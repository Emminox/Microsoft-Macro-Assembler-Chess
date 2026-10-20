; =====================================================================
;  board.asm  -  Representacion del tablero y operaciones basicas
;  Modulo responsable de: almacenar la matriz 8x8, inicializarla,
;  y dar acceso controlado a cada casilla (lectura/escritura).
;  (ADR1: Matriz 8x8.  ADR2: toda la logica vive en MASM.)
;
;  Quien usa este modulo:
;   - main.asm           -> Board_Init (al empezar la partida)
;   - ui_console.asm     -> Board_GetCell (para dibujar cada casilla), y
;                           Piece_Color y Board_FindKing (color de cada pieza
;                           y rey en jaque) [CAMBIO Personalizacion visual]
;   - move_validator.asm -> el resto (leer/escribir casillas, color de
;                           una pieza, buscar al rey, probar jugadas)
;   - file_manager.asm   -> Board_GetCell (para armar el FEN)
;                           [CAMBIO Historial y archivos]
; =====================================================================

INCLUDE Irvine32.inc                    ; modelo de memoria y rutinas de consola
INCLUDE archess.inc                     ; constantes, datos y prototipos del proyecto

; ---- Este modulo EXPORTA sus procedimientos (visibles para el linker) ----
PUBLIC Board_Init, Board_GetCell, Board_SetCell, Piece_Color
PUBLIC Board_FindKing, Board_Snapshot, Board_Restore

.data
; -----------------------------------------------------------------
;  Estado compartido del tablero (declarado como EXTERNDEF en el .inc,
;  por lo que aqui queda PUBLIC automaticamente).
;  'board' solo se escribe desde este modulo (Init, SetCell, Restore);
;  los demas lo leen con Board_GetCell.
; -----------------------------------------------------------------
board        BYTE BOARD_CELLS DUP(EMPTY_SQ)  ; matriz 8x8 lineal
sideToMove   BYTE COLOR_WHITE                ; comienzan las blancas (lo cambia Move_Apply)
castleRights BYTE CR_ALL                     ; los 4 enroques disponibles al inicio
epRow        BYTE 0                          ; fila de captura al paso (valida si epCol != EP_NONE)
epCol        BYTE EP_NONE                    ; columna al paso; EP_NONE = no hay
; >>> INICIO CAMBIO [Historial y archivos] -----------------------------
; Contadores del FEN (los dos numeros finales de "... w KQkq - 0 1").
; Los reinicia Board_Init, los actualiza Move_Apply y los lee file_manager.
halfmoveClock  DWORD 0                       ; medias jugadas sin captura ni movida de peon
fullmoveNumber DWORD 1                       ; jugada completa actual (empieza en 1)
; <<< FIN CAMBIO [Historial y archivos] --------------------------------

; -----------------------------------------------------------------
;  Copia de respaldo del tablero, usada por Board_Snapshot/Restore
;  para probar una jugada y luego deshacerla (verificacion de jaque).
; -----------------------------------------------------------------
boardBackup  BYTE BOARD_CELLS DUP(EMPTY_SQ)

; -----------------------------------------------------------------
;  Plantilla con la posicion inicial estandar (solo la lee Board_Init).
;  Fila 0 = rank 8 (piezas negras arriba); fila 7 = rank 1 (blancas).
; -----------------------------------------------------------------
startPos    BYTE 'r','n','b','q','k','b','n','r'   ; fila 0  (rank 8)
            BYTE 'p','p','p','p','p','p','p','p'   ; fila 1  (rank 7)
            BYTE BOARD_DIM DUP(EMPTY_SQ)           ; fila 2  (rank 6)
            BYTE BOARD_DIM DUP(EMPTY_SQ)           ; fila 3  (rank 5)
            BYTE BOARD_DIM DUP(EMPTY_SQ)           ; fila 4  (rank 4)
            BYTE BOARD_DIM DUP(EMPTY_SQ)           ; fila 5  (rank 3)
            BYTE 'P','P','P','P','P','P','P','P'   ; fila 6  (rank 2)
            BYTE 'R','N','B','Q','K','B','N','R'   ; fila 7  (rank 1)

