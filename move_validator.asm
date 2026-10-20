; =====================================================================
;  move_validator.asm  -  Validacion de movimientos y aplicacion
;  Modulo responsable de: interpretar la jugada del usuario, validar
;  que sea LEGAL (no solo pseudo-legal) y aplicarla al tablero.
;
;  ALCANCE (Incremento 2 - legalidad completa):
;   - Movimientos de las 6 piezas, control de turno y captura.
;   - Camino libre para piezas deslizantes (alfil/torre/dama).
;   - Deteccion de casilla atacada (Square_IsAttacked): base de jaque,
;     jaque mate, ahogado y enroque.
;   - Filtro de seguridad del rey: una jugada es ilegal si deja al
;     propio rey en jaque (se prueba y se deshace con Board_Snapshot).
;   - Reglas avanzadas OBLIGATORIAS: enroque (corto/largo), captura al
;     paso y promocion de peones.
;   - Game_Status: jaque / jaque mate / ahogado / en curso.
;   - [CAMBIO] Tablas por material insuficiente (Game_IsInsufficientMaterial).
;
;  ORGANIZACION EN CAPAS (de menor a mayor nivel):
;   IsPathClear / PieceAttacks   -> geometria basica
;   Square_IsAttacked            -> "¿esa casilla esta amenazada?"
;   Move_IsPseudoLegal           -> patron de la pieza + turno + al paso + enroque
;   Move_ApplyCore               -> muta el tablero (sin cambiar el turno)
;   Move_LeavesOwnKingInCheck    -> prueba la jugada y mira si el rey queda en jaque
;   Move_IsLegal                 -> pseudo-legal + seguridad del rey (interfaz publica)
;   Move_HasAnyLegalMove / Game_Status -> fin de partida
;   Game_IsInsufficientMaterial  -> tablas por falta de material [CAMBIO]
;   Move_Apply                   -> ejecuta de verdad (turno, enroque, al paso)
;
;  QUIEN LLAMA A QUIEN (resumen):
;   main -> Game_Status -> Game_IsInsufficientMaterial
;                       -> Square_IsAttacked
;                       -> Move_HasAnyLegalMove -> Move_IsLegal
;   main -> Move_Parse
;   main -> Move_Format (texto de la jugada para el historial) [CAMBIO]
;   main -> Move_IsLegal -> Move_IsPseudoLegal -> IsPathClear
;                                              -> Square_IsAttacked (enroque)
;                        -> Move_LeavesOwnKingInCheck -> Move_ApplyCore
;                                                     -> Square_IsAttacked
;   main -> Move_Apply -> Move_ApplyCore
;   Square_IsAttacked -> PieceAttacks -> IsPathClear
; =====================================================================

INCLUDE Irvine32.inc                    ; modelo de memoria (no se usan rutinas de consola aqui)
INCLUDE archess.inc                     ; constantes, datos compartidos y prototipos

; Procedimientos que main.asm (u otros modulos) pueden llamar:
PUBLIC Move_Parse, Move_IsLegal, Move_Apply, Square_IsAttacked, Game_Status
PUBLIC Move_Format                      ; [CAMBIO Historial y archivos]

; ---- Ayudantes privados de este modulo (no se exportan) ----
; Se declaran aqui para poder usar INVOKE antes de su definicion.
IsPathClear             PROTO, fromRow:DWORD, fromCol:DWORD, toRow:DWORD, toCol:DWORD
PieceAttacks            PROTO, pieceRow:DWORD, pieceCol:DWORD, toRow:DWORD, toCol:DWORD
Move_IsPseudoLegal      PROTO, fromRow:DWORD, fromCol:DWORD, toRow:DWORD, toCol:DWORD
Move_ApplyCore          PROTO, fromRow:DWORD, fromCol:DWORD, toRow:DWORD, toCol:DWORD, promo:DWORD
Move_LeavesOwnKingInCheck PROTO, fromRow:DWORD, fromCol:DWORD, toRow:DWORD, toCol:DWORD, promo:DWORD
Move_HasAnyLegalMove    PROTO, color:DWORD
; [CAMBIO Tablas por material insuficiente] nuevo ayudante privado:
Game_IsInsufficientMaterial PROTO

; ---------------------------------------------------------------------
;  Macro mAbs: deja en 'reg' el valor absoluto de 'reg' (entero con signo).
;  Se usa en PieceAttacks, Move_IsPseudoLegal, Move_ApplyCore y Move_Apply
;  para medir distancias (|dr|, |dc|) sin importar la direccion.
;  LOCAL noNeg crea una etiqueta distinta en cada uso de la macro.
; ---------------------------------------------------------------------
mAbs MACRO reg
    LOCAL noNeg
    cmp  reg, 0
    jge  noNeg                          ; ya es positivo o cero: no cambiar
    neg  reg                            ; negativo: cambiar de signo
noNeg:                                   ; (ya es valor absoluto)
ENDM

.code

; =====================================================================
;  Move_Parse(pMove, pFromRow, pFromCol, pToRow, pToCol, pPromo)
;  Convierte "e2e4" (4 chars) o "e7e8q" (5 chars, con promocion) en
;  coordenadas 0..7 y, si aplica, la letra de promocion en minuscula.
;     file 'a'..'h'  ->  col 0..7        (col = letra - 'a')
;     rank '1'..'8'  ->  fila 7..0       (fila = 8 - digito)
;  Es ESTRICTO: exige exactamente 4 chars, o 5 con letra q/r/b/n valida;
;  cualquier caracter sobrante hace fallar el formato.
;  Retorna EAX=1 si el formato es valido; EAX=0 en caso contrario.
;  Lo llama: main (readMove), justo despues de UI_ReadMove.
;  [CAMBIO Juego en linea] tambien sync_manager (Sync_Push, Sync_Rebuild,
;  Sync_RecoverPending: jugadas remotas) y UI_MarkLastMove [CAMBIO Menu principal].
;  Los resultados se escriben a traves de punteros (variables de main).
; =====================================================================
Move_Parse PROC USES ebx esi, pMove:PTR BYTE, pFromRow:PTR DWORD, \
                pFromCol:PTR DWORD, pToRow:PTR DWORD, pToCol:PTR DWORD, pPromo:PTR DWORD
    mov  esi, pMove                     ; ESI -> texto tecleado

    ; ---- caracter 0: file de origen ----
    movzx eax, BYTE PTR [esi]
    cmp  al, 'a'
    jb   mp_bad
    cmp  al, 'h'
    ja   mp_bad
    sub  al, 'a'                        ; col 0..7
    mov  ebx, pFromCol                  ; EBX -> variable de destino en main
    mov  [ebx], eax

    ; ---- caracter 1: rank de origen ----
    movzx eax, BYTE PTR [esi+1]
    cmp  al, '1'
    jb   mp_bad
    cmp  al, '8'
    ja   mp_bad
    sub  al, '0'                        ; digito 1..8
    mov  ecx, BOARD_DIM
    sub  ecx, eax                       ; fila = 8 - digito  (7..0)
    mov  eax, ecx
    mov  ebx, pFromRow
    mov  [ebx], eax

    ; ---- caracter 2: file de destino ----
    movzx eax, BYTE PTR [esi+2]
    cmp  al, 'a'
    jb   mp_bad
    cmp  al, 'h'
    ja   mp_bad
    sub  al, 'a'
    mov  ebx, pToCol
    mov  [ebx], eax

    ; ---- caracter 3: rank de destino ----
    movzx eax, BYTE PTR [esi+3]
    cmp  al, '1'
    jb   mp_bad
    cmp  al, '8'
    ja   mp_bad
    sub  al, '0'
    mov  ecx, BOARD_DIM
    sub  ecx, eax
    mov  eax, ecx
    mov  ebx, pToRow
    mov  [ebx], eax

    ; ---- caracter 4: fin de cadena (4 chars) o letra de promocion ----
    movzx eax, BYTE PTR [esi+4]
    cmp  al, 0
    je   mp_noPromo                     ; jugada de 4 caracteres exactos
    ; hay un 5º caracter: debe ser una letra de promocion valida
    or   al, 20h                        ; pasar a minuscula (q/r/b/n)
    cmp  al, 'q'
    je   mp_promoOk
    cmp  al, 'r'
    je   mp_promoOk
    cmp  al, 'b'
    je   mp_promoOk
    cmp  al, 'n'
    je   mp_promoOk
    jmp  mp_bad                         ; 5º caracter invalido
