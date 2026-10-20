; =====================================================================
;  sync_manager.asm  -  Sincronizacion de la partida en linea
;  [CAMBIO Juego en linea] modulo nuevo.
;
;  Implementa el protocolo de los Hitos 1 y 2 (ADR3: Firebase con campo
;  "version"). La logica esta toda aqui, en MASM (ADR2); el servicio
;  Python solo sube y baja los datos.
;
;  Diagramas de secuencia que sigue:
;   1) Jugada normal: el cliente valida y aplica la jugada localmente,
;      el estado queda en game_state.json / moves.log y se envia
;      ("push") con su version; el servicio la acepta. El otro cliente
;      la recibe al consultar ("pull") y la muestra.
;   2) Falla / timeout: si el servicio no responde a tiempo, la jugada
;      queda PENDIENTE (ya esta guardada en los archivos locales) y se
;      avisa "Conexion perdida". [CAMBIO Reenvio manual] No se reintenta
;      sola: el jugador la reenvia con 'r' (main llama a Sync_Push).
;   3) Conflicto de version: si el servicio rechaza por version
;      desactualizada, se pide el ultimo estado, se REVALIDA la propia
;      jugada sobre ese estado y, si sigue siendo legal, se reintenta con
;      la version nueva.
;  Reconexion: al iniciar (o al volver la conexion) se pide el estado
;  remoto y, si su version es mayor que la local, la partida se
;  reconstruye jugada por jugada, validando cada una con Move_IsLegal
;  (el estado remoto es una entrada externa: no se confia en el).
;
;  Quien usa este modulo: main.asm.
;  Llama a: network_connector.asm (Net_Request, Net_GetResponse),
;  file_manager.asm (historial, lectura del moves.log remoto, gameId),
;  board.asm (Board_Init) y move_validator.asm (Move_Parse,
;  Move_IsLegal, Move_Format, Move_Apply).
; =====================================================================

INCLUDE Irvine32.inc
INCLUDE archess.inc

PUBLIC Sync_Join, Sync_GetMyColor, Sync_HasPending, Sync_Push, Sync_Poll
PUBLIC Sync_Resign, Sync_GetAbandonedBy     ; [CAMBIO Menu principal]
PUBLIC Sync_ListGames, Sync_GetListedGame, Sync_Watch ; [CAMBIO Lista de partidas]

; ---- Ayudantes privados ----
Sync_Pull    PROTO, force:DWORD
Sync_Rebuild PROTO
Sync_RecoverPending PROTO

NET_TIMEOUT_MS EQU 5000                 ; espera maxima por el servicio (join/push/pull)

.data
myColor          DWORD COLOR_WHITE      ; color de este cliente (lo asigna el servicio)
confirmedVersion DWORD 0                ; ultima version que Firebase tiene confirmada
remoteVersion    DWORD 0                ; "version" leida de la respuesta de pull
onlineGameId     BYTE GAME_ID_SIZE DUP(0) ; id de la partida en linea
colorText        BYTE 4 DUP(0)          ; "w" o "b" leido de la respuesta de join
ownMove          BYTE MOVE_TEXT_SIZE DUP(0) ; jugada propia a revalidar en un conflicto
remoteLog        BYTE "remote_moves.log",0 ; moves.log de Firebase (lo escribe Python)
opJoin           BYTE "join",0
opPush           BYTE "push",0
opPull           BYTE "pull",0
keyGameId        BYTE "gameId",0
keyColor         BYTE "color",0
keyVersion       BYTE "version",0
; ---- Recuperar una jugada pendiente de la ejecucion anterior ----
localState       BYTE "game_state.json",0 ; archivos que dejo la ejecucion anterior
localLog         BYTE "moves.log",0
localGameId      BYTE GAME_ID_SIZE DUP(0) ; gameId de ese game_state.json
stateBuf         BYTE 1024 DUP(0)       ; texto de ese game_state.json
; >>> INICIO CAMBIO [Menu principal] -----------------------------------
; ---- Abandono (tecla 'x'): Firebase guarda "status": "abandoned" y
;      "abandonedBy": "w"/"b"; pull los devuelve en su respuesta ----
opResign         BYTE "resign",0
keyStatus        BYTE "status",0
keyAbandonedBy   BYTE "abandonedBy",0
stAbandoned      BYTE "abandoned",0
remoteStatus     BYTE 24 DUP(0)         ; "status" leido de la respuesta de pull
abandonedText    BYTE 4 DUP(0)          ; "abandonedBy" leido de la respuesta
abandonedBy      DWORD COLOR_NONE       ; color de quien abandono
; <<< FIN CAMBIO [Menu principal] --------------------------------------
; >>> INICIO CAMBIO [Lista de partidas] --------------------------------
; ---- Partidas en curso para el espectador: el servicio escribe
;      games_list.txt con una linea por partida: "<gameId> <version>" ----
MAX_LISTED       EQU 20                 ; partidas que se muestran como maximo
opList           BYTE "list",0
opWatch          BYTE "watch",0
gamesFile        BYTE "games_list.txt",0
listBuf          BYTE 2048 DUP(0)       ; texto de games_list.txt
listIds          BYTE MAX_LISTED * GAME_ID_SIZE DUP(0) ; id de cada partida (con 0 final)
listVersions     DWORD MAX_LISTED DUP(0) ; jugadas de cada partida
listCount        DWORD 0                ; partidas leidas
; <<< FIN CAMBIO [Lista de partidas] -----------------------------------

