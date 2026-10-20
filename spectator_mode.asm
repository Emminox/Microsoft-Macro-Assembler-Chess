; =====================================================================
;  spectator_mode.asm  -  Modo espectador (tercer cliente, solo lectura)
;  [CAMBIO Menu principal] modulo nuevo.
;
;  Sigue el "Diagrama Modo espectador" del Hito 1: usa los mismos
;  modulos que el modo jugador, pero sin mover piezas:
;    spectator_mode -> sync_manager (unirse y consultar la partida)
;    spectator_mode -> ui_console   (dibujar tablero y mensajes)
;  El espectador corre su propio servicio Python con --color s.
;  [CAMBIO Lista de partidas] Primero ve la lista de partidas en linea
;  que no han terminado y elige una (ya no necesita saber su id). Se une
;  a la partida, la reconstruye (validando cada jugada, igual que un
;  jugador) y cada WATCH_POLL_MS consulta si hubo jugadas nuevas. Nunca
;  registra jugadas propias, asi que nunca envia nada a Firebase.
;  'm' vuelve al menu principal.
;
;  Quien usa este modulo: main.asm (opcion 3 del menu principal).
;  Llama a: sync_manager.asm (Sync_ListGames, Sync_GetListedGame,
;  Sync_Watch, Sync_Join, Sync_Poll, Sync_GetAbandonedBy),
;  ui_console.asm (UI_DrawBoard, UI_ShowMessage, UI_ShowStatus,
;  UI_ChooseTheme, UI_ClearLastMove, UI_MarkLastMove, UI_CheckKey,
;  UI_ShowGameItem, UI_ReadNumber),
;  board.asm (Board_Init), file_manager.asm (File_NewGame) y
;  move_validator.asm (Game_Status).
; =====================================================================

INCLUDE Irvine32.inc
INCLUDE archess.inc

PUBLIC Spectator_Run

WATCH_POLL_MS EQU 1000                  ; cada cuanto se consulta la partida

.data
spTitle      BYTE "=== arChess 4.0 - Modo espectador ===",0
spHelp       BYTE "Partida en vivo (solo lectura).  'm' = volver al menu.",0
spNoService  BYTE "Sin respuesta del servicio (archess_service.py). Reintentando... ('m' = menu)",0
; [CAMBIO Lista de partidas]
spSearching  BYTE "Buscando partidas en linea en curso...",0
spListTitle  BYTE "Partidas en curso:",0
spNoGames    BYTE "No hay partidas en linea en curso.",0
spOffline    BYTE "Conexion perdida. Reintentando...",0
spBadRemote  BYTE "Aviso: el estado remoto trae una jugada invalida; no se aplico.",0
spTurnW      BYTE "Juegan las BLANCAS...",0
spTurnB      BYTE "Juegan las NEGRAS...",0
spCheck      BYTE ">>> JAQUE <<<",0
spMateW      BYTE "JAQUE MATE. Ganan las BLANCAS!",0
spMateB      BYTE "JAQUE MATE. Ganan las NEGRAS!",0
spStale      BYTE "AHOGADO (tablas). La partida termina en empate.",0
spInsuf      BYTE "TABLAS por material insuficiente: ningun bando puede dar mate.",0
spResignW    BYTE "Las BLANCAS abandonaron. Ganan las NEGRAS!",0
spResignB    BYTE "Las NEGRAS abandonaron. Ganan las BLANCAS!",0
abandoned    DWORD 0                    ; 1 = la partida fue abandonada
offShown     DWORD 0                    ; 1 = ya se aviso que no hay conexion
badShown     DWORD 0                    ; 1 = ya se aviso que el estado remoto es invalido

.code

