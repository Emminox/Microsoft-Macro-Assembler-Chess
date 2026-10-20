; =====================================================================
;  archess.inc  -  Definiciones compartidas del proyecto arChess 4.0
;  IC-3101 Arquitectura de Computadoras - TEC
; ---------------------------------------------------------------------
;  QUE ES: no es una libreria ni tiene codigo ejecutable. Es texto que
;  cada .asm copia con "INCLUDE archess.inc" para compartir las mismas
;  constantes, datos y prototipos. Lo incluyen main.asm, board.asm,
;  ui_console.asm, move_validator.asm, file_manager.asm y [CAMBIO Juego
;  en linea] network_connector.asm, sync_manager.asm, engine_own.asm y
;  engine_connector.asm, siempre DESPUES de Irvine32.inc (Irvine es
;  quien define el modelo de memoria).
; ---------------------------------------------------------------------
;  CONVENCIONES DEL PROYECTO (referencia para la Justificacion
;  Arquitectonica y la defensa oral):
;
;  * Modelo de memoria: flat, stdcall  (heredado de Irvine32.inc).
;
;  * Convencion de llamada entre modulos: STDCALL via INVOKE / PROTO.
;       - Parametros: en la pila, empujados de derecha a izquierda.
;       - Valor de retorno: en EAX.
;       - Registros preservados por el procedimiento llamado (callee):
;             EBX, ESI, EDI, EBP.
;       - Registros de trabajo (el llamado puede destruirlos):
;             EAX, ECX, EDX.
;
;  * Tablero: matriz 8x8 de BYTE almacenada de forma lineal.
;       indice = fila * 8 + columna       (0 <= fila,columna <= 7)
;       fila 0 = rank 8 (arriba)  ...  fila 7 = rank 1 (abajo)
;       col  0 = file 'a' (izq.)  ...  col  7 = file 'h' (der.)
;    (ADR1: se eligio Matriz 8x8 por simplicidad de recorrido/impresion.)
;
;  * Codificacion de piezas: letras FEN.
;       Mayusculas = blancas:  P N B R Q K
;       Minusculas = negras :  p n b r q k
;       Casilla vacia        :  EMPTY_SQ (0)
;    (Usar letras FEN facilita luego exportar el campo "fen" del estado.)
; =====================================================================

; ---- Constantes del tablero (las usan todos los modulos) ----
BOARD_DIM   EQU 8            ; lado del tablero
BOARD_CELLS EQU 64           ; total de casillas (8*8)
EMPTY_SQ    EQU 0            ; valor de casilla vacia

; ---- Colores (para procedimientos que reciben/retornan color) ----
;   Los retorna Piece_Color; se guardan en sideToMove.
COLOR_NONE  EQU 0
COLOR_WHITE EQU 1
COLOR_BLACK EQU 2

; ---- Derechos de enroque (mascara de bits en 'castleRights') ----
;   Un bit encendido significa "ese enroque todavia es posible".
;   Se apagan cuando el rey o la torre correspondiente se mueve, o
;   cuando esa torre es capturada en su casilla de origen.
;   Los enciende Board_Init; los apaga Move_Apply; los consulta
;   Move_IsPseudoLegal al validar un enroque.
CR_WK   EQU 1                ; blancas, flanco de rey  (corto,  O-O)
CR_WQ   EQU 2                ; blancas, flanco de dama (largo, O-O-O)
CR_BK   EQU 4                ; negras,  flanco de rey  (corto)
CR_BQ   EQU 8                ; negras,  flanco de dama (largo)
CR_ALL  EQU 15               ; los cuatro enroques disponibles (posicion inicial)

; ---- Captura al paso ----
;   'epCol' guarda la columna donde es posible capturar al paso; vale
;   EP_NONE cuando no hay ninguna captura al paso disponible este turno.
;   La fija Move_Apply tras un avance doble de peon; la consulta
;   Move_IsPseudoLegal cuando un peon captura hacia una casilla vacia.
EP_NONE EQU 0FFh

