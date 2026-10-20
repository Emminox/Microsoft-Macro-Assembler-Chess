; =====================================================================
;  ui_console.asm  -  Visualizacion ASCII del tablero e interaccion
;  Modulo responsable de: dibujar el tablero, leer la jugada tecleada
;  por el usuario, mostrar mensajes en consola y [CAMBIO] manejar los
;  temas de personalizacion visual.
;  [CAMBIO Movimiento con mouse] la jugada tambien se puede ingresar
;  con clics sobre el tablero (UI_ReadMove).
;  Quien usa este modulo: main.asm (en cada turno del ciclo principal).
;  [CAMBIO Historial y archivos] tambien dibuja el historial visual; para
;  eso lee el historial de file_manager (File_GetMoveCount, File_GetMove).
; =====================================================================

INCLUDE Irvine32.inc                    ; WriteChar, WriteString, ReadString, Crlf, Clrscr,
                                        ; WriteDec, GetTextColor, SetTextColor y los
                                        ; nombres de colores (black, yellow, ...)
INCLUDE archess.inc                     ; constantes y prototipos del proyecto

PUBLIC UI_DrawBoard, UI_ReadMove, UI_ShowMessage
; [CAMBIO Personalizacion visual] nuevos procedimientos publicos:
PUBLIC UI_ShowStatus, UI_SetLastMove, UI_ChooseTheme, UI_ApplyTheme
; [CAMBIO Juego en linea] menu de modo y comparacion de sugerencias:
PUBLIC UI_ChooseMode, UI_ShowSuggestions
; [CAMBIO Menu principal] resaltado de la ultima jugada y teclas sin espera:
PUBLIC UI_ClearLastMove, UI_MarkLastMove, UI_CheckKey
PUBLIC UI_ShowGameItem, UI_ReadNumber   ; [CAMBIO Lista de partidas]
PUBLIC UI_ClockReset, UI_ClockDisable   ; [CAMBIO Blitz / reloj]
PUBLIC UI_ClockStartTurn, UI_ClockCommitColor, UI_ClockRefresh ; [CAMBIO Blitz en linea]

; [CAMBIO Historial y archivos] ayudante privado (se usa antes de definirse):
UI_DrawHistoryLine PROTO, row:DWORD
; [CAMBIO Movimiento con mouse] ayudantes privados de UI_ReadMove:
UI_WriteSquare  PROTO, row:DWORD, col:DWORD, pOut:PTR BYTE
UI_EraseTyped   PROTO, count:DWORD
UI_RedrawBoard  PROTO
; [CAMBIO Piezas de ajedrez] ayudante privado de UI_DrawBoard y la
; funcion de Windows que escribe texto Unicode (Irvine solo declara la
; version ANSI, WriteConsoleA):
UI_WriteGlyph   PROTO, piece:DWORD
WriteConsoleW   PROTO, hConsoleOutput:DWORD, lpBuffer:PTR WORD, \
                nNumberOfCharsToWrite:DWORD, lpNumberOfCharsWritten:PTR DWORD, \
                lpReserved:DWORD
; [CAMBIO Blitz / reloj] ayudantes privados del reloj (usados por UI_ReadMove):
UI_ClockRefresh PROTO                                   ; refresca el reloj; -> EAX = 1 si se agoto
UI_ClockCommit  PROTO                                   ; descuenta el tiempo consumido en el turno
UI_WriteClock   PROTO, ms:DWORD                         ; escribe "M:SS"
Clock_Elapsed   PROTO                                   ; -> EAX = ms transcurridos desde el inicio del turno

; >>> INICIO CAMBIO [Personalizacion visual] ---------------------------
; Problema: el tablero tenia un solo aspecto fijo (el cambio [Coordenadas
; a color] usaba las constantes COORD_ROW_COLOR / COORD_COL_COLOR), el
; usuario no podia elegir nada, y las piezas de ambos bandos y todas las
; casillas se veian del mismo color.
; Solucion: los colores ahora forman un TEMA guardado en variables. Hay
; 3 temas en una tabla; el jugador elige uno con UI_ChooseTheme y
; UI_ApplyTheme lo copia a 'activeTheme', que es lo que leen UI_DrawBoard
; y UI_ShowStatus. Las constantes COORD_* se reemplazaron por tmRowFg y
; tmColFg.
; Cada valor es un color de 4 bits (0-15, nombres de Irvine32.inc).
; Un atributo de consola es un byte:  (fondo SHL 4) OR letra.

NO_SQUARE EQU 0FFh                      ; "ninguna casilla" (aun no hay ultima jugada)

.data
; ---- Tema ACTIVO (lo leen UI_DrawBoard y UI_ShowStatus) ----
;   Estos THEME_SIZE bytes van en el MISMO orden que cada tema de la tabla,
;   porque UI_ApplyTheme los copia de una sola vez con REP MOVSB.
;   Valores iniciales = tema 1 (Clasico), por si nunca se elige tema.
activeTheme LABEL BYTE
tmRowFg     BYTE yellow                 ; letra de los numeros de fila
tmColFg     BYTE lightCyan              ; letra de las letras de columna
tmWhiteFg   BYTE white                  ; letra de las piezas blancas
tmBlackFg   BYTE black                  ; letra de las piezas negras
tmEmptyFg   BYTE lightGray              ; letra de la casilla vacia
tmEmptyChar BYTE ' '                    ; caracter que se dibuja en la casilla vacia
tmLightBg   BYTE cyan                   ; fondo de las casillas claras
tmDarkBg    BYTE gray                   ; fondo de las casillas oscuras
tmLastBg    BYTE green                  ; fondo de la ultima jugada (origen y destino)
tmSelBg     BYTE brown                  ; [CAMBIO Movimiento con mouse] fondo de la pieza elegida con clic
tmCheckFg   BYTE white                  ; letra del rey en jaque
tmCheckBg   BYTE red                    ; fondo del rey en jaque
tmInfoFg    BYTE lightCyan              ; mensajes MSG_INFO (titulo)
tmErrFg     BYTE lightRed               ; mensajes MSG_ERROR
tmWarnFg    BYTE yellow                 ; mensajes MSG_WARN (jaque)
tmEndFg     BYTE lightGreen             ; mensajes MSG_END (fin de partida)
tmGlyphs    BYTE 0                      ; [CAMBIO Piezas de ajedrez] 0 = letras FEN, 1 = figuras Unicode
THEME_SIZE = $ - activeTheme            ; bytes por tema (17)

; ---- Tabla de temas: bloques de THEME_SIZE bytes, uno por tema ----
;   Cada tema cuida que las piezas de ambos bandos se lean sobre los
;   dos colores de casilla y sobre el resaltado de la ultima jugada.
;   [CAMBIO Movimiento con mouse] cada tema agrega el fondo de la pieza
;   seleccionada con el mouse (4o valor de la linea de resaltados).
;   [CAMBIO Piezas de ajedrez] y un ultimo byte: 0 = piezas como letras
;   FEN (ASCII, como pide el enunciado), 1 = figuras de ajedrez Unicode.
themeTable  LABEL BYTE
; Tema 1: Clasico (casillas celeste/gris, piezas blancas y negras)
    BYTE yellow, lightCyan                      ; coordenadas: filas, columnas
    BYTE white, black, lightGray, ' '           ; piezas blancas, negras; vacia (letra, caracter)
    BYTE cyan, gray                             ; casillas claras, oscuras
    BYTE green, brown, white, red               ; ultima jugada (fondo); seleccion (fondo); jaque (letra, fondo)
    BYTE lightCyan, lightRed, yellow, lightGreen ; mensajes: info, error, aviso, fin
    BYTE 0                                      ; piezas: letras
; Tema 2: Alto contraste (casillas azul/negro, piezas blancas y amarillas)
    BYTE lightGreen, lightCyan
    BYTE white, yellow, gray, ' '
    BYTE blue, black
    BYTE magenta, green, white, red
    BYTE white, lightRed, yellow, lightGreen
    BYTE 0
; Tema 3: Monocromo (sin colores: escala de grises, casillas vacias con '.')
    BYTE white, lightGray
    BYTE white, lightGray, gray, '.'
    BYTE black, black
    BYTE gray, gray, black, lightGray
    BYTE white, white, white, white
    BYTE 0
; [CAMBIO Piezas de ajedrez] Tema 4: colores del Clasico, piezas como figuras
    BYTE yellow, lightCyan
    BYTE white, black, lightGray, ' '
    BYTE cyan, gray
    BYTE green, brown, white, red
    BYTE lightCyan, lightRed, yellow, lightGreen
    BYTE 1                                      ; piezas: figuras Unicode
; >>> INICIO CAMBIO [Proteccion de la tabla de temas] ------------------
; Problema: si alguien agrega un color a activeTheme y olvida agregarlo
; en cada tema de la tabla (o al reves), los temas quedan desalineados y
; THEME_COUNT sale mal, sin ningun error al compilar.
; Solucion: .ERRNZ detiene el ensamblado si el tamano de la tabla no es
; un multiplo exacto de THEME_SIZE (bytes por tema).
.ERRNZ (($ - themeTable) MOD THEME_SIZE), <La tabla de temas no coincide con activeTheme>
; <<< FIN CAMBIO [Proteccion de la tabla de temas] ---------------------
THEME_COUNT = ($ - themeTable) / THEME_SIZE     ; cantidad de temas (4)

; >>> INICIO CAMBIO [Piezas de ajedrez] --------------------------------
; Figuras de ajedrez de Unicode (UTF-16, una por letra de pieza). Se usa
; la version RELLENA para los dos bandos: el bando se distingue por el
; color que ya pone el tema (las figuras huecas se ven mal sobre fondos
; de color). El tablero sigue guardando letras FEN; esto solo cambia el
; dibujo.
; Excepcion: el peon relleno (265Fh) tambien es un EMOJI y Windows
; Terminal lo dibuja morado para ambos bandos, ignorando el color del
; tema (probado; el selector de texto U+FE0E no lo evita). Por eso el
; peon usa la figura hueca (2659h), que si toma el color del bando.
glyphLetters BYTE "KQRBNP"              ; letra de la pieza en mayuscula...
glyphCodes   WORD 265Ah, 265Bh, 265Ch, 265Dh, 265Eh, 2659h ; ...y su figura (mismo orden)
.ERRNZ (LENGTHOF glyphLetters - LENGTHOF glyphCodes), <glyphLetters y glyphCodes no coinciden>
; <<< FIN CAMBIO [Piezas de ajedrez] -----------------------------------