mp_promoOk:                             ; el 5o caracter es q/r/b/n
    ; el 6º caracter debe ser el fin de cadena (no se admite basura extra)
    movzx ecx, BYTE PTR [esi+5]
    cmp  cl, 0
    jne  mp_bad
    mov  ebx, pPromo
    mov  [ebx], eax                     ; guarda la letra de promocion (minuscula)
    mov  eax, 1
    ret
mp_noPromo:                             ; jugada normal de 4 caracteres
    mov  ebx, pPromo
    mov  DWORD PTR [ebx], 0             ; sin promocion
    mov  eax, 1                         ; formato valido
    ret
mp_bad:                                 ; algun caracter fuera de rango o sobrante
    mov  eax, 0                         ; formato invalido
    ret
Move_Parse ENDP

; =====================================================================
; >>> INICIO CAMBIO [Historial y archivos] -----------------------------
;  Problema: para guardar el historial (moves.log) hace falta la jugada
;  como texto, y el texto que tecleo el usuario no sirve tal cual: si
;  escribe "e7e8" el juego promueve a dama, pero el registro debe decir
;  "e7e8q" para que el replay y el servicio externo lo entiendan.
;  Solucion: Move_Format arma el texto desde las coordenadas (lo inverso
;  de Move_Parse) y agrega la letra de promocion cuando corresponde.
;
;  Move_Format(fromRow, fromCol, toRow, toCol, promo, pBuf)
;  Escribe en pBuf "e2e4" (4 caracteres + 0), o "e7e8q" si un peon llega
;  a su ultima fila. La letra es 'promo' en minuscula o, si es 0, 'q'
;  (la misma regla que usa Move_ApplyCore).
;     col 0..7  -> 'a'..'h'        fila 0..7 -> '8'..'1'  ('8' - fila)
;  IMPORTANTE: llamarlo ANTES de Move_Apply, porque mira la pieza que
;  esta en el origen para saber si es un peon que promueve.
;  Lo llama: main, para registrar la jugada con File_RecordMove.
;  [CAMBIO Juego en linea] tambien Engine_Suggest (texto de la sugerencia)
;  y sync_manager (jugadas remotas que se registran).
; =====================================================================
Move_Format PROC USES ebx edi, fromRow:DWORD, fromCol:DWORD, toRow:DWORD, \
                 toCol:DWORD, promo:DWORD, pBuf:PTR BYTE
    mov  edi, pBuf                      ; EDI -> buffer de salida (preservado en INVOKEs)

    ; ---- 4 caracteres de coordenadas ----
    mov  eax, fromCol
    add  eax, 'a'                       ; columna de origen -> letra
    mov  [edi], al
    mov  eax, '8'
    sub  eax, fromRow                   ; fila de origen -> numero
    mov  [edi+1], al
    mov  eax, toCol
    add  eax, 'a'                       ; columna de destino -> letra
    mov  [edi+2], al
    mov  eax, '8'
    sub  eax, toRow                     ; fila de destino -> numero
    mov  [edi+3], al
    mov  BYTE PTR [edi+4], 0            ; por ahora, sin promocion

    ; ---- ¿es un peon que llega a su ultima fila? ----
    INVOKE Board_GetCell, fromRow, fromCol
    mov  ebx, eax                       ; EBX = pieza en el origen
    and  eax, 0DFh                      ; tipo en mayuscula
    cmp  eax, 'P'
    jne  mf_done                        ; no es peon: no hay promocion
    INVOKE Piece_Color, ebx
    cmp  eax, COLOR_WHITE
    jne  mf_black
    cmp  toRow, 0                       ; blancas promueven en la fila 0 (rank 8)
    jne  mf_done
    jmp  mf_promo
mf_black:                               ; peon negro: promueve en la fila 7 (rank 1)
    cmp  toRow, 7
    jne  mf_done
mf_promo:                               ; si promueve: agregar la letra
    mov  eax, promo
    cmp  eax, 0
    jne  mf_letter
    mov  eax, 'q'                       ; sin letra: dama (igual que Move_ApplyCore)
mf_letter:                              ; EAX = letra de la pieza promovida
    or   al, 20h                        ; siempre en minuscula ("e7e8q")
    mov  [edi+4], al
    mov  BYTE PTR [edi+5], 0
mf_done:                                ; texto listo en pBuf
    ret
Move_Format ENDP
; <<< FIN CAMBIO [Historial y archivos] --------------------------------

; =====================================================================
;  IsPathClear(fromRow, fromCol, toRow, toCol)  (privado)
;  Verifica que todas las casillas INTERMEDIAS entre origen y destino
;  esten vacias (no incluye ni el origen ni el destino). Se usa para
;  piezas deslizantes en linea recta o diagonal.
;  Retorna EAX=1 si el camino esta libre; EAX=0 si hay obstaculo.
;  Lo llaman: Move_IsPseudoLegal (mover alfil/torre/dama) y
;  PieceAttacks (saber si esas piezas alcanzan una casilla).
; =====================================================================
IsPathClear PROC USES ebx esi edi, fromRow:DWORD, fromCol:DWORD, \
                 toRow:DWORD, toCol:DWORD
    LOCAL stepR:SDWORD, stepC:SDWORD, curR:DWORD, curC:DWORD
    ; stepR/stepC: direccion del recorrido (-1, 0 o +1) en fila y columna
    ; curR/curC  : casilla del camino que se esta revisando

    ; ---- paso en fila: signo de (toRow - fromRow) ----
    mov  eax, toRow
    sub  eax, fromRow
    mov  ebx, 0
    cmp  eax, 0
    jg   pc_rPos
    jl   pc_rNeg
    jmp  pc_rSet
pc_rPos:                                ; destino en fila mayor (hacia abajo): +1
    mov  ebx, 1
    jmp  pc_rSet
pc_rNeg:                                ; destino en fila menor (hacia arriba): -1
    mov  ebx, -1
pc_rSet:                                ; EBX tiene el paso de fila
    mov  stepR, ebx

    ; ---- paso en columna: signo de (toCol - fromCol) ----
    mov  eax, toCol
    sub  eax, fromCol
    mov  ebx, 0
    cmp  eax, 0
    jg   pc_cPos
    jl   pc_cNeg
    jmp  pc_cSet
pc_cPos:                                ; destino a la derecha: +1
    mov  ebx, 1
    jmp  pc_cSet
pc_cNeg:                                ; destino a la izquierda: -1
    mov  ebx, -1
pc_cSet:                                ; EBX tiene el paso de columna
    mov  stepC, ebx

    ; ---- primera casilla intermedia = origen + un paso ----
    mov  eax, fromRow
    add  eax, stepR
    mov  curR, eax
    mov  eax, fromCol
    add  eax, stepC
    mov  curC, eax

pc_scan:                                ; revisa la casilla actual (curR, curC)
    ; si llegamos al destino, no hubo obstaculos -> camino libre
    mov  eax, curR
    cmp  eax, toRow
    jne  pc_check
    mov  eax, curC
    cmp  eax, toCol
    je   pc_clear
pc_check:                               ; no es el destino: ver si esta ocupada
    INVOKE Board_GetCell, curR, curC
    cmp  eax, EMPTY_SQ
    jne  pc_blocked                     ; hay una pieza en el camino
    ; avanzar un paso mas
    mov  eax, curR
    add  eax, stepR
    mov  curR, eax
    mov  eax, curC
    add  eax, stepC
    mov  curC, eax
    jmp  pc_scan

pc_clear:                               ; se llego al destino sin obstaculos
    mov  eax, 1
    ret
pc_blocked:                             ; una casilla intermedia esta ocupada
    mov  eax, 0
    ret
IsPathClear ENDP