; ---- Estado de la partida (retorno de Game_Status) ----
;   Game_Status (move_validator) los retorna; main.asm decide con ellos
;   si la partida sigue, avisa jaque o termina.
GS_ONGOING   EQU 0           ; la partida sigue, sin jaque
GS_CHECK     EQU 1           ; el rey del jugador en turno esta en jaque
GS_CHECKMATE EQU 2           ; jaque mate: el jugador en turno no tiene salida
GS_STALEMATE EQU 3           ; ahogado (tablas): sin jaque pero sin jugadas legales
; >>> INICIO CAMBIO [Tablas por material insuficiente] -----------------
; Nuevo estado de fin de partida: ningun bando tiene material para dar
; mate (rey vs rey, rey+alfil vs rey, rey+caballo vs rey, o rey+alfil vs
; rey+alfil con ambos alfiles en casillas del mismo color).
GS_INSUFFICIENT EQU 4        ; tablas por material insuficiente
; <<< FIN CAMBIO [Tablas por material insuficiente] --------------------

; >>> INICIO CAMBIO [Personalizacion visual] ---------------------------
; ---- Tipos de mensaje (parametro 'kind' de UI_ShowStatus) ----
;   main solo dice QUE tipo de mensaje es; ui_console elige el color
;   segun el tema activo. Asi main no depende de ningun color.
MSG_INFO  EQU 0              ; titulo / informacion
MSG_ERROR EQU 1              ; formato invalido o jugada ilegal
MSG_WARN  EQU 2              ; aviso de jaque
MSG_END   EQU 3              ; fin de partida (mate, ahogado, tablas)
; <<< FIN CAMBIO [Personalizacion visual] ------------------------------

; >>> INICIO CAMBIO [Historial y archivos] -----------------------------
; Tamano del texto de UNA jugada: hasta 5 caracteres ("e7e8q") + el 0 final.
; Lo usan main (buffer moveText) y file_manager (historial en memoria).
MOVE_TEXT_SIZE EQU 6
; <<< FIN CAMBIO [Historial y archivos] --------------------------------

; >>> INICIO CAMBIO [Blitz / reloj] ------------------------------------
; UI_ReadMove retorna UI_TIMEOUT cuando, en una partida con reloj (blitz),
; el jugador en turno se queda sin tiempo antes de completar su jugada.
; main lo detecta y termina la partida (gana el rival por tiempo).
UI_TIMEOUT EQU -1
; <<< FIN CAMBIO [Blitz / reloj] ---------------------------------------

; >>> INICIO CAMBIO [Juego en linea] -----------------------------------
; Tamano del gameId (incluye el 0 final). Lo usan file_manager
; (gameIdText) y sync_manager (id recibido del servicio).
GAME_ID_SIZE EQU 24

; ---- Resultado de una solicitud al servicio Python (Net_Request) ----
NET_FAIL     EQU 0           ; sin respuesta a tiempo (timeout) o error del servicio
NET_OK       EQU 1           ; el servicio atendio la solicitud
NET_OUTDATED EQU 2           ; rechazo: la version enviada esta desactualizada

; ---- Resultado de las operaciones de sincronizacion (sync_manager) ----
;   main decide con ellos que mensaje mostrar (diagramas de secuencia).
SYNC_OK            EQU 0     ; todo al dia (jugada aceptada / conectado)
SYNC_NOCHANGE      EQU 1     ; el rival todavia no juega
SYNC_NEWMOVES      EQU 2     ; llegaron jugadas nuevas y ya se aplicaron
SYNC_OFFLINE       EQU 3     ; conexion perdida (la jugada queda pendiente)
SYNC_CONFLICT_RETRY EQU 4    ; version desactualizada: se revalido la jugada y se reintenta
SYNC_CONFLICT_DROP EQU 5     ; version desactualizada: la jugada ya no era legal
SYNC_BADREMOTE     EQU 6     ; el estado remoto trae una jugada invalida
SYNC_RECOVERED     EQU 7     ; al conectarse se recupero una jugada propia sin enviar
SYNC_ABANDONED     EQU 8     ; [CAMBIO Menu principal] la partida fue abandonada ('x' en linea)

; ---- Opcion del menu principal (retorno de UI_ChooseMode) ----
MODE_LOCAL     EQU 1         ; dos jugadores en la misma consola
MODE_ONLINE    EQU 2         ; un jugador por cliente, sincronizado por Firebase
MODE_SPECTATOR EQU 3         ; [CAMBIO Menu principal] tercer cliente de solo lectura
MODE_REPLAY    EQU 4         ; [CAMBIO Replay] reproducir una partida guardada
MODE_EXIT      EQU 5         ; [CAMBIO Menu principal] salir del programa
; <<< FIN CAMBIO [Juego en linea] --------------------------------------