.code

; ---------------------------------------------------------------------
;  Board_Init
;  Copia la posicion inicial a 'board' y reinicia turno, enroques y
;  captura al paso.
;  Lo llama: main (una vez, al iniciar la partida).
;  [CAMBIO Juego en linea] tambien Sync_Rebuild (reconstruir la partida
;  remota desde la posicion inicial) y Spectator_Run [CAMBIO Menu principal].
;  Sin parametros. No retorna valor.
; ---------------------------------------------------------------------
Board_Init PROC USES esi edi ecx               ; preserva los registros que usa REP MOVSB
    cld                                 ; DF=0: MOVSB avanza hacia adelante
    mov  esi, OFFSET startPos           ; origen  = plantilla
    mov  edi, OFFSET board              ; destino = tablero en uso
    mov  ecx, BOARD_CELLS               ; 64 bytes a copiar
    rep  movsb                          ; board[0..63] <- startPos[0..63]
    mov  sideToMove, COLOR_WHITE        ; reinicia el turno
    mov  castleRights, CR_ALL           ; los 4 enroques disponibles
    mov  epCol, EP_NONE                 ; sin captura al paso pendiente
    ; >>> INICIO CAMBIO [Historial y archivos] -------------------------
    mov  halfmoveClock, 0               ; contadores del FEN de la posicion inicial
    mov  fullmoveNumber, 1              ;   ("... 0 1")
    ; <<< FIN CAMBIO [Historial y archivos] ----------------------------
    ret
Board_Init ENDP

; ---------------------------------------------------------------------
;  Board_GetCell(row, col)  ->  EAX = pieza en esa casilla (0 si vacia)
;  indice lineal = row*8 + col.
;  Lo llaman: UI_DrawBoard (dibujar), casi todo move_validator.asm y
;  File_AddFEN (armar el FEN) [CAMBIO Historial y archivos] y UI_ReadMove
;  (ver si el clic cayo en una pieza) [CAMBIO Movimiento con mouse] y
;  Engine_Suggest (piezas propias y capturas) [CAMBIO Motor propio].
;  Es la UNICA forma en que otros modulos leen el tablero.
; ---------------------------------------------------------------------
Board_GetCell PROC USES ebx, row:DWORD, col:DWORD
    mov  eax, row
    shl  eax, 3                         ; eax = row * 8   (8 = 2^3)
    add  eax, col                       ; eax = indice lineal
    mov  ebx, OFFSET board              ; ebx = direccion base del tablero
    movzx eax, BYTE PTR [ebx + eax]     ; lee el byte y lo extiende a EAX
    ret
Board_GetCell ENDP

; ---------------------------------------------------------------------
;  Board_SetCell(row, col, piece)  ->  escribe 'piece' en la casilla.
;  Lo llama: Move_ApplyCore (move_validator), unico lugar que mueve piezas.
; ---------------------------------------------------------------------
Board_SetCell PROC USES ebx, row:DWORD, col:DWORD, piece:DWORD
    mov  eax, row
    shl  eax, 3                         ; eax = row * 8
    add  eax, col                       ; eax = indice lineal
    mov  ebx, OFFSET board
    add  ebx, eax                       ; ebx -> casilla destino
    mov  edx, piece                     ; edx = pieza (EDX es registro de trabajo)
    mov  [ebx], dl                      ; guarda solo el byte bajo
    ret
Board_SetCell ENDP