.code

; ---------------------------------------------------------------------
;  Sync_Join  ->  EAX = SYNC_OK / SYNC_OFFLINE / SYNC_BADREMOTE
;  Se conecta a la partida en linea: el servicio responde el gameId y el
;  color de este cliente. Luego trae el estado remoto; si la partida ya
;  tenia jugadas (reconexion tras una caida), la reconstruye.
;  Si el juego se cerro con una jugada propia sin enviar, la recupera
;  (Sync_RecoverPending) y retorna SYNC_RECOVERED: queda pendiente y el
;  jugador la reenvia con 'r' [CAMBIO Reenvio manual].
;  Lo llaman: main (al elegir el modo en linea; se repite mientras
;  retorne SYNC_OFFLINE) y Spectator_Run [CAMBIO Menu principal].
; ---------------------------------------------------------------------
Sync_Join PROC USES ebx
    INVOKE Net_Request, OFFSET opJoin, 0, NET_TIMEOUT_MS
    cmp  eax, NET_OK
    jne  sj_offline
    INVOKE Net_GetResponse
    mov  ebx, eax                       ; EBX -> texto de la respuesta
    INVOKE File_JsonGetStr, ebx, OFFSET keyGameId, OFFSET onlineGameId, GAME_ID_SIZE
    cmp  eax, 1
    jne  sj_bad                         ; respuesta sin gameId
    INVOKE File_JsonGetStr, ebx, OFFSET keyColor, OFFSET colorText, SIZEOF colorText
    mov  myColor, COLOR_WHITE
    cmp  colorText, 'w'
    je   sj_colorSet
    mov  myColor, COLOR_BLACK
    cmp  colorText, 'b'
    je   sj_colorSet
    mov  myColor, COLOR_NONE            ; [CAMBIO Menu principal] 's' = espectador: no juega
sj_colorSet:                            ; color ya asignado
    INVOKE File_SetGameId, OFFSET onlineGameId  ; game_state.json lleva el id en linea
    mov  confirmedVersion, 0
    INVOKE Sync_Pull, 0                 ; traer la partida (reanudar si ya tenia jugadas)
    cmp  eax, SYNC_NEWMOVES
    je   sj_ok
    cmp  eax, SYNC_NOCHANGE
    je   sj_ok
    ret                                 ; SYNC_OFFLINE, SYNC_BADREMOTE o SYNC_ABANDONED
sj_ok:                                  ; conectado y al dia
    INVOKE Sync_RecoverPending          ; ¿quedo una jugada sin enviar?
    cmp  eax, 1
    je   sj_recovered
    mov  eax, SYNC_OK
    ret