; ---- Datos compartidos (definidos en board.asm) ----
; EXTERNDEF se comporta como PUBLIC en el modulo que define el simbolo
; y como EXTERN en los modulos que solo lo referencian.
EXTERNDEF board:BYTE          ; matriz 8x8 lineal (64 bytes); se lee con Board_GetCell
EXTERNDEF sideToMove:BYTE     ; turno actual: COLOR_WHITE o COLOR_BLACK (lo cambia Move_Apply)
EXTERNDEF castleRights:BYTE   ; mascara CR_* de enroques todavia posibles
EXTERNDEF epRow:BYTE          ; fila de la casilla de captura al paso
EXTERNDEF epCol:BYTE          ; columna de captura al paso (EP_NONE = ninguna)
; >>> INICIO CAMBIO [Historial y archivos] -----------------------------
; Contadores que pide el formato FEN (los dos numeros del final). Los
; reinicia Board_Init, los actualiza Move_Apply y los lee file_manager.
EXTERNDEF halfmoveClock:DWORD  ; medias jugadas desde la ultima captura o movida de peon
EXTERNDEF fullmoveNumber:DWORD ; numero de jugada completa (sube tras mover las negras)
; <<< FIN CAMBIO [Historial y archivos] --------------------------------

; =====================================================================
;  PROTOTIPOS PUBLICOS POR MODULO
;  PROTO le dice a INVOKE cuantos parametros empujar y de que tipo, lo
;  que permite llamar procedimientos definidos en OTRO archivo .asm.
; =====================================================================

; ---- board.asm ----
Board_Init      PROTO                                   ; coloca la posicion inicial
;   Lo llama: main (al iniciar la partida), Sync_Rebuild [CAMBIO Juego en linea]
;   y Spectator_Run [CAMBIO Menu principal].
Board_GetCell  PROTO, row:DWORD, col:DWORD             ; -> EAX = pieza (0..255)
;   Lo llaman: UI_DrawBoard, casi todo move_validator y File_AddFEN
;   (file_manager) [CAMBIO Historial y archivos] y UI_ReadMove (ver si el
;   clic cayo en una pieza) [CAMBIO Movimiento con mouse] y Engine_Suggest
;   [CAMBIO Motor propio]. Toda lectura del tablero.
Board_SetCell   PROTO, row:DWORD, col:DWORD, piece:DWORD
;   Lo llama: Move_ApplyCore (unico lugar que mueve piezas).
Piece_Color     PROTO, piece:DWORD                      ; -> EAX = COLOR_*
;   Lo llaman: move_validator (turno, capturas, ataques) y UI_DrawBoard
;   (color de cada pieza) [CAMBIO Personalizacion visual] y UI_ReadMove
;   (solo se elige con clic una pieza propia) [CAMBIO Movimiento con mouse]
;   y Engine_Suggest (recorrer las piezas propias) [CAMBIO Motor propio].
; Board_FindKing: localiza al rey del color dado. Retorna el indice lineal
;                 (fila*8+col) de la casilla, o -1 si no se encuentra.
Board_FindKing  PROTO, color:DWORD
;   Lo llaman: Move_LeavesOwnKingInCheck y Game_Status (para ver si hay jaque)
;   y UI_DrawBoard (para pintar al rey en jaque) [CAMBIO Personalizacion visual].
; Board_Snapshot / Board_Restore: guardan y restauran una copia del tablero.
; Sirven para "probar" una jugada y deshacerla al validar la seguridad del rey.
Board_Snapshot  PROTO
Board_Restore   PROTO
;   Los llama: Move_LeavesOwnKingInCheck (Snapshot antes de probar, Restore despues).