; =====================================================================
;  PieceAttacks(pieceRow, pieceCol, toRow, toCol)  (privado)
;  ¿La pieza que ESTA en (pieceRow,pieceCol) ataca la casilla destino?
;  A diferencia de Move_IsPseudoLegal, NO mira el turno ni si el destino
;  tiene pieza propia: solo la geometria de ataque. El peon ataca en
;  diagonal (no de frente). Se usa desde Square_IsAttacked.
;  Retorna EAX=1 si la ataca; EAX=0 si no.
;  Lo llama: Square_IsAttacked, una vez por cada pieza del color atacante.
; =====================================================================
PieceAttacks PROC USES ebx esi edi, pieceRow:DWORD, pieceCol:DWORD, \
                  toRow:DWORD, toCol:DWORD
    LOCAL piece:DWORD, dr:SDWORD, dc:SDWORD, absR:DWORD, absC:DWORD
    ; piece     : letra de la pieza atacante
    ; dr / dc   : desplazamiento con signo hasta la casilla objetivo
    ; absR/absC : |dr| y |dc| (distancia sin direccion)

    INVOKE Board_GetCell, pieceRow, pieceCol
    mov  piece, eax
    cmp  eax, EMPTY_SQ
    je   pa_no                          ; no hay pieza: no ataca nada

    ; ---- deltas y sus valores absolutos ----
    mov  eax, toRow
    sub  eax, pieceRow
    mov  dr, eax
    mAbs eax
    mov  absR, eax
    mov  eax, toCol
    sub  eax, pieceCol
    mov  dc, eax
    mAbs eax
    mov  absC, eax

    ; ---- despachar segun tipo de pieza (en mayuscula) ----
    mov  eax, piece
    and  eax, 0DFh                      ; a mayuscula (quita el bit 0x20)
    cmp  eax, 'P'
    je   pa_pawn
    cmp  eax, 'N'
    je   pa_knight
    cmp  eax, 'B'
    je   pa_bishop
    cmp  eax, 'R'
    je   pa_rook
    cmp  eax, 'Q'
    je   pa_queen
    cmp  eax, 'K'
    je   pa_king
    jmp  pa_no

; ---- PEON: ataca una casilla en diagonal hacia adelante ----
pa_pawn:                                ; la pieza atacante es un peon
    mov  eax, absC
    cmp  eax, 1
    jne  pa_no                          ; debe ser una columna a un lado
    ; direccion de avance segun color
    INVOKE Piece_Color, piece
    cmp  eax, COLOR_WHITE
    jne  pa_pawnBlack
    mov  eax, dr
    cmp  eax, -1                        ; blancas atacan hacia fila menor
    je   pa_yes
    jmp  pa_no
pa_pawnBlack:                           ; peon negro
    mov  eax, dr
    cmp  eax, 1                         ; negras atacan hacia fila mayor
    je   pa_yes
    jmp  pa_no

; ---- CABALLO: (1,2) o (2,1) ----
pa_knight:                              ; prueba el caso (1,2)
    mov  eax, absR
    cmp  eax, 1
    jne  pa_kn2
    mov  eax, absC
    cmp  eax, 2
    je   pa_yes
    jmp  pa_no
pa_kn2:                                 ; prueba el caso (2,1)
    mov  eax, absR
    cmp  eax, 2
    jne  pa_no
    mov  eax, absC
    cmp  eax, 1
    je   pa_yes
    jmp  pa_no

; ---- ALFIL: diagonal con camino libre ----
pa_bishop:                              ; la pieza atacante es un alfil
    mov  eax, absR
    cmp  eax, absC
    jne  pa_no                          ; no es diagonal
    cmp  eax, 0
    je   pa_no                          ; misma casilla
    INVOKE IsPathClear, pieceRow, pieceCol, toRow, toCol
    cmp  eax, 1
    je   pa_yes
    jmp  pa_no

; ---- TORRE: recto con camino libre ----
pa_rook:                                ; la pieza atacante es una torre
    mov  eax, dr
    cmp  eax, 0
    jne  pa_rookVert
    mov  eax, dc
    cmp  eax, 0
    je   pa_no                          ; (0,0) sin desplazamiento
    jmp  pa_rookPath
pa_rookVert:                            ; dr != 0: solo vale si dc == 0 (vertical)
    mov  eax, dc
    cmp  eax, 0
    jne  pa_no                          ; ambos != 0 -> no es recto
pa_rookPath:                            ; linea recta confirmada: revisar camino
    INVOKE IsPathClear, pieceRow, pieceCol, toRow, toCol
    cmp  eax, 1
    je   pa_yes
    jmp  pa_no

; ---- DAMA: diagonal o recto con camino libre ----
pa_queen:                               ; primero prueba la diagonal
    mov  eax, absR
    cmp  eax, absC
    jne  pa_qStraight                   ; no diagonal -> probar recto
    cmp  eax, 0
    je   pa_no
    jmp  pa_qPath
pa_qStraight:                           ; prueba linea recta (dr == 0 o dc == 0)
    mov  eax, dr
    cmp  eax, 0
    jne  pa_qs2
    mov  eax, dc
    cmp  eax, 0
    je   pa_no
    jmp  pa_qPath
pa_qs2:                                 ; dr != 0: solo vale si dc == 0
    mov  eax, dc
    cmp  eax, 0
    jne  pa_no
pa_qPath:                               ; linea valida: revisar camino
    INVOKE IsPathClear, pieceRow, pieceCol, toRow, toCol
    cmp  eax, 1
    je   pa_yes
    jmp  pa_no

; ---- REY: una casilla en cualquier direccion ----
pa_king:                                ; la pieza atacante es un rey
    mov  eax, absR
    cmp  eax, 1
    jg   pa_no
    mov  eax, absC
    cmp  eax, 1
    jg   pa_no
    mov  eax, absR
    or   eax, absC
    cmp  eax, 0
    je   pa_no
    jmp  pa_yes

pa_yes:                                 ; la pieza SI ataca la casilla
    mov  eax, 1
    ret
pa_no:                                  ; la pieza NO ataca la casilla
    mov  eax, 0
    ret
PieceAttacks ENDP

; =====================================================================
;  Square_IsAttacked(row, col, byColor)  ->  EAX = 1 / 0
;  ¿Alguna pieza del color 'byColor' ataca la casilla (row,col)?
;  Recorre las 64 casillas; por cada pieza de ese color pregunta a
;  PieceAttacks si alcanza la casilla objetivo. Es la funcion madre de
;  jaque, jaque mate, ahogado y de la legalidad del enroque.
;  Lo llaman: Move_IsPseudoLegal (enroque), Move_LeavesOwnKingInCheck y
;  Game_Status. Es PUBLIC para que modulos futuros (ej. engine_own) lo usen.
; =====================================================================
Square_IsAttacked PROC USES ebx esi edi, row:DWORD, col:DWORD, byColor:DWORD
    LOCAL idx:DWORD, sqR:DWORD, sqC:DWORD, piece:DWORD
    ; idx       : casilla 0..63 que se revisa
    ; sqR / sqC : fila y columna de esa casilla
    ; piece     : pieza que hay en ella

    mov  idx, 0
sa_loop:                                ; revisa la casilla 'idx'
    ; ---- decodificar el indice lineal en fila/columna ----
    mov  eax, idx
    shr  eax, 3                         ; fila = idx / 8
    mov  sqR, eax
    mov  eax, idx
    and  eax, 7                         ; col  = idx mod 8
    mov  sqC, eax

    INVOKE Board_GetCell, sqR, sqC
    mov  piece, eax
    cmp  eax, EMPTY_SQ
    je   sa_next                        ; casilla vacia

    INVOKE Piece_Color, piece
    cmp  eax, byColor
    jne  sa_next                        ; no es del color atacante

    INVOKE PieceAttacks, sqR, sqC, row, col
    cmp  eax, 1
    je   sa_yes                         ; esta pieza ataca la casilla

sa_next:                                ; pasar a la siguiente casilla
    inc  idx
    cmp  idx, BOARD_CELLS
    jl   sa_loop
    mov  eax, 0                         ; ninguna pieza la ataca
    ret
sa_yes:                                 ; se encontro al menos un atacante
    mov  eax, 1
    ret
Square_IsAttacked ENDP