sj_recovered:                           ; jugada recuperada: queda pendiente
    mov  eax, SYNC_RECOVERED
    ret
sj_offline:                             ; el servicio no respondio
    mov  eax, SYNC_OFFLINE
    ret
sj_bad:                                 ; respuesta invalida
    mov  eax, SYNC_BADREMOTE
    ret
Sync_Join ENDP

; ---------------------------------------------------------------------
;  Sync_GetMyColor  ->  EAX = COLOR_WHITE / COLOR_BLACK / COLOR_NONE
;  (COLOR_NONE = espectador [CAMBIO Menu principal]).
;  Lo llama: main (para saber si le toca jugar o esperar al rival).
; ---------------------------------------------------------------------
Sync_GetMyColor PROC
    mov  eax, myColor
    ret
Sync_GetMyColor ENDP

; ---------------------------------------------------------------------
;  Sync_HasPending  ->  EAX = 1 si hay una jugada local sin confirmar
;  Hay jugada pendiente cuando el historial local tiene mas jugadas que
;  la ultima version confirmada por Firebase.
;  Lo llama: main (para ofrecer 'r' = reenviar).
; ---------------------------------------------------------------------
Sync_HasPending PROC
    INVOKE File_GetMoveCount            ; EAX = version local
    cmp  eax, confirmedVersion
    ja   hp_yes
    mov  eax, 0
    ret
hp_yes:                                 ; hay jugadas sin confirmar
    mov  eax, 1
    ret
Sync_HasPending ENDP

; ---------------------------------------------------------------------
;  Sync_Push  ->  EAX = SYNC_OK / SYNC_OFFLINE / SYNC_CONFLICT_RETRY /
;                        SYNC_CONFLICT_DROP / SYNC_BADREMOTE
;  Envia la jugada pendiente. El servicio lee game_state.json y
;  moves.log (ya escritos por File_SaveState) y los sube solo si la
;  version remota es la anterior a la local.
;   - Aceptada          -> SYNC_OK (queda confirmada).
;   - Sin respuesta     -> SYNC_OFFLINE (sigue pendiente, guardada en disco).
;   - Version vieja     -> conflicto (diagrama del Hito 2): se guarda la
;     propia jugada, se trae el ultimo estado y se revalida la jugada
;     sobre el. Si le toca a este cliente y sigue siendo legal, se aplica
;     de nuevo (SYNC_CONFLICT_RETRY: main vuelve a guardar y a enviar);
;     si no, se descarta (SYNC_CONFLICT_DROP).
;  Lo llama: main (despues de guardar el turno y, [CAMBIO Reenvio manual],
;  cuando el jugador presiona 'r' para reenviar una jugada pendiente).
; ---------------------------------------------------------------------
Sync_Push PROC USES ebx
    LOCAL fr:DWORD, fc:DWORD, tr:DWORD, tc:DWORD, promo:DWORD ; jugada revalidada
    LOCAL moveText[MOVE_TEXT_SIZE]:BYTE ; jugada normalizada para el historial

    INVOKE Net_Request, OFFSET opPush, 0, NET_TIMEOUT_MS
    cmp  eax, NET_OK
    je   sp_accepted
    cmp  eax, NET_OUTDATED
    je   sp_conflict
    mov  eax, SYNC_OFFLINE              ; timeout o error: sigue pendiente
    ret
sp_accepted:                            ; Firebase ya tiene esta version
    INVOKE File_GetMoveCount
    mov  confirmedVersion, eax
    mov  eax, SYNC_OK
    ret