currentTheme BYTE 1                     ; numero del tema activo (1..THEME_COUNT)

; ---- Ultima jugada a resaltar: indices 0..63 o NO_SQUARE ----
lastFrom    BYTE NO_SQUARE              ; casilla de origen (la fija UI_SetLastMove)
lastTo      BYTE NO_SQUARE              ; casilla de destino

; >>> INICIO CAMBIO [Movimiento con mouse] -----------------------------
; ---- Lectura de la jugada con teclado y mouse (UI_ReadMove) ----
; Un INPUT_RECORD (Irvine: SmallWin.inc) guarda en su campo 'Event' un
; KEY_EVENT_RECORD o un MOUSE_EVENT_RECORD, que empieza en el byte 4.
; Estos desplazamientos (desde el inicio del INPUT_RECORD) son los
; campos que se leen:
IR_KEY_DOWN     EQU 4                   ; DWORD: 1 = tecla presionada, 0 = soltada
IR_KEY_CHAR     EQU 14                  ; BYTE : caracter ASCII de la tecla
IR_MOUSE_X      EQU 4                   ; WORD : columna del clic (en caracteres)
IR_MOUSE_Y      EQU 6                   ; WORD : fila del clic (en caracteres)
IR_MOUSE_BTN    EQU 8                   ; DWORD: botones presionados (bit 0 = izquierdo)
IR_MOUSE_FLAGS  EQU 16                  ; DWORD: 0 = presionar/soltar (1 mover, 2 doble clic...)
LEFT_BUTTON     EQU 1                   ; bit del boton izquierdo
; Si los desplazamientos no coinciden con las estructuras de Irvine, el
; ensamblado se detiene (en vez de leer campos equivocados sin avisar).
.ERRNZ (INPUT_RECORD.Event + KEY_EVENT_RECORD.bKeyDown - IR_KEY_DOWN), <IR_KEY_DOWN no coincide>
.ERRNZ (INPUT_RECORD.Event + KEY_EVENT_RECORD.uChar - IR_KEY_CHAR), <IR_KEY_CHAR no coincide>
.ERRNZ (INPUT_RECORD.Event + MOUSE_EVENT_RECORD.dwMousePosition - IR_MOUSE_X), <IR_MOUSE_X no coincide>
.ERRNZ (INPUT_RECORD.Event + MOUSE_EVENT_RECORD.dwButtonState - IR_MOUSE_BTN), <IR_MOUSE_BTN no coincide>
.ERRNZ (INPUT_RECORD.Event + MOUSE_EVENT_RECORD.dwEventFlags - IR_MOUSE_FLAGS), <IR_MOUSE_FLAGS no coincide>
; Modo de la consola mientras se lee la jugada:
;   ENABLE_EXTENDED_FLAGS (80h) sin ENABLE_QUICK_EDIT_MODE: el clic ya no
;   selecciona texto de la ventana, sino que llega al programa;
;   ENABLE_MOUSE_INPUT (10h): la consola entrega los clics;
;   ENABLE_PROCESSED_INPUT (1): Ctrl+C sigue cerrando el programa.
ENABLE_EXTENDED_FLAGS EQU 80h
RM_CONSOLE_MODE EQU ENABLE_EXTENDED_FLAGS OR ENABLE_MOUSE_INPUT OR ENABLE_PROCESSED_INPUT
RM_MAX_CHARS    EQU 7                   ; maximo de caracteres de la jugada (igual que antes)
BOARD_LEFT_X    EQU 2                   ; columna de pantalla donde empieza la casilla 'a'
                                        ; (antes van el numero de fila y un espacio)
boardTopY   DWORD 0                     ; fila de pantalla de la fila 0 del tablero (la fija UI_DrawBoard)
lastShowCheck DWORD 0                   ; ultimo showCheck recibido (para redibujar igual)
selSquare   BYTE NO_SQUARE              ; casilla elegida con el primer clic (o NO_SQUARE)
; <<< FIN CAMBIO [Movimiento con mouse] --------------------------------

; ---- Textos del menu de temas (los muestra UI_ChooseTheme) ----
thTitle     BYTE "=== Personalizacion: elija un tema ===",0
thOptions   BYTE "  1) Clasico        - casillas celeste/gris, piezas blancas y negras",0Dh,0Ah
            BYTE "  2) Alto contraste - casillas azul/negro, piezas blancas y amarillas",0Dh,0Ah
            BYTE "  3) Monocromo      - sin colores, casillas vacias con '.'",0Dh,0Ah
            ; [CAMBIO Piezas de ajedrez]
            BYTE "  4) Piezas de ajedrez - colores del Clasico con figuras en vez de letras",0Dh,0Ah
            BYTE "                         (se ven bien en Windows Terminal)",0Dh,0Ah,0Dh,0Ah,0
thCurrent   BYTE "Tema actual: ",0
thPrompt    BYTE "Numero del tema (Enter = mantener el actual): ",0
; [CAMBIO Aviso de opcion invalida] aviso cuando el numero no es valido.
thInvalid   BYTE "Opcion invalida. Escriba un numero de la lista o Enter.",0
; <<< FIN CAMBIO [Personalizacion visual] ------------------------------

; >>> INICIO CAMBIO [Historial y archivos] -----------------------------
; ---- Panel de historial a la derecha del tablero (UI_DrawHistoryLine) ----
; >>> INICIO CAMBIO [Historial por columnas] ---------------------------
; Problema: cada linea empezaba con el numero de jugada ("1.", "2.") y no
; se indicaba cual columna era de blancas y cual de negras.
; Solucion: la fila 1 del panel es un encabezado "Blancas  Negras" y las
; jugadas van debajo, sin numero, alineadas a esas columnas. Por eso las
; jugadas visibles bajan de 7 a 6 (filas 2..7 del tablero).
HIST_LINES  EQU 6                       ; jugadas completas visibles (filas 2..7 del tablero)
HIST_FIRST_ROW EQU 2                    ; fila del tablero donde va la primera jugada
HIST_COL_W  EQU 9                       ; ancho de la columna de blancas (= largo de "Blancas  ")
histHeader  BYTE "   Blancas  Negras",0 ; encabezado de columnas (junto a la fila 1)
; <<< FIN CAMBIO [Historial por columnas] ------------------------------
histIndent  BYTE "   ",0                ; separacion entre el tablero y el panel
histTitle   BYTE "   Historial",0       ; titulo (junto a la fila 0 del tablero)
histEmpty   BYTE "   (sin jugadas)",0   ; cuando todavia no se ha jugado nada
; <<< FIN CAMBIO [Historial y archivos] --------------------------------

; >>> INICIO CAMBIO [Juego en linea] -----------------------------------
; ---- Menu principal (UI_ChooseMode) ----
; [CAMBIO Menu principal] ahora es el menu al que se vuelve siempre.
mdTitle     BYTE "=== arChess 4.0 - Menu principal ===",0
mdOptions   BYTE "  1) Local       - dos jugadores en esta consola",0Dh,0Ah
            BYTE "  2) En linea    - contra otro cliente (requiere archess_service.py)",0Dh,0Ah
            BYTE "  3) Espectador  - ver en vivo una partida en linea (solo lectura)",0Dh,0Ah
            BYTE "  4) Replay      - reproducir la ultima partida guardada (moves.log)",0Dh,0Ah
            BYTE "  5) Salir",0Dh,0Ah,0Dh,0Ah,0
mdPrompt    BYTE "Numero de la opcion: ",0
; ---- Comparacion de sugerencias (UI_ShowSuggestions) ----
sgTitle     BYTE "Sugerencias para el jugador en turno:",0
sgOwn       BYTE "  Motor propio : ",0
sgCapture   BYTE "   (captura una pieza de valor ",0
sgFallback  BYTE "   (no hay capturas: primera jugada legal)",0
sgNoMoves   BYTE "sin jugadas legales",0
sgExt       BYTE "  Motor externo: ",0
sgEval      BYTE "   (evaluacion ",0
sgDepth     BYTE " cp, profundidad ",0
sgNoExt     BYTE "sin respuesta (timeout o error del servicio)",0
; [CAMBIO Lista de partidas] lista de partidas en curso (UI_ShowGameItem / UI_ReadNumber)
giSep       BYTE ") ",0
giOpen      BYTE "  (",0
giClose     BYTE " jugadas)",0
rnPrompt    BYTE "Numero de la partida (0 = volver al menu): ",0
; <<< FIN CAMBIO [Juego en linea] --------------------------------------

; >>> INICIO CAMBIO [Blitz / reloj] ------------------------------------
; Estado del reloj de la partida. blitzOn = 1 activa el descuento de
; tiempo; clockMs guarda el tiempo restante de cada bando (ms) y
; turnStartMs la hora en que empezo el turno actual. El reloj se dibuja
; arriba a la derecha para no chocar con el tablero ni el historial.
CLOCK_SLICE_MS EQU 200                   ; cada cuanto se refresca el reloj mientras se espera
CLOCK_COL      EQU 55                    ; columna de pantalla del reloj (fila 0)
MS_PER_DAY_CLK EQU 86400000              ; GetMseconds vuelve a 0 a medianoche
blitzOn      DWORD 0                     ; 1 = partida con reloj (blitz)
clockMs      DWORD 2 DUP(0)              ; tiempo restante: [0]=blancas, [1]=negras
turnStartMs  DWORD 0                     ; hora (ms) en que empezo el turno actual
clkLabel     BYTE "Reloj  B ",0          ; etiqueta del reloj de blancas
clkLabelN    BYTE "   N ",0              ; etiqueta del reloj de negras
; <<< FIN CAMBIO [Blitz / reloj] ---------------------------------------

.code