; =====================================================================
;  Move_IsPseudoLegal(fromRow, fromCol, toRow, toCol)  ->  EAX = 1 / 0
;  Valida el PATRON del movimiento (sin mirar la seguridad del rey):
;    1. Debe haber una pieza propia en el origen y ser su turno.
;    2. El destino no puede tener una pieza propia.
;    3. El patron debe corresponder al tipo de pieza (camino libre para
;       deslizantes). Incluye captura al paso del peon y el enroque.
;  Lo llama: Move_IsLegal (primer filtro, antes de probar la jugada).
; =====================================================================
Move_IsPseudoLegal PROC USES ebx esi edi, fromRow:DWORD, fromCol:DWORD, \
                  toRow:DWORD, toCol:DWORD
    LOCAL piece:DWORD, target:DWORD, moverColor:DWORD
    LOCAL dr:SDWORD, dc:SDWORD
    LOCAL fwd:SDWORD, startRow:DWORD, midRow:DWORD
    ; piece / target : pieza en el origen / pieza en el destino
    ; moverColor     : color de la pieza que se mueve
    ; dr / dc        : desplazamiento con signo (destino - origen)
    ; fwd            : direccion de avance del peon (-1 blancas, +1 negras)
    ; startRow       : fila inicial del peon (para el avance doble)
    ; midRow         : casilla intermedia del avance doble

    ; ---- (1) pieza de origen ----
    INVOKE Board_GetCell, fromRow, fromCol
    mov  piece, eax
    cmp  eax, EMPTY_SQ
    je   pl_illegal                     ; no hay pieza que mover

    INVOKE Piece_Color, piece
    mov  moverColor, eax
    movzx ebx, sideToMove
    cmp  eax, ebx
    jne  pl_illegal                     ; no es el turno de ese color

    ; ---- (2) pieza de destino ----
    INVOKE Board_GetCell, toRow, toCol
    mov  target, eax
    cmp  eax, EMPTY_SQ
    je   pl_destOk                      ; destino vacio: sin problema
    INVOKE Piece_Color, target
    cmp  eax, moverColor
    je   pl_illegal                     ; no se puede capturar pieza propia
pl_destOk:                              ; destino vacio o con pieza enemiga

    ; ---- deltas de fila y columna ----
    mov  eax, toRow
    sub  eax, fromRow
    mov  dr, eax
    mov  eax, toCol
    sub  eax, fromCol
    mov  dc, eax

    ; ---- (3) despachar segun el tipo de pieza (en mayuscula) ----
    mov  eax, piece
    and  eax, 0DFh                      ; a mayuscula (quita el bit 0x20)
    cmp  eax, 'P'
    je   pl_pawn
    cmp  eax, 'N'
    je   pl_knight
    cmp  eax, 'B'
    je   pl_bishop
    cmp  eax, 'R'
    je   pl_rook
    cmp  eax, 'Q'
    je   pl_queen
    cmp  eax, 'K'
    je   pl_king
    jmp  pl_illegal                     ; simbolo desconocido

; ------------------ PEON ------------------
pl_pawn:                                ; se mueve un peon
    ; direccion de avance y fila inicial segun color
    mov  eax, moverColor
    cmp  eax, COLOR_WHITE
    jne  pl_pawnBlack
    mov  fwd, -1                        ; blancas avanzan hacia rank 8 (fila -)
    mov  startRow, 6                    ; peones blancos parten en fila 6 (rank 2)
    jmp  pl_pawnCommon
pl_pawnBlack:                           ; peon negro
    mov  fwd, 1                         ; negras avanzan hacia rank 1 (fila +)
    mov  startRow, 1                    ; peones negros parten en fila 1 (rank 7)
pl_pawnCommon:                          ; fwd y startRow ya definidos
    ; captura diagonal si |dc| == 1
    mov  eax, dc
    mAbs eax
    cmp  eax, 1
    jne  pl_pawnFwd
    mov  eax, dr
    cmp  eax, fwd                       ; debe avanzar exactamente una fila
    jne  pl_illegal
    mov  eax, target
    cmp  eax, EMPTY_SQ
    jne  pl_legal                       ; hay enemigo (lo propio ya se descarto)
    ; destino vacio: solo es legal como captura AL PASO
    movzx eax, epCol
    cmp  eax, EP_NONE
    je   pl_illegal                     ; no hay captura al paso disponible
    mov  eax, toCol
    movzx ebx, epCol
    cmp  eax, ebx
    jne  pl_illegal                     ; el destino no es la casilla al paso
    mov  eax, toRow
    movzx ebx, epRow
    cmp  eax, ebx
    jne  pl_illegal
    jmp  pl_legal
pl_pawnFwd:                             ; avance recto (misma columna)
    ; avance recto: dc debe ser 0
    mov  eax, dc
    cmp  eax, 0
    jne  pl_illegal
    mov  eax, target
    cmp  eax, EMPTY_SQ
    jne  pl_illegal                     ; no se avanza sobre una pieza
    ; avance simple: dr == fwd
    mov  eax, dr
    cmp  eax, fwd
    je   pl_legal
    ; avance doble: solo desde la fila inicial y con la intermedia vacia
    mov  eax, fromRow
    cmp  eax, startRow
    jne  pl_illegal
    mov  eax, fwd
    add  eax, fwd                       ; 2 * fwd
    cmp  dr, eax
    jne  pl_illegal
    mov  eax, fromRow
    add  eax, fwd                       ; fila intermedia
    mov  midRow, eax
    INVOKE Board_GetCell, midRow, fromCol
    cmp  eax, EMPTY_SQ
    jne  pl_illegal
    jmp  pl_legal

; ------------------ CABALLO ------------------
pl_knight:                              ; prueba el salto (1,2)
    mov  eax, dr
    mAbs eax
    mov  ebx, eax                       ; ebx = |dr|
    mov  eax, dc
    mAbs eax                            ; eax = |dc|
    cmp  ebx, 1
    jne  pl_kn2
    cmp  eax, 2                         ; (1,2)
    je   pl_legal
    jmp  pl_illegal
pl_kn2:                                 ; prueba el salto (2,1)
    cmp  ebx, 2
    jne  pl_illegal
    cmp  eax, 1                         ; (2,1)
    je   pl_legal
    jmp  pl_illegal

; ------------------ ALFIL ------------------
pl_bishop:                              ; se mueve un alfil
    mov  eax, dr
    mAbs eax
    mov  ebx, eax                       ; |dr|
    mov  eax, dc
    mAbs eax                            ; |dc|
    cmp  eax, ebx
    jne  pl_illegal                     ; no es diagonal perfecta
    cmp  eax, 0
    je   pl_illegal                     ; no hubo movimiento
    INVOKE IsPathClear, fromRow, fromCol, toRow, toCol
    cmp  eax, 1
    je   pl_legal
    jmp  pl_illegal

; ------------------ TORRE ------------------
pl_rook:                                ; se mueve una torre
    mov  eax, dr
    mov  ebx, dc
    cmp  eax, 0
    jne  pl_rookVert                    ; dr != 0 -> debe ser vertical (dc == 0)
    cmp  ebx, 0
    je   pl_illegal                     ; (0,0): sin movimiento
    jmp  pl_rookPath
pl_rookVert:                            ; movimiento vertical: dc debe ser 0
    cmp  ebx, 0
    jne  pl_illegal                     ; ambos != 0 -> no es recto
pl_rookPath:                            ; linea recta confirmada: revisar camino
    INVOKE IsPathClear, fromRow, fromCol, toRow, toCol
    cmp  eax, 1
    je   pl_legal
    jmp  pl_illegal

; ------------------ DAMA ------------------
pl_queen:                               ; se mueve la dama: primero diagonal
    mov  eax, dr
    mAbs eax
    mov  ebx, eax                       ; |dr|
    mov  eax, dc
    mAbs eax                            ; |dc|
    cmp  eax, ebx
    jne  pl_qStraight                   ; no diagonal -> probar recto
    cmp  eax, 0
    je   pl_illegal                     ; sin movimiento
    jmp  pl_qPath
pl_qStraight:                           ; prueba linea recta
    mov  eax, dr
    mov  ebx, dc
    cmp  eax, 0
    jne  pl_qs2
    cmp  ebx, 0                         ; dr==0 -> dc debe ser != 0
    je   pl_illegal
    jmp  pl_qPath
pl_qs2:                                 ; dr != 0: solo vale si dc == 0
    cmp  ebx, 0                         ; dr!=0 -> dc debe ser 0
    jne  pl_illegal
pl_qPath:                               ; linea valida: revisar camino
    INVOKE IsPathClear, fromRow, fromCol, toRow, toCol
    cmp  eax, 1
    je   pl_legal
    jmp  pl_illegal

; ------------------ REY ------------------
pl_king:                                ; se mueve el rey
    ; ¿intento de enroque?  dr == 0 y |dc| == 2
    mov  eax, dr
    cmp  eax, 0
    jne  pl_kingNormal
    mov  eax, dc
    mAbs eax
    cmp  eax, 2
    je   pl_castle