sp_conflict:                            ; rechazo: version desactualizada
    ; ---- 1) guardar la propia jugada (la ultima del historial) ----
    INVOKE File_GetMoveCount
    dec  eax
    INVOKE File_GetMove, eax            ; EAX -> texto de la jugada propia
    INVOKE Str_copy, eax, OFFSET ownMove
    ; ---- 2) pedir el ultimo estado y reconstruir la partida con el ----
    INVOKE Sync_Pull, 1                 ; 1 = reconstruir aunque la version no sea mayor
    cmp  eax, SYNC_NEWMOVES
    jne  sp_done                        ; SYNC_OFFLINE o SYNC_BADREMOTE: se informa tal cual
    ; ---- 3) revalidar la jugada propia sobre el estado nuevo ----
    movzx eax, sideToMove
    cmp  eax, myColor
    jne  sp_drop                        ; ya no es el turno de este cliente
    lea  ebx, ownMove                   ; EBX -> jugada (INVOKE usa EAX para los ADDR)
    INVOKE Move_Parse, ebx, ADDR fr, ADDR fc, ADDR tr, ADDR tc, ADDR promo
    cmp  eax, 1
    jne  sp_drop
    INVOKE Move_IsLegal, fr, fc, tr, tc, promo
    cmp  eax, 1
    jne  sp_drop                        ; ya no es legal en la posicion nueva
    INVOKE Move_Format, fr, fc, tr, tc, promo, ADDR moveText
    INVOKE Move_Apply, fr, fc, tr, tc, promo
    INVOKE File_RecordMove, ADDR moveText ; queda pendiente con la version nueva
    mov  eax, SYNC_CONFLICT_RETRY
    ret
sp_drop:                                ; la jugada propia se descarta
    mov  eax, SYNC_CONFLICT_DROP
sp_done:                                ; EAX = resultado
    ret
Sync_Push ENDP

; ---------------------------------------------------------------------
;  Sync_Poll  ->  EAX = SYNC_NEWMOVES / SYNC_NOCHANGE / SYNC_OFFLINE /
;                        SYNC_BADREMOTE / SYNC_ABANDONED
;  Consulta si el rival ya jugo (solo LEE el estado remoto).
; >>> INICIO CAMBIO [Reenvio manual] -----------------------------------
;  Problema: si quedaba una jugada pendiente, Sync_Poll la reenviaba
;  sola en cada consulta; el equipo pidio que el reenvio sea una accion
;  del jugador, como en el diagrama de falla del Hito 2 (se avisa
;  "Conexion perdida. Jugada guardada offline" y se espera).
;  Solucion: Sync_Poll ya no envia nada; main ofrece 'r' = reenviar y
;  llama a Sync_Push cuando el jugador lo pide.
; <<< FIN CAMBIO [Reenvio manual] --------------------------------------
;  Lo llaman: main (mientras espera la jugada del rival) y Spectator_Run.
; ---------------------------------------------------------------------
Sync_Poll PROC
    INVOKE Sync_Pull, 0                 ; traer el estado remoto
    ret
Sync_Poll ENDP

; >>> INICIO CAMBIO [Menu principal] -----------------------------------
; ---------------------------------------------------------------------
;  Sync_Resign  ->  EAX = SYNC_OK / SYNC_OFFLINE
;  Abandona la partida: el servicio marca en Firebase "status":
;  "abandoned" y "abandonedBy" con el color de este cliente. La version
;  no cambia (sigue siendo la cantidad de jugadas). El rival lo ve en su
;  siguiente consulta (Sync_Pull -> SYNC_ABANDONED) y gana.
;  Lo llama: main (tecla 'x' en linea).
; ---------------------------------------------------------------------
Sync_Resign PROC
    INVOKE Net_Request, OFFSET opResign, 0, NET_TIMEOUT_MS
    cmp  eax, NET_OK
    jne  rs_offline
    mov  eax, myColor
    mov  abandonedBy, eax
    mov  eax, SYNC_OK
    ret
rs_offline:                             ; no se pudo avisar
    mov  eax, SYNC_OFFLINE
    ret
Sync_Resign ENDP

; ---------------------------------------------------------------------
;  Sync_GetAbandonedBy  ->  EAX = COLOR_WHITE / COLOR_BLACK
;  Color de quien abandono (valido despues de SYNC_ABANDONED).
;  Lo llaman: main y Spectator_Run (para el mensaje del resultado).
; ---------------------------------------------------------------------
Sync_GetAbandonedBy PROC
    mov  eax, abandonedBy
    ret