; ---------------------------------------------------------------------
;  UI_DrawBoard(showCheck)
;  Dibuja el tablero con el formato del enunciado:
;
;      8 r n b q k b n r
;      7 p p p p p p p p
;      ...
;      1 R N B Q K B N R
;        a b c d e f g h
;
;  Recorre fila 0..7 (rank 8..1) y columna 0..7 (file a..h).
;  [CAMBIO Coordenadas a color] numeros de fila y letras de columna en
;  colores propios.
;  [CAMBIO Personalizacion visual] usa el tema activo: casillas claras y
;  oscuras, piezas coloreadas por bando, ultima jugada resaltada y, si
;  showCheck = 1, el rey del jugador en turno pintado "en jaque".
;  Cada casilla ocupa 2 caracteres (pieza + espacio) del mismo color.
;  [CAMBIO Historial y archivos] a la derecha de cada fila dibuja una
;  linea del historial (UI_DrawHistoryLine).
;  [CAMBIO Movimiento con mouse] anota en que fila de la pantalla quedo
;  el tablero (boardTopY), para traducir un clic a casilla, y pinta con
;  tmSelBg la pieza elegida con el mouse (selSquare).
;  Lo llama: main (gameLoop), despues de Game_Status, y UI_RedrawBoard
;  (repintar la seleccion del mouse) [CAMBIO Movimiento con mouse] y
;  Spectator_Run [CAMBIO Menu principal].
;  Nota: preserva tambien EAX/ECX/EDX aunque la convencion no lo exige.
; ---------------------------------------------------------------------
UI_DrawBoard PROC USES eax ebx ecx edx, showCheck:DWORD
    LOCAL row:DWORD, col:DWORD          ; fila y columna que se estan dibujando
    ; >>> INICIO CAMBIO [Coordenadas a color] --------------------------
    LOCAL oldColor:DWORD                ; atributo original de la consola (para restaurar)
    LOCAL rowColor:DWORD                ; atributo para los numeros de fila
    LOCAL colColor:DWORD                ; atributo para las letras de columna
    ; <<< FIN CAMBIO [Coordenadas a color] -----------------------------
    ; >>> INICIO CAMBIO [Personalizacion visual] -----------------------
    LOCAL idx:DWORD                     ; indice 0..63 de la casilla actual
    LOCAL piece:DWORD                   ; pieza en la casilla actual
    LOCAL kingIdx:DWORD                 ; casilla del rey a pintar en jaque (-1 = ninguna)
    LOCAL fgColor:DWORD                 ; color de letra de la casilla actual
    LOCAL bgColor:DWORD                 ; color de fondo de la casilla actual
    LOCAL cellChar:DWORD                ; caracter a imprimir en la casilla actual
    ; <<< FIN CAMBIO [Personalizacion visual] --------------------------
    LOCAL csbi:CONSOLE_SCREEN_BUFFER_INFO ; [CAMBIO Movimiento con mouse] posicion del cursor

    ; [CAMBIO Movimiento con mouse] recordar showCheck para que
    ; UI_RedrawBoard pueda volver a dibujar exactamente lo mismo.
    mov  eax, showCheck
    mov  lastShowCheck, eax

    ; >>> INICIO CAMBIO [Coordenadas a color] --------------------------
    ; Problema: los numeros de fila y las letras de columna se veian del
    ; mismo color que las piezas y costaba distinguir filas de columnas.
    ; Solucion: se lee el color actual de la consola y se preparan dos
    ; atributos (filas y columnas) que conservan el FONDO original y solo
    ; cambian el color de la LETRA. Un atributo de consola es un byte:
    ;   bits 4-7 = color de fondo,  bits 0-3 = color de letra.
    ; [CAMBIO Personalizacion visual] los colores de letra ya no son
    ; constantes: salen del tema activo (tmRowFg / tmColFg).
    call GetTextColor                   ; AL = atributo actual completo (fondo + letra)
    movzx eax, al
    mov  oldColor, eax                  ; se guarda para restaurarlo despues
    and  eax, 0F0h                      ; conservar solo el fondo (bits 4-7)
    mov  ebx, eax                       ; EBX = fondo original
    movzx edx, tmRowFg                  ; color de letra de las filas (tema activo)
    or   eax, edx                       ; fondo original + letra de las filas
    mov  rowColor, eax
    mov  eax, ebx
    movzx edx, tmColFg                  ; color de letra de las columnas (tema activo)
    or   eax, edx                       ; fondo original + letra de las columnas
    mov  colColor, eax
    ; <<< FIN CAMBIO [Coordenadas a color] -----------------------------

    ; >>> INICIO CAMBIO [Personalizacion visual] -----------------------
    ; Casilla del rey a pintar "en jaque": solo si main lo pidio.
    mov  kingIdx, -1                    ; por defecto, ninguna
    cmp  showCheck, 0
    je   ui_checkReady
    movzx eax, sideToMove               ; el rey en jaque es el del jugador en turno
    INVOKE Board_FindKing, eax          ; EAX = indice del rey (o -1 si no esta)
    mov  kingIdx, eax
ui_checkReady:                          ; kingIdx ya definido
    ; <<< FIN CAMBIO [Personalizacion visual] --------------------------

    call Crlf
    ; >>> INICIO CAMBIO [Movimiento con mouse] -------------------------
    ; Problema: para saber que casilla toco el mouse hay que conocer en
    ; que fila de la pantalla empieza el tablero.
    ; Solucion: el cursor esta justo donde se dibujara la fila 0; se lee su
    ; posicion Y con GetConsoleScreenBufferInfo y se guarda en boardTopY.
    INVOKE GetStdHandle, STD_OUTPUT_HANDLE  ; EAX = handle de la pantalla
    mov  edx, eax                       ; a EDX: INVOKE usa EAX para calcular ADDR csbi
    INVOKE GetConsoleScreenBufferInfo, edx, ADDR csbi
    movzx eax, csbi.dwCursorPosition.Y  ; fila actual del cursor
    mov  boardTopY, eax
    ; <<< FIN CAMBIO [Movimiento con mouse] ----------------------------
    mov  row, 0
ui_rowLoop:                             ; inicio de cada fila (rank 8 -> 1)
    ; --- numero de rank a la izquierda (8 - fila) ---
    ; >>> INICIO CAMBIO [Coordenadas a color] --------------------------
    mov  eax, rowColor
    call SetTextColor                   ; el numero de fila sale en su color
    ; <<< FIN CAMBIO [Coordenadas a color] -----------------------------
    mov  eax, BOARD_DIM
    sub  eax, row                       ; eax = 8 - fila  (8..1)
    add  eax, '0'                       ; a caracter '8'..'1'
    call WriteChar                      ; imprime AL
    ; >>> INICIO CAMBIO [Coordenadas a color] --------------------------
    mov  eax, oldColor
    call SetTextColor                   ; vuelve al color original de la consola
    ; <<< FIN CAMBIO [Coordenadas a color] -----------------------------
    mov  al, ' '
    call WriteChar

    ; --- casillas de la fila ---
    mov  col, 0
ui_colLoop:                             ; dibuja una casilla de la fila
    ; >>> INICIO CAMBIO [Personalizacion visual] -----------------------
    ; Antes se imprimia la pieza (o '.') con el color normal de la consola.
    ; Ahora, por cada casilla: (1) caracter y color de letra segun la pieza,
    ; (2) color de fondo segun jaque / ultima jugada / clara u oscura,
    ; (3) se imprime la casilla con el atributo (fondo SHL 4) OR letra.
    mov  eax, row
    shl  eax, 3
    add  eax, col
    mov  idx, eax                       ; idx = fila*8 + columna

    ; ---- (1) caracter y color de letra ----
    INVOKE Board_GetCell, row, col      ; EAX = pieza (0 si vacia)
    mov  piece, eax
    cmp  eax, EMPTY_SQ
    jne  ui_hasPiece
    movzx eax, tmEmptyChar              ; casilla vacia: caracter y letra del tema
    mov  cellChar, eax
    movzx eax, tmEmptyFg
    mov  fgColor, eax
    jmp  ui_pickBg
ui_hasPiece:                            ; hay pieza: su letra FEN, coloreada por bando
    mov  cellChar, eax
    INVOKE Piece_Color, piece
    cmp  eax, COLOR_WHITE
    jne  ui_blackPiece
    movzx eax, tmWhiteFg
    mov  fgColor, eax
    jmp  ui_pickBg
ui_blackPiece:                          ; pieza negra
    movzx eax, tmBlackFg
    mov  fgColor, eax

    ; ---- (2) color de fondo: seleccion > jaque > ultima jugada > clara/oscura ----
ui_pickBg:                              ; letra ya elegida; falta el fondo
    mov  eax, idx
    ; >>> INICIO CAMBIO [Movimiento con mouse] -------------------------
    ; La pieza elegida con el primer clic se pinta con tmSelBg (gana
    ; incluso al jaque, para que el jugador vea que su clic se tomo).
    movzx ebx, selSquare
    cmp  eax, ebx
    jne  ui_notSelSq
    movzx eax, tmSelBg
    mov  bgColor, eax
    jmp  ui_paint
ui_notSelSq:                            ; no es la casilla seleccionada
    mov  eax, idx                       ; EAX se uso arriba: recuperar el indice
    ; <<< FIN CAMBIO [Movimiento con mouse] ----------------------------
    cmp  eax, kingIdx
    jne  ui_notCheckSq
    movzx eax, tmCheckFg                ; rey en jaque: letra y fondo propios
    mov  fgColor, eax
    movzx eax, tmCheckBg
    mov  bgColor, eax
    jmp  ui_paint
ui_notCheckSq:                          ; ¿es origen o destino de la ultima jugada?
    movzx ebx, lastFrom
    cmp  eax, ebx
    je   ui_lastSq
    movzx ebx, lastTo
    cmp  eax, ebx
    je   ui_lastSq
    mov  eax, row                       ; casilla normal: (fila + columna) AND 1
    add  eax, col
    and  eax, 1                         ;   0 = clara, 1 = oscura (a8 es clara)
    jnz  ui_darkSq
    movzx eax, tmLightBg
    mov  bgColor, eax
    jmp  ui_paint
ui_darkSq:                              ; casilla oscura
    movzx eax, tmDarkBg
    mov  bgColor, eax
    jmp  ui_paint
ui_lastSq:                              ; casilla de la ultima jugada
    movzx eax, tmLastBg
    mov  bgColor, eax

    ; ---- (3) imprimir la casilla con su atributo ----