; ---------------------------------------------------------------------
;  Spectator_Run
;  Muestra una partida en linea en vivo hasta que el jugador presiona
;  'm' o la partida termina (mate, tablas o abandono). Vuelve al menu.
;  Lo llama: main (opcion 3 del menu principal).
; ---------------------------------------------------------------------
Spectator_Run PROC USES ebx
    LOCAL listed:DWORD                  ; [CAMBIO Lista de partidas] partidas en la lista
    LOCAL moves:DWORD                   ; jugadas de la partida que se esta listando
    ; EBX = resultado de Game_Status de la posicion mostrada
    ;       (antes, en la lista: numero de la partida que se muestra)
    INVOKE Board_Init                   ; empezar de cero (como una partida nueva)
    INVOKE File_NewGame
    INVOKE UI_ClearLastMove
    mov  abandoned, 0
    mov  offShown, 0
    mov  badShown, 0
    INVOKE UI_ChooseTheme

    call Clrscr
    INVOKE UI_ShowStatus, OFFSET spTitle, MSG_INFO
    ; >>> INICIO CAMBIO [Lista de partidas] ----------------------------
    ; ---- elegir la partida: lista de partidas en linea sin terminar ----
    INVOKE UI_ShowMessage, OFFSET spSearching
sr_list:                                ; pedir la lista al servicio
    INVOKE Sync_ListGames               ; EAX = cantidad, o -1 sin conexion
    cmp  eax, -1
    jne  sr_gotList
    cmp  offShown, 1
    je   sr_listWait
    INVOKE UI_ShowStatus, OFFSET spNoService, MSG_WARN
    mov  offShown, 1
sr_listWait:                            ; esperar y reintentar ('m' = menu)
    INVOKE UI_CheckKey
    cmp  eax, 'm'
    je   sr_exit
    mov  eax, WATCH_POLL_MS
    call Delay
    jmp  sr_list
sr_gotList:                             ; EAX = partidas en curso
    mov  offShown, 0
    mov  listed, eax
    cmp  eax, 0
    jne  sr_showList
    INVOKE UI_ShowStatus, OFFSET spNoGames, MSG_WARN
    call WaitMsg
    jmp  sr_exit
sr_showList:                            ; mostrar una linea por partida
    INVOKE UI_ShowStatus, OFFSET spListTitle, MSG_INFO
    mov  ebx, 0                         ; EBX = indice de la partida
sr_item:                                ; muestra la partida EBX
    INVOKE Sync_GetListedGame, ebx, ADDR moves ; EAX -> id
    lea  edx, [ebx+1]                   ; numero que ve el usuario (1, 2, ...)
    INVOKE UI_ShowGameItem, edx, eax, moves
    inc  ebx
    cmp  ebx, listed
    jb   sr_item
    INVOKE UI_ReadNumber, listed        ; EAX = 0..listed
    cmp  eax, 0
    je   sr_exit                        ; 0 = volver al menu
    dec  eax                            ; numero 1.. -> indice 0..
    INVOKE Sync_Watch, eax              ; decirle al servicio cual mirar
    cmp  eax, SYNC_OK
    je   sr_join
    INVOKE UI_ShowStatus, OFFSET spNoService, MSG_WARN
    call WaitMsg
    jmp  sr_exit
    ; <<< FIN CAMBIO [Lista de partidas] -------------------------------

    ; ---- unirse a la partida (mismo Sync_Join que un jugador) ----
sr_join:                                ; intento de conexion
    INVOKE Sync_Join
    cmp  eax, SYNC_OFFLINE
    jne  sr_joined
    cmp  offShown, 1
    je   sr_joinWait
    INVOKE UI_ShowStatus, OFFSET spNoService, MSG_WARN
    mov  offShown, 1
sr_joinWait:                            ; esperar y reintentar ('m' = menu)
    INVOKE UI_CheckKey
    cmp  eax, 'm'
    je   sr_exit
    mov  eax, WATCH_POLL_MS
    call Delay
    jmp  sr_join
sr_joined:                              ; conectado (EAX = resultado de Sync_Join)
    mov  offShown, 0
    cmp  eax, SYNC_ABANDONED
    jne  sr_mark
    mov  abandoned, 1
sr_mark:                                ; resaltar la ultima jugada remota
    INVOKE UI_MarkLastMove

    ; ---- dibujar la posicion actual ----
sr_draw:                                ; se vuelve aqui cada vez que la partida cambia
    call Clrscr
    INVOKE UI_ShowStatus, OFFSET spTitle, MSG_INFO
    INVOKE UI_ShowMessage, OFFSET spHelp
    movzx eax, sideToMove
    INVOKE Game_Status, eax             ; EAX = GS_* del jugador en turno
    mov  ebx, eax
    mov  eax, 0                         ; showCheck: pintar al rey solo en jaque o mate
    cmp  ebx, GS_CHECK
    je   sr_check
    cmp  ebx, GS_CHECKMATE
    jne  sr_board