pl_kingNormal:                          ; movimiento normal de una casilla
    mov  eax, dr
    mAbs eax
    cmp  eax, 1
    jg   pl_illegal                     ; se movio mas de una fila
    mov  eax, dc
    mAbs eax
    cmp  eax, 1
    jg   pl_illegal                     ; se movio mas de una columna
    mov  eax, dr
    or   eax, dc
    cmp  eax, 0
    je   pl_illegal                     ; (0,0): sin movimiento
    jmp  pl_legal

; ------------------ ENROQUE ------------------
; Reglas: el rey en su casilla inicial, el derecho todavia vigente, las
; casillas intermedias vacias, y el rey ni esta en jaque ni pasa por (o
; llega a) una casilla atacada. El movimiento de la torre lo hace Apply.
pl_castle:                              ; el rey se movio 2 columnas: validar enroque
    mov  eax, fromCol
    cmp  eax, 4                         ; el rey debe partir de la columna 'e'
    jne  pl_illegal
    mov  eax, moverColor
    cmp  eax, COLOR_WHITE
    jne  pl_castleBlack

    ; ---- Enroque de BLANCAS (fila 7); el enemigo es NEGRO ----
    mov  eax, fromRow
    cmp  eax, 7
    jne  pl_illegal
    mov  eax, toCol
    cmp  eax, 6
    je   pl_wk
    cmp  eax, 2
    je   pl_wq
    jmp  pl_illegal
pl_wk:                                  ; blancas, enroque corto (e1 -> g1)
    test castleRights, CR_WK
    jz   pl_illegal
    INVOKE Board_GetCell, 7, 5
    cmp  eax, EMPTY_SQ
    jne  pl_illegal
    INVOKE Board_GetCell, 7, 6
    cmp  eax, EMPTY_SQ
    jne  pl_illegal
    INVOKE Square_IsAttacked, 7, 4, COLOR_BLACK
    cmp  eax, 1
    je   pl_illegal                     ; el rey esta en jaque
    INVOKE Square_IsAttacked, 7, 5, COLOR_BLACK
    cmp  eax, 1
    je   pl_illegal                     ; pasa por casilla atacada
    INVOKE Square_IsAttacked, 7, 6, COLOR_BLACK
    cmp  eax, 1
    je   pl_illegal                     ; llega a casilla atacada
    jmp  pl_legal
pl_wq:                                  ; blancas, enroque largo (e1 -> c1)
    test castleRights, CR_WQ
    jz   pl_illegal
    INVOKE Board_GetCell, 7, 3
    cmp  eax, EMPTY_SQ
    jne  pl_illegal
    INVOKE Board_GetCell, 7, 2
    cmp  eax, EMPTY_SQ
    jne  pl_illegal
    INVOKE Board_GetCell, 7, 1         ; la casilla 'b1' tambien debe estar vacia
    cmp  eax, EMPTY_SQ
    jne  pl_illegal
    INVOKE Square_IsAttacked, 7, 4, COLOR_BLACK
    cmp  eax, 1
    je   pl_illegal
    INVOKE Square_IsAttacked, 7, 3, COLOR_BLACK
    cmp  eax, 1
    je   pl_illegal
    INVOKE Square_IsAttacked, 7, 2, COLOR_BLACK
    cmp  eax, 1
    je   pl_illegal
    jmp  pl_legal

    ; ---- Enroque de NEGRAS (fila 0); el enemigo es BLANCO ----
pl_castleBlack:                         ; enroque de las negras
    mov  eax, fromRow
    cmp  eax, 0
    jne  pl_illegal
    mov  eax, toCol
    cmp  eax, 6
    je   pl_bk
    cmp  eax, 2
    je   pl_bq
    jmp  pl_illegal
pl_bk:                                  ; negras, enroque corto (e8 -> g8)
    test castleRights, CR_BK
    jz   pl_illegal
    INVOKE Board_GetCell, 0, 5
    cmp  eax, EMPTY_SQ
    jne  pl_illegal
    INVOKE Board_GetCell, 0, 6
    cmp  eax, EMPTY_SQ
    jne  pl_illegal
    INVOKE Square_IsAttacked, 0, 4, COLOR_WHITE
    cmp  eax, 1
    je   pl_illegal
    INVOKE Square_IsAttacked, 0, 5, COLOR_WHITE
    cmp  eax, 1
    je   pl_illegal
    INVOKE Square_IsAttacked, 0, 6, COLOR_WHITE
    cmp  eax, 1
    je   pl_illegal
    jmp  pl_legal
pl_bq:                                  ; negras, enroque largo (e8 -> c8)
    test castleRights, CR_BQ
    jz   pl_illegal
    INVOKE Board_GetCell, 0, 3
    cmp  eax, EMPTY_SQ
    jne  pl_illegal
    INVOKE Board_GetCell, 0, 2
    cmp  eax, EMPTY_SQ
    jne  pl_illegal
    INVOKE Board_GetCell, 0, 1
    cmp  eax, EMPTY_SQ
    jne  pl_illegal
    INVOKE Square_IsAttacked, 0, 4, COLOR_WHITE
    cmp  eax, 1
    je   pl_illegal
    INVOKE Square_IsAttacked, 0, 3, COLOR_WHITE
    cmp  eax, 1
    je   pl_illegal
    INVOKE Square_IsAttacked, 0, 2, COLOR_WHITE
    cmp  eax, 1
    je   pl_illegal
    jmp  pl_legal

pl_legal:                               ; el patron del movimiento es valido
    mov  eax, 1
    ret
pl_illegal:                             ; el patron del movimiento NO es valido
    mov  eax, 0
    ret
Move_IsPseudoLegal ENDP

; =====================================================================
;  Move_ApplyCore(fromRow, fromCol, toRow, toCol, promo)  (privado)
;  Muta el tablero para el movimiento SIN cambiar el turno ni actualizar
;  derechos/al paso. Contempla los tres casos especiales:
;    - Promocion: coloca la pieza promovida en vez del peon.
;    - Captura al paso: elimina el peon capturado (en OTRA casilla).
;    - Enroque: mueve tambien la torre.
;  Lo usan tanto la prueba de seguridad del rey como Move_Apply.
;  Lo llaman: Move_LeavesOwnKingInCheck (simulacion sobre el tablero
;  respaldado) y Move_Apply (jugada real).
; =====================================================================
Move_ApplyCore PROC USES ebx esi edi, fromRow:DWORD, fromCol:DWORD, \
                    toRow:DWORD, toCol:DWORD, promo:DWORD
    LOCAL piece:DWORD, target:DWORD, mColor:DWORD, ptype:DWORD
    LOCAL finalPiece:DWORD, isEP:DWORD
    ; piece / ptype : pieza que se mueve / su tipo en mayuscula
    ; target        : lo que habia en el destino antes de mover
    ; mColor        : color de la pieza que se mueve
    ; finalPiece    : pieza que queda en el destino (cambia si promueve)
    ; isEP          : 1 si la jugada es una captura al paso

    INVOKE Board_GetCell, fromRow, fromCol
    mov  piece, eax
    mov  finalPiece, eax                ; por defecto, la misma pieza
    INVOKE Piece_Color, piece
    mov  mColor, eax
    mov  eax, piece
    and  eax, 0DFh
    mov  ptype, eax                     ; tipo en mayuscula

    ; pieza que hay en el destino ANTES de mover (para detectar al paso)
    INVOKE Board_GetCell, toRow, toCol
    mov  target, eax

    ; ---- ¿captura al paso?  peon + cambio de columna + destino vacio ----
    mov  isEP, 0
    mov  eax, ptype
    cmp  eax, 'P'
    jne  ac_promoCheck
    mov  eax, fromCol
    cmp  eax, toCol
    je   ac_promoCheck                  ; misma columna: no es diagonal
    mov  eax, target
    cmp  eax, EMPTY_SQ
    jne  ac_promoCheck                  ; habia pieza: captura normal
    mov  isEP, 1                        ; diagonal a casilla vacia = al paso

ac_promoCheck:                          ; ya se sabe si es al paso; ¿promueve?
    ; ---- ¿promocion?  peon que llega a su ultima fila ----
    mov  eax, ptype
    cmp  eax, 'P'
    jne  ac_place
    mov  eax, mColor
    cmp  eax, COLOR_WHITE
    jne  ac_pbLast
    mov  eax, toRow
    cmp  eax, 0                         ; blancas promueven en fila 0
    jne  ac_place
    jmp  ac_doPromo