ui_paint:                               ; fgColor y bgColor ya definidos
    mov  eax, bgColor
    shl  eax, 4                         ; fondo a los bits 4-7
    or   eax, fgColor                   ; letra en los bits 0-3
    call SetTextColor
    ; >>> INICIO CAMBIO [Piezas de ajedrez] ----------------------------
    ; Tema con figuras: la pieza se dibuja como figura Unicode (ocupa una
    ; columna, igual que la letra, asi el tablero y los clics no cambian).
    cmp  tmGlyphs, 0
    je   ui_letter                      ; tema con letras
    cmp  piece, EMPTY_SQ
    je   ui_letter                      ; casilla vacia: su caracter normal
    INVOKE UI_WriteGlyph, piece
    jmp  ui_secondChar
ui_letter:                              ; letra FEN o caracter de casilla vacia
    ; <<< FIN CAMBIO [Piezas de ajedrez] -------------------------------
    mov  eax, cellChar
    call WriteChar                      ; imprime AL (pieza o caracter de vacia)
ui_secondChar:                          ; [CAMBIO Piezas de ajedrez] 2o caracter de la casilla
    mov  al, ' '
    call WriteChar                      ; 2o caracter de la casilla, mismo color
    ; <<< FIN CAMBIO [Personalizacion visual] --------------------------
    inc  col
    cmp  col, BOARD_DIM
    jl   ui_colLoop                     ; faltan casillas en esta fila

    ; >>> INICIO CAMBIO [Personalizacion visual] -----------------------
    mov  eax, oldColor
    call SetTextColor                   ; restaurar el color antes del salto de linea
    ; <<< FIN CAMBIO [Personalizacion visual] --------------------------
    INVOKE UI_DrawHistoryLine, row      ; [CAMBIO Historial y archivos] panel a la derecha
    call Crlf
    inc  row
    cmp  row, BOARD_DIM
    jl   ui_rowLoop                     ; faltan filas por dibujar

    ; --- pie con las letras de columna:  "  a b c d e f g h" ---
    mov  al, ' '
    call WriteChar
    mov  al, ' '
    call WriteChar
    ; >>> INICIO CAMBIO [Coordenadas a color] --------------------------
    mov  eax, colColor
    call SetTextColor                   ; las letras de columna salen en su color
    ; <<< FIN CAMBIO [Coordenadas a color] -----------------------------
    mov  ecx, BOARD_DIM                 ; ECX = contador de LOOP (8 letras)
    mov  al, 'a'
ui_ftrLoop:                             ; imprime una letra de columna por vuelta
    call WriteChar                      ; letra de columna
    push eax                            ; guarda la letra actual
    mov  al, ' '
    call WriteChar
    pop  eax                            ; recupera la letra
    inc  al                             ; siguiente letra
    loop ui_ftrLoop                     ; ECX-- y repite mientras ECX != 0
    ; >>> INICIO CAMBIO [Coordenadas a color] --------------------------
    mov  eax, oldColor
    call SetTextColor                   ; restaurar el color original de la consola
    ; <<< FIN CAMBIO [Coordenadas a color] -----------------------------
    call Crlf
    ret
UI_DrawBoard ENDP

; >>> INICIO CAMBIO [Piezas de ajedrez] --------------------------------
; ---------------------------------------------------------------------
;  UI_WriteGlyph(piece)  (privado)
;  Escribe la figura de ajedrez de la pieza (letra FEN) con el color que
;  ya esta puesto en la consola. Busca la letra en mayuscula (AND 0DFh)
;  en glyphLetters y escribe el codigo UTF-16 de la misma posicion de
;  glyphCodes con WriteConsoleW (WriteChar de Irvine solo escribe bytes
;  ANSI y no puede mostrar estas figuras).
;  Lo llama: UI_DrawBoard (tema con figuras, casilla con pieza).
; ---------------------------------------------------------------------
UI_WriteGlyph PROC USES ecx esi, piece:DWORD
    LOCAL glyph:WORD                    ; figura a escribir (un caracter UTF-16)
    LOCAL written:DWORD                 ; caracteres escritos (lo pide WriteConsoleW)

    mov  eax, piece
    and  eax, 0DFh                      ; 'k' -> 'K' (misma figura para ambos bandos)
    mov  esi, 0                         ; ESI = posicion en glyphLetters
wg_find:                                ; ¿es la letra de esta posicion?
    cmp  al, glyphLetters[esi]
    je   wg_found
    inc  esi
    cmp  esi, LENGTHOF glyphLetters
    jb   wg_find
    mov  glyph, '?'                     ; letra desconocida (no deberia pasar)
    jmp  wg_write
wg_found:                               ; ESI = posicion de la pieza
    mov  cx, glyphCodes[esi*2]          ; cada codigo ocupa 2 bytes (WORD)
    mov  glyph, cx
wg_write:                               ; escribir la figura
    INVOKE GetStdHandle, STD_OUTPUT_HANDLE
    mov  edx, eax                       ; a EDX: INVOKE usa EAX para los ADDR
    INVOKE WriteConsoleW, edx, ADDR glyph, 1, ADDR written, 0
    ret
UI_WriteGlyph ENDP
; <<< FIN CAMBIO [Piezas de ajedrez] -----------------------------------

; ---------------------------------------------------------------------
;  UI_ReadMove(pMove)
;  Lee la jugada en el buffer apuntado por pMove.
;  Formatos esperados: "e2e4" o "e7e8q" (promocion). EAX = cantidad leida.
;  Lo llama: main (readMove); luego main pasa el buffer a Move_Parse.
; >>> INICIO CAMBIO [Movimiento con mouse] -----------------------------
;  Problema: el enunciado (2.2) pide ingresar las jugadas "mediante
;  teclado o mouse" y solo se podia escribir. ReadString de Irvine no
;  entrega los clics.
;  Solucion: se leen los eventos de la consola uno por uno con
;  ReadConsoleInput, que entrega tanto teclas como clics:
;   - Tecla: se agrega al texto y se muestra (Backspace borra, Enter
;     termina), igual que hacia ReadString.
;   - Clic izquierdo sobre el tablero: se traduce a casilla y se ESCRIBE
;     su nombre en el texto, como si se hubiera tecleado:
;       1er clic (pieza propia) -> "e2" y la casilla se resalta;
;       2o clic (destino)       -> "e2e4" y la jugada se envia sola.
;     Clic otra vez en la pieza elegida = cancelar; clic en otra pieza
;     propia = cambiar la eleccion. Tambien vale teclear "e2" y hacer
;     clic en el destino.
;  Asi main y Move_Parse no cambian: reciben el mismo texto de siempre.
;  Con el mouse la promocion es a dama (Move_Parse sin letra); para otra
;  pieza se escribe la jugada ("e7e8n").
;  Registros: ESI -> buffer, EDI = caracteres ya escritos (ambos
;  sobreviven a los INVOKE porque la convencion los preserva).
; ---------------------------------------------------------------------
UI_ReadMove PROC USES ebx esi edi, pMove:PTR BYTE
    LOCAL hIn:DWORD                     ; handle de la entrada de la consola
    LOCAL oldMode:DWORD                 ; modo de la consola antes de leer (se restaura)
    LOCAL nRead:DWORD                   ; eventos leidos (lo pide ReadConsoleInput)
    LOCAL inRec:INPUT_RECORD            ; evento leido: tecla o mouse
    LOCAL clickRow:DWORD                ; fila del tablero donde se hizo clic
    LOCAL clickCol:DWORD                ; columna del tablero donde se hizo clic
    LOCAL nPending:DWORD               ; [CAMBIO Blitz] eventos de consola pendientes

    mov  esi, pMove                     ; ESI -> buffer destino
    mov  edi, 0                         ; EDI = largo del texto (todavia vacio)
    mov  BYTE PTR [esi], 0
    mov  selSquare, NO_SQUARE           ; ninguna pieza elegida al empezar

    INVOKE GetStdHandle, STD_INPUT_HANDLE
    mov  hIn, eax
    INVOKE GetConsoleMode, hIn, ADDR oldMode        ; guardar el modo normal
    INVOKE SetConsoleMode, hIn, RM_CONSOLE_MODE     ; activar el mouse

    ; >>> INICIO CAMBIO [Blitz] marcar el inicio del turno para el reloj ----
    cmp  blitzOn, 0
    je   rm_wait
    call GetMseconds
    mov  turnStartMs, eax
    ; <<< FIN CAMBIO [Blitz] -------------------------------------------

rm_wait:                                ; esperar el siguiente evento
    ; >>> INICIO CAMBIO [Blitz] ----------------------------------------
    ; En blitz no se bloquea la lectura: se refresca el reloj y solo se
    ; leen eventos cuando hay alguno; si no, se duerme un instante. Asi la
    ; bandera puede caer aunque el jugador no toque el teclado.
    cmp  blitzOn, 0
    je   rm_read                        ; partida normal: leer bloqueante (como antes)
    INVOKE UI_ClockRefresh              ; redibuja el reloj; EAX = 1 si se acabo el tiempo
    cmp  eax, 1
    je   rm_timeout
    INVOKE GetNumberOfConsoleInputEvents, hIn, ADDR nPending
    cmp  nPending, 0
    jne  rm_read                        ; hay evento: procesarlo
    INVOKE Sleep, CLOCK_SLICE_MS        ; sin evento: dormir un poco y volver a chequear
    jmp  rm_wait
rm_read:                                ; leer el siguiente evento (tecla o mouse)
    ; <<< FIN CAMBIO [Blitz] -------------------------------------------
    INVOKE ReadConsoleInput, hIn, ADDR inRec, 1, ADDR nRead
    lea  ebx, inRec                     ; EBX -> evento leido (LEA: direccion en la pila)
    movzx eax, WORD PTR [ebx]           ; EventType (primer campo del INPUT_RECORD)
    cmp  eax, KEY_EVENT
    je   rm_key
    cmp  eax, MOUSE_EVENT
    je   rm_mouse
    jmp  rm_wait                        ; otro evento (foco, tamano...): se ignora

    ; ---- tecla ----
