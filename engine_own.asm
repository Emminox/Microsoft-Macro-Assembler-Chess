; =====================================================================
;  engine_own.asm  -  Motor propio de recomendacion (Opcion C)
;  [CAMBIO Motor propio] modulo nuevo.
;
;  Implementa el "Plan del Motor Propio" entregado en el Hito 2:
;   - Criterio: valor material de la pieza capturada
;       peon = 1, caballo/alfil = 3, torre = 5, dama = 9.
;   - Candidatas: se recorre el tablero buscando las piezas propias y,
;     para cada una, sus jugadas legales, reutilizando Move_IsLegal
;     (move_validator.asm). Una jugada es captura si su destino tiene
;     una pieza enemiga.
;   - Eleccion: la captura de mayor valor; si dos empatan, la PRIMERA
;     encontrada en el recorrido; si no hay capturas (fallback), la
;     primera jugada legal encontrada.
;  La tabla de valores, el recorrido, la comparacion y el fallback viven
;  aqui; board.asm y move_validator.asm solo se consultan.
;
;  Quien usa este modulo: main.asm (comando 's').
;  Llama a: board.asm (Board_GetCell, Piece_Color) y move_validator.asm
;  (Move_IsLegal, Move_Format).
; =====================================================================

INCLUDE Irvine32.inc
INCLUDE archess.inc

PUBLIC Engine_Suggest

; ---- Ayudante privado ----
Engine_PieceValue PROTO, piece:DWORD

.code

; ---------------------------------------------------------------------
;  Engine_Suggest(pBuf)  ->  EAX = valor de la pieza capturada
;                             (0 = no hay capturas: jugada de respaldo)
;                             (-1 = el jugador no tiene jugadas legales)
;  Busca la mejor jugada para el jugador en turno (sideToMove) y escribe
;  su texto en pBuf ("e2e4", o "e7e8q" si promueve), usando Move_Format.
;  NO mueve ninguna pieza: Move_IsLegal prueba cada jugada sobre el
;  respaldo del tablero y lo restaura.
;  Recorrido: origen 0..63 (a8, b8, ... h1) y, para cada pieza propia,
;  destino 0..63, igual que Move_HasAnyLegalMove.
;  Lo llama: main (comando 's', antes de mostrar las sugerencias).
; ---------------------------------------------------------------------
Engine_Suggest PROC USES ebx esi edi, pBuf:PTR BYTE
    LOCAL fr:DWORD, fc:DWORD, tr:DWORD, tc:DWORD ; jugada que se esta probando
    LOCAL bestFr:DWORD, bestFc:DWORD             ; mejor jugada encontrada
    LOCAL bestTr:DWORD, bestTc:DWORD
    ; ESI = casilla de origen (0..63), EDI = casilla de destino (0..63),
    ; EBX = valor de la mejor jugada (-1 = todavia ninguna).
    ; Los tres sobreviven a los INVOKE (la convencion los preserva).

    mov  ebx, -1                        ; todavia no hay ninguna jugada
    mov  esi, 0
es_from:                                ; prueba la casilla de origen ESI
    mov  eax, esi
    shr  eax, 3                         ; fila = indice / 8
    mov  fr, eax
    mov  eax, esi
    and  eax, 7                         ; columna = indice MOD 8
    mov  fc, eax
    INVOKE Board_GetCell, fr, fc
    cmp  eax, EMPTY_SQ
    je   es_nextFrom                    ; casilla vacia
    INVOKE Piece_Color, eax
    movzx edx, sideToMove
    cmp  eax, edx
    jne  es_nextFrom                    ; pieza del rival

    mov  edi, 0
es_to:                                  ; prueba el destino EDI para esa pieza
    cmp  edi, esi
    je   es_nextTo                      ; origen == destino
    mov  eax, edi
    shr  eax, 3
    mov  tr, eax
    mov  eax, edi
    and  eax, 7
    mov  tc, eax
    INVOKE Move_IsLegal, fr, fc, tr, tc, 0 ; promocion sin letra = dama
    cmp  eax, 1
    jne  es_nextTo                      ; jugada ilegal: no es candidata

    ; ---- valor de la jugada: la pieza enemiga del destino (0 si vacia) ----
    ; Si es legal, el destino no tiene pieza propia: o esta vacio o es
    ; una pieza enemiga.
    INVOKE Board_GetCell, tr, tc
    INVOKE Engine_PieceValue, eax       ; EAX = valor (0 = no es captura)
    cmp  eax, ebx
    jle  es_nextTo                      ; no supera a la mejor (empate: se queda la primera)
    mov  ebx, eax                       ; nueva mejor jugada
    mov  eax, fr
    mov  bestFr, eax
    mov  eax, fc
    mov  bestFc, eax
    mov  eax, tr
    mov  bestTr, eax
    mov  eax, tc
    mov  bestTc, eax
es_nextTo:                              ; siguiente destino
    inc  edi
    cmp  edi, BOARD_CELLS
    jl   es_to
es_nextFrom:                            ; siguiente origen
    inc  esi
    cmp  esi, BOARD_CELLS
    jl   es_from

    ; ---- resultado ----
    cmp  ebx, -1
    je   es_none                        ; ninguna jugada legal
    INVOKE Move_Format, bestFr, bestFc, bestTr, bestTc, 0, pBuf
    mov  eax, ebx                       ; EAX = valor de la captura (0 = fallback)
    ret
es_none:                                ; sin jugadas (mate o ahogado)
    mov  edx, pBuf
    mov  BYTE PTR [edx], 0
    mov  eax, -1
    ret
Engine_Suggest ENDP

; ---------------------------------------------------------------------
;  Engine_PieceValue(piece)  (privado)  ->  EAX = valor material
;  Tabla del plan del Hito 2: P=1, N=3, B=3, R=5, Q=9. La casilla vacia
;  y el rey valen 0 (un rey nunca se captura en una jugada legal).
;  AND 0DFh pasa la letra a mayuscula (apaga el bit 5), asi la misma
;  tabla sirve para piezas blancas y negras.
;  Lo llama: Engine_Suggest.
; ---------------------------------------------------------------------
Engine_PieceValue PROC, piece:DWORD
    mov  eax, piece
    and  eax, 0DFh                      ; 'p' -> 'P', 'n' -> 'N', ...
    cmp  eax, 'P'
    je   pv_pawn
    cmp  eax, 'N'
    je   pv_minor
    cmp  eax, 'B'
    je   pv_minor
    cmp  eax, 'R'
    je   pv_rook
    cmp  eax, 'Q'
    je   pv_queen
    mov  eax, 0                         ; vacia (0) o rey: no suma valor
    ret
pv_pawn:                                ; peon
    mov  eax, 1
    ret
pv_minor:                               ; caballo o alfil
    mov  eax, 3
    ret
pv_rook:                                ; torre
    mov  eax, 5
    ret
pv_queen:                               ; dama
    mov  eax, 9
    ret
Engine_PieceValue ENDP

END