Sync_GetAbandonedBy ENDP
; <<< FIN CAMBIO [Menu principal] --------------------------------------

; >>> INICIO CAMBIO [Lista de partidas] --------------------------------
; ---------------------------------------------------------------------
;  Problema: para mirar una partida, el espectador tenia que conocer su
;  id y ponerlo al lanzar el servicio (--game).
;  Solucion: el servicio lista las partidas en linea que no han
;  terminado (Sync_ListGames), el espectador elige una y se le dice al
;  servicio cual mirar (Sync_Watch); despues todo sigue igual (Sync_Join).
; ---------------------------------------------------------------------

; ---------------------------------------------------------------------
;  Sync_ListGames  ->  EAX = cantidad de partidas (0..MAX_LISTED), o -1
;  Pide al servicio las partidas en curso ("list"): el servicio escribe
;  games_list.txt ("<gameId> <version>" por linea). Se guardan el id y
;  la cantidad de jugadas de cada una. EAX = -1 si no hay conexion.
;  Lo llama: Spectator_Run.
; ---------------------------------------------------------------------
Sync_ListGames PROC USES ebx esi edi
    ; ESI recorre el texto; EDI -> id que se esta copiando; EBX = caracteres que caben
    mov  listCount, 0
    INVOKE Net_Request, OFFSET opList, 0, NET_TIMEOUT_MS
    cmp  eax, NET_OK
    jne  lg_offline
    INVOKE File_ReadText, OFFSET gamesFile, OFFSET listBuf, SIZEOF listBuf
    cmp  eax, -1
    je   lg_offline                     ; no se pudo leer la lista
    mov  esi, OFFSET listBuf
lg_line:                                ; ESI = inicio de una linea
    cmp  listCount, MAX_LISTED
    jae  lg_done                        ; ya no caben mas
    mov  al, [esi]
    cmp  al, 0
    je   lg_done                        ; fin del texto
    cmp  al, 0Dh
    je   lg_skip                        ; linea vacia (o el LF de un CR LF)
    cmp  al, 0Ah
    je   lg_skip
    ; ---- copiar el id (hasta el espacio) ----
    mov  eax, listCount
    imul eax, GAME_ID_SIZE
    lea  edi, listIds[eax]              ; EDI -> lugar del id numero listCount
    mov  ebx, GAME_ID_SIZE - 1
lg_id:                                  ; copia un caracter del id
    mov  al, [esi]
    cmp  al, ' '
    jbe  lg_idEnd                       ; espacio, fin de linea o fin del texto
    cmp  ebx, 0
    je   lg_idNext                      ; id demasiado largo: se recorta
    mov  [edi], al
    inc  edi
    dec  ebx
lg_idNext:                              ; siguiente caracter del id
    inc  esi
    jmp  lg_id
lg_idEnd:                               ; cerrar el id
    mov  BYTE PTR [edi], 0
    ; ---- jugadas: el numero despues del espacio (0 si falta) ----
    mov  ebx, 0                         ; EBX = numero acumulado
    cmp  BYTE PTR [esi], ' '
    jne  lg_store
    inc  esi
lg_digit:                               ; un digito por vuelta
    movzx eax, BYTE PTR [esi]
    sub  eax, '0'
    cmp  eax, 9
    ja   lg_store                       ; no es digito: fin del numero
    imul ebx, 10
    add  ebx, eax
    inc  esi
    jmp  lg_digit
lg_store:                               ; guardar las jugadas de esta partida
    mov  eax, listCount
    mov  listVersions[eax*4], ebx
    inc  listCount
lg_toEnd:                               ; saltar el resto de la linea
    mov  al, [esi]
    cmp  al, 0
    je   lg_done
    cmp  al, 0Ah
    je   lg_skip
    inc  esi
    jmp  lg_toEnd
lg_skip:                                ; pasar al siguiente caracter/linea
    inc  esi
    jmp  lg_line
lg_done:                                ; lista completa
    mov  eax, listCount
    ret
lg_offline:                             ; sin respuesta del servicio
    mov  eax, -1
    ret
Sync_ListGames ENDP