ac_pbLast:                              ; peon negro: su ultima fila es la 7
    mov  eax, toRow
    cmp  eax, 7                         ; negras promueven en fila 7
    jne  ac_place
ac_doPromo:                             ; hay promocion: elegir la pieza nueva
    mov  eax, promo
    cmp  eax, 0
    jne  ac_haveLetter
    mov  eax, 'q'                       ; sin letra -> dama por defecto
ac_haveLetter:                          ; EAX = letra de la pieza promovida
    mov  edx, mColor
    cmp  edx, COLOR_WHITE
    jne  ac_promoBlack
    and  eax, 0DFh                      ; blancas: mayuscula
    jmp  ac_setFinal
ac_promoBlack:                          ; promocion negra
    or   eax, 20h                       ; negras: minuscula
ac_setFinal:                            ; EAX = pieza final ya con su color
    mov  finalPiece, eax

ac_place:                               ; mover la pieza (ya decidida) al destino
    ; ---- colocar la pieza en el destino y vaciar el origen ----
    mov  ebx, finalPiece
    INVOKE Board_SetCell, toRow, toCol, ebx
    INVOKE Board_SetCell, fromRow, fromCol, EMPTY_SQ

    ; ---- al paso: borrar el peon capturado (fila del origen, col destino) ----
    mov  eax, isEP
    cmp  eax, 1
    jne  ac_castleCheck
    INVOKE Board_SetCell, fromRow, toCol, EMPTY_SQ

ac_castleCheck:                         ; ¿fue un enroque? (rey movio 2 columnas)
    ; ---- enroque: si el rey se movio 2 columnas, mover tambien la torre ----
    mov  eax, ptype
    cmp  eax, 'K'
    jne  ac_done
    mov  eax, toCol
    sub  eax, fromCol
    mAbs eax
    cmp  eax, 2
    jne  ac_done
    ; ¿flanco de rey (toCol>fromCol) o de dama?
    mov  eax, toCol
    cmp  eax, fromCol
    jl   ac_castleQ
    ; flanco de rey: torre de la col 7 a la col 5
    INVOKE Board_GetCell, fromRow, 7
    mov  ebx, eax
    INVOKE Board_SetCell, fromRow, 5, ebx
    INVOKE Board_SetCell, fromRow, 7, EMPTY_SQ
    jmp  ac_done
ac_castleQ:                             ; enroque largo
    ; flanco de dama: torre de la col 0 a la col 3
    INVOKE Board_GetCell, fromRow, 0
    mov  ebx, eax
    INVOKE Board_SetCell, fromRow, 3, ebx
    INVOKE Board_SetCell, fromRow, 0, EMPTY_SQ
ac_done:                                ; tablero ya actualizado
    ret
Move_ApplyCore ENDP

; =====================================================================
;  Move_LeavesOwnKingInCheck(fromRow, fromCol, toRow, toCol, promo)
;  Prueba la jugada sobre una copia del tablero y comprueba si, tras
;  hacerla, el rey del jugador en turno queda atacado. Luego restaura.
;  Retorna EAX=1 si la jugada deja al rey en jaque (ilegal); EAX=0 si no.
;  Lo llama: Move_IsLegal (ultimo filtro de legalidad).
; =====================================================================
Move_LeavesOwnKingInCheck PROC USES ebx esi edi, fromRow:DWORD, fromCol:DWORD, \
                     toRow:DWORD, toCol:DWORD, promo:DWORD
    LOCAL mColor:DWORD, enemy:DWORD, kingIdx:DWORD
    LOCAL kingR:DWORD, kingC:DWORD, attacked:DWORD
    ; mColor / enemy : color del que mueve / color contrario
    ; kingIdx        : indice 0..63 del rey propio despues de la jugada
    ; kingR / kingC  : fila y columna de ese rey
    ; attacked       : resultado a devolver (1 = rey en jaque)

    movzx eax, sideToMove               ; el que mueve es el jugador en turno
    mov  mColor, eax
    ; color enemigo
    cmp  eax, COLOR_WHITE
    jne  lk_enemyWhite
    mov  enemy, COLOR_BLACK
    jmp  lk_enemyReady
lk_enemyWhite:                          ; juegan negras: el enemigo es blanco
    mov  enemy, COLOR_WHITE
lk_enemyReady:                          ; mColor y enemy ya definidos

    INVOKE Board_Snapshot               ; guarda el tablero real
    INVOKE Move_ApplyCore, fromRow, fromCol, toRow, toCol, promo

    INVOKE Board_FindKing, mColor
    mov  kingIdx, eax
    cmp  eax, -1
    je   lk_treatAttacked               ; sin rey (no deberia): tratar como ilegal

    mov  eax, kingIdx
    shr  eax, 3                         ; fila = indice / 8
    mov  kingR, eax
    mov  eax, kingIdx
    and  eax, 7                         ; col  = indice mod 8
    mov  kingC, eax
    INVOKE Square_IsAttacked, kingR, kingC, enemy
    mov  attacked, eax
    jmp  lk_restore
lk_treatAttacked:                       ; no se hallo el rey: se trata como jaque
    mov  attacked, 1
lk_restore:                             ; deshacer la simulacion
    INVOKE Board_Restore                ; deja el tablero como estaba
    mov  eax, attacked
    ret
Move_LeavesOwnKingInCheck ENDP

; =====================================================================
;  Move_IsLegal(fromRow, fromCol, toRow, toCol, promo)  ->  EAX = 1 / 0
;  Legalidad completa = pseudo-legal + consistencia de la promocion +
;  que la jugada no deje al propio rey en jaque.
;  Lo llaman: main (validar la jugada del usuario) y
;  Move_HasAnyLegalMove (buscar si queda alguna jugada posible).
;  [CAMBIO Juego en linea] tambien Engine_Suggest (jugadas candidatas del
;  motor propio) y sync_manager (validar las jugadas remotas).
; =====================================================================
Move_IsLegal PROC USES ebx esi edi, fromRow:DWORD, fromCol:DWORD, \
                  toRow:DWORD, toCol:DWORD, promo:DWORD
    LOCAL piece:DWORD, ptype:DWORD, needsPromo:DWORD
    ; piece      : pieza en el origen
    ; ptype      : su tipo en mayuscula (se guarda, pero no se vuelve a leer)
    ; needsPromo : 1 si la jugada lleva un peon a su ultima fila

    INVOKE Move_IsPseudoLegal, fromRow, fromCol, toRow, toCol
    cmp  eax, 1
    jne  il_illegal

    ; ---- consistencia de la promocion ----
    INVOKE Board_GetCell, fromRow, fromCol
    mov  piece, eax
    and  eax, 0DFh
    mov  ptype, eax
    mov  needsPromo, 0
    cmp  eax, 'P'
    jne  il_promoDone                   ; solo el peon promueve
    ; ¿el destino es la ultima fila para su color?
    INVOKE Piece_Color, piece
    cmp  eax, COLOR_WHITE
    jne  il_pbLast
    mov  eax, toRow
    cmp  eax, 0
    jne  il_promoDone
    mov  needsPromo, 1
    jmp  il_promoDone
il_pbLast:                              ; peon negro: promueve en la fila 7
    mov  eax, toRow
    cmp  eax, 7
    jne  il_promoDone
    mov  needsPromo, 1
il_promoDone:                           ; needsPromo ya calculado
    ; si se dio letra de promocion pero NO es una jugada de promocion -> ilegal
    mov  eax, promo
    cmp  eax, 0
    je   il_kingSafety
    mov  eax, needsPromo
    cmp  eax, 0
    je   il_illegal                     ; letra de promocion en jugada que no promueve

il_kingSafety:                          ; ultimo filtro: ¿deja al rey en jaque?
    ; ---- filtro de seguridad del rey ----
    INVOKE Move_LeavesOwnKingInCheck, fromRow, fromCol, toRow, toCol, promo
    cmp  eax, 1
    je   il_illegal

    mov  eax, 1
    ret
il_illegal:                             ; fallo algun filtro
    mov  eax, 0
    ret
Move_IsLegal ENDP