; ---- ui_console.asm ----
; >>> INICIO CAMBIO [Personalizacion visual] ---------------------------
; UI_DrawBoard ahora recibe 'showCheck': 1 = pintar al rey en turno como
; "en jaque"; 0 = no pintarlo.
UI_DrawBoard    PROTO, showCheck:DWORD                  ; dibuja el tablero con el tema activo
;   Lo llama: main (cada turno, en gameLoop), despues de Game_Status, y
;   Spectator_Run [CAMBIO Menu principal].
; <<< FIN CAMBIO [Personalizacion visual] ------------------------------
UI_ReadMove     PROTO, pMove:PTR BYTE                   ; lee la jugada del usuario
;   Lo llama: main (readMove).
;   [CAMBIO Movimiento con mouse] acepta teclado o dos clics sobre el
;   tablero (origen y destino); en ambos casos deja el texto "e2e4".
UI_ShowMessage  PROTO, pMsg:PTR BYTE                    ; imprime un mensaje + salto
;   Lo llama: main (mensajes sin color especial: turno y despedida).
; >>> INICIO CAMBIO [Blitz / reloj] ------------------------------------
; Reloj de la partida (modo blitz). El descuento en vivo y el dibujo del
; reloj ocurren dentro de UI_ReadMove mientras se espera la jugada.
UI_ClockReset   PROTO, perSideMs:DWORD                  ; activa el reloj con ese tiempo por lado (ms)
UI_ClockDisable PROTO                                   ; desactiva el reloj (partida normal, sin limite)
;   Los llama: main (al empezar cada partida).
; [CAMBIO Blitz en linea] main tambien maneja el reloj del rival en linea:
UI_ClockStartTurn   PROTO                               ; marca el inicio del turno del rival
UI_ClockRefresh     PROTO                               ; -> EAX = 1 si el que mueve se quedo sin tiempo
UI_ClockCommitColor PROTO, color:DWORD                  ; descuenta el tiempo al color indicado
; <<< FIN CAMBIO [Blitz / reloj] ---------------------------------------
; >>> INICIO CAMBIO [Personalizacion visual] ---------------------------
UI_ShowStatus   PROTO, pMsg:PTR BYTE, kind:DWORD        ; mensaje con el color de su tipo (MSG_*)
;   Lo llaman: main (titulo, errores, aviso de jaque y fin de partida) y
;   UI_ChooseTheme (titulo del menu de temas).
UI_SetLastMove  PROTO, fromRow:DWORD, fromCol:DWORD, toRow:DWORD, toCol:DWORD
;   Lo llama: main, despues de Move_Apply (para resaltar la ultima jugada),
;   y UI_MarkLastMove [CAMBIO Menu principal] (jugadas remotas) [CAMBIO Juego en linea].
UI_ChooseTheme  PROTO                                   ; menu para elegir el tema
;   Lo llama: main (al iniciar y cuando el jugador escribe 't') y Spectator_Run.
UI_ApplyTheme   PROTO, themeNum:DWORD                   ; activa el tema 1..3
;   Lo llama: UI_ChooseTheme. Un numero fuera de rango se ignora.
; <<< FIN CAMBIO [Personalizacion visual] ------------------------------
; >>> INICIO CAMBIO [Juego en linea] -----------------------------------
UI_ChooseMode   PROTO                                   ; -> EAX = MODE_* (menu principal)
;   Lo llama: main (al iniciar y al volver de cada partida) [CAMBIO Menu principal].
; >>> INICIO CAMBIO [Menu principal] -----------------------------------
UI_ClearLastMove PROTO                                  ; quita el resaltado de ultima jugada
;   Lo llaman: main y Spectator_Run (al empezar una partida nueva).
UI_MarkLastMove PROTO                                   ; resalta la ultima jugada del historial
;   Lo llaman: main y Spectator_Run (cuando la partida cambia por la sincronizacion).
UI_CheckKey     PROTO                                   ; -> EAX = tecla presionada (minuscula), 0 = ninguna; no espera
;   Lo llaman: main y Spectator_Run (mientras esperan a la red: 'x' / 'm' / 'r').
; [CAMBIO Lista de partidas]
UI_ShowGameItem PROTO, number:DWORD, pGameId:PTR BYTE, moves:DWORD ; "  1) partida1  (12 jugadas)"
;   Lo llama: Spectator_Run.
UI_ReadNumber   PROTO, maxValue:DWORD                   ; -> EAX = numero 0..maxValue (repregunta si no)
;   Lo llama: Spectator_Run (elegir la partida; 0 = volver al menu).
; <<< FIN CAMBIO [Menu principal] --------------------------------------
UI_ShowSuggestions PROTO, pOwnMove:PTR BYTE, ownValue:DWORD, pExtMove:PTR BYTE, \
                          extOk:DWORD, scoreCp:DWORD, depth:DWORD
;   Muestra y compara las dos recomendaciones. Lo llama: main (comando 's').
; <<< FIN CAMBIO [Juego en linea] --------------------------------------