; ---------------------------------------------------------------------
;  Sync_GetListedGame(index, pMoves)  ->  EAX = puntero al id, o 0
;  Partida numero 'index' (0 = primera) de la ultima lista; en [pMoves]
;  deja cuantas jugadas lleva.
;  Lo llama: Spectator_Run (para mostrar la lista).
; ---------------------------------------------------------------------
Sync_GetListedGame PROC, index:DWORD, pMoves:PTR DWORD
    mov  eax, index
    cmp  eax, listCount
    jae  gg_none                        ; no existe esa partida
    mov  edx, listVersions[eax*4]
    mov  ecx, pMoves
    mov  [ecx], edx
    imul eax, GAME_ID_SIZE
    add  eax, OFFSET listIds            ; EAX -> id
    ret
gg_none:                                ; indice fuera de la lista
    mov  eax, 0
    ret
Sync_GetListedGame ENDP

; ---------------------------------------------------------------------
;  Sync_Watch(index)  ->  EAX = SYNC_OK / SYNC_OFFLINE
;  Le dice al servicio que partida mirar ("watch" con el id como
;  argumento). Despues se usa Sync_Join como siempre.
;  Lo llama: Spectator_Run (despues de que el espectador elige).
; ---------------------------------------------------------------------
Sync_Watch PROC, index:DWORD
    LOCAL moves:DWORD                   ; (no se usa aqui; lo pide Sync_GetListedGame)
    INVOKE Sync_GetListedGame, index, ADDR moves
    cmp  eax, 0
    je   sw_fail                        ; indice invalido
    INVOKE Net_Request, OFFSET opWatch, eax, NET_TIMEOUT_MS
    cmp  eax, NET_OK
    jne  sw_fail
    mov  eax, SYNC_OK
    ret
sw_fail:                                ; no se pudo elegir la partida
    mov  eax, SYNC_OFFLINE
    ret
Sync_Watch ENDP
; <<< FIN CAMBIO [Lista de partidas] -----------------------------------

; ---------------------------------------------------------------------
;  Sync_Pull(force)  (privado)  ->  EAX = SYNC_NEWMOVES / SYNC_NOCHANGE /
;                                         SYNC_OFFLINE / SYNC_BADREMOTE
;  Pide el estado remoto: el servicio responde su "version" y escribe
;  remote_moves.log. Si la version remota es mayor que la local (o si
;  force = 1, en un conflicto), la partida se reconstruye con esas
;  jugadas y esa version queda confirmada.
;  [CAMBIO Menu principal] Si la respuesta dice "status": "abandoned",
;  retorna SYNC_ABANDONED (despues de traer las jugadas, para que el
;  tablero quede al dia) y guarda quien abandono.
;  Lo llaman: Sync_Join, Sync_Push (conflicto) y Sync_Poll.
; ---------------------------------------------------------------------
Sync_Pull PROC USES ebx esi, force:DWORD
    ; ESI = resultado de las jugadas (SYNC_NEWMOVES / SYNC_NOCHANGE)
    INVOKE Net_Request, OFFSET opPull, 0, NET_TIMEOUT_MS
    cmp  eax, NET_OK
    jne  pl_offline
    INVOKE Net_GetResponse
    mov  ebx, eax                       ; EBX -> texto de la respuesta
    INVOKE File_JsonGetInt, ebx, OFFSET keyVersion, OFFSET remoteVersion
    cmp  eax, 1
    jne  pl_bad                         ; respuesta sin version
    ; [CAMBIO Menu principal] estado de la partida (si falta, queda vacio)
    INVOKE File_JsonGetStr, ebx, OFFSET keyStatus, OFFSET remoteStatus, SIZEOF remoteStatus
    INVOKE File_JsonGetStr, ebx, OFFSET keyAbandonedBy, OFFSET abandonedText, SIZEOF abandonedText
    mov  esi, SYNC_NOCHANGE
    cmp  force, 1
    je   pl_load                        ; conflicto: reconstruir siempre
    INVOKE File_GetMoveCount            ; EAX = version local
    cmp  remoteVersion, eax
    jle  pl_checkStatus                 ; el remoto no tiene jugadas nuevas
