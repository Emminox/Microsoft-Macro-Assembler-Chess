; =====================================================================
;  replay_manager.asm  -  Reproduccion (replay) de una partida guardada
;  [CAMBIO Replay] modulo nuevo (nombre sugerido en la seccion 8 del
;  enunciado: replay_manager.asm).
;
;  Reproduce la partida guardada en moves.log, con navegacion entre
;  jugadas (requisito de la seccion 6): el usuario avanza y retrocede
;  jugada por jugada y ve el tablero en cada posicion. Es SOLO LECTURA:
;  no escribe archivos ni modifica moves.log.
;
;  Como no hay forma de "deshacer" una jugada, para mostrar la posicion
;  despues de k jugadas se RECONSTRUYE desde el inicio aplicando las
;  primeras k (igual que Sync_Rebuild en el modo en linea). Cada jugada
;  se valida con Move_IsLegal antes de aplicarla.
;
;  Quien usa este modulo: main.asm (opcion del menu principal).
;  Llama a: file_manager.asm (File_LoadMoveList, File_GetLoadedMove,
;  File_NewGame, File_RecordMove), move_validator.asm (Move_Parse,
;  Move_IsLegal, Move_Format, Move_Apply, Game_Status), board.asm
;  (Board_Init) y ui_console.asm (UI_DrawBoard, UI_ShowStatus,
;  UI_ShowMessage, UI_ChooseTheme, UI_ClearLastMove, UI_MarkLastMove).
; =====================================================================

INCLUDE Irvine32.inc
INCLUDE archess.inc

PUBLIC Replay_Run

; Ayudante privado: reconstruye la posicion tras 'upTo' jugadas.
Replay_RebuildTo PROTO, upTo:DWORD

.data
; [CAMBIO Seguridad XOR] la partida se lee del historial CIFRADO (partida.sec)
; y se descifra a un archivo temporal para reproducirla.
rpEncFile  BYTE "partida.sec",0         ; historial cifrado (lo escribe main)
rpTmpFile  BYTE "replay_plain.txt",0    ; descifrado temporal
rpTitle    BYTE "=== arChess 4.0 - Replay ===",0
rpHelp     BYTE "n / Enter = siguiente,  p = anterior,  m = volver al menu.",0
rpEmpty    BYTE "No hay una partida guardada para reproducir (moves.log vacio).",0
rpMovePre  BYTE "Jugada ",0
rpMoveMid  BYTE " de ",0
rpStart    BYTE "(posicion inicial)",0

.code

; ---------------------------------------------------------------------
;  Replay_Run
;  Carga moves.log y deja navegar la partida jugada por jugada hasta que
;  el usuario presiona 'm'. Vuelve al menu principal.
;  Lo llama: main (opcion "Replay" del menu principal).
; ---------------------------------------------------------------------
Replay_Run PROC USES ebx
    LOCAL total:DWORD, k:DWORD           ; total de jugadas y jugada mostrada (0..total)

    INVOKE UI_ClearLastMove
    ; ---- descifrar el historial y cargarlo ----
    INVOKE Sec_DecryptFile, OFFSET rpEncFile, OFFSET rpTmpFile
    cmp  eax, 1
    jne  rp_none                        ; no hay partida cifrada guardada
    INVOKE File_LoadMoveList, OFFSET rpTmpFile
    cmp  eax, 0
    jle  rp_none                        ; -1 (no existe) o 0 (sin jugadas)
    mov  total, eax

    INVOKE UI_ChooseTheme               ; elegir el tema, como en el espectador
    mov  k, 0                           ; empezar en la posicion inicial

rp_show:                                ; dibujar la posicion tras 'k' jugadas
    INVOKE Replay_RebuildTo, k
    call Clrscr
    INVOKE UI_ShowStatus, OFFSET rpTitle, MSG_INFO
    INVOKE UI_ShowMessage, OFFSET rpHelp
    ; ---- contador "Jugada k de total" (o "posicion inicial") ----
    cmp  k, 0
    jne  rp_counter
    INVOKE UI_ShowMessage, OFFSET rpStart
    jmp  rp_status
rp_counter:                             ; "Jugada k de total"
    mov  edx, OFFSET rpMovePre
    call WriteString
    mov  eax, k
    call WriteDec
    mov  edx, OFFSET rpMoveMid
    call WriteString
    mov  eax, total
    call WriteDec
    call Crlf