; ---- move_validator.asm ----
; Move_Parse: convierte "e2e4" (o "e7e8q" con promocion) a coordenadas.
;   pPromo recibe 0 si no hay promocion, o la letra minuscula de la pieza
;   promovida ('q','r','b','n'). Retorna EAX=1 si el formato es valido.
;   Lo llama: main, justo despues de UI_ReadMove. [CAMBIO Juego en linea]
;   Tambien sync_manager (jugadas remotas) y UI_MarkLastMove [CAMBIO Menu principal].
Move_Parse      PROTO, pMove:PTR BYTE, pFromRow:PTR DWORD, pFromCol:PTR DWORD, \
                       pToRow:PTR DWORD, pToCol:PTR DWORD, pPromo:PTR DWORD
; >>> INICIO CAMBIO [Historial y archivos] -----------------------------
; Move_Format: lo inverso de Move_Parse. Escribe en pBuf la jugada como
;   texto ("e2e4", o "e7e8q" si es promocion) + 0. Debe llamarse ANTES de
;   Move_Apply (mira la pieza en el origen para saber si promueve).
;   Lo llama: main, para registrar la jugada en el historial. [CAMBIO Juego
;   en linea] Tambien Engine_Suggest y sync_manager.
Move_Format     PROTO, fromRow:DWORD, fromCol:DWORD, toRow:DWORD, toCol:DWORD, \
                       promo:DWORD, pBuf:PTR BYTE
; <<< FIN CAMBIO [Historial y archivos] --------------------------------
; Move_IsLegal: legalidad COMPLETA del movimiento (patron de la pieza + turno +
;   no capturar pieza propia + camino libre + al paso + enroque) Y ademas que la
;   jugada no deje al propio rey en jaque. 'promo' = 0 o letra de promocion.
;   Retorna EAX=1 si es legal, EAX=0 si no.
;   Lo llaman: main (jugada del usuario) y Move_HasAnyLegalMove (buscar salidas).
;   [CAMBIO Juego en linea] Tambien Engine_Suggest y sync_manager.
Move_IsLegal    PROTO, fromRow:DWORD, fromCol:DWORD, toRow:DWORD, toCol:DWORD, promo:DWORD
; Move_Apply: ejecuta el movimiento (incluye captura al paso, enroque y
;   promocion), actualiza los derechos de enroque y la casilla al paso, y
;   cambia el turno. Se asume ya validado con Move_IsLegal.
;   Lo llama: main, solo despues de que Move_IsLegal aprobo la jugada.
;   [CAMBIO Juego en linea] Tambien sync_manager (con la misma condicion).
Move_Apply      PROTO, fromRow:DWORD, fromCol:DWORD, toRow:DWORD, toCol:DWORD, promo:DWORD
; Square_IsAttacked: EAX=1 si la casilla (row,col) esta atacada por alguna
;   pieza del color 'byColor'. Es la funcion base para jaque, mate y enroque.
;   Lo llaman (dentro de move_validator): Move_IsPseudoLegal (enroque),
;   Move_LeavesOwnKingInCheck y Game_Status. Es publico para modulos futuros.
Square_IsAttacked PROTO, row:DWORD, col:DWORD, byColor:DWORD
; Game_Status: evalua la situacion del jugador cuyo color se pasa (el que
;   tiene el turno). Retorna GS_ONGOING / GS_CHECK / GS_CHECKMATE / GS_STALEMATE.
;   [CAMBIO Tablas por material insuficiente] tambien puede retornar
;   GS_INSUFFICIENT cuando ningun bando puede dar mate.
;   Lo llama: main (una vez por turno, antes de pedir la jugada) y
;   Spectator_Run [CAMBIO Menu principal].
Game_Status     PROTO, color:DWORD