pl_load:                                ; leer las jugadas remotas
    INVOKE File_LoadMoveList, OFFSET remoteLog
    cmp  eax, remoteVersion
    jne  pl_bad                         ; ilegible o no coincide con la version
    INVOKE Sync_Rebuild
    cmp  eax, 1
    jne  pl_bad                         ; alguna jugada remota no es legal
    mov  eax, remoteVersion
    mov  confirmedVersion, eax          ; lo que se ve ahora es lo que tiene Firebase
    mov  esi, SYNC_NEWMOVES
    ; >>> INICIO CAMBIO [Menu principal] -------------------------------
pl_checkStatus:                         ; ¿la partida fue abandonada?
    INVOKE Str_compare, OFFSET remoteStatus, OFFSET stAbandoned
    jne  pl_result                      ; no: informar las jugadas
    mov  abandonedBy, COLOR_WHITE
    cmp  abandonedText, 'w'
    je   pl_abandoned
    mov  abandonedBy, COLOR_BLACK
pl_abandoned:                           ; quien abandono ya esta guardado
    mov  eax, SYNC_ABANDONED
    ret
pl_result:                              ; partida en curso
    mov  eax, esi                       ; SYNC_NEWMOVES o SYNC_NOCHANGE
    ret
    ; <<< FIN CAMBIO [Menu principal] ----------------------------------
pl_offline:                             ; sin respuesta del servicio
    mov  eax, SYNC_OFFLINE
    ret
pl_bad:                                 ; estado remoto invalido
    mov  eax, SYNC_BADREMOTE
    ret
Sync_Pull ENDP

; ---------------------------------------------------------------------
;  Sync_Rebuild  (privado)  ->  EAX = 1 ok / 0 hay una jugada invalida
;  Reconstruye la partida desde la posicion inicial con las jugadas de
;  remote_moves.log (ya cargadas con File_LoadMoveList). Cada jugada se
;  valida con Move_IsLegal antes de aplicarla, igual que una jugada del
;  teclado: no hay forma de "deshacer", por eso se parte de cero.
;  Si una jugada no es valida se detiene ahi (EAX = 0).
;  Lo llama: Sync_Pull.
; ---------------------------------------------------------------------
Sync_Rebuild PROC USES ebx esi
    LOCAL fr:DWORD, fc:DWORD, tr:DWORD, tc:DWORD, promo:DWORD ; jugada actual
    LOCAL moveText[MOVE_TEXT_SIZE]:BYTE ; jugada normalizada para el historial

    INVOKE Board_Init                   ; posicion inicial
    INVOKE File_NewGame                 ; historial vacio (version 0)...
    INVOKE File_SetGameId, OFFSET onlineGameId ; ...con el id de la partida en linea
    mov  esi, 0                         ; ESI = indice de la jugada remota
rb_loop:                                ; aplica la jugada numero ESI
    INVOKE File_GetLoadedMove, esi
    cmp  eax, 0
    je   rb_ok                          ; no quedan jugadas
    mov  ebx, eax                       ; EBX -> texto (INVOKE usa EAX para los ADDR)
    INVOKE Move_Parse, ebx, ADDR fr, ADDR fc, ADDR tr, ADDR tc, ADDR promo
    cmp  eax, 1
    jne  rb_bad                         ; formato invalido
    INVOKE Move_IsLegal, fr, fc, tr, tc, promo
    cmp  eax, 1
    jne  rb_bad                         ; jugada ilegal
    INVOKE Move_Format, fr, fc, tr, tc, promo, ADDR moveText
    INVOKE Move_Apply, fr, fc, tr, tc, promo
    INVOKE File_RecordMove, ADDR moveText
    inc  esi
    jmp  rb_loop
rb_ok:                                  ; todas las jugadas aplicadas
    mov  eax, 1
    ret
rb_bad:                                 ; se detuvo en una jugada invalida
    mov  eax, 0
    ret
Sync_Rebuild ENDP