; ---------------------------------------------------------------------
;  Piece_Color(piece)  ->  EAX = COLOR_WHITE / COLOR_BLACK / COLOR_NONE
;  Regla: 0 = vacia; letras minusculas ('a'..'z') = negras; el resto
;  (letras mayusculas) = blancas.
;  Lo llaman: procedimientos de move_validator (turno, capturas, ataques)
;  y UI_DrawBoard (color de cada pieza) [CAMBIO Personalizacion visual].
;  Tambien UI_ReadMove (solo se elige con clic una pieza propia)
;  [CAMBIO Movimiento con mouse] y Engine_Suggest (recorrer solo las
;  piezas propias) [CAMBIO Motor propio].
; ---------------------------------------------------------------------
Piece_Color PROC, piece:DWORD
    mov  eax, piece
    cmp  eax, EMPTY_SQ
    je   pc_none                        ; casilla vacia
    cmp  al, 'a'
    jae  pc_black                       ; 'a'(0x61).. -> minuscula -> negras
    mov  eax, COLOR_WHITE               ; en otro caso es mayuscula -> blancas
    ret
pc_black:                               ; llega aqui si la letra es minuscula
    mov  eax, COLOR_BLACK
    ret
pc_none:                                ; llega aqui si la casilla esta vacia
    mov  eax, COLOR_NONE
    ret
Piece_Color ENDP

; ---------------------------------------------------------------------
;  Board_FindKing(color)  ->  EAX = indice lineal (fila*8+col) del rey
;  de ese color, o -1 si no aparece en el tablero.
;  Recorre las 64 casillas buscando 'K' (blancas) o 'k' (negras).
;  Lo llaman: Move_LeavesOwnKingInCheck y Game_Status (para saber donde
;  esta el rey antes de preguntar si esta atacado), y UI_DrawBoard (para
;  pintar al rey en jaque) [CAMBIO Personalizacion visual].
; ---------------------------------------------------------------------
Board_FindKing PROC USES ebx ecx, color:DWORD
    ; ---- elegir la letra del rey segun el color ----
    mov  cl, 'K'                        ; por defecto, rey blanco
    mov  eax, color
    cmp  eax, COLOR_WHITE
    je   fk_haveLetter
    mov  cl, 'k'                        ; rey negro
fk_haveLetter:                          ; CL ya tiene la letra del rey buscado
    mov  ebx, OFFSET board
    mov  eax, 0                         ; eax = indice de recorrido 0..63
fk_loop:                                ; revisa la casilla board[EAX]
    cmp  BYTE PTR [ebx + eax], cl
    je   fk_found                       ; hallado: EAX ya tiene el indice
    inc  eax
    cmp  eax, BOARD_CELLS
    jl   fk_loop
    mov  eax, -1                        ; no se encontro
    ret
fk_found:                               ; rey encontrado en el indice EAX
    ret
Board_FindKing ENDP

; ---------------------------------------------------------------------
;  Board_Snapshot / Board_Restore
;  Copian la matriz 'board' hacia/desde 'boardBackup'. Se usan en pareja
;  para simular una jugada (Snapshot -> mover -> comprobar -> Restore) sin
;  perder la posicion real. Solo se respalda la matriz: el turno y los
;  derechos no se tocan durante esa simulacion.
;  Los llama: Move_LeavesOwnKingInCheck (move_validator).
; ---------------------------------------------------------------------
Board_Snapshot PROC USES esi edi ecx
    cld
    mov  esi, OFFSET board              ; origen  = tablero real
    mov  edi, OFFSET boardBackup        ; destino = copia de respaldo
    mov  ecx, BOARD_CELLS
    rep  movsb
    ret
Board_Snapshot ENDP

; Board_Restore: ver descripcion arriba (pareja de Board_Snapshot).
; Lo llama: Move_LeavesOwnKingInCheck, al terminar la simulacion.
Board_Restore PROC USES esi edi ecx
    cld
    mov  esi, OFFSET boardBackup        ; origen  = copia de respaldo
    mov  edi, OFFSET board              ; destino = tablero real
    mov  ecx, BOARD_CELLS
    rep  movsb
    ret
Board_Restore ENDP

END
