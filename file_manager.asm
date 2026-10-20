; =====================================================================
;  file_manager.asm  -  Lectura/escritura de archivos de estado local
;  [CAMBIO Historial y archivos] modulo nuevo.
;
;  Modulo responsable de: llevar el registro (historial) de la partida
;  y guardarlo en disco en los dos archivos del enunciado (seccion 4.3):
;    - moves.log       : una jugada por linea  ("1. e2e4" / "... e7e5")
;    - game_state.json : estado completo (gameId, version, turno, FEN,
;                        ultima jugada, fecha y estado de la partida)
;  Estos archivos son el CONTRATO con el servicio Python (ADR2): Python
;  solo los lee/escribe y los sincroniza con Firebase; la logica del
;  juego sigue toda en MASM.
;
;  Quien usa este modulo:
;   - main.asm       -> File_NewGame, File_RecordMove, File_SaveState
;   - ui_console.asm -> File_GetMoveCount, File_GetMove (historial visual)
;   - [CAMBIO Juego en linea] network_connector, sync_manager y
;     engine_connector -> lectura de archivos (File_ReadText,
;     File_JsonGetInt/Str, File_LoadMoveList, File_GetLoadedMove),
;     File_WriteNetRequest y File_SetGameId.
;  Llama a: board.asm (Board_GetCell, para el FEN) e Irvine32
;  (CreateOutputFile, OpenInputFile, ReadFromFile, WriteToFile,
;  CloseFile, GetMseconds, Delay) y Windows (GetSystemTime, hora UTC).
;
;  Idea general: el texto de cada archivo se ARMA primero en memoria
;  (fileBuf, con los ayudantes Buf_*) y luego se escribe de una sola vez
;  (Buf_Flush). Ambos archivos se reescriben completos en cada turno: son
;  pequenos (moves.log cabe en 8 KB aun con 300 jugadas).
; =====================================================================

INCLUDE Irvine32.inc                    ; archivos, GetMseconds, SYSTEMTIME, GetSystemTime
INCLUDE archess.inc                     ; constantes, datos compartidos y prototipos

PUBLIC File_NewGame, File_RecordMove, File_SaveState
PUBLIC File_GetMoveCount, File_GetMove
; [CAMBIO Juego en linea] lectura de archivos y archivo de solicitud:
PUBLIC File_ReadText, File_JsonGetInt, File_JsonGetStr
PUBLIC File_LoadMoveList, File_GetLoadedMove, File_WriteNetRequest, File_SetGameId
PUBLIC File_MakeOnlineId                 ; [CAMBIO Crear/Unirse desde el juego]

; ---- Ayudantes privados de este modulo (no se exportan) ----
Json_FindValue     PROTO, pText:PTR BYTE, pKey:PTR BYTE   ; [CAMBIO Juego en linea]
Buf_AddChar        PROTO, charCode:DWORD
Buf_AddStr         PROTO, pStr:PTR BYTE
Buf_AddDec         PROTO, value:DWORD
Buf_AddDec2        PROTO, value:DWORD
Buf_Flush          PROTO, pFileName:PTR BYTE
File_AddFEN        PROTO
File_AddTimestamp  PROTO
File_WriteMovesLog PROTO
File_WriteState    PROTO, status:DWORD

MAX_MOVES     EQU 600               ; maximo de medias jugadas registradas (300 jugadas)
                                    ; (si cambia, actualizar el texto msgHistFull de main.asm)
FILE_BUF_SIZE EQU 8192              ; bytes del buffer donde se arma cada archivo

; Peor caso de moves.log: 300 lineas "300. e7e8q"+CRLF (12) y 300 lineas
; "... e7e8q"+CRLF (11). .ERRE detiene el ensamblado si no cabe en el buffer.
.ERRE ((MAX_MOVES / 2) * (12 + 11)) LE FILE_BUF_SIZE, <moves.log no cabe en FILE_BUF_SIZE>

.data
movesFile    BYTE "moves.log",0
stateFile    BYTE "game_state.json",0

; ---- Registro de la partida (historial en memoria) ----
moveHistory  BYTE MAX_MOVES * MOVE_TEXT_SIZE DUP(0) ; jugadas en texto: "e2e4",0 cada 6 bytes
moveCount    DWORD 0                ; medias jugadas registradas (0..MAX_MOVES)
stateVersion DWORD 0                ; campo "version": sube con cada jugada registrada
gameIdText   BYTE GAME_ID_SIZE DUP(0) ; campo "gameId": "local-" + milisegundos
                                    ; [CAMBIO Juego en linea] o el id de la partida en linea

; ---- Buffer donde se arma el texto de cada archivo ----
fileBuf      BYTE FILE_BUF_SIZE DUP(?)
bufLen       DWORD 0                ; bytes ya usados en fileBuf

sysTime      SYSTEMTIME <>          ; fecha/hora UTC para "updatedAt"