rp_status:                              ; estado para pintar jaque/mate
    movzx eax, sideToMove
    INVOKE Game_Status, eax
    mov  ebx, eax                       ; EBX = GS_*
    mov  eax, 0                         ; showCheck
    cmp  ebx, GS_CHECK
    je   rp_chk
    cmp  ebx, GS_CHECKMATE
    jne  rp_board
rp_chk:                                 ; hay jaque (o mate): pintar al rey
    mov  eax, 1
rp_board:                               ; EAX = showCheck
    INVOKE UI_DrawBoard, eax
    call Crlf

rp_key:                                 ; leer una tecla (bloqueante, sin eco)
    call ReadChar                       ; AL = caracter
    cmp  al, 'A'
    jb   rp_k2
    cmp  al, 'Z'
    ja   rp_k2
    or   al, 20h                        ; mayuscula -> minuscula
rp_k2:                                  ; AL normalizado
    cmp  al, 'm'
    je   rp_exit
    cmp  al, 'p'
    je   rp_prev
    cmp  al, 'n'
    je   rp_next
    cmp  al, 0Dh                        ; Enter = siguiente
    je   rp_next
    cmp  al, ' '                        ; espacio = siguiente
    je   rp_next
    jmp  rp_key                         ; otra tecla: se ignora

rp_next:                                ; avanzar una jugada (si no es el final)
    mov  eax, k
    cmp  eax, total
    jae  rp_key                         ; ya en la ultima posicion
    inc  k
    jmp  rp_show
rp_prev:                                ; retroceder una jugada (si no es el inicio)
    cmp  k, 0
    je   rp_key                         ; ya en la posicion inicial
    dec  k
    jmp  rp_show

rp_none:                                ; no hay partida que reproducir
    call Clrscr
    INVOKE UI_ShowStatus, OFFSET rpTitle, MSG_INFO
    INVOKE UI_ShowStatus, OFFSET rpEmpty, MSG_WARN
    call WaitMsg
rp_exit:                                ; volver al menu principal
    ret
Replay_Run ENDP

; ---------------------------------------------------------------------
;  Replay_RebuildTo(upTo)  (privado)
;  Reconstruye el tablero y el historial visible aplicando las primeras
;  'upTo' jugadas de moves.log (ya cargadas por File_LoadMoveList). Se
;  parte de la posicion inicial. Si una jugada resulta corrupta o ilegal
;  se detiene ahi (igual que Sync_Rebuild).
;  Lo llama: Replay_Run.
; ---------------------------------------------------------------------
Replay_RebuildTo PROC USES ebx esi, upTo:DWORD
    LOCAL fr:DWORD, fc:DWORD, tr:DWORD, tc:DWORD, promo:DWORD
    LOCAL mtext[MOVE_TEXT_SIZE]:BYTE    ; jugada normalizada para el historial

    INVOKE Board_Init                   ; posicion inicial
    INVOKE File_NewGame                 ; historial visible vacio (version 0)
    mov  esi, 0                         ; ESI = indice de la jugada a aplicar
rb_loop:                                ; aplica la jugada ESI si aun faltan
    mov  eax, esi
    cmp  eax, upTo
    jae  rb_done                        ; ya se aplicaron las 'upTo' pedidas
    INVOKE File_GetLoadedMove, esi
    cmp  eax, 0
    je   rb_done                        ; no hay mas jugadas cargadas
    mov  ebx, eax                       ; EBX -> texto (INVOKE usa EAX para los ADDR)
    INVOKE Move_Parse, ebx, ADDR fr, ADDR fc, ADDR tr, ADDR tc, ADDR promo
    cmp  eax, 1
    jne  rb_done                        ; formato invalido: parar
    INVOKE Move_IsLegal, fr, fc, tr, tc, promo
    cmp  eax, 1
    jne  rb_done                        ; ilegal en esta posicion: parar
    INVOKE Move_Format, fr, fc, tr, tc, promo, ADDR mtext
    INVOKE Move_Apply, fr, fc, tr, tc, promo
    INVOKE File_RecordMove, ADDR mtext
    inc  esi
    jmp  rb_loop
rb_done:                                ; posicion reconstruida
    INVOKE UI_MarkLastMove              ; resaltar la ultima jugada aplicada
    ret
Replay_RebuildTo ENDP

END