rm_key:                                 ; el evento es de teclado
    cmp  DWORD PTR [ebx+IR_KEY_DOWN], 0
    je   rm_wait                        ; tecla soltada: solo cuenta al presionar
    mov  al, BYTE PTR [ebx+IR_KEY_CHAR] ; AL = caracter de la tecla
    cmp  al, 0Dh
    je   rm_finish                      ; Enter: jugada terminada
    cmp  al, 08h
    je   rm_backspace                   ; Backspace: borrar el ultimo caracter
    cmp  al, ' '
    jb   rm_wait                        ; sin caracter imprimible (Shift, flechas...)
    cmp  al, '~'
    ja   rm_wait
    cmp  edi, RM_MAX_CHARS
    jae  rm_wait                        ; texto lleno: se ignora la tecla
    mov  [esi+edi], al                  ; guardar el caracter
    inc  edi
    call WriteChar                      ; mostrarlo (eco)
    jmp  rm_wait

rm_backspace:                           ; borrar el ultimo caracter, si hay
    cmp  edi, 0
    je   rm_wait                        ; nada que borrar
    dec  edi
    INVOKE UI_EraseTyped, 1
    cmp  selSquare, NO_SQUARE
    je   rm_wait                        ; no habia pieza elegida con el mouse
    cmp  edi, 2
    jae  rm_wait                        ; la casilla elegida sigue completa en el texto
    mov  selSquare, NO_SQUARE           ; se borro parte de la casilla: quitar resaltado
    INVOKE UI_RedrawBoard
    jmp  rm_wait

    ; ---- mouse ----
rm_mouse:                               ; el evento es del mouse
    cmp  DWORD PTR [ebx+IR_MOUSE_FLAGS], 0
    jne  rm_wait                        ; mover, rueda o doble clic: se ignora
    test DWORD PTR [ebx+IR_MOUSE_BTN], LEFT_BUTTON
    jz   rm_wait                        ; no es el boton izquierdo presionado
    ; columna: cada casilla ocupa 2 caracteres desde BOARD_LEFT_X
    movzx eax, WORD PTR [ebx+IR_MOUSE_X]
    sub  eax, BOARD_LEFT_X              ; a la izquierda del tablero da un numero enorme
    shr  eax, 1                         ; / 2 caracteres por casilla
    cmp  eax, BOARD_DIM
    jae  rm_wait                        ; fuera del tablero (comparacion sin signo)
    mov  clickCol, eax
    ; fila: una linea de pantalla por fila, desde boardTopY
    movzx eax, WORD PTR [ebx+IR_MOUSE_Y]
    sub  eax, boardTopY
    cmp  eax, BOARD_DIM
    jae  rm_wait                        ; arriba o abajo del tablero
    mov  clickRow, eax

    cmp  selSquare, NO_SQUARE
    jne  rm_haveOrigin
    cmp  edi, 0
    je   rm_pickOrigin                  ; texto vacio: este clic elige el origen
    cmp  edi, 2
    je   rm_destination                 ; origen tecleado ("e2"): el clic es el destino
    jmp  rm_wait                        ; otro largo: el clic no encaja, se ignora

rm_haveOrigin:                          ; ya hay una pieza elegida con el mouse
    cmp  edi, 2
    jne  rm_wait                        ; se tecleo algo despues: se ignoran los clics
    mov  eax, clickRow
    shl  eax, 3
    add  eax, clickCol                  ; EAX = indice de la casilla tocada
    movzx edx, selSquare
    cmp  eax, edx
    jne  rm_otherSquare
    sub  edi, 2                         ; clic en la misma pieza: cancelar
    INVOKE UI_EraseTyped, 2
    mov  selSquare, NO_SQUARE
    INVOKE UI_RedrawBoard
    jmp  rm_wait

rm_otherSquare:                         ; otra casilla: ¿destino o cambio de pieza?
    INVOKE Board_GetCell, clickRow, clickCol
    cmp  eax, EMPTY_SQ
    je   rm_destination                 ; casilla vacia: es el destino
    INVOKE Piece_Color, eax
    movzx edx, sideToMove
    cmp  eax, edx
    jne  rm_destination                 ; pieza rival: es el destino (captura)
    sub  edi, 2                         ; otra pieza propia: cambiar la eleccion
    INVOKE UI_EraseTyped, 2

rm_pickOrigin:                          ; EDI = 0: el clic elige la pieza a mover
    INVOKE Board_GetCell, clickRow, clickCol
    cmp  eax, EMPTY_SQ
    je   rm_wait                        ; casilla vacia: no hay nada que mover
    INVOKE Piece_Color, eax
    movzx edx, sideToMove
    cmp  eax, edx
    jne  rm_wait                        ; pieza del rival: no se puede elegir
    lea  eax, [esi+edi]                 ; EAX -> donde va el nombre de la casilla
    INVOKE UI_WriteSquare, clickRow, clickCol, eax
    add  edi, 2
    mov  eax, clickRow
    shl  eax, 3
    add  eax, clickCol
    mov  selSquare, al                  ; recordar la pieza elegida
    INVOKE UI_RedrawBoard               ; mostrarla resaltada
    jmp  rm_wait

rm_destination:                         ; EDI = 2: el clic completa la jugada
    lea  eax, [esi+edi]
    INVOKE UI_WriteSquare, clickRow, clickCol, eax
    add  edi, 2                         ; jugada completa: se envia sin esperar Enter

rm_finish:                              ; Enter o jugada completada con el mouse
    INVOKE UI_ClockCommit               ; [CAMBIO Blitz] descontar el tiempo usado en el turno
    mov  BYTE PTR [esi+edi], 0          ; terminar el texto con 0
    cmp  selSquare, NO_SQUARE
    je   rm_restore                     ; no hay resaltado que quitar
    mov  selSquare, NO_SQUARE           ; quitar el resaltado ya (si la jugada es
    INVOKE UI_RedrawBoard               ;   ilegal, el aviso sale con el tablero limpio)
rm_restore:                             ; salir: salto de linea y modo normal
    call Crlf
    INVOKE SetConsoleMode, hIn, oldMode ; devolver el modo normal (ReadString, WaitMsg)
    mov  eax, edi                       ; EAX = cantidad de caracteres
    ret
; >>> INICIO CAMBIO [Blitz] el tiempo del jugador en turno llego a 0 -----
rm_timeout:                             ; se agoto el reloj: no hubo jugada
    call Crlf
    INVOKE SetConsoleMode, hIn, oldMode
    mov  eax, UI_TIMEOUT                ; main lo interpreta como derrota por tiempo
    ret
; <<< FIN CAMBIO [Blitz] -----------------------------------------------
UI_ReadMove ENDP

; >>> INICIO CAMBIO [Blitz / reloj] ------------------------------------
; ---------------------------------------------------------------------
;  UI_ClockReset(perSideMs)   activa el reloj (blitz) con ese tiempo por
;                             lado (en ms) y lo pone en marcha.
;  UI_ClockDisable            desactiva el reloj (partida normal).
;  Los llama: main (al empezar cada partida).
; ---------------------------------------------------------------------
UI_ClockReset PROC, perSideMs:DWORD
    mov  eax, perSideMs
    mov  clockMs[0], eax                 ; blancas
    mov  clockMs[4], eax                 ; negras
    mov  blitzOn, 1
    ret
UI_ClockReset ENDP

UI_ClockDisable PROC
    mov  blitzOn, 0
    ret
UI_ClockDisable ENDP

; ---------------------------------------------------------------------
;  Clock_Elapsed (privado)  ->  EAX = ms transcurridos desde turnStartMs.
;  Corrige el salto de medianoche igual que network_connector.
; ---------------------------------------------------------------------
Clock_Elapsed PROC
    call GetMseconds                     ; EAX = ms desde medianoche
    sub  eax, turnStartMs
    jns  cel_ok
    add  eax, MS_PER_DAY_CLK             ; paso la medianoche: corregir
cel_ok:
    ret
Clock_Elapsed ENDP

; ---------------------------------------------------------------------
;  UI_WriteClock(ms)  (privado)  escribe el tiempo como "M:SS".
; ---------------------------------------------------------------------
UI_WriteClock PROC USES ebx, ms:DWORD
    LOCAL mn:DWORD, sc:DWORD
    mov  eax, ms
    mov  ebx, 1000
    xor  edx, edx
    div  ebx                             ; EAX = segundos totales
    mov  ebx, 60
    xor  edx, edx
    div  ebx                             ; EAX = minutos, EDX = segundos
    mov  mn, eax
    mov  sc, edx
    mov  eax, mn
    call WriteDec                        ; minutos (1 digito: el maximo es 5)
    mov  al, ':'
    call WriteChar
    cmp  sc, 10
    jae  wc_two
    mov  al, '0'                         ; segundos < 10: cero a la izquierda
    call WriteChar
wc_two:
    mov  eax, sc
    call WriteDec
    ret
UI_WriteClock ENDP

; ---------------------------------------------------------------------
;  UI_ClockRefresh (privado)  ->  EAX = 1 si el jugador en turno se quedo
;  sin tiempo, 0 si no. Redibuja el reloj arriba a la derecha (el bando
;  que mueve se muestra ya con el tiempo del turno descontado) y deja el
;  cursor donde estaba. La llama UI_ReadMove mientras espera la jugada.
; ---------------------------------------------------------------------
UI_ClockRefresh PROC USES ebx esi edi
    LOCAL csbi:CONSOLE_SCREEN_BUFFER_INFO
    LOCAL wMs:DWORD, bMs:DWORD, elapsed:DWORD, flagged:DWORD

    cmp  blitzOn, 0
    jne  cr_go
    mov  eax, 0                          ; sin reloj: nada que refrescar
    ret
cr_go:
    mov  flagged, 0
    call Clock_Elapsed
    mov  elapsed, eax
    mov  eax, clockMs[0]
    mov  wMs, eax
    mov  eax, clockMs[4]
    mov  bMs, eax
    ; descontar el tiempo del turno al bando que mueve
    movzx eax, sideToMove
    cmp  eax, COLOR_WHITE
    jne  cr_black
    mov  eax, wMs
    sub  eax, elapsed
    jg   cr_wOk
    mov  eax, 0
    mov  flagged, 1
cr_wOk:
    mov  wMs, eax
    jmp  cr_draw