; =====================================================================
;  Move_HasAnyLegalMove(color)  (privado)  ->  EAX = 1 / 0
;  ¿El jugador 'color' (que tiene el turno) tiene al menos una jugada
;  legal? Prueba todas las piezas de ese color hacia todas las casillas.
;  Sirve para distinguir jaque mate (sin salida y en jaque) de ahogado
;  (sin salida y sin jaque).
;  Lo llama: Game_Status.
; =====================================================================
Move_HasAnyLegalMove PROC USES ebx esi edi, color:DWORD
    LOCAL fromIdx:DWORD, toIdx:DWORD
    LOCAL fr:DWORD, fc:DWORD, tr:DWORD, tc:DWORD, piece:DWORD
    ; fromIdx / toIdx : casilla de origen / destino que se prueba (0..63)
    ; fr, fc / tr, tc : esas mismas casillas en fila y columna
    ; piece           : pieza en la casilla de origen

    mov  fromIdx, 0
ha_outer:                               ; prueba la casilla de origen fromIdx
    mov  eax, fromIdx
    shr  eax, 3
    mov  fr, eax
    mov  eax, fromIdx
    and  eax, 7
    mov  fc, eax

    INVOKE Board_GetCell, fr, fc
    mov  piece, eax
    cmp  eax, EMPTY_SQ
    je   ha_nextFrom
    INVOKE Piece_Color, piece
    cmp  eax, color
    jne  ha_nextFrom                    ; no es pieza del jugador

    mov  toIdx, 0
ha_inner:                               ; prueba el destino toIdx para esa pieza
    mov  eax, toIdx
    cmp  eax, fromIdx
    je   ha_nextTo                      ; origen == destino: saltar
    mov  eax, toIdx
    shr  eax, 3
    mov  tr, eax
    mov  eax, toIdx
    and  eax, 7
    mov  tc, eax
    INVOKE Move_IsLegal, fr, fc, tr, tc, 0
    cmp  eax, 1
    je   ha_found                       ; existe al menos una jugada legal
ha_nextTo:                              ; siguiente destino
    inc  toIdx
    cmp  toIdx, BOARD_CELLS
    jl   ha_inner
ha_nextFrom:                            ; siguiente casilla de origen
    inc  fromIdx
    cmp  fromIdx, BOARD_CELLS
    jl   ha_outer
    mov  eax, 0                         ; no hay ninguna jugada legal
    ret
ha_found:                               ; se encontro una jugada legal
    mov  eax, 1
    ret
Move_HasAnyLegalMove ENDP

; =====================================================================
; >>> INICIO CAMBIO [Tablas por material insuficiente] -----------------
;  Problema: la partida solo terminaba por jaque mate o ahogado. Con
;  rey vs rey (o rey + una pieza menor vs rey) nadie puede dar mate y el
;  juego seguia para siempre hasta que alguien escribiera 'q'.
;  Solucion: este procedimiento cuenta el material que queda y detecta
;  las posiciones donde el mate es imposible. Game_Status lo consulta y
;  declara tablas (GS_INSUFFICIENT).
;
;  Game_IsInsufficientMaterial()  (privado)  ->  EAX = 1 / 0
;  Retorna EAX=1 si ningun bando puede dar mate:
;    - rey vs rey
;    - rey + alfil vs rey,  o  rey + caballo vs rey
;    - rey + alfil vs rey + alfil, con ambos alfiles en casillas del
;      mismo color
;  Cualquier peon, torre o dama significa que el mate todavia es posible.
;  Lo llama: Game_Status (al inicio, antes de buscar jaque o mate).
; =====================================================================
Game_IsInsufficientMaterial PROC USES ebx
    LOCAL idx:DWORD, sqR:DWORD, sqC:DWORD, piece:DWORD
    LOCAL minors:DWORD, wBishops:DWORD, bBishops:DWORD
    LOCAL wShade:DWORD, bShade:DWORD
    ; wShade / bShade : color de casilla del alfil blanco / negro (0 o 1)

    mov  minors, 0                      ; alfiles + caballos de ambos bandos
    mov  wBishops, 0                    ; alfiles blancos
    mov  bBishops, 0                    ; alfiles negros
    mov  idx, 0
im_loop:                                ; revisa la casilla 'idx'
    ; ---- decodificar el indice lineal en fila/columna ----
    mov  eax, idx
    shr  eax, 3                         ; fila = idx / 8
    mov  sqR, eax
    mov  eax, idx
    and  eax, 7                         ; col  = idx mod 8
    mov  sqC, eax

    INVOKE Board_GetCell, sqR, sqC
    mov  piece, eax
    cmp  eax, EMPTY_SQ
    je   im_next                        ; casilla vacia
    and  eax, 0DFh                      ; tipo en mayuscula
    cmp  eax, 'K'
    je   im_next                        ; los reyes no cuentan
    cmp  eax, 'N'
    je   im_knight
    cmp  eax, 'B'
    je   im_bishop
    jmp  im_enough                      ; peon, torre o dama: el mate es posible

im_knight:                              ; se encontro un caballo
    inc  minors
    jmp  im_next

im_bishop:                              ; se encontro un alfil
    inc  minors
    ; color de la casilla del alfil: (fila + columna) AND 1
    ;   0 = casilla clara, 1 = casilla oscura  (ej. a1 = 7+0 -> 1, oscura)
    mov  ebx, sqR
    add  ebx, sqC
    and  ebx, 1                         ; EBX sobrevive al INVOKE (callee-saved)
    INVOKE Piece_Color, piece
    cmp  eax, COLOR_WHITE
    jne  im_blackBishop
    inc  wBishops
    mov  wShade, ebx
    jmp  im_next
im_blackBishop:                         ; el alfil es negro
    inc  bBishops
    mov  bShade, ebx

im_next:                                ; siguiente casilla
    inc  idx
    cmp  idx, BOARD_CELLS
    jl   im_loop

    ; ---- decidir con los conteos (solo quedan reyes, alfiles y caballos) ----
    cmp  minors, 1
    jbe  im_draw                        ; 0 o 1 pieza menor: nadie puede dar mate
    cmp  minors, 2
    jne  im_enough                      ; 3 o mas piezas menores: mate posible
    ; exactamente 2 piezas menores: solo es tablas si es un alfil por bando
    cmp  wBishops, 1
    jne  im_enough
    cmp  bBishops, 1
    jne  im_enough
    mov  eax, wShade
    cmp  eax, bShade
    je   im_draw                        ; alfiles en casillas del mismo color
im_enough:                              ; queda material suficiente para mate
    mov  eax, 0                         ; todavia hay material para dar mate
    ret
im_draw:                                ; nadie puede dar mate: tablas
    mov  eax, 1                         ; material insuficiente: tablas
    ret
Game_IsInsufficientMaterial ENDP
; <<< FIN CAMBIO [Tablas por material insuficiente] --------------------

; =====================================================================
;  Game_Status(color)  ->  EAX = GS_ONGOING / GS_CHECK / GS_CHECKMATE /
;                                GS_STALEMATE
;  Evalua la situacion del jugador 'color' (el que tiene el turno):
;    en jaque?  +  tiene jugadas legales?
;      si + no  -> jaque mate      no + no -> ahogado (tablas)
;      si + si  -> jaque           no + si -> en curso
;  [CAMBIO Tablas por material insuficiente] antes de todo lo anterior,
;  si ningun bando puede dar mate retorna GS_INSUFFICIENT.
;  Lo llama: main (gameLoop), una vez por turno antes de pedir la jugada,
;  y Spectator_Run (estado de la posicion mostrada) [CAMBIO Menu principal].
;  Importante: 'color' debe ser sideToMove (Move_IsLegal valida el turno).
; =====================================================================
Game_Status PROC USES ebx esi edi, color:DWORD
    LOCAL enemy:DWORD, kingIdx:DWORD, kingR:DWORD, kingC:DWORD
    LOCAL inCheck:DWORD, hasMove:DWORD
    ; enemy         : color contrario
    ; kingIdx/R/C   : posicion del rey del jugador en turno
    ; inCheck       : 1 si ese rey esta atacado
    ; hasMove       : 1 si el jugador tiene alguna jugada legal

    ; >>> INICIO CAMBIO [Tablas por material insuficiente] -------------
    ; Antes de buscar jaque o mate se revisa si queda material para dar
    ; mate. Si no queda, la partida termina en tablas de inmediato: con
    ; ese material el mate es imposible, asi que no hace falta seguir.
    INVOKE Game_IsInsufficientMaterial
    cmp  eax, 1
    jne  gs_materialOk
    mov  eax, GS_INSUFFICIENT
    ret