sr_check:                               ; hay jaque (o mate)
    mov  eax, 1
sr_board:                               ; EAX = showCheck
    INVOKE UI_DrawBoard, eax
    call Crlf

    ; ---- ¿termino la partida? ----
    cmp  abandoned, 1
    je   sr_resigned
    cmp  ebx, GS_CHECKMATE
    je   sr_mate
    cmp  ebx, GS_STALEMATE
    je   sr_stale
    cmp  ebx, GS_INSUFFICIENT
    je   sr_insuf
    ; ---- sigue: de quien es el turno ----
    cmp  sideToMove, COLOR_WHITE
    jne  sr_turnB
    INVOKE UI_ShowMessage, OFFSET spTurnW
    jmp  sr_turnShown
sr_turnB:                               ; turno de las negras
    INVOKE UI_ShowMessage, OFFSET spTurnB
sr_turnShown:                           ; ¿hay jaque?
    cmp  ebx, GS_CHECK
    jne  sr_wait
    INVOKE UI_ShowStatus, OFFSET spCheck, MSG_WARN

    ; ---- esperar cambios ----
sr_wait:                                ; revisar teclado y consultar la partida
    INVOKE UI_CheckKey
    cmp  eax, 'm'
    je   sr_exit
    INVOKE Sync_Poll
    cmp  eax, SYNC_NEWMOVES
    je   sr_newMoves
    cmp  eax, SYNC_ABANDONED
    je   sr_gotAbandoned
    cmp  eax, SYNC_OFFLINE
    je   sr_offline
    cmp  eax, SYNC_BADREMOTE
    je   sr_bad
    mov  offShown, 0                    ; hay conexion
    jmp  sr_pause
sr_offline:                             ; sin conexion: avisar una sola vez
    cmp  offShown, 1
    je   sr_pause
    INVOKE UI_ShowStatus, OFFSET spOffline, MSG_WARN
    mov  offShown, 1
    jmp  sr_pause
sr_bad:                                 ; estado remoto invalido: avisar una sola vez
    cmp  badShown, 1
    je   sr_pause
    INVOKE UI_ShowStatus, OFFSET spBadRemote, MSG_WARN
    mov  badShown, 1
sr_pause:                               ; esperar antes de volver a consultar
    mov  eax, WATCH_POLL_MS
    call Delay
    jmp  sr_wait
sr_gotAbandoned:                        ; alguien abandono
    mov  abandoned, 1
sr_newMoves:                            ; la partida cambio: redibujar
    mov  offShown, 0
    INVOKE UI_MarkLastMove
    jmp  sr_draw

    ; ---- fin de la partida ----
sr_resigned:                            ; ¿quien abandono?
    INVOKE Sync_GetAbandonedBy
    cmp  eax, COLOR_WHITE
    jne  sr_resignedB
    INVOKE UI_ShowStatus, OFFSET spResignW, MSG_END
    jmp  sr_end
sr_resignedB:                           ; abandonaron las negras
    INVOKE UI_ShowStatus, OFFSET spResignB, MSG_END
    jmp  sr_end
sr_mate:                                ; el jugador en turno esta mateado
    cmp  sideToMove, COLOR_WHITE
    je   sr_mateWhite
    INVOKE UI_ShowStatus, OFFSET spMateW, MSG_END
    jmp  sr_end
sr_mateWhite:                           ; las blancas estan mateadas
    INVOKE UI_ShowStatus, OFFSET spMateB, MSG_END
    jmp  sr_end
sr_stale:                               ; ahogado
    INVOKE UI_ShowStatus, OFFSET spStale, MSG_END
    jmp  sr_end
sr_insuf:                               ; material insuficiente
    INVOKE UI_ShowStatus, OFFSET spInsuf, MSG_END
sr_end:                                 ; resultado a la vista
    call WaitMsg
sr_exit:                                ; volver al menu principal
    ret
Spectator_Run ENDP

END