; ---- Fragmentos fijos del JSON (comillas simples para poder usar " dentro) ----
jsGameId     BYTE '{',0Dh,0Ah,'  "gameId": "',0
jsVersion    BYTE '",',0Dh,0Ah,'  "version": ',0
jsTurn       BYTE ',',0Dh,0Ah,'  "turn": "',0
jsFen        BYTE '",',0Dh,0Ah,'  "fen": "',0
jsLastMove   BYTE '",',0Dh,0Ah,'  "lastMove": "',0
jsUpdated    BYTE '",',0Dh,0Ah,'  "updatedAt": "',0
jsStatus     BYTE '",',0Dh,0Ah,'  "status": "',0
jsEnd        BYTE '"',0Dh,0Ah,'}',0Dh,0Ah,0
idPrefix     BYTE "local-",0        ; prefijo del gameId de una partida local
onlinePrefix BYTE "net-",0         ; [CAMBIO Crear/Unirse] prefijo del id en linea (normal)
onlinePrefixB BYTE "netb-",0       ; [CAMBIO Blitz en linea] prefijo si la partida es blitz
logDot       BYTE ". ",0            ; moves.log: "1. e2e4"   (blancas)
logBlack     BYTE "... ",0          ; moves.log: "... e7e5"  (negras)

; ---- Textos del campo "status", en el MISMO orden que los GS_* (0..4) ----
;   "check" = la partida sigue, pero el jugador en turno esta en jaque.
stOngoing    BYTE "ongoing",0
stCheck      BYTE "check",0
stMate       BYTE "checkmate",0
stStale      BYTE "stalemate",0
stInsuf      BYTE "insufficient_material",0
statusTable  DWORD OFFSET stOngoing, OFFSET stCheck, OFFSET stMate
             DWORD OFFSET stStale, OFFSET stInsuf
; .ERRNZ detiene el ensamblado si la tabla no tiene un texto por cada GS_*.
.ERRNZ (($ - statusTable) / 4) - (GS_INSUFFICIENT + 1), <statusTable no coincide con los GS_*>

; >>> INICIO CAMBIO [Juego en linea] -----------------------------------
; ---- Lectura de archivos (respuestas del servicio Python, hint.json y
;      el moves.log remoto) ----
readBuf     BYTE FILE_BUF_SIZE + 1 DUP(?)  ; texto leido por File_LoadMoveList (+1 para el 0)
loadedMoves  BYTE MAX_MOVES * MOVE_TEXT_SIZE DUP(0) ; jugadas leidas de un .log ("e2e4",0 c/u)
loadedCount  DWORD 0                ; cuantas jugadas tiene loadedMoves
; ---- Archivo de solicitud al servicio: {"id": N, "op": "push"} ----
netReqFile   BYTE "net_request.json",0
jsReqId      BYTE '{"id": ',0
jsReqOp      BYTE ', "op": "',0
jsReqArg     BYTE '", "arg": "',0       ; [CAMBIO Lista de partidas] argumento opcional
jsReqEnd     BYTE '"}',0Dh,0Ah,0
; <<< FIN CAMBIO [Juego en linea] --------------------------------------

.code

; ---------------------------------------------------------------------
;  File_NewGame
;  Deja el registro listo para una partida nueva: historial vacio,
;  version 0 y un gameId nuevo ("local-" + milisegundos desde medianoche,
;  asi dos partidas seguidas no comparten id). No escribe archivos: eso
;  lo hace File_SaveState al inicio de cada turno.
;  Lo llama: main (al iniciar, despues de Board_Init).
;  [CAMBIO Juego en linea] tambien Sync_Rebuild (seguido de File_SetGameId)
;  y Spectator_Run [CAMBIO Menu principal].
; ---------------------------------------------------------------------
File_NewGame PROC USES esi edi ecx
    mov  moveCount, 0
    mov  stateVersion, 0
    ; ---- armar "local-<ms>" en fileBuf y copiarlo a gameIdText ----
    mov  bufLen, 0
    INVOKE Buf_AddStr, OFFSET idPrefix
    call GetMseconds                    ; EAX = milisegundos desde medianoche
    INVOKE Buf_AddDec, eax
    INVOKE Buf_AddChar, 0               ; terminador de la cadena
    cld
    mov  esi, OFFSET fileBuf            ; origen  = texto armado
    mov  edi, OFFSET gameIdText         ; destino = campo gameId
    mov  ecx, bufLen                    ; bytes a copiar (incluye el 0)
    rep  movsb
    mov  bufLen, 0
    ret
File_NewGame ENDP

; ---------------------------------------------------------------------
;  File_MakeOnlineId(pBuf)   [CAMBIO Crear/Unirse desde el juego]
;  Escribe en pBuf un id de partida nuevo: "net-" + los milisegundos
;  desde medianoche (asi dos partidas seguidas no comparten id), + 0.
;  Reusa el mismo armado que File_NewGame. pBuf debe tener GAME_ID_SIZE.
;  Lo llama: main (al elegir "Crear partida nueva").
; ---------------------------------------------------------------------
File_MakeOnlineId PROC USES esi edi ecx, pBuf:PTR BYTE, blitz:DWORD
    mov  bufLen, 0
    ; [CAMBIO Blitz en linea] el modo viaja en el prefijo del codigo, para
    ; que el rival lo detecte al unirse sin tener que elegirlo.
    cmp  blitz, 0
    jne  mkid_blitz
    INVOKE Buf_AddStr, OFFSET onlinePrefix   ; "net-"  (partida normal)
    jmp  mkid_ms
mkid_blitz:
    INVOKE Buf_AddStr, OFFSET onlinePrefixB  ; "netb-" (partida blitz)
mkid_ms:
    call GetMseconds                    ; EAX = milisegundos desde medianoche
    INVOKE Buf_AddDec, eax
    INVOKE Buf_AddChar, 0               ; terminador de la cadena
    cld
    mov  esi, OFFSET fileBuf            ; origen  = texto armado
    mov  edi, pBuf                      ; destino = buffer del llamador
    mov  ecx, bufLen                    ; bytes a copiar (incluye el 0)
    rep  movsb
    mov  bufLen, 0
    ret
File_MakeOnlineId ENDP

; ---------------------------------------------------------------------
;  File_RecordMove(pMoveText)  ->  EAX = 1 registrada / 0 historial lleno
;  Copia la jugada ("e2e4" o "e7e8q") al final del historial en memoria
;  y sube la version del estado. Los archivos se escriben despues, en
;  File_SaveState.
;  Lo llama: main, justo despues de Move_Apply.
;  [CAMBIO Juego en linea] tambien sync_manager (jugadas remotas y la
;  propia revalidada o recuperada).
; ---------------------------------------------------------------------
File_RecordMove PROC USES esi edi ecx, pMoveText:PTR BYTE
    mov  eax, moveCount
    cmp  eax, MAX_MOVES
    jae  rm_full                        ; historial lleno: no se registra
    mov  ecx, MOVE_TEXT_SIZE
    imul eax, ecx                       ; desplazamiento = indice * 6 bytes
    mov  edi, OFFSET moveHistory
    add  edi, eax                       ; EDI -> espacio libre del historial
    mov  esi, pMoveText                 ; ESI -> texto de la jugada
    mov  ecx, MOVE_TEXT_SIZE - 1        ; copiar como maximo 5 caracteres
rm_copy:                                ; copia un caracter por vuelta
    mov  al, [esi]
    cmp  al, 0
    je   rm_end                         ; fin del texto
    mov  [edi], al
    inc  esi
    inc  edi
    loop rm_copy                        ; ECX-- y repite mientras ECX != 0
rm_end:                                 ; cerrar la cadena
    mov  BYTE PTR [edi], 0
    inc  moveCount
    inc  stateVersion                   ; cada jugada es una version nueva
    mov  eax, 1
    ret
rm_full:                                ; no cabe: se informa con EAX = 0
    mov  eax, 0
    ret
File_RecordMove ENDP

; ---------------------------------------------------------------------
;  File_SaveState(status)  ->  EAX = 1 si ambos archivos se escribieron
;  Escribe moves.log (todo el historial) y game_state.json (estado actual
;  con el 'status' recibido, un GS_*). main lo llama una vez por turno,
;  asi los archivos siempre coinciden con lo que se ve en pantalla.
;  Lo llama: main (gameLoop), despues de Game_Status.
; ---------------------------------------------------------------------
File_SaveState PROC USES ebx, status:DWORD
    INVOKE File_WriteMovesLog
    mov  ebx, eax                       ; EBX = resultado de moves.log (preservado)
    INVOKE File_WriteState, status
    and  eax, ebx                       ; 1 solo si ambos salieron bien
    ret
File_SaveState ENDP

; ---------------------------------------------------------------------
;  File_GetMoveCount  ->  EAX = medias jugadas registradas
;  File_GetMove(index) ->  EAX = puntero al texto de esa jugada, o 0 si
;                          el indice no existe (0 = primera jugada).
;  Los llaman: UI_DrawHistoryLine (historial visual) y File_WriteMovesLog
;  / File_WriteState (dentro de este modulo).
;  [CAMBIO Juego en linea] tambien sync_manager (version local y jugadas),
;  EngineConn_GetHint (version actual) y UI_MarkLastMove [CAMBIO Menu principal].
; ---------------------------------------------------------------------
File_GetMoveCount PROC
    mov  eax, moveCount
    ret
File_GetMoveCount ENDP

; File_GetMove(index): ver descripcion arriba. Lo llaman: UI_DrawHistoryLine,
; File_WriteMovesLog y File_WriteState.
File_GetMove PROC, index:DWORD
    mov  eax, index
    cmp  eax, moveCount
    jae  gm_none                        ; indice fuera del historial
    mov  ecx, MOVE_TEXT_SIZE
    imul eax, ecx                       ; desplazamiento = indice * 6 bytes
    add  eax, OFFSET moveHistory        ; EAX -> texto de la jugada
    ret
gm_none:                                ; no existe esa jugada
    mov  eax, 0
    ret
File_GetMove ENDP

; ---------------------------------------------------------------------
;  File_WriteMovesLog  (privado)  ->  EAX = 1 ok / 0 error
;  Arma moves.log con el formato del enunciado y lo escribe:
;     1. e2e4      <- jugada de blancas: numero + ". "
;     ... e7e5     <- jugada de negras: "... "
;  Lo llama: File_SaveState.
; ---------------------------------------------------------------------
File_WriteMovesLog PROC USES esi
    mov  bufLen, 0
    mov  esi, 0                         ; ESI = indice de la jugada (preservado en INVOKEs)
wl_loop:                                ; escribe la jugada numero ESI
    cmp  esi, moveCount
    jae  wl_write                       ; ya estan todas
    test esi, 1                         ; indice par = blancas, impar = negras
    jnz  wl_black
    mov  eax, esi
    shr  eax, 1                         ; numero de jugada = indice / 2 + 1
    inc  eax
    INVOKE Buf_AddDec, eax
    INVOKE Buf_AddStr, OFFSET logDot
    jmp  wl_move
wl_black:                               ; jugada de negras
    INVOKE Buf_AddStr, OFFSET logBlack
wl_move:                                ; el texto de la jugada y fin de linea
    INVOKE File_GetMove, esi            ; EAX -> texto de la jugada
    INVOKE Buf_AddStr, eax
    INVOKE Buf_AddChar, 0Dh             ; fin de linea de Windows: CR LF
    INVOKE Buf_AddChar, 0Ah
    inc  esi
    jmp  wl_loop
wl_write:                               ; volcar el buffer al archivo
    INVOKE Buf_Flush, OFFSET movesFile  ; EAX = 1 / 0
    ret
File_WriteMovesLog ENDP

; ---------------------------------------------------------------------
;  File_WriteState(status)  (privado)  ->  EAX = 1 ok / 0 error
;  Arma game_state.json con el formato del enunciado y lo escribe:
;    { "gameId": "...", "version": N, "turn": "w", "fen": "...",
;      "lastMove": "e2e4", "updatedAt": "AAAA-MM-DDTHH:MM:SSZ",
;      "status": "ongoing" }
;  Lo llama: File_SaveState.
; ---------------------------------------------------------------------
File_WriteState PROC, status:DWORD
    mov  bufLen, 0
    INVOKE Buf_AddStr, OFFSET jsGameId
    INVOKE Buf_AddStr, OFFSET gameIdText
    INVOKE Buf_AddStr, OFFSET jsVersion
    INVOKE Buf_AddDec, stateVersion
    ; ---- turno: "w" o "b" ----
    INVOKE Buf_AddStr, OFFSET jsTurn
    mov  eax, 'w'
    cmp  sideToMove, COLOR_WHITE
    je   ws_turn
    mov  eax, 'b'
ws_turn:                                ; EAX = letra del turno
    INVOKE Buf_AddChar, eax
    ; ---- posicion ----
    INVOKE Buf_AddStr, OFFSET jsFen
    INVOKE File_AddFEN
    ; ---- ultima jugada ("" si todavia no hay) ----
    INVOKE Buf_AddStr, OFFSET jsLastMove
    mov  eax, moveCount
    cmp  eax, 0
    je   ws_noLast
    dec  eax                            ; indice de la ultima jugada
    INVOKE File_GetMove, eax
    INVOKE Buf_AddStr, eax
ws_noLast:                              ; fecha, estado y cierre
    INVOKE Buf_AddStr, OFFSET jsUpdated
    INVOKE File_AddTimestamp
    ; ---- estado: texto de statusTable[status] ----
    INVOKE Buf_AddStr, OFFSET jsStatus
    mov  eax, status
    cmp  eax, GS_INSUFFICIENT
    jbe  ws_statusOk
    mov  eax, GS_ONGOING                ; valor desconocido: se escribe "ongoing"
ws_statusOk:                            ; EAX = indice valido de la tabla
    mov  eax, statusTable[eax*4]        ; cada entrada es un DWORD (4 bytes)
    INVOKE Buf_AddStr, eax
    INVOKE Buf_AddStr, OFFSET jsEnd
    INVOKE Buf_Flush, OFFSET stateFile  ; EAX = 1 / 0
    ret
File_WriteState ENDP

; ---------------------------------------------------------------------
;  File_AddFEN  (privado)
;  Agrega al buffer la posicion en notacion FEN, por ejemplo despues de
;  e2e4:   rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1
;  Como el tablero ya guarda las piezas como letras FEN (esa fue la razon
;  de esa convencion), cada pieza se copia tal cual; las casillas vacias
;  seguidas se cuentan y se escriben como un digito. Las filas van de la
;  0 (rank 8) a la 7 (rank 1), igual que en el FEN.
;  Lo llama: File_WriteState.
; ---------------------------------------------------------------------
File_AddFEN PROC USES ebx esi edi
    LOCAL row:DWORD, col:DWORD          ; casilla que se esta recorriendo
    ; EBX = casillas vacias seguidas; ESI = pieza actual (preservados en INVOKEs)

    mov  row, 0
fen_row:                                ; inicio de cada fila (rank 8 -> 1)
    mov  ebx, 0
    mov  col, 0
fen_col:                                ; revisa la casilla (row, col)
    INVOKE Board_GetCell, row, col
    cmp  eax, EMPTY_SQ
    jne  fen_piece
    inc  ebx                            ; una vacia mas en la racha
    jmp  fen_nextCol
fen_piece:                              ; hay pieza: primero volcar las vacias
    mov  esi, eax                       ; guardar la letra (EAX se pierde en INVOKE)
    cmp  ebx, 0
    je   fen_putPiece
    mov  eax, ebx
    add  eax, '0'                       ; cantidad de vacias como digito
    INVOKE Buf_AddChar, eax
    mov  ebx, 0
fen_putPiece:                           ; la letra de la pieza, tal cual
    INVOKE Buf_AddChar, esi
fen_nextCol:                            ; siguiente columna
    inc  col
    cmp  col, BOARD_DIM
    jl   fen_col
    cmp  ebx, 0                         ; vacias al final de la fila
    je   fen_rowEnd
    mov  eax, ebx
    add  eax, '0'
    INVOKE Buf_AddChar, eax
fen_rowEnd:                             ; fin de fila: '/' salvo en la ultima
    inc  row
    cmp  row, BOARD_DIM
    je   fen_fields
    INVOKE Buf_AddChar, '/'
    jmp  fen_row

fen_fields:                             ; campos despues del tablero
    ; ---- turno ----
    INVOKE Buf_AddChar, ' '
    mov  eax, 'w'
    cmp  sideToMove, COLOR_WHITE
    je   fen_turn
    mov  eax, 'b'
fen_turn:                               ; EAX = letra del turno
    INVOKE Buf_AddChar, eax
    INVOKE Buf_AddChar, ' '
    ; ---- enroques disponibles: "KQkq", o "-" si no queda ninguno ----
    mov  edi, bufLen                    ; largo antes: para saber si se agrego algo
    test castleRights, CR_WK
    jz   fen_noWK
    INVOKE Buf_AddChar, 'K'
fen_noWK:                               ; (enroque corto blanco ya revisado)
    test castleRights, CR_WQ
    jz   fen_noWQ
    INVOKE Buf_AddChar, 'Q'
fen_noWQ:                               ; (enroque largo blanco ya revisado)
    test castleRights, CR_BK
    jz   fen_noBK
    INVOKE Buf_AddChar, 'k'
fen_noBK:                               ; (enroque corto negro ya revisado)
    test castleRights, CR_BQ
    jz   fen_noBQ
    INVOKE Buf_AddChar, 'q'
fen_noBQ:                               ; ¿se agrego alguna letra?
    cmp  edi, bufLen
    jne  fen_castleDone
    INVOKE Buf_AddChar, '-'             ; ningun enroque disponible
fen_castleDone:                         ; campo de enroques terminado
    INVOKE Buf_AddChar, ' '
    ; ---- casilla de captura al paso (ej. "e3"), o "-" ----
    movzx eax, epCol
    cmp  eax, EP_NONE
    jne  fen_ep
    INVOKE Buf_AddChar, '-'
    jmp  fen_epDone
fen_ep:                                 ; hay casilla al paso
    add  eax, 'a'                       ; columna -> letra
    INVOKE Buf_AddChar, eax
    movzx eax, epRow
    mov  edx, '8'
    sub  edx, eax                       ; fila -> numero ('8' - fila)
    INVOKE Buf_AddChar, edx
fen_epDone:                             ; campo de al paso terminado
    ; ---- contadores: medias jugadas y jugada completa ----
    INVOKE Buf_AddChar, ' '
    INVOKE Buf_AddDec, halfmoveClock
    INVOKE Buf_AddChar, ' '
    INVOKE Buf_AddDec, fullmoveNumber
    ret
File_AddFEN ENDP

; ---------------------------------------------------------------------
;  File_AddTimestamp  (privado)
;  Agrega la fecha y hora actuales en UTC con formato ISO 8601, como en
;  el ejemplo del enunciado: AAAA-MM-DDTHH:MM:SSZ  (la "Z" = hora UTC).
;  Lo llama: File_WriteState.
; ---------------------------------------------------------------------
File_AddTimestamp PROC
    INVOKE GetSystemTime, ADDR sysTime  ; Windows llena la estructura (hora UTC)
    movzx eax, sysTime.wYear
    INVOKE Buf_AddDec, eax
    INVOKE Buf_AddChar, '-'
    movzx eax, sysTime.wMonth
    INVOKE Buf_AddDec2, eax
    INVOKE Buf_AddChar, '-'
    movzx eax, sysTime.wDay
    INVOKE Buf_AddDec2, eax
    INVOKE Buf_AddChar, 'T'
    movzx eax, sysTime.wHour
    INVOKE Buf_AddDec2, eax
    INVOKE Buf_AddChar, ':'
    movzx eax, sysTime.wMinute
    INVOKE Buf_AddDec2, eax
    INVOKE Buf_AddChar, ':'
    movzx eax, sysTime.wSecond
    INVOKE Buf_AddDec2, eax
    INVOKE Buf_AddChar, 'Z'
    ret
File_AddTimestamp ENDP

; =====================================================================
;  AYUDANTES DEL BUFFER (privados): arman el texto dentro de fileBuf
; =====================================================================

; ---------------------------------------------------------------------
;  Buf_AddChar(charCode): agrega un caracter al final de fileBuf.
;  Si el buffer esta lleno, el caracter se descarta (proteccion: nunca
;  se escribe fuera del arreglo).
;  Lo llaman: todos los Buf_* y los armadores de archivos.
; ---------------------------------------------------------------------
Buf_AddChar PROC USES ebx, charCode:DWORD
    mov  ebx, bufLen
    cmp  ebx, FILE_BUF_SIZE
    jae  bc_full                        ; buffer lleno: no escribir fuera
    mov  eax, charCode
    mov  fileBuf[ebx], al               ; fileBuf[bufLen] = caracter
    inc  bufLen
bc_full:                                ; (lleno) no se agrega nada
    ret
Buf_AddChar ENDP

; ---------------------------------------------------------------------
;  Buf_AddStr(pStr): agrega una cadena terminada en 0 (sin el 0).
;  Lo llaman: File_NewGame, File_WriteMovesLog, File_WriteState.
; ---------------------------------------------------------------------
Buf_AddStr PROC USES esi, pStr:PTR BYTE
    mov  esi, pStr                      ; ESI -> cadena (preservado en INVOKE)
bs_loop:                                ; agrega un caracter por vuelta
    movzx eax, BYTE PTR [esi]
    cmp  eax, 0
    je   bs_done                        ; llego al 0 final
    INVOKE Buf_AddChar, eax
    inc  esi
    jmp  bs_loop
bs_done:                                ; cadena agregada completa
    ret
Buf_AddStr ENDP

; ---------------------------------------------------------------------
;  Buf_AddDec(value): agrega un entero sin signo en decimal (ej. 125).
;  Se divide entre 10 repetidamente; los residuos salen al reves (primero
;  las unidades), por eso se guardan en 'digits' y se recorren al reves.
;  Lo llaman: File_NewGame, File_WriteMovesLog, File_WriteState,
;  File_AddFEN (contadores), File_AddTimestamp y Buf_AddDec2.
; ---------------------------------------------------------------------
Buf_AddDec PROC USES ebx esi, value:DWORD
    LOCAL digits[10]:BYTE               ; hasta 10 digitos (4 294 967 295)
    mov  eax, value
    mov  ebx, 10                        ; divisor
    mov  esi, 0                         ; ESI = cantidad de digitos obtenidos
ad_div:                                 ; saca el digito de las unidades
    mov  edx, 0                         ; DIV divide EDX:EAX, asi que EDX = 0
    div  ebx                            ; EAX = cociente, EDX = residuo (0..9)
    add  dl, '0'                        ; residuo -> caracter
    mov  digits[esi], dl
    inc  esi
    cmp  eax, 0
    jne  ad_div                         ; quedan digitos
ad_out:                                 ; escribe del ultimo digito al primero
    dec  esi
    movzx eax, digits[esi]
    INVOKE Buf_AddChar, eax
    cmp  esi, 0
    jne  ad_out
    ret
Buf_AddDec ENDP

; ---------------------------------------------------------------------
;  Buf_AddDec2(value): como Buf_AddDec, pero con al menos 2 digitos
;  (ej. 7 -> "07").
;  Lo llama: File_AddTimestamp (mes, dia, hora, minutos, segundos).
; ---------------------------------------------------------------------
Buf_AddDec2 PROC, value:DWORD
    cmp  value, 10
    jae  d2_twoDigits
    INVOKE Buf_AddChar, '0'             ; un solo digito: agregar el 0 de relleno
d2_twoDigits:                           ; (relleno ya puesto si hacia falta)
    INVOKE Buf_AddDec, value
    ret
Buf_AddDec2 ENDP

; ---------------------------------------------------------------------
;  Buf_Flush(pFileName)  ->  EAX = 1 ok / 0 error
;  Crea (o sobrescribe) el archivo y escribe en el los bufLen bytes de
;  fileBuf. Falla si la carpeta no permite escribir o si otro programa
;  sigue teniendo el archivo abierto despues de los reintentos.
;  Lo llaman: File_WriteMovesLog y File_WriteState.
; ---------------------------------------------------------------------
; >>> INICIO CAMBIO [Reintento al guardar] -----------------------------
; Problema: CreateOutputFile de Irvine abre el archivo SIN compartir; si
; otro programa lo tiene abierto en ese mismo instante (OneDrive subiendo
; el archivo, un antivirus, o luego el servicio Python leyendolo), la
; apertura falla y ese turno no se guarda (aparece el aviso en pantalla).
; Como los archivos se reescriben en cada turno y el proyecto esta en una
; carpeta de OneDrive, esto puede pasar de verdad.
; Solucion: si no se puede abrir, se espera FLUSH_WAIT_MS y se reintenta,
; hasta FLUSH_TRIES veces (como maximo ~160 ms, imperceptible).
FLUSH_TRIES   EQU 5                     ; intentos para abrir el archivo
FLUSH_WAIT_MS EQU 40                    ; espera entre intentos (milisegundos)
; <<< FIN CAMBIO [Reintento al guardar] --------------------------------
Buf_Flush PROC USES ebx esi, pFileName:PTR BYTE
    mov  esi, FLUSH_TRIES               ; ESI = intentos que quedan [CAMBIO Reintento al guardar]
bf_try:                                 ; intento de crear/abrir el archivo
    mov  edx, pFileName
    call CreateOutputFile               ; Irvine: EAX = handle o INVALID_HANDLE_VALUE
    cmp  eax, INVALID_HANDLE_VALUE
    jne  bf_opened                      ; se pudo abrir
    ; >>> INICIO CAMBIO [Reintento al guardar] -------------------------
    dec  esi
    jz   bf_fail                        ; se agotaron los intentos
    mov  eax, FLUSH_WAIT_MS
    call Delay                          ; Irvine: espera EAX milisegundos
    jmp  bf_try                         ; volver a intentar
    ; <<< FIN CAMBIO [Reintento al guardar] ----------------------------
bf_opened:                              ; archivo abierto: escribir el buffer
    mov  ebx, eax                       ; EBX = handle del archivo
    mov  edx, OFFSET fileBuf
    mov  ecx, bufLen
    call WriteToFile                    ; Irvine: EAX = bytes escritos
    push eax                            ; guardarlo mientras se cierra el archivo
    mov  eax, ebx
    call CloseFile
    pop  eax
    cmp  eax, bufLen
    jne  bf_fail                        ; se escribio menos de lo esperado
    mov  eax, 1
    ret
bf_fail:                                ; error de escritura
    mov  eax, 0
    ret
Buf_Flush ENDP

; >>> INICIO CAMBIO [Juego en linea] -----------------------------------
; =====================================================================
;  Problema: para jugar en linea, MASM debe LEER lo que deja el servicio
;  Python (su respuesta, el moves.log de Firebase y hint.json) y pedirle
;  operaciones. Este modulo solo sabia escribir.
;  Solucion: procedimientos de lectura y el archivo de solicitud. Python
;  sigue siendo solo un puente (ADR2): toda decision se toma en MASM.
; =====================================================================

; ---------------------------------------------------------------------
;  File_ReadText(pName, pBuf, bufSize)  ->  EAX = bytes leidos, o -1
;  Lee el archivo completo (hasta bufSize-1 bytes) y agrega un 0 al
;  final, para poder recorrerlo como cadena. EAX = -1 si no se pudo
;  abrir (no existe o Python lo esta reemplazando justo en ese momento;
;  se reintenta igual que al escribir).
;  Lo llaman: Net_Request (respuesta del servicio), EngineConn_GetHint
;  (hint.json), File_LoadMoveList y Sync_RecoverPending (game_state.json).
; ---------------------------------------------------------------------
File_ReadText PROC USES ebx esi, pName:PTR BYTE, pBuf:PTR BYTE, bufSize:DWORD
    mov  esi, FLUSH_TRIES               ; ESI = intentos que quedan
rt_try:                                 ; intento de abrir el archivo
    mov  edx, pName
    call OpenInputFile                  ; Irvine: EAX = handle o INVALID_HANDLE_VALUE
    cmp  eax, INVALID_HANDLE_VALUE
    jne  rt_opened
    dec  esi
    jz   rt_fail                        ; se agotaron los intentos
    mov  eax, FLUSH_WAIT_MS
    call Delay
    jmp  rt_try
rt_opened:                              ; archivo abierto: leerlo
    mov  ebx, eax                       ; EBX = handle
    mov  edx, pBuf
    mov  ecx, bufSize
    dec  ecx                            ; dejar espacio para el 0 final
    call ReadFromFile                   ; Irvine: EAX = bytes leidos; CF = 1 si hubo error
    jnc  rt_readOk
    mov  eax, 0                         ; error de lectura: se toma como vacio
rt_readOk:                              ; EAX = bytes leidos
    mov  esi, eax                       ; guardarlo mientras se cierra
    mov  eax, ebx
    call CloseFile
    mov  edx, pBuf
    mov  BYTE PTR [edx+esi], 0          ; terminar el texto con 0
    mov  eax, esi
    ret
rt_fail:                                ; no se pudo abrir
    mov  edx, pBuf
    mov  BYTE PTR [edx], 0              ; buffer vacio, por seguridad
    mov  eax, -1
    ret
File_ReadText ENDP

; ---------------------------------------------------------------------
;  Json_FindValue(pText, pKey)  (privado)  ->  EAX = puntero o 0
;  Busca en el texto JSON la clave "pKey" seguida de ':' y devuelve un
;  puntero al primer caracter de su valor (despues de ':' y espacios).
;  EAX = 0 si la clave no esta. Alcanza para los JSON planos del
;  proyecto (sin objetos anidados con claves repetidas).
;  Lo llaman: File_JsonGetInt y File_JsonGetStr.
; ---------------------------------------------------------------------
Json_FindValue PROC USES ebx esi edi, pText:PTR BYTE, pKey:PTR BYTE
    mov  esi, pText                     ; ESI recorre el texto
jf_scan:                                ; revisa la posicion ESI
    mov  al, [esi]
    cmp  al, 0
    je   jf_none                        ; fin del texto: no esta
    cmp  al, '"'
    jne  jf_next                        ; una clave empieza con comillas
    lea  ebx, [esi+1]                   ; EBX -> texto despues de la comilla
    mov  edi, pKey                      ; EDI -> clave buscada
jf_cmp:                                 ; compara un caracter de la clave
    mov  al, [edi]
    cmp  al, 0
    je   jf_keyEnd                      ; se comparo toda la clave
    cmp  al, [ebx]
    jne  jf_next                        ; distinta: seguir buscando
    inc  ebx
    inc  edi
    jmp  jf_cmp
jf_keyEnd:                              ; ¿el texto cierra la clave ahi mismo?
    cmp  BYTE PTR [ebx], '"'
    jne  jf_next                        ; la del texto es mas larga ("versionX")
    inc  ebx
jf_space1:                              ; saltar espacios antes de ':'
    cmp  BYTE PTR [ebx], ' '
    jne  jf_colon
    inc  ebx
    jmp  jf_space1
jf_colon:                               ; debe venir ':' (si no, era un valor)
    cmp  BYTE PTR [ebx], ':'
    jne  jf_next
    inc  ebx
jf_space2:                              ; saltar espacios antes del valor
    cmp  BYTE PTR [ebx], ' '
    jne  jf_found
    inc  ebx
    jmp  jf_space2
jf_found:                               ; EBX -> primer caracter del valor
    mov  eax, ebx
    ret
jf_next:                                ; avanzar un caracter
    inc  esi
    jmp  jf_scan
jf_none:                                ; la clave no aparece
    mov  eax, 0
    ret
Json_FindValue ENDP

; ---------------------------------------------------------------------
;  File_JsonGetInt(pText, pKey, pValue)  ->  EAX = 1 / 0
;  Lee el entero (con signo) de la clave pKey y lo guarda en [pValue].
;  EAX = 0 si la clave no esta o su valor no es un numero.
;  Lo llaman: Net_Request ("id"), sync_manager ("version") y
;  EngineConn_GetHint ("basedOnVersion", "scoreCp", "depth").
; ---------------------------------------------------------------------
File_JsonGetInt PROC USES ebx esi edi, pText:PTR BYTE, pKey:PTR BYTE, pValue:PTR DWORD
    INVOKE Json_FindValue, pText, pKey
    cmp  eax, 0
    je   ji_fail
    mov  esi, eax                       ; ESI -> valor
    mov  ebx, 0                         ; EBX = numero acumulado
    mov  edi, 0                         ; EDI = 1 si es negativo
    cmp  BYTE PTR [esi], '-'
    jne  ji_first
    mov  edi, 1
    inc  esi
ji_first:                               ; debe haber al menos un digito
    movzx eax, BYTE PTR [esi]
    sub  eax, '0'
    cmp  eax, 9
    ja   ji_fail                        ; no es digito (sin signo: tambien < '0')
ji_digit:                               ; EAX = digito actual (0..9)
    imul ebx, 10                        ; acumulado = acumulado * 10 + digito
    add  ebx, eax
    inc  esi
    movzx eax, BYTE PTR [esi]
    sub  eax, '0'
    cmp  eax, 9
    jbe  ji_digit                       ; sigue otro digito
    cmp  edi, 0
    je   ji_store
    neg  ebx                            ; habia '-': cambiar el signo
ji_store:                               ; guardar el resultado
    mov  edx, pValue
    mov  [edx], ebx
    mov  eax, 1
    ret
ji_fail:                                ; no hay numero valido
    mov  eax, 0
    ret
File_JsonGetInt ENDP

; ---------------------------------------------------------------------
;  File_JsonGetStr(pText, pKey, pOut, outSize)  ->  EAX = 1 / 0
;  Copia en pOut el texto entre comillas de la clave pKey (como maximo
;  outSize-1 caracteres; el resto se descarta) y agrega el 0.
;  EAX = 0 si la clave no esta o su valor no es un texto completo.
;  Lo llaman: Net_Request ("result"), Sync_Join ("gameId", "color"),
;  Sync_RecoverPending ("gameId") y EngineConn_GetHint ("bestMove").
; ---------------------------------------------------------------------
File_JsonGetStr PROC USES ebx esi edi, pText:PTR BYTE, pKey:PTR BYTE, \
                     pOut:PTR BYTE, outSize:DWORD
    mov  edi, pOut
    mov  BYTE PTR [edi], 0              ; vacio por defecto
    INVOKE Json_FindValue, pText, pKey
    cmp  eax, 0
    je   js_fail
    mov  esi, eax                       ; ESI -> valor
    cmp  BYTE PTR [esi], '"'
    jne  js_fail                        ; no es un texto
    inc  esi
    mov  ebx, outSize
    dec  ebx                            ; EBX = caracteres que caben (sin el 0)
js_copy:                                ; copia un caracter por vuelta
    mov  al, [esi]
    cmp  al, '"'
    je   js_close                       ; fin del texto
    cmp  al, 0
    je   js_fail                        ; el archivo se corto: texto incompleto
    cmp  ebx, 0
    je   js_skip                        ; ya no cabe: se descarta
    mov  [edi], al
    inc  edi
    dec  ebx
js_skip:                                ; siguiente caracter del valor
    inc  esi
    jmp  js_copy
js_close:                               ; cerrar la cadena copiada
    mov  BYTE PTR [edi], 0
    mov  eax, 1
    ret
js_fail:                                ; clave ausente o texto incompleto
    mov  edi, pOut
    mov  BYTE PTR [edi], 0
    mov  eax, 0
    ret
File_JsonGetStr ENDP

; ---------------------------------------------------------------------
;  File_LoadMoveList(pName)  ->  EAX = cantidad de jugadas, o -1
;  Lee un archivo con el formato de moves.log ("1. e2e4" / "... e7e5")
;  y guarda en loadedMoves la jugada de cada linea: el texto despues del
;  ultimo espacio. Las lineas vacias se saltan. EAX = -1 si el archivo
;  no se pudo leer o una linea no es valida (jugada de mas de 5
;  caracteres o mas de MAX_MOVES jugadas). NO valida el ajedrez: eso lo
;  hace quien use las jugadas (con Move_IsLegal).
;  Lo llaman: Sync_Pull (moves.log remoto de Firebase) y
;  Sync_RecoverPending (moves.log local de la sesion anterior).
; ---------------------------------------------------------------------
File_LoadMoveList PROC USES ebx esi edi, pName:PTR BYTE
    mov  loadedCount, 0
    INVOKE File_ReadText, pName, OFFSET readBuf, SIZEOF readBuf
    cmp  eax, -1
    je   lm_bad                         ; no se pudo leer
    cld                                 ; REP MOVSB avanza hacia adelante
    mov  esi, OFFSET readBuf            ; ESI recorre el texto
lm_line:                                ; ESI = inicio de una linea
    mov  ebx, esi                       ; EBX = inicio del ultimo "token" de la linea
lm_scan:                                ; busca el fin de la linea
    mov  al, [esi]
    cmp  al, 0
    je   lm_lineEnd
    cmp  al, 0Dh
    je   lm_lineEnd
    cmp  al, 0Ah
    je   lm_lineEnd
    cmp  al, ' '
    jne  lm_nextChar
    lea  ebx, [esi+1]                   ; despues de un espacio empieza otro token
lm_nextChar:                            ; siguiente caracter de la linea
    inc  esi
    jmp  lm_scan
lm_lineEnd:                             ; la jugada es el texto de EBX a ESI
    mov  ecx, esi
    sub  ecx, ebx                       ; ECX = largo de la jugada
    jz   lm_afterLine                   ; linea vacia (o el LF de un CR LF)
    cmp  ecx, MOVE_TEXT_SIZE - 1
    ja   lm_bad                         ; mas de 5 caracteres: no es una jugada
    cmp  loadedCount, MAX_MOVES
    jae  lm_bad                         ; mas jugadas de las que caben
    mov  eax, loadedCount
    imul eax, MOVE_TEXT_SIZE            ; desplazamiento = indice * 6 bytes
    lea  edi, loadedMoves[eax]          ; EDI -> lugar de esta jugada
    push esi                            ; ESI se usa para copiar: guardarlo
    mov  esi, ebx
    rep  movsb                          ; copiar los ECX caracteres
    pop  esi
    mov  BYTE PTR [edi], 0
    inc  loadedCount
lm_afterLine:                           ; ¿fin del texto o sigue otra linea?
    cmp  BYTE PTR [esi], 0
    je   lm_done
    inc  esi                            ; saltar el CR o el LF
    jmp  lm_line
lm_done:                                ; todas las lineas leidas
    mov  eax, loadedCount
    ret
lm_bad:                                 ; archivo ilegible o linea invalida
    mov  loadedCount, 0
    mov  eax, -1
    ret
File_LoadMoveList ENDP

; ---------------------------------------------------------------------
;  File_GetLoadedMove(index)  ->  EAX = puntero al texto, o 0
;  Jugada numero 'index' (0 = primera) leida por File_LoadMoveList.
;  Lo llaman: Sync_Rebuild y Sync_RecoverPending (sync_manager).
; ---------------------------------------------------------------------
File_GetLoadedMove PROC, index:DWORD
    mov  eax, index
    cmp  eax, loadedCount
    jae  gl_none                        ; no existe esa jugada
    imul eax, MOVE_TEXT_SIZE
    add  eax, OFFSET loadedMoves
    ret
gl_none:                                ; indice fuera de la lista
    mov  eax, 0
    ret
File_GetLoadedMove ENDP

; ---------------------------------------------------------------------
;  File_SetGameId(pId)
;  Reemplaza el gameId local ("local-...") por el de la partida en
;  linea, para que game_state.json lleve el mismo id que Firebase.
;  Copia como maximo GAME_ID_SIZE-1 caracteres.
;  Lo llaman: Sync_Join y Sync_Rebuild (despues de File_NewGame).
; ---------------------------------------------------------------------
File_SetGameId PROC USES esi edi ecx, pId:PTR BYTE
    mov  esi, pId
    mov  edi, OFFSET gameIdText
    mov  ecx, GAME_ID_SIZE - 1          ; ECX = caracteres que caben
sg_copy:                                ; copia un caracter por vuelta
    mov  al, [esi]
    cmp  al, 0
    je   sg_end
    mov  [edi], al
    inc  esi
    inc  edi
    loop sg_copy
sg_end:                                 ; cerrar la cadena
    mov  BYTE PTR [edi], 0
    ret
File_SetGameId ENDP

; ---------------------------------------------------------------------
;  File_WriteNetRequest(requestId, pOpName, pArg)  ->  EAX = 1 ok / 0 error
;  Escribe net_request.json:  {"id": 12345, "op": "push"}
;  [CAMBIO Lista de partidas] si pArg no es 0, agrega su texto:
;                             {"id": 12345, "op": "watch", "arg": "partida1"}
;  El servicio Python atiende la operacion y responde en
;  net_response.json con el mismo "id".
;  Lo llama: Net_Request (network_connector).
; ---------------------------------------------------------------------
File_WriteNetRequest PROC, requestId:DWORD, pOpName:PTR BYTE, pArg:PTR BYTE
    mov  bufLen, 0
    INVOKE Buf_AddStr, OFFSET jsReqId
    INVOKE Buf_AddDec, requestId
    INVOKE Buf_AddStr, OFFSET jsReqOp
    INVOKE Buf_AddStr, pOpName
    ; >>> INICIO CAMBIO [Lista de partidas] ----------------------------
    cmp  pArg, 0
    je   wr_close                       ; operacion sin argumento
    INVOKE Buf_AddStr, OFFSET jsReqArg
    INVOKE Buf_AddStr, pArg
wr_close:                               ; cerrar el JSON
    ; <<< FIN CAMBIO [Lista de partidas] -------------------------------
    INVOKE Buf_AddStr, OFFSET jsReqEnd
    INVOKE Buf_Flush, OFFSET netReqFile ; EAX = 1 / 0
    ret
File_WriteNetRequest ENDP
; <<< FIN CAMBIO [Juego en linea] --------------------------------------

END