gs_materialOk:                          ; hay material: seguir con jaque/mate
    ; <<< FIN CAMBIO [Tablas por material insuficiente] ----------------

    ; color enemigo
    mov  eax, color
    cmp  eax, COLOR_WHITE
    jne  gs_enemyWhite
    mov  enemy, COLOR_BLACK
    jmp  gs_enemyReady
gs_enemyWhite:                          ; juegan negras: el enemigo es blanco
    mov  enemy, COLOR_WHITE
gs_enemyReady:                          ; enemy ya definido

    ; ¿el rey esta en jaque?
    INVOKE Board_FindKing, color
    mov  kingIdx, eax
    mov  eax, kingIdx
    shr  eax, 3                         ; fila = indice / 8
    mov  kingR, eax
    mov  eax, kingIdx
    and  eax, 7                         ; col  = indice mod 8
    mov  kingC, eax
    INVOKE Square_IsAttacked, kingR, kingC, enemy
    mov  inCheck, eax

    ; ¿tiene alguna jugada legal?
    INVOKE Move_HasAnyLegalMove, color
    mov  hasMove, eax

    cmp  eax, 0
    jne  gs_hasMoves
    ; sin jugadas legales
    mov  eax, inCheck
    cmp  eax, 0
    jne  gs_mate
    mov  eax, GS_STALEMATE
    ret
gs_mate:                                ; sin jugadas y en jaque
    mov  eax, GS_CHECKMATE
    ret
gs_hasMoves:                            ; tiene jugadas: ¿esta en jaque?
    mov  eax, inCheck
    cmp  eax, 0
    jne  gs_inChk
    mov  eax, GS_ONGOING
    ret
gs_inChk:                               ; tiene jugadas pero esta en jaque
    mov  eax, GS_CHECK
    ret
Game_Status ENDP

; =====================================================================
;  Move_Apply(fromRow, fromCol, toRow, toCol, promo)
;  Ejecuta el movimiento REAL: muta el tablero (incluye al paso, enroque
;  y promocion via Move_ApplyCore), actualiza la casilla de captura al
;  paso y los derechos de enroque, y cambia el turno.
;  [CAMBIO Historial y archivos] tambien actualiza los contadores del FEN
;  (halfmoveClock y fullmoveNumber).
;  Se asume que ya fue validado con Move_IsLegal.
;  Lo llama: main, solo despues de que Move_IsLegal aprobo la jugada.
;  [CAMBIO Juego en linea] tambien sync_manager, igual: solo con jugadas
;  remotas ya aprobadas por Move_IsLegal.
; =====================================================================

; ----- Macro auxiliar: si el origen o el destino coinciden con una
;       casilla-esquina (r,c), apaga el bit de enroque 'bitmask'. -----
;       Se usa solo en Move_Apply (una vez por cada esquina con torre).
mClearRightIf MACRO r, c, bitmask
    LOCAL skipFrom, doClear, endMac
    mov  eax, fromRow
    cmp  eax, r
    jne  skipFrom
    mov  eax, fromCol
    cmp  eax, c
    je   doClear                        ; el origen es la esquina (r,c)
skipFrom:                               ; el origen no es la esquina: probar destino
    mov  eax, toRow
    cmp  eax, r
    jne  endMac
    mov  eax, toCol
    cmp  eax, c
    jne  endMac                         ; el destino no es la esquina (r,c)
doClear:                                ; la esquina se toco: pierde ese enroque
    and  castleRights, (NOT bitmask) AND 0FFh
endMac:                                  ; fin de la revision de esta esquina
ENDM

; Move_Apply: ver descripcion arriba de la macro. Lo llaman: main y sync_manager.
Move_Apply PROC USES ebx, fromRow:DWORD, fromCol:DWORD, toRow:DWORD, toCol:DWORD, promo:DWORD
    LOCAL piece:DWORD, ptype:DWORD, mColor:DWORD
    ; piece / ptype / mColor : pieza que se mueve, su tipo y su color
    LOCAL target:DWORD                  ; [CAMBIO Historial y archivos] pieza en el destino

    ; capturar datos de la pieza ANTES de mutar el tablero
    INVOKE Board_GetCell, fromRow, fromCol
    mov  piece, eax
    INVOKE Piece_Color, piece
    mov  mColor, eax
    mov  eax, piece
    and  eax, 0DFh
    mov  ptype, eax
    ; [CAMBIO Historial y archivos] ¿habia pieza en el destino? (= captura)
    INVOKE Board_GetCell, toRow, toCol
    mov  target, eax

    ; mutar el tablero (normal / al paso / enroque / promocion)
    INVOKE Move_ApplyCore, fromRow, fromCol, toRow, toCol, promo

    ; >>> INICIO CAMBIO [Historial y archivos] -------------------------
    ; Problema: game_state.json lleva la posicion en FEN, que termina con
    ; dos contadores ("... - 0 1") que el juego no llevaba.
    ; Solucion: se actualizan aqui, que es donde se ejecuta cada jugada:
    ;   halfmoveClock : vuelve a 0 si movio un peon o hubo captura; si no, +1
    ;                   (la captura al paso la mueve un peon, asi que tambien 0)
    ;   fullmoveNumber: +1 despues de cada jugada de las negras
    mov  eax, ptype
    cmp  eax, 'P'
    je   ap_resetHalf                   ; movio un peon
    mov  eax, target
    cmp  eax, EMPTY_SQ
    jne  ap_resetHalf                   ; hubo captura
    inc  halfmoveClock
    jmp  ap_fullmove
ap_resetHalf:                           ; peon o captura: reiniciar el contador
    mov  halfmoveClock, 0
ap_fullmove:                            ; ¿jugaron las negras?
    mov  eax, mColor
    cmp  eax, COLOR_BLACK
    jne  ap_countersDone
    inc  fullmoveNumber
ap_countersDone:                        ; contadores del FEN al dia
    ; <<< FIN CAMBIO [Historial y archivos] ----------------------------

    ; ---- actualizar la casilla de captura al paso ----
    ; Por defecto no hay; si este movimiento fue avance doble de peon, la
    ; casilla al paso es la intermedia (fila entre origen y destino).
    mov  epCol, EP_NONE
    mov  eax, ptype
    cmp  eax, 'P'
    jne  ap_epDone
    mov  eax, toRow
    sub  eax, fromRow
    mAbs eax
    cmp  eax, 2
    jne  ap_epDone
    mov  eax, fromRow
    add  eax, toRow
    shr  eax, 1                         ; fila intermedia = (from+to)/2
    mov  epRow, al
    mov  eax, fromCol
    mov  epCol, al
ap_epDone:                              ; casilla al paso ya actualizada

    ; ---- actualizar derechos de enroque ----
    ; Si se movio el rey, se pierden ambos enroques de su color.
    mov  eax, ptype
    cmp  eax, 'K'
    jne  ap_rooks
    mov  eax, mColor
    cmp  eax, COLOR_WHITE
    jne  ap_kingBlack
    and  castleRights, (NOT (CR_WK OR CR_WQ)) AND 0FFh
    jmp  ap_rooks
ap_kingBlack:                           ; se movio el rey negro
    and  castleRights, (NOT (CR_BK OR CR_BQ)) AND 0FFh
ap_rooks:                               ; revisar las 4 esquinas de las torres
    ; Si una torre sale de su esquina, o es capturada en su esquina, se
    ; pierde el enroque de ese flanco. (fila 7 = blancas, fila 0 = negras)
    mClearRightIf 7, 0, CR_WQ
    mClearRightIf 7, 7, CR_WK
    mClearRightIf 0, 0, CR_BQ
    mClearRightIf 0, 7, CR_BK

    ; ---- cambiar el turno ----
    movzx eax, sideToMove
    cmp  eax, COLOR_WHITE
    jne  ap_setWhite
    mov  sideToMove, COLOR_BLACK
    jmp  ap_done
ap_setWhite:                            ; jugaron negras: ahora juegan blancas
    mov  sideToMove, COLOR_WHITE
ap_done:                                ; turno cambiado
    ret
Move_Apply ENDP

END