; >>> INICIO CAMBIO [Historial y archivos] -----------------------------
; ---- file_manager.asm ----
; Registro de la partida en memoria + archivos del enunciado (4.3):
; moves.log y game_state.json (contrato con el servicio Python, ADR2).
File_NewGame      PROTO                                 ; historial vacio, version 0, gameId nuevo
;   Lo llama: main (al iniciar, despues de Board_Init), Sync_Rebuild [CAMBIO Juego en linea]
;   y Spectator_Run [CAMBIO Menu principal].
File_RecordMove   PROTO, pMoveText:PTR BYTE             ; -> EAX = 1 registrada / 0 historial lleno
;   Lo llama: main, justo despues de Move_Apply, y sync_manager [CAMBIO Juego en linea].
File_SaveState    PROTO, status:DWORD                   ; escribe ambos archivos -> EAX = 1 ok / 0 error
;   Lo llama: main (una vez por turno, con el resultado de Game_Status).
File_GetMoveCount PROTO                                 ; -> EAX = medias jugadas registradas
File_GetMove      PROTO, index:DWORD                    ; -> EAX = puntero al texto, o 0 si no existe
;   Los llaman: UI_DrawHistoryLine (historial visual) y el propio file_manager.
;   [CAMBIO Juego en linea] tambien sync_manager, EngineConn_GetHint y
;   UI_MarkLastMove [CAMBIO Menu principal].
; <<< FIN CAMBIO [Historial y archivos] --------------------------------
; >>> INICIO CAMBIO [Juego en linea] -----------------------------------
; Lectura de archivos del servicio Python y archivo de solicitud.
File_ReadText     PROTO, pName:PTR BYTE, pBuf:PTR BYTE, bufSize:DWORD ; -> EAX = bytes, o -1
;   Lo llaman: Net_Request, EngineConn_GetHint, File_LoadMoveList y Sync_RecoverPending.
File_JsonGetInt   PROTO, pText:PTR BYTE, pKey:PTR BYTE, pValue:PTR DWORD ; -> EAX = 1 / 0
;   Lo llaman: Net_Request, Sync_Pull y EngineConn_GetHint.
File_JsonGetStr   PROTO, pText:PTR BYTE, pKey:PTR BYTE, pOut:PTR BYTE, outSize:DWORD ; -> EAX = 1 / 0
;   Lo llaman: Net_Request, Sync_Join, Sync_RecoverPending y EngineConn_GetHint.
File_LoadMoveList PROTO, pName:PTR BYTE                 ; -> EAX = cantidad de jugadas, o -1
;   Lo llaman: Sync_Pull (moves.log remoto) y Sync_RecoverPending (moves.log local).
File_GetLoadedMove PROTO, index:DWORD                   ; -> EAX = puntero al texto, o 0
;   Lo llaman: Sync_Rebuild y Sync_RecoverPending.
File_SetGameId    PROTO, pId:PTR BYTE                   ; gameId de la partida en linea
;   Lo llaman: Sync_Join y Sync_Rebuild.
File_WriteNetRequest PROTO, requestId:DWORD, pOpName:PTR BYTE, pArg:PTR BYTE ; -> EAX = 1 / 0 (net_request.json)
;   [CAMBIO Lista de partidas] pArg = 0 si la operacion no lleva argumento.
;   Lo llama: Net_Request.
; >>> INICIO CAMBIO [Crear/Unirse desde el juego] ----------------------
; File_MakeOnlineId: escribe en pBuf un id de partida nuevo + 0. El prefijo
;   codifica el modo: "net-" normal, "netb-" blitz (blitz=1). Asi el rival
;   detecta el modo del codigo al unirse. Lo usa main al "Crear partida".
File_MakeOnlineId PROTO, pBuf:PTR BYTE, blitz:DWORD
; <<< FIN CAMBIO [Crear/Unirse desde el juego] -------------------------

; ---- network_connector.asm ----
; Capa de red: pide una operacion al servicio Python y espera su
; respuesta con timeout (diagrama de secuencia de falla).
Net_Request       PROTO, pOpName:PTR BYTE, pArg:PTR BYTE, timeoutMs:DWORD ; -> EAX = NET_OK / NET_OUTDATED / NET_FAIL
;   [CAMBIO Lista de partidas] pArg = texto del argumento, o 0 si no lleva.
;   Lo llaman: sync_manager (join, push, pull) y EngineConn_GetHint (hint).
Net_GetResponse   PROTO                                 ; -> EAX = puntero al texto de la ultima respuesta
;   Lo llaman: sync_manager (version, gameId, color).
; >>> INICIO CAMBIO [Crear/Unirse desde el juego] ----------------------
; Net_StartService: lanza archess_service.py en una ventana aparte, en la
;   MISMA carpeta del juego, con la partida y el color elegidos, para no
;   tener que abrir la terminal a mano. colorChar = 'w' o 'b'. EAX = 1/0.
Net_StartService  PROTO, pGameId:PTR BYTE, colorChar:DWORD
; [CAMBIO Sugerencias en local] lanza el servicio solo-sugerencias (sin --db)
; para que el motor externo ('s') ande en el modo local.
Net_StartHintService PROTO
; <<< FIN CAMBIO [Crear/Unirse desde el juego] -------------------------