cr_black:
    mov  eax, bMs
    sub  eax, elapsed
    jg   cr_bOk
    mov  eax, 0
    mov  flagged, 1
cr_bOk:
    mov  bMs, eax
cr_draw:
    ; guardar el cursor actual para restaurarlo despues
    INVOKE GetStdHandle, STD_OUTPUT_HANDLE
    mov  edx, eax
    INVOKE GetConsoleScreenBufferInfo, edx, ADDR csbi
    mov  dh, 0
    mov  dl, CLOCK_COL
    call Gotoxy
    mov  edx, OFFSET clkLabel
    call WriteString
    INVOKE UI_WriteClock, wMs
    mov  edx, OFFSET clkLabelN
    call WriteString
    INVOKE UI_WriteClock, bMs
    ; restaurar el cursor donde el usuario escribe la jugada
    mov  dh, BYTE PTR csbi.dwCursorPosition.Y
    mov  dl, BYTE PTR csbi.dwCursorPosition.X
    call Gotoxy
    mov  eax, flagged
    ret
UI_ClockRefresh ENDP

; ---------------------------------------------------------------------
;  UI_ClockCommit (privado)  descuenta del reloj del jugador en turno el
;  tiempo consumido; se llama al completar la jugada. No hace nada si el
;  reloj esta desactivado.
; ---------------------------------------------------------------------
UI_ClockCommit PROC
    LOCAL elapsed:DWORD
    cmp  blitzOn, 0
    je   cc_done
    call Clock_Elapsed
    mov  elapsed, eax
    movzx eax, sideToMove
    cmp  eax, COLOR_WHITE
    jne  cc_black
    mov  eax, clockMs[0]
    sub  eax, elapsed
    jns  cc_wStore
    xor  eax, eax                        ; no bajar de 0
cc_wStore:
    mov  clockMs[0], eax
    jmp  cc_done
cc_black:
    mov  eax, clockMs[4]
    sub  eax, elapsed
    jns  cc_bStore
    xor  eax, eax
cc_bStore:
    mov  clockMs[4], eax
cc_done:
    ret
UI_ClockCommit ENDP

; ---------------------------------------------------------------------
;  UI_ClockStartTurn   marca "ahora" como inicio del turno actual. La usa
;  main en el modo en linea al empezar el turno del rival (en su propio
;  turno lo hace UI_ReadMove). Sin reloj no hace nada.
; ---------------------------------------------------------------------
UI_ClockStartTurn PROC
    cmp  blitzOn, 0
    je    st_done
    call GetMseconds
    mov  turnStartMs, eax
st_done:
    ret
UI_ClockStartTurn ENDP

; ---------------------------------------------------------------------
;  UI_ClockCommitColor(color)  descuenta el tiempo del turno al reloj del
;  color indicado (no del que mueve). La usa main al recibir la jugada del
;  rival en linea: en ese momento el turno ya cambio, asi que hay que
;  cobrarle al color que acaba de jugar. Sin reloj no hace nada.
; ---------------------------------------------------------------------
UI_ClockCommitColor PROC, color:DWORD
    LOCAL elapsed:DWORD
    cmp  blitzOn, 0
    je   ccc_done
    call Clock_Elapsed
    mov  elapsed, eax
    mov  eax, color
    cmp  eax, COLOR_WHITE
    jne  ccc_black
    mov  eax, clockMs[0]
    sub  eax, elapsed
    jns  ccc_wStore
    xor  eax, eax
ccc_wStore:
    mov  clockMs[0], eax
    jmp  ccc_done
ccc_black:
    mov  eax, clockMs[4]
    sub  eax, elapsed
    jns  ccc_bStore
    xor  eax, eax
ccc_bStore:
    mov  clockMs[4], eax
ccc_done:
    ret
UI_ClockCommitColor ENDP
; <<< FIN CAMBIO [Blitz / reloj] ---------------------------------------

; ---------------------------------------------------------------------
;  UI_WriteSquare(row, col, pOut)  (privado)
;  Escribe en pOut el nombre de la casilla (2 caracteres, ej. "e2") y
;  lo muestra en pantalla, como si se hubiera tecleado. No agrega el 0.
;    letra  = 'a' + col        numero = '0' + (8 - row)
;  Lo llama: UI_ReadMove (al elegir origen o destino con el mouse).
; ---------------------------------------------------------------------
UI_WriteSquare PROC, row:DWORD, col:DWORD, pOut:PTR BYTE
    mov  edx, pOut                      ; EDX -> destino (WriteChar no lo toca)
    mov  eax, col
    add  eax, 'a'                       ; columna 0..7 -> 'a'..'h'
    mov  [edx], al
    call WriteChar
    mov  eax, BOARD_DIM
    sub  eax, row                       ; fila 0..7 -> rank 8..1
    add  eax, '0'
    mov  [edx+1], al
    call WriteChar
    ret
UI_WriteSquare ENDP

; ---------------------------------------------------------------------
;  UI_EraseTyped(count)  (privado)
;  Borra de la pantalla los ultimos 'count' caracteres escritos (count
;  debe ser >= 1): por cada uno, retrocede, escribe un espacio y vuelve
;  a retroceder. No toca el buffer: quien llama ajusta su largo.
;  Lo llama: UI_ReadMove (Backspace, cancelar o cambiar la pieza elegida).
; ---------------------------------------------------------------------
UI_EraseTyped PROC USES ecx, count:DWORD
    mov  ecx, count                     ; ECX = contador de LOOP
et_loop:                                ; borra un caracter por vuelta
    mov  al, 08h
    call WriteChar                      ; retroceder
    mov  al, ' '
    call WriteChar                      ; tapar el caracter
    mov  al, 08h
    call WriteChar                      ; volver a la posicion borrada
    loop et_loop
    ret
UI_EraseTyped ENDP

; ---------------------------------------------------------------------
;  UI_RedrawBoard  (privado)
;  Vuelve a dibujar el tablero en el mismo lugar de la pantalla (para
;  mostrar o quitar el resaltado de la pieza elegida) y deja el cursor
;  donde estaba, en la linea donde se escribe la jugada.
;  UI_DrawBoard empieza con un salto de linea, por eso el cursor se
;  lleva a la fila anterior al tablero (boardTopY - 1).
;  Lo llama: UI_ReadMove (al elegir, cambiar o cancelar la pieza).
; ---------------------------------------------------------------------
UI_RedrawBoard PROC
    LOCAL csbi:CONSOLE_SCREEN_BUFFER_INFO ; posicion del cursor antes de redibujar

    INVOKE GetStdHandle, STD_OUTPUT_HANDLE
    mov  edx, eax                       ; a EDX: INVOKE usa EAX para calcular ADDR csbi
    INVOKE GetConsoleScreenBufferInfo, edx, ADDR csbi
    mov  eax, boardTopY
    dec  eax
    mov  dh, al                         ; Gotoxy: DH = fila, DL = columna
    mov  dl, 0
    call Gotoxy
    INVOKE UI_DrawBoard, lastShowCheck  ; mismo tablero, ahora con selSquare
    mov  dh, BYTE PTR csbi.dwCursorPosition.Y
    mov  dl, BYTE PTR csbi.dwCursorPosition.X
    call Gotoxy                         ; volver a la linea de la jugada
    ret
UI_RedrawBoard ENDP
; <<< FIN CAMBIO [Movimiento con mouse] --------------------------------

; ---------------------------------------------------------------------
;  UI_ShowMessage(pMsg)
;  Imprime la cadena terminada en 0 apuntada por pMsg, seguida de salto.
;  Lo llama: main (mensajes sin color especial: turno y despedida) y
;  Spectator_Run [CAMBIO Menu principal].
; ---------------------------------------------------------------------
UI_ShowMessage PROC, pMsg:PTR BYTE
    mov  edx, pMsg                      ; WriteString espera la cadena en EDX
    call WriteString
    call Crlf
    ret
UI_ShowMessage ENDP

; >>> INICIO CAMBIO [Personalizacion visual] ---------------------------
; ---------------------------------------------------------------------
;  UI_ShowStatus(pMsg, kind)
;  Igual que UI_ShowMessage, pero la cadena sale con el color de letra
;  que el tema activo le da a su tipo (MSG_INFO / MSG_ERROR / MSG_WARN /
;  MSG_END). Conserva el fondo de la consola y al final lo restaura.
;  Lo llama: main (titulo, errores, aviso de jaque y fin de partida) y
;  UI_ChooseTheme (titulo del menu) y Spectator_Run [CAMBIO Menu principal].
; ---------------------------------------------------------------------
UI_ShowStatus PROC, pMsg:PTR BYTE, kind:DWORD
    LOCAL oldColor:DWORD                ; atributo original de la consola

    call GetTextColor                   ; AL = atributo actual completo
    movzx eax, al
    mov  oldColor, eax
    ; ---- color de letra segun el tipo de mensaje ----
    mov  edx, kind
    cmp  edx, MSG_ERROR
    je   us_error
    cmp  edx, MSG_WARN
    je   us_warn
    cmp  edx, MSG_END
    je   us_end
    movzx edx, tmInfoFg                 ; MSG_INFO (o cualquier otro valor)
    jmp  us_setColor
us_error:                               ; formato invalido / jugada ilegal
    movzx edx, tmErrFg
    jmp  us_setColor
us_warn:                                ; aviso de jaque
    movzx edx, tmWarnFg
    jmp  us_setColor
us_end:                                 ; fin de partida
    movzx edx, tmEndFg
us_setColor:                            ; EDX = color de letra elegido; EAX = oldColor
    and  eax, 0F0h                      ; conservar el fondo actual (bits 4-7)
    or   eax, edx                       ; y poner la letra del tipo de mensaje
    call SetTextColor
    mov  edx, pMsg                      ; WriteString espera la cadena en EDX
    call WriteString
    mov  eax, oldColor
    call SetTextColor                   ; restaurar el color original
    call Crlf
    ret
UI_ShowStatus ENDP