; ---------------------------------------------------------------------
;  Sync_RecoverPending  (privado)  ->  EAX = 1 recuperada / 0 no habia
;  Caso: el jugador hizo su jugada sin conexion (quedo guardada en
;  game_state.json y moves.log, diagrama de falla) y cerro el juego antes
;  de que se enviara. Al volver a abrirlo, la partida se reconstruye
;  desde Firebase, que no tiene esa jugada. Para no perderla se revisan
;  los archivos que dejo la ejecucion anterior (todavia no se
;  sobrescriben: main recien los escribe en el primer turno):
;    1) su gameId debe ser el de esta partida en linea;
;    2) moves.log debe tener exactamente UNA jugada mas que la partida
;       reconstruida, y las anteriores deben ser las mismas;
;    3) esa jugada debe ser de este cliente y seguir siendo legal.
;  Si todo se cumple, la jugada se aplica y queda pendiente de envio.
;  Lo llama: Sync_Join (despues de traer el estado remoto).
; ---------------------------------------------------------------------
Sync_RecoverPending PROC USES ebx esi
    LOCAL fr:DWORD, fc:DWORD, tr:DWORD, tc:DWORD, promo:DWORD ; jugada recuperada
    LOCAL moveText[MOVE_TEXT_SIZE]:BYTE ; jugada normalizada para el historial

    ; ---- 1) ¿los archivos locales son de esta partida? ----
    INVOKE File_ReadText, OFFSET localState, OFFSET stateBuf, SIZEOF stateBuf
    cmp  eax, 0
    jle  rp_none                        ; no hay game_state.json
    INVOKE File_JsonGetStr, OFFSET stateBuf, OFFSET keyGameId, OFFSET localGameId, GAME_ID_SIZE
    cmp  eax, 1
    jne  rp_none
    INVOKE Str_compare, OFFSET localGameId, OFFSET onlineGameId
    jne  rp_none                        ; es de otra partida (o de una local)
    ; ---- 2) una jugada mas que la partida actual, con el mismo inicio ----
    INVOKE File_LoadMoveList, OFFSET localLog
    mov  ebx, eax                       ; EBX = jugadas del moves.log local
    INVOKE File_GetMoveCount
    inc  eax
    cmp  ebx, eax
    jne  rp_none                        ; no hay exactamente una jugada extra
    mov  esi, 0                         ; ESI = indice de la jugada que se compara
rp_compare:                             ; ¿la jugada ESI es igual en ambos?
    INVOKE File_GetMoveCount
    cmp  esi, eax
    jae  rp_extra                       ; todas las comunes coinciden
    INVOKE File_GetLoadedMove, esi
    mov  ebx, eax                       ; EBX -> jugada del moves.log local
    INVOKE File_GetMove, esi            ; EAX -> jugada de la partida reconstruida
    INVOKE Str_compare, ebx, eax
    jne  rp_none                        ; las partidas no coinciden
    inc  esi
    jmp  rp_compare
    ; ---- 3) la jugada extra: de este cliente y legal ----
rp_extra:                               ; ESI = indice de la jugada extra
    movzx eax, sideToMove
    cmp  eax, myColor
    jne  rp_none                        ; no le toca a este cliente
    INVOKE File_GetLoadedMove, esi
    mov  ebx, eax                       ; EBX -> texto (INVOKE usa EAX para los ADDR)
    INVOKE Move_Parse, ebx, ADDR fr, ADDR fc, ADDR tr, ADDR tc, ADDR promo
    cmp  eax, 1
    jne  rp_none
    INVOKE Move_IsLegal, fr, fc, tr, tc, promo
    cmp  eax, 1
    jne  rp_none
    INVOKE Move_Format, fr, fc, tr, tc, promo, ADDR moveText
    INVOKE Move_Apply, fr, fc, tr, tc, promo
    INVOKE File_RecordMove, ADDR moveText ; queda pendiente (version local > confirmada)
    mov  eax, 1
    ret
rp_none:                                ; no habia nada que recuperar
    mov  eax, 0
    ret
Sync_RecoverPending ENDP

END