; ---- sync_manager.asm ----
; Sincronizacion con Firebase por medio del servicio (ADR3), con
; control de version, conflicto y reconexion (Hitos 1 y 2).
Sync_Join         PROTO                                 ; -> EAX = SYNC_OK / SYNC_RECOVERED / SYNC_OFFLINE / SYNC_BADREMOTE
;   Lo llaman: main (al iniciar el modo en linea; tambien reanuda la partida)
;   y Spectator_Run [CAMBIO Menu principal].
Sync_GetMyColor   PROTO                                 ; -> EAX = COLOR_WHITE / COLOR_BLACK
;   Lo llama: main (saber si es su turno o el del rival).
Sync_HasPending   PROTO                                 ; -> EAX = 1 si hay una jugada sin confirmar
;   Lo llama: main (cada turno y al terminar la partida).
Sync_Push         PROTO                                 ; -> EAX = SYNC_OK / OFFLINE / CONFLICT_* / BADREMOTE
;   Lo llaman: main (enviar la jugada) y Sync_Poll (reintentar la pendiente).
Sync_Poll         PROTO                                 ; -> EAX = SYNC_NEWMOVES / NOCHANGE / OFFLINE / ...
;   Lo llaman: main (mientras espera la jugada del rival) y Spectator_Run.
; >>> INICIO CAMBIO [Menu principal] -----------------------------------
Sync_Resign       PROTO                                 ; -> EAX = SYNC_OK / SYNC_OFFLINE
;   Marca la partida como abandonada. Lo llama: main (tecla 'x' en linea).
Sync_GetAbandonedBy PROTO                               ; -> EAX = COLOR_* de quien abandono
;   Lo llaman: main y Spectator_Run (despues de SYNC_ABANDONED).

; >>> INICIO CAMBIO [Lista de partidas] --------------------------------
Sync_ListGames    PROTO                                 ; -> EAX = partidas en curso (0..20), o -1 sin conexion
;   Lo llama: Spectator_Run.
Sync_GetListedGame PROTO, index:DWORD, pMoves:PTR DWORD ; -> EAX = puntero al id, o 0
;   Lo llaman: Spectator_Run y Sync_Watch.
Sync_Watch        PROTO, index:DWORD                    ; -> EAX = SYNC_OK / SYNC_OFFLINE
;   Le dice al servicio que partida mirar. Lo llama: Spectator_Run.
; <<< FIN CAMBIO [Lista de partidas] -----------------------------------

; ---- spectator_mode.asm ----
; Modo espectador: tercer cliente de solo lectura (Hito 1, diagrama
; "Modo espectador": spectator_mode -> sync_manager y ui_console).
Spectator_Run     PROTO                                 ; sigue una partida en vivo hasta 'm' o el final
;   Lo llama: main (opcion 3 del menu principal).
; <<< FIN CAMBIO [Menu principal] --------------------------------------

; ---- replay_manager.asm ----
; [CAMBIO Replay] Reproduce moves.log con navegacion entre jugadas.
Replay_Run        PROTO                                 ; navega la partida guardada; vuelve con 'm'
;   Lo llama: main (opcion 4 del menu principal).

; ---- security.asm ----
; [CAMBIO Seguridad] cifrado XOR de archivos (seccion 7 del enunciado).
Sec_EncryptFile   PROTO, pSrc:PTR BYTE, pDst:PTR BYTE   ; escribe pDst = XOR(pSrc)
Sec_DecryptFile   PROTO, pSrc:PTR BYTE, pDst:PTR BYTE   ; escribe pDst = XOR(pSrc) (simetrico)
;   Los llaman: main (cifra el historial tras cada jugada) y
;   replay_manager (descifra para reproducir).

; ---- engine_own.asm ----
; Motor propio de recomendacion (Opcion C, plan del Hito 2).
Engine_Suggest    PROTO, pBuf:PTR BYTE                  ; -> EAX = valor capturado (0 = sin captura), -1 = sin jugadas
;   Lo llama: main (comando 's').

; ---- engine_connector.asm ----
; Motor externo (Opcion B, ADR4): API en la nube via el servicio Python.
EngineConn_GetHint PROTO, pBuf:PTR BYTE, pScoreCp:PTR DWORD, pDepth:PTR DWORD ; -> EAX = 1 / 0
;   Lo llama: main (comando 's').
; <<< FIN CAMBIO [Juego en linea] --------------------------------------