; ---------------------------------------------------------------------
;  UI_SetLastMove(fromRow, fromCol, toRow, toCol)
;  Guarda origen y destino de la ultima jugada (como indices 0..63) para
;  que UI_DrawBoard los resalte con tmLastBg.
;  Lo llama: main, justo despues de Move_Apply.
;  [CAMBIO Juego en linea] tambien UI_MarkLastMove [CAMBIO Menu principal] (jugadas remotas).
; ---------------------------------------------------------------------
UI_SetLastMove PROC, fromRow:DWORD, fromCol:DWORD, toRow:DWORD, toCol:DWORD
    mov  eax, fromRow
    shl  eax, 3                         ; fila * 8
    add  eax, fromCol                   ; + columna = indice de origen
    mov  lastFrom, al
    mov  eax, toRow
    shl  eax, 3
    add  eax, toCol                     ; indice de destino
    mov  lastTo, al
    ret
UI_SetLastMove ENDP

; ---------------------------------------------------------------------
;  UI_ApplyTheme(themeNum)
;  Activa el tema numero themeNum (1..THEME_COUNT): copia sus THEME_SIZE
;  bytes desde themeTable hacia activeTheme. Si el numero esta fuera de
;  rango no hace nada (el tema actual se mantiene).
;  Lo llama: UI_ChooseTheme.
; ---------------------------------------------------------------------
UI_ApplyTheme PROC USES esi edi ecx, themeNum:DWORD
    mov  eax, themeNum
    cmp  eax, 1
    jb   th_done                        ; menor que 1: se ignora
    cmp  eax, THEME_COUNT
    ja   th_done                        ; mayor que la cantidad de temas: se ignora
    dec  eax                            ; tema 1..3 -> indice 0..2
    mov  ecx, THEME_SIZE                ; ECX = bytes por tema (tambien contador de REP)
    imul eax, ecx                       ; desplazamiento = indice * THEME_SIZE bytes
    mov  esi, OFFSET themeTable
    add  esi, eax                       ; ESI -> inicio del tema elegido
    mov  edi, OFFSET activeTheme        ; EDI -> tema activo
    cld                                 ; DF=0: MOVSB avanza hacia adelante
    rep  movsb                          ; activeTheme <- tema elegido
    mov  eax, themeNum
    mov  currentTheme, al               ; recordar cual quedo activo
th_done:                                ; tema aplicado (o numero ignorado)
    ret
UI_ApplyTheme ENDP

; ---------------------------------------------------------------------
;  UI_ChooseTheme
;  Muestra el menu de temas, lee el numero que escribe el jugador y lo
;  aplica con UI_ApplyTheme. Enter vacio mantiene el tema actual.
;  [CAMBIO Aviso de opcion invalida] un valor invalido muestra un aviso
;  y se vuelve a preguntar.
;  Usa ReadString (y no ReadChar) para que el Enter no quede pendiente y
;  se lea luego como una jugada vacia.
;  Lo llama: main (al iniciar y cuando el jugador escribe 't') y
;  Spectator_Run [CAMBIO Menu principal].
; ---------------------------------------------------------------------
UI_ChooseTheme PROC
    LOCAL choice[8]:BYTE                ; texto tecleado (hasta 7 caracteres)

    call Clrscr
    INVOKE UI_ShowStatus, OFFSET thTitle, MSG_INFO
    call Crlf
    mov  edx, OFFSET thOptions
    call WriteString                    ; lista de temas disponibles
    mov  edx, OFFSET thCurrent
    call WriteString
    movzx eax, currentTheme
    call WriteDec                       ; imprime EAX en decimal (tema actual)
    call Crlf
    ; >>> INICIO CAMBIO [Aviso de opcion invalida] ---------------------
    ; Problema: si el jugador escribia un valor invalido (ej. "5" o "12")
    ; el menu se cerraba sin avisar y mantenia el tema, como si no le
    ; hubiera hecho caso.
    ; Solucion: se valida la entrada (UN solo digito entre 1 y
    ; THEME_COUNT). Si es invalida se muestra un aviso con el color de
    ; error y se vuelve a preguntar. Enter vacio sigue = mantener el tema.
ct_ask:                                 ; pedir el numero (se repite si es invalido)
    mov  edx, OFFSET thPrompt
    call WriteString
    mov  BYTE PTR choice, 0             ; vacio por defecto, por si ReadString no lee nada
    lea  edx, choice                    ; EDX -> buffer local (LEA: direccion en la pila)
    mov  ecx, 8                         ; tamano del buffer (incluye el 0 final)
    call ReadString
    movzx eax, BYTE PTR choice          ; primer caracter tecleado
    cmp  eax, 0
    je   ct_done                        ; Enter vacio: mantener el tema actual
    movzx edx, BYTE PTR choice+1        ; segundo caracter
    cmp  edx, 0
    jne  ct_invalid                     ; mas de un caracter (ej. "12"): invalido
    sub  eax, '0'                       ; digito '1'..'9' -> 1..9
    cmp  eax, 1
    jb   ct_invalid                     ; '0' o menor (no es un tema)
    cmp  eax, THEME_COUNT
    ja   ct_invalid                     ; no existe ese tema (o no era un digito)
    INVOKE UI_ApplyTheme, eax           ; numero valido: activar el tema
    jmp  ct_done
ct_invalid:                             ; entrada invalida: avisar y repetir
    INVOKE UI_ShowStatus, OFFSET thInvalid, MSG_ERROR
    jmp  ct_ask
ct_done:                                ; tema aplicado o mantenido
    ; <<< FIN CAMBIO [Aviso de opcion invalida] ------------------------
    ret
UI_ChooseTheme ENDP
; <<< FIN CAMBIO [Personalizacion visual] ------------------------------

; >>> INICIO CAMBIO [Historial y archivos] -----------------------------
; ---------------------------------------------------------------------
;  Problema: el enunciado pide "historial visual de movimientos" y el
;  jugador no veia las jugadas anteriores.
;  Solucion: a la derecha del tablero se dibuja un panel con las
;  ultimas HIST_LINES jugadas completas, una por fila del tablero:
;
;      8 r n b q k b n r    Historial
;      7 p p p . p p p p    Blancas  Negras
;      6 . . . . . . . .    e2e4     d7d5
;      5 . . . p . . . .    e4d5     d8d5
;
;  UI_DrawHistoryLine(row)  (privado)
;  Dibuja la parte del panel que va junto a la fila 'row' del tablero:
;    fila 0     -> titulo "Historial"
;    fila 1     -> [CAMBIO Historial por columnas] encabezado "Blancas  Negras"
;    filas 2..7 -> una jugada completa: blancas y negras en su columna
;  Si hay mas jugadas que filas, se muestran las ULTIMAS.
;  Lo llama: UI_DrawBoard (una vez por fila, antes del salto de linea).
; ---------------------------------------------------------------------
UI_DrawHistoryLine PROC USES ebx esi, row:DWORD
    LOCAL lines:DWORD                   ; jugadas completas registradas
    LOCAL lineIdx:DWORD                 ; linea del historial que va en esta fila

    cmp  row, 0
    jne  hl_header
    mov  edx, OFFSET histTitle          ; fila 0: titulo del panel
    call WriteString
    ret

    ; >>> INICIO CAMBIO [Historial por columnas] -----------------------
hl_header:                              ; fila 1: encabezado de las columnas
    cmp  row, 1
    jne  hl_moves
    mov  edx, OFFSET histHeader
    call WriteString
    ret
    ; <<< FIN CAMBIO [Historial por columnas] --------------------------

hl_moves:                               ; filas 2..7: jugadas
    INVOKE File_GetMoveCount            ; EAX = medias jugadas registradas
    cmp  eax, 0
    jne  hl_hasMoves
    cmp  row, HIST_FIRST_ROW            ; [CAMBIO Historial por columnas] sin jugadas: aviso solo en la fila 2
    jne  hl_done
    mov  edx, OFFSET histEmpty
    call WriteString
    jmp  hl_done

hl_hasMoves:                            ; lines = (medias jugadas + 1) / 2
    inc  eax
    shr  eax, 1
    mov  lines, eax
    ; primera linea visible: si hay mas de HIST_LINES, las ultimas
    mov  ebx, 0
    cmp  eax, HIST_LINES
    jbe  hl_first
    mov  ebx, eax
    sub  ebx, HIST_LINES                ; EBX = primera linea visible
hl_first:                               ; linea que corresponde a esta fila
    mov  eax, row
    sub  eax, HIST_FIRST_ROW            ; [CAMBIO Historial por columnas] filas 2..7 -> posiciones 0..5
    add  eax, ebx
    mov  lineIdx, eax
    cmp  eax, lines
    jae  hl_done                        ; no hay tantas jugadas: fila sin texto

    mov  edx, OFFSET histIndent         ; misma sangria que el encabezado
    call WriteString

    ; >>> INICIO CAMBIO [Historial por columnas] -----------------------
    ; Problema: se escribia el numero de jugada ("1.", "2.") antes de las
    ; jugadas y las negras quedaban a 2 espacios de las blancas, sin
    ; alinearse con ningun titulo.
    ; Solucion: sin numero; la jugada de blancas se rellena con espacios
    ; hasta HIST_COL_W para que la de negras quede bajo "Negras".

    ; ---- jugada de blancas: indice 2*linea ----
    mov  esi, lineIdx
    shl  esi, 1                         ; ESI = indice de la jugada blanca (preservado)
    INVOKE File_GetMove, esi            ; EAX -> texto
    mov  ebx, eax                       ; EBX -> texto de blancas (se usa para medirlo)
    mov  edx, eax
    call WriteString

    ; ---- jugada de negras: indice 2*linea+1 (puede no existir aun) ----
    inc  esi
    INVOKE File_GetMove, esi            ; EAX = 0 si las negras todavia no jugaron
    cmp  eax, 0
    je   hl_done                        ; sin jugada negra: no hace falta rellenar
    mov  esi, eax                       ; ESI -> texto de negras (el indice ya no se usa)

    INVOKE Str_length, ebx              ; EAX = largo de la jugada blanca (4 o 5)
    mov  ecx, HIST_COL_W
    sub  ecx, eax                       ; ECX = espacios hasta la columna "Negras" (4 o 5)
hl_pad:                                 ; un espacio por vuelta hasta llegar a la columna
    mov  al, ' '
    call WriteChar                      ; Irvine preserva ECX
    loop hl_pad

    mov  edx, esi
    call WriteString                    ; jugada de negras
    ; <<< FIN CAMBIO [Historial por columnas] --------------------------
hl_done:                                ; linea del panel terminada
    ret
UI_DrawHistoryLine ENDP
; <<< FIN CAMBIO [Historial y archivos] --------------------------------

; >>> INICIO CAMBIO [Juego en linea] -----------------------------------
; ---------------------------------------------------------------------
;  UI_ChooseMode  ->  EAX = MODE_LOCAL / MODE_ONLINE / MODE_SPECTATOR / MODE_EXIT
;  Menu principal [CAMBIO Menu principal]: jugar local, en linea, ver
;  una partida como espectador o salir. Repite la pregunta hasta recibir
;  un numero valido (mismo aviso que el menu de temas).
;  Lo llama: main (al iniciar y cada vez que termina o se deja una partida).
; ---------------------------------------------------------------------
UI_ChooseMode PROC
    LOCAL choice[8]:BYTE                ; texto tecleado (hasta 7 caracteres)

    call Clrscr
    INVOKE UI_ShowStatus, OFFSET mdTitle, MSG_INFO
    call Crlf
    mov  edx, OFFSET mdOptions
    call WriteString
cm_ask:                                 ; pedir el numero (se repite si es invalido)
    mov  edx, OFFSET mdPrompt
    call WriteString
    mov  BYTE PTR choice, 0
    lea  edx, choice                    ; EDX -> buffer local
    mov  ecx, 8                         ; tamano del buffer (incluye el 0)
    call ReadString
    movzx edx, BYTE PTR choice+1
    cmp  edx, 0
    jne  cm_invalid                     ; mas de un caracter
    movzx eax, BYTE PTR choice
    sub  eax, '0'                       ; '1'..'4' -> 1..4
    cmp  eax, MODE_LOCAL
    jb   cm_invalid                     ; menor que 1 (o no era un digito)
    cmp  eax, MODE_EXIT
    jbe  cm_done                        ; 1..4: opcion valida
cm_invalid:                             ; no es una opcion: avisar y repetir
    INVOKE UI_ShowStatus, OFFSET thInvalid, MSG_ERROR
    jmp  cm_ask
cm_done:                                ; EAX = modo elegido
    ret
UI_ChooseMode ENDP

; ---------------------------------------------------------------------
;  UI_ShowSuggestions(pOwnMove, ownValue, pExtMove, extOk, scoreCp, depth)
;  Muestra, una debajo de la otra, la recomendacion del motor propio y
;  la del motor externo para poder compararlas (seccion 2.4):
;    Motor propio : d1h5   (captura una pieza de valor 3)
;    Motor externo: g1f3   (evaluacion +24 cp, profundidad 12)
;  ownValue: valor capturado (0 = jugada de respaldo, -1 = sin jugadas).
;  extOk = 0 si el motor externo no respondio (timeout o error).
;  Lo llama: main (comando 's').
; ---------------------------------------------------------------------
UI_ShowSuggestions PROC, pOwnMove:PTR BYTE, ownValue:DWORD, pExtMove:PTR BYTE, \
                         extOk:DWORD, scoreCp:DWORD, depth:DWORD
    INVOKE UI_ShowStatus, OFFSET sgTitle, MSG_INFO
    ; ---- motor propio ----
    mov  edx, OFFSET sgOwn
    call WriteString
    cmp  ownValue, -1
    jne  ss_ownMove
    mov  edx, OFFSET sgNoMoves          ; mate o ahogado: no hay que sugerir
    call WriteString
    jmp  ss_ownDone
ss_ownMove:                             ; hay jugada: mostrarla y por que
    mov  edx, pOwnMove
    call WriteString
    cmp  ownValue, 0
    jne  ss_capture
    mov  edx, OFFSET sgFallback         ; sin capturas: plan de respaldo
    call WriteString
    jmp  ss_ownDone
ss_capture:                             ; es la captura de mayor valor
    mov  edx, OFFSET sgCapture
    call WriteString
    mov  eax, ownValue
    call WriteDec
    mov  al, ')'
    call WriteChar
ss_ownDone:                             ; linea del motor propio terminada
    call Crlf
    ; ---- motor externo ----
    mov  edx, OFFSET sgExt
    call WriteString
    cmp  extOk, 0
    jne  ss_extMove
    mov  edx, OFFSET sgNoExt            ; timeout o error: se informa y se sigue
    call WriteString
    jmp  ss_extDone
ss_extMove:                             ; hay sugerencia externa
    mov  edx, pExtMove
    call WriteString
    mov  edx, OFFSET sgEval
    call WriteString
    mov  eax, scoreCp
    call WriteInt                       ; Irvine: entero con signo (+24 / -130)
    mov  edx, OFFSET sgDepth
    call WriteString
    mov  eax, depth
    call WriteDec
    mov  al, ')'
    call WriteChar
ss_extDone:                             ; linea del motor externo terminada
    call Crlf
    ret
UI_ShowSuggestions ENDP
; <<< FIN CAMBIO [Juego en linea] --------------------------------------

; >>> INICIO CAMBIO [Menu principal] -----------------------------------
; ---------------------------------------------------------------------
;  UI_ClearLastMove
;  Quita el resaltado de la ultima jugada (partida nueva: sin esto se
;  veria resaltada la ultima jugada de la partida anterior).
;  Lo llaman: main y Spectator_Run (al empezar), y UI_MarkLastMove.
; ---------------------------------------------------------------------
UI_ClearLastMove PROC
    mov  lastFrom, NO_SQUARE
    mov  lastTo, NO_SQUARE
    ret
UI_ClearLastMove ENDP

; ---------------------------------------------------------------------
;  UI_MarkLastMove
;  Cuando la partida cambia por la sincronizacion (jugada del rival,
;  reconexion o conflicto), la ultima jugada del historial se resalta
;  igual que una jugada propia: se interpreta su texto y se pasa a
;  UI_SetLastMove. Sin jugadas, se quita el resaltado.
;  (Antes era Main_MarkLastMove en main.asm; se movio aqui porque ahora
;  tambien lo usa el modo espectador.)
;  Lo llaman: main (al conectarse y cuando llegan jugadas remotas) y
;  Spectator_Run.
; ---------------------------------------------------------------------
UI_MarkLastMove PROC USES ebx
    LOCAL fr:DWORD, fc:DWORD, tr:DWORD, tc:DWORD, pr:DWORD ; jugada interpretada
    INVOKE File_GetMoveCount
    cmp  eax, 0
    je   mk_none                        ; no hay jugadas
    dec  eax                            ; indice de la ultima jugada
    INVOKE File_GetMove, eax
    mov  ebx, eax                       ; EBX -> texto (INVOKE usa EAX para los ADDR)
    INVOKE Move_Parse, ebx, ADDR fr, ADDR fc, ADDR tr, ADDR tc, ADDR pr
    cmp  eax, 1
    jne  mk_none
    INVOKE UI_SetLastMove, fr, fc, tr, tc
    ret
mk_none:                                ; nada que resaltar
    INVOKE UI_ClearLastMove
    ret
UI_MarkLastMove ENDP

; ---------------------------------------------------------------------
;  UI_CheckKey  ->  EAX = tecla presionada (letras en minuscula), 0 = ninguna
;  Revisa el teclado SIN esperar (ReadKey de Irvine), para que 'x' / 'm'
;  funcionen mientras el programa espera a la red.
;  ReadKey cambia EBX (flags del teclado): por eso USES ebx.
;  Lo llaman: main (esperas del modo en linea) y Spectator_Run.
; ---------------------------------------------------------------------
UI_CheckKey PROC USES ebx
    call ReadKey                        ; Irvine: ZF = 1 si no hay tecla; AL = caracter
    jz   ck_none
    movzx eax, al
    cmp  eax, 'A'
    jb   ck_done
    cmp  eax, 'Z'
    ja   ck_done
    or   eax, 20h                       ; mayuscula -> minuscula (enciende el bit 5)
ck_done:                                ; EAX = tecla
    ret
ck_none:                                ; no se presiono nada
    mov  eax, 0
    ret
UI_CheckKey ENDP
; <<< FIN CAMBIO [Menu principal] --------------------------------------

; >>> INICIO CAMBIO [Lista de partidas] --------------------------------
; ---------------------------------------------------------------------
;  UI_ShowGameItem(number, pGameId, moves)
;  Muestra una linea de la lista de partidas en curso:
;      "  1) partida1  (12 jugadas)"
;  Lo llama: Spectator_Run (una vez por partida).
; ---------------------------------------------------------------------
UI_ShowGameItem PROC, number:DWORD, pGameId:PTR BYTE, moves:DWORD
    mov  al, ' '
    call WriteChar
    call WriteChar
    mov  eax, number
    call WriteDec
    mov  edx, OFFSET giSep              ; ") "
    call WriteString
    mov  edx, pGameId
    call WriteString
    mov  edx, OFFSET giOpen             ; "  ("
    call WriteString
    mov  eax, moves
    call WriteDec
    mov  edx, OFFSET giClose            ; " jugadas)"
    call WriteString
    call Crlf
    ret
UI_ShowGameItem ENDP

; ---------------------------------------------------------------------
;  UI_ReadNumber(maxValue)  ->  EAX = numero entre 0 y maxValue
;  Pide un numero y repite la pregunta (con el aviso de opcion invalida)
;  hasta que este en el rango. 0 = volver.
;  ReadDec de Irvine deja CF = 1 si no se escribio un numero valido.
;  Lo llama: Spectator_Run (elegir la partida a mirar).
; ---------------------------------------------------------------------
UI_ReadNumber PROC, maxValue:DWORD
rn_ask:                                 ; pedir el numero
    mov  edx, OFFSET rnPrompt
    call WriteString
    call ReadDec                        ; EAX = numero; CF = 1 si no era valido
    jc   rn_invalid
    cmp  eax, maxValue
    jbe  rn_done                        ; 0..maxValue: valido
rn_invalid:                             ; fuera de rango o no es numero
    INVOKE UI_ShowStatus, OFFSET thInvalid, MSG_ERROR
    jmp  rn_ask
rn_done:                                ; EAX = numero elegido
    ret
UI_ReadNumber ENDP
; <<< FIN CAMBIO [Lista de partidas] -----------------------------------

END
