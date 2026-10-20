; =====================================================================
;  main.asm  -  Punto de entrada y ciclo principal del juego (local)
;  Modulo responsable de: inicializar el tablero y ejecutar el bucle
;  evaluar estado -> dibujar -> leer jugada -> validar -> aplicar.
;
;  Llama a:
;   - board.asm          -> Board_Init
;   - ui_console.asm     -> UI_DrawBoard, UI_ReadMove, UI_ShowMessage,
;                           UI_ShowStatus, UI_SetLastMove, UI_ChooseTheme
;   - move_validator.asm -> Game_Status, Move_Parse, Move_IsLegal, Move_Apply,
;                           Move_Format
;   - file_manager.asm   -> File_NewGame, File_RecordMove, File_SaveState
;                           [CAMBIO Historial y archivos]
;                           File_GetMoveCount, File_GetMove [CAMBIO Juego en linea]
;   - [CAMBIO Juego en linea]
;     sync_manager.asm   -> Sync_Join, Sync_GetMyColor, Sync_HasPending,
;                           Sync_Push, Sync_Poll
;     engine_own.asm     -> Engine_Suggest          [CAMBIO Motor propio]
;     engine_connector.asm -> EngineConn_GetHint    [CAMBIO Motor externo]
;
;  [CAMBIO Juego en linea] Dos modos: LOCAL (dos jugadores en la misma
;  consola, como antes) y EN LINEA (un jugador por cliente; la partida
;  se sincroniza por Firebase a traves de sync_manager).
;  [CAMBIO Menu principal] Menu principal (Local / En linea / Espectador
;  / Salir) al que se vuelve al terminar o dejar cada partida.
;     spectator_mode.asm -> Spectator_Run
;     ui_console.asm     -> UI_ChooseMode, UI_ClearLastMove,
;                           UI_MarkLastMove, UI_CheckKey
;     sync_manager.asm   -> Sync_Resign, Sync_GetAbandonedBy
;  [CAMBIO Reenvio manual] Si el envio de una jugada falla, queda
;  pendiente y el jugador la reenvia con 'r' (ya no es automatico).
; =====================================================================

INCLUDE Irvine32.inc                    ; Clrscr, Crlf, WaitMsg, Delay, exit
INCLUDE archess.inc                     ; constantes y prototipos del proyecto

WAIT_POLL_MS EQU 1000                   ; [CAMBIO Juego en linea] cada cuanto se consulta al rival

; >>> INICIO CAMBIO [Evitar cierre por Ctrl+C] -------------------------
; SetConsoleCtrlHandler (kernel32): registra un manejador de eventos de
; consola (Ctrl+C, Ctrl+Break, cierre). No esta en SmallWin.inc.
; Problema: al lanzar el servicio (cmd/start comparte la consola del
; juego), a veces llegaba una senal Ctrl+C al juego y este se cerraba con
; el codigo 0xC000013A (STATUS_CONTROL_C_EXIT). El juego se sale por el
; menu (opcion 4), no con Ctrl+C, asi que conviene ignorar esas senales.
SetConsoleCtrlHandler PROTO, HandlerRoutine:DWORD, addFlag:DWORD
; <<< FIN CAMBIO [Evitar cierre por Ctrl+C] ---------------------------

.data
moveBuf     BYTE 16 DUP(0)              ; buffer para la jugada tecleada (lo llena UI_ReadMove)
fromRow     DWORD ?                     ; fromRow..toCol: los llena Move_Parse y se
fromCol     DWORD ?                     ;   pasan a Move_IsLegal y Move_Apply
toRow       DWORD ?
toCol       DWORD ?
promo       DWORD ?                     ; letra de promocion (0 si no aplica)
gameStatus  DWORD ?                     ; ultimo resultado de Game_Status
; >>> INICIO CAMBIO [Historial y archivos] -----------------------------
moveText    BYTE MOVE_TEXT_SIZE DUP(0)  ; jugada normalizada ("e7e8q"): la arma Move_Format
saveOk      DWORD 1                     ; 1 si File_SaveState pudo escribir los archivos
msgSaveFail BYTE "Aviso: no se pudo guardar moves.log / game_state.json.",0
; <<< FIN CAMBIO [Historial y archivos] --------------------------------
; >>> INICIO CAMBIO [Aviso de historial lleno] -------------------------
historyFull DWORD 0                     ; 1 si File_RecordMove ya rechazo una jugada
msgHistFull BYTE "Aviso: historial lleno (300 jugadas): ya no se registran mas jugadas.",0
; <<< FIN CAMBIO [Aviso de historial lleno] ----------------------------

; >>> INICIO CAMBIO [Juego en linea] -----------------------------------
gameMode    DWORD MODE_LOCAL            ; MODE_LOCAL o MODE_ONLINE (lo elige el jugador)
myColor     DWORD COLOR_WHITE           ; en linea: color de este cliente
syncNotice  DWORD 0                     ; mensaje de sincronizacion a mostrar tras dibujar (0 = ninguno)
offlineShown DWORD 0                    ; 1 = ya se aviso "Conexion perdida" mientras se espera
badShown    DWORD 0                     ; 1 = ya se aviso que el estado remoto es invalido
; ---- Sugerencias (comando 's') ----
ownSug      BYTE MOVE_TEXT_SIZE DUP(0)  ; jugada del motor propio
extSug      BYTE MOVE_TEXT_SIZE DUP(0)  ; jugada del motor externo
ownValue    DWORD 0                     ; valor capturado por la jugada propia (-1 = ninguna)
extOk       DWORD 0                     ; 1 si el motor externo respondio
extScore    DWORD 0                     ; evaluacion externa (centipeones)
extDepth    DWORD 0                     ; profundidad del analisis externo
; <<< FIN CAMBIO [Juego en linea] --------------------------------------

; ---- Mensajes (se muestran con UI_ShowMessage o UI_ShowStatus) ----
titleTxt    BYTE "=== arChess 4.0 - Juego Local ===",0
; [CAMBIO Personalizacion visual] los avisos de turno mencionan la opcion 't'.
; [CAMBIO Juego en linea] y la opcion 's' (sugerencias de los dos motores).
; [CAMBIO Menu principal] 'q' (salir del programa) se reemplazo por 'm'
; (volver al menu); se sale del programa desde el menu principal.
msgTurnW    BYTE "Turno de las BLANCAS. Jugada (ej. e2e4, e7e8q), 's' = sugerencias, 't' = tema, 'm' = menu:",0
msgTurnB    BYTE "Turno de las NEGRAS.  Jugada (ej. e7e5, e2e1q), 's' = sugerencias, 't' = tema, 'm' = menu:",0
; >>> INICIO CAMBIO [Juego en linea] -----------------------------------
titleOnline BYTE "=== arChess 4.0 - Juego en linea ===",0
; [CAMBIO Menu principal] en linea se recuerdan las dos teclas nuevas.
msgYouW     BYTE "Usted juega con las BLANCAS.  'x' = abandonar,  'm' = menu (la partida queda en pausa).",0
msgYouB     BYTE "Usted juega con las NEGRAS.  'x' = abandonar,  'm' = menu (la partida queda en pausa).",0
msgNoService BYTE "Sin respuesta del servicio (archess_service.py). Reintentando... ('m' = menu)",0
msgWaiting  BYTE "Esperando la jugada del rival... ('x' = abandonar, 'm' = menu, 'r' = reenviar)",0
; [CAMBIO Reenvio manual] el aviso del diagrama de falla ofrece 'r'.
msgOffline  BYTE "Conexion perdida. Jugada guardada offline. 'r' = reenviar.",0
msgReconn   BYTE "Conexion restablecida.",0
msgRetry    BYTE "Version desactualizada: se cargo el ultimo estado y su jugada se volvio a enviar.",0
msgDrop     BYTE "Version desactualizada: su jugada ya no es legal; se cargo el ultimo estado de la partida.",0
msgRecovered BYTE "Se recupero su jugada pendiente de la sesion anterior. 'r' = reenviar.",0
; >>> INICIO CAMBIO [Reenvio manual] -----------------------------------
pushNow      DWORD 0                    ; 1 = enviar al inicio del turno (jugada recien hecha)
msgConnLost  BYTE "Conexion perdida: no se pueden recibir jugadas. Reintentando...",0
msgPendHint  BYTE "Tiene una jugada sin enviar. 'r' = reenviar.",0
msgResent    BYTE "Jugada reenviada.",0
msgEndPend   BYTE "La jugada final no se envio. 'r' = reenviar, 'm' = menu.",0
; <<< FIN CAMBIO [Reenvio manual] --------------------------------------
msgBadRemote BYTE"Aviso: el estado remoto trae una jugada invalida; no se aplico.",0
msgThinking BYTE "Consultando los motores de recomendacion...",0
; <<< FIN CAMBIO [Juego en linea] --------------------------------------
; >>> INICIO CAMBIO [Menu principal] -----------------------------------
gameAbandoned    DWORD 0                ; 1 = la partida en linea fue abandonada (se muestra tras dibujar)
msgYouResigned   BYTE "Usted abandono la partida. Gana el rival.",0
msgRivalResigned BYTE "El rival abandono la partida. Usted gana!",0
msgResignFail    BYTE "No se pudo registrar el abandono (sin conexion). Intente de nuevo.",0
; <<< FIN CAMBIO [Menu principal] --------------------------------------
; [CAMBIO Movimiento con mouse] ayuda para mover con clics (sale antes del turno).
msgMouse    BYTE "Con el mouse: clic en su pieza y luego en la casilla de destino.",0
msgBadFmt   BYTE "Formato invalido. Use origen+destino, por ejemplo e2e4.",0
msgIllegal  BYTE "Movimiento ilegal. Intente de nuevo.",0
msgCheck    BYTE ">>> JAQUE al rey en turno <<<",0
msgMateW    BYTE "JAQUE MATE. Ganan las BLANCAS!",0
msgMateB    BYTE "JAQUE MATE. Ganan las NEGRAS!",0
msgStale    BYTE "AHOGADO (tablas). La partida termina en empate.",0
; >>> INICIO CAMBIO [Tablas por material insuficiente] -----------------
; Mensaje del nuevo fin de partida cuando nadie puede dar mate.
msgInsuf    BYTE "TABLAS por material insuficiente: ningun bando puede dar mate.",0
; <<< FIN CAMBIO [Tablas por material insuficiente] --------------------
msgBye      BYTE "Hasta luego!",0      ; [CAMBIO Menu principal] (antes: "Fin del juego local...")

; >>> INICIO CAMBIO [Crear/Unirse desde el juego] ----------------------
; Submenu del modo en linea: crear (blancas, id nuevo) o unirse (negras,
; id del rival). El juego lanza el servicio Python solo (Net_StartService),
; asi no hay que abrir la terminal a mano.
onlineIdBuf BYTE GAME_ID_SIZE DUP(0)    ; id de la partida en linea
onlineColor DWORD 'w'                    ; 'w' (crear) / 'b' (unirse)
olChoice    BYTE 4 DUP(0)                ; opcion tecleada en el submenu
olTitle     BYTE "=== Juego en linea ===",0
olOptions   BYTE " 1) Crear partida nueva (usted juega BLANCAS)",0Dh,0Ah,\
                 " 2) Unirse a una partida (usted juega NEGRAS)",0Dh,0Ah,\
                 " 3) Volver al menu",0Dh,0Ah,0
olPrompt    BYTE "Opcion: ",0
olInvalid   BYTE "Opcion invalida.",0
olCreated   BYTE "Partida creada. Comparta este codigo con su rival:",0
olStarting  BYTE "Iniciando el servicio en otra ventana...",0
olEnterId   BYTE "Escriba el codigo de la partida a la que unirse: ",0
; <<< FIN CAMBIO [Crear/Unirse desde el juego] -------------------------

; >>> INICIO CAMBIO [Blitz / reloj] ------------------------------------
; Elegir partida Normal o Blitz (5 min por jugador). El reloj corre en
; UI_ReadMove; si un jugador se queda sin tiempo, pierde.
blzChoice   BYTE 4 DUP(0)
blzOptions  BYTE " 1) Normal (sin reloj)",0Dh,0Ah,\
                 " 2) Blitz (5 minutos por jugador)",0Dh,0Ah,0
blzPrompt   BYTE "Modo de tiempo: ",0
msgTimeW    BYTE "Se acabo el tiempo de las BLANCAS. Ganan las NEGRAS!",0
msgTimeB    BYTE "Se acabo el tiempo de las NEGRAS. Ganan las BLANCAS!",0
; <<< FIN CAMBIO [Blitz / reloj] ---------------------------------------

; >>> INICIO CAMBIO [Seguridad XOR] ------------------------------------
; Copia cifrada (XOR) del historial: se protege el archivo de estado en
; disco sin tocar moves.log/game_state.json (que el servicio Python lee).
secSrcLog   BYTE "moves.log",0          ; historial en texto plano
secEncFile  BYTE "partida.sec",0        ; copia cifrada del historial
; <<< FIN CAMBIO [Seguridad XOR] ---------------------------------------

.code

; >>> INICIO CAMBIO [Evitar cierre por Ctrl+C] -------------------------
; Manejador de eventos de consola. Devuelve TRUE (1) para decir "ya lo
; atendi": asi Ctrl+C y Ctrl+Break NO terminan el juego. Lo llama el
; sistema operativo (en otro hilo) cuando ocurre uno de esos eventos.
; Convencion: BOOL WINAPI (stdcall, un DWORD); el retorno va en EAX.
CtrlHandler PROC ctrlType:DWORD
    mov  eax, 1                         ; TRUE = evento manejado (no cerrar)
    ret
CtrlHandler ENDP
; <<< FIN CAMBIO [Evitar cierre por Ctrl+C] ---------------------------

main PROC                               ; punto de entrada (lo fija "END main")
    ; [CAMBIO Evitar cierre por Ctrl+C] ignorar Ctrl+C/Ctrl+Break
    INVOKE SetConsoleCtrlHandler, OFFSET CtrlHandler, TRUE
    ; >>> INICIO CAMBIO [Menu principal] -------------------------------
    ; Problema: el programa jugaba UNA partida y terminaba; no habia forma
    ; de volver a elegir modo ni de entrar como espectador.
    ; Solucion: menu principal al que se vuelve siempre (fin de partida,
    ; 'm' o abandono). Cada partida empieza desde cero: tablero, historial,
    ; resaltado y avisos. Del programa se sale con la opcion 4.
menuLoop:                               ; menu principal
    INVOKE UI_ChooseMode
    cmp  eax, MODE_EXIT
    je   quit
    cmp  eax, MODE_SPECTATOR
    jne  chkReplay
    INVOKE Spectator_Run                ; solo lectura; vuelve con 'm' o al terminar
    jmp  menuLoop
chkReplay:                              ; [CAMBIO Replay] opcion 4 del menu
    cmp  eax, MODE_REPLAY
    jne  newGame
    INVOKE Replay_Run                   ; reproduce moves.log; vuelve con 'm'
    jmp  menuLoop
newGame:                                ; partida local o en linea
    mov  gameMode, eax
    INVOKE Board_Init                   ; posicion inicial y turno de blancas
    INVOKE File_NewGame                 ; [CAMBIO Historial y archivos] historial vacio
    INVOKE UI_ClearLastMove             ; sin resaltado de la partida anterior
    mov  historyFull, 0
    mov  syncNotice, 0
    mov  offlineShown, 0
    mov  badShown, 0
    mov  gameAbandoned, 0
    mov  pushNow, 0                     ; [CAMBIO Reenvio manual]
    ; <<< FIN CAMBIO [Menu principal] ----------------------------------
    ; >>> INICIO CAMBIO [Blitz / reloj] --------------------------------
    ; Por defecto la partida no tiene reloj. En modo LOCAL se ofrece Blitz
    ; (5 min por jugador). El blitz en linea se maneja aparte (submenu).
    INVOKE UI_ClockDisable
    cmp  gameMode, MODE_LOCAL
    jne  afterBlitz                     ; solo el modo local pregunta aqui
    ; [CAMBIO Sugerencias en local] lanzar el servicio solo-sugerencias para
    ; que el motor externo ('s') funcione tambien en local.
    INVOKE Net_StartHintService
blitzAsk:                               ; elegir Normal o Blitz
    call Clrscr
    mov  edx, OFFSET blzOptions
    call WriteString
    mov  edx, OFFSET blzPrompt
    call WriteString
    mov  BYTE PTR blzChoice, 0
    lea  edx, blzChoice
    mov  ecx, 3
    call ReadString
    mov  al, BYTE PTR blzChoice
    cmp  al, '2'
    jne  afterBlitz                     ; cualquier otra opcion = Normal
    INVOKE UI_ClockReset, 300000        ; 5 minutos (300000 ms) por jugador
afterBlitz:
    ; <<< FIN CAMBIO [Blitz / reloj] -----------------------------------
    ; >>> INICIO CAMBIO [Juego en linea] -------------------------------
    ; Problema: sin interaccion en linea el proyecto no se acepta
    ; (seccion 14 del enunciado); solo existia el juego local.
    ; Solucion: el jugador elige el modo. En linea, primero se conecta a
    ; la partida (Sync_Join): recibe su color y, si la partida ya tenia
    ; jugadas (reconexion tras una caida), la reanuda donde iba. Si el
    ; servicio no responde, se avisa una vez y se reintenta cada segundo.
    cmp  gameMode, MODE_ONLINE
    jne  chooseTheme                    ; modo local: igual que antes
    ; >>> INICIO CAMBIO [Crear/Unirse desde el juego] ------------------
    ; Problema: para jugar en linea habia que abrir una terminal y correr
    ; "python archess_service.py --game ... --color ..." a mano, y ademas
    ; se caia siempre en la misma partida vieja.
    ; Solucion: un submenu decide crear (blancas, id NUEVO) o unirse
    ; (negras, id del rival) y el juego lanza el servicio solo, en esta
    ; misma carpeta (Net_StartService). El id nuevo evita reentrar a una
    ; partida ya terminada.
onlineMenu:                             ; crear o unirse
    call Clrscr
    INVOKE UI_ShowStatus, OFFSET olTitle, MSG_INFO
    call Crlf
    mov  edx, OFFSET olOptions
    call WriteString
olAsk:                                  ; pedir la opcion (repite si es invalida)
    mov  edx, OFFSET olPrompt
    call WriteString
    mov  BYTE PTR olChoice, 0
    lea  edx, olChoice
    mov  ecx, 3
    call ReadString
    mov  al, BYTE PTR olChoice
    cmp  al, '1'
    je   olCreate
    cmp  al, '2'
    je   olJoin
    cmp  al, '3'
    je   menuLoop                       ; volver al menu principal
    INVOKE UI_ShowStatus, OFFSET olInvalid, MSG_ERROR
    jmp  olAsk
olCreate:                               ; crear: elegir modo, generar codigo, blancas
    ; [CAMBIO Blitz en linea] SOLO quien crea elige Normal/Blitz; el modo
    ; viaja en el prefijo del codigo ("net-" / "netb-") para que el rival lo
    ; adopte solo al unirse (no se le pregunta nada).
    call Clrscr
    mov  edx, OFFSET blzOptions
    call WriteString
    mov  edx, OFFSET blzPrompt
    call WriteString
    mov  BYTE PTR blzChoice, 0
    lea  edx, blzChoice
    mov  ecx, 3
    call ReadString
    cmp  BYTE PTR blzChoice, '2'
    jne  olCreateNormal
    INVOKE File_MakeOnlineId, OFFSET onlineIdBuf, 1   ; codigo "netb-..." (blitz)
    INVOKE UI_ClockReset, 300000                      ; 5 minutos por jugador
    jmp  olCreateShow
olCreateNormal:                         ; partida normal (sin reloj)
    INVOKE File_MakeOnlineId, OFFSET onlineIdBuf, 0   ; codigo "net-..."
olCreateShow:                           ; mostrar el codigo para compartir (queda a la vista)
    mov  onlineColor, 'w'
    call Clrscr
    INVOKE UI_ShowStatus, OFFSET olCreated, MSG_INFO
    mov  edx, OFFSET onlineIdBuf
    call WriteString
    call Crlf
    jmp  olLaunch
olJoin:                                 ; unirse: id del rival, negras; el modo sale del codigo
    mov  edx, OFFSET olEnterId
    call WriteString
    mov  BYTE PTR onlineIdBuf, 0
    mov  edx, OFFSET onlineIdBuf
    mov  ecx, GAME_ID_SIZE - 1
    call ReadString
    cmp  BYTE PTR onlineIdBuf, 0
    je   olAsk                          ; codigo vacio: volver a preguntar
    mov  onlineColor, 'b'
    ; [CAMBIO Blitz en linea] detectar el modo por el prefijo del codigo:
    ; "net-" -> normal (4to caracter '-');  "netb-" -> blitz (4to caracter 'b').
    cmp  BYTE PTR onlineIdBuf+3, 'b'
    jne  olLaunch
    INVOKE UI_ClockReset, 300000        ; el codigo indica blitz
olLaunch:                               ; lanzar el servicio en esta carpeta (sin borrar el codigo)
    INVOKE Net_StartService, OFFSET onlineIdBuf, onlineColor
    INVOKE UI_ShowStatus, OFFSET olStarting, MSG_INFO
    call WaitMsg                        ; el usuario lee el codigo; da tiempo al servicio
    ; <<< FIN CAMBIO [Crear/Unirse desde el juego] --------------------
joinLoop:                               ; intento de conectarse a la partida
    INVOKE Sync_Join
    cmp  eax, SYNC_OK
    je   joined
    cmp  eax, SYNC_RECOVERED
    je   joinedRecovered
    cmp  eax, SYNC_BADREMOTE
    je   joinedBad
    cmp  eax, SYNC_ABANDONED
    je   joinedAbandoned                ; [CAMBIO Menu principal] partida ya abandonada
    cmp  offlineShown, 1                ; SYNC_OFFLINE: avisar una sola vez
    je   joinWait
    INVOKE UI_ShowStatus, OFFSET msgNoService, MSG_WARN
    mov  offlineShown, 1
joinWait:                               ; esperar y reintentar
    INVOKE UI_CheckKey                  ; [CAMBIO Menu principal] 'm' = dejar de intentar
    cmp  eax, 'm'
    je   menuLoop
    mov  eax, WAIT_POLL_MS
    call Delay
    jmp  joinLoop
joinedAbandoned:                        ; [CAMBIO Menu principal] no se puede seguir jugando:
    mov  gameAbandoned, 1               ;   se muestra el tablero y luego el resultado
    jmp  joined
joinedRecovered:                        ; habia una jugada propia sin enviar: se recupero
    mov  syncNotice, OFFSET msgRecovered
    jmp  joined
joinedBad:                              ; conectado, pero el estado remoto no es valido
    mov  syncNotice, OFFSET msgBadRemote
joined:                               ; conectado: ya se sabe el color
    mov  offlineShown, 0
    INVOKE Sync_GetMyColor
    mov  myColor, eax
    INVOKE UI_MarkLastMove            ; si se reanudo, resaltar la ultima jugada
chooseTheme:                            ; elegir el tema (ambos modos)
    ; <<< FIN CAMBIO [Juego en linea] ----------------------------------
    ; >>> INICIO CAMBIO [Personalizacion visual] -----------------------
    INVOKE UI_ChooseTheme               ; el jugador elige el tema antes de empezar
    ; <<< FIN CAMBIO [Personalizacion visual] --------------------------

gameLoop:                               ; inicio de cada turno; se vuelve aqui tras
                                        ; una jugada aplicada o un error del usuario
    call Clrscr
    ; >>> INICIO CAMBIO [Personalizacion visual] -----------------------
    ; Problema: el estado se evaluaba DESPUES de dibujar, asi que el
    ; tablero no podia saber si habia que pintar al rey en jaque.
    ; Solucion: primero Game_Status y luego UI_DrawBoard, pasandole
    ; showCheck = 1 cuando hay jaque o jaque mate. El titulo sale con el
    ; color de informacion del tema (UI_ShowStatus con MSG_INFO).
    ; >>> INICIO CAMBIO [Juego en linea] -------------------------------
    ; En linea: otro titulo y el color que le toco a este cliente.
    cmp  gameMode, MODE_ONLINE
    je   titleOnlineMode
    INVOKE UI_ShowStatus, OFFSET titleTxt, MSG_INFO
    jmp  titleShown
titleOnlineMode:                        ; titulo del modo en linea
    INVOKE UI_ShowStatus, OFFSET titleOnline, MSG_INFO
    cmp  myColor, COLOR_WHITE
    jne  showYouBlack
    INVOKE UI_ShowMessage, OFFSET msgYouW
    jmp  titleShown
showYouBlack:                           ; este cliente juega con negras
    INVOKE UI_ShowMessage, OFFSET msgYouB
titleShown:                             ; titulo listo
    ; <<< FIN CAMBIO [Juego en linea] ----------------------------------

    ; --- evaluar la situacion del jugador en turno ---
    movzx eax, sideToMove
    INVOKE Game_Status, eax             ; EAX = GS_* (ver archess.inc)
    mov  gameStatus, eax

    ; >>> INICIO CAMBIO [Historial y archivos] -------------------------
    ; Problema: la partida no quedaba guardada en ningun lado (ni moves.log
    ; ni game_state.json), y sin esos archivos no hay replay ni sync.
    ; Solucion: una vez por turno, ya con el estado calculado, se escriben
    ; ambos archivos. Asi siempre coinciden con lo que se ve en pantalla
    ; (tambien el mate o las tablas quedan registrados al terminar).
    INVOKE File_SaveState, gameStatus   ; EAX = 1 si se pudo escribir
    mov  saveOk, eax
    ; [CAMBIO Seguridad XOR] guardar una copia CIFRADA del historial
    INVOKE Sec_EncryptFile, OFFSET secSrcLog, OFFSET secEncFile
    ; <<< FIN CAMBIO [Historial y archivos] ----------------------------

    ; >>> INICIO CAMBIO [Juego en linea] -------------------------------
    ; Diagrama de secuencia (jugada normal): la jugada ya se valido y
    ; aplico localmente y el estado ya esta en los archivos; ahora se
    ; envia con su version. Tambien se envia el estado final (mate o
    ; tablas), por eso va antes de revisar el fin de partida.
    cmp  gameMode, MODE_ONLINE
    jne  pushDone
    cmp  gameAbandoned, 1               ; [CAMBIO Menu principal] abandonada: nada que enviar
    je   pushDone
    ; >>> INICIO CAMBIO [Reenvio manual] -------------------------------
    ; Solo se envia automaticamente la jugada RECIEN hecha (pushNow = 1).
    ; Si ese envio falla, la jugada queda pendiente y ya no se reenvia
    ; sola: el jugador la reenvia con 'r'.
    cmp  pushNow, 1
    jne  pushDone                       ; no hay jugada nueva que enviar
    mov  pushNow, 0
    ; <<< FIN CAMBIO [Reenvio manual] ----------------------------------
    INVOKE Sync_Push
    cmp  eax, SYNC_OFFLINE
    je   pushOffline
    cmp  eax, SYNC_CONFLICT_RETRY
    je   pushRetry
    cmp  eax, SYNC_CONFLICT_DROP
    je   pushDrop
    cmp  eax, SYNC_ABANDONED
    je   gotAbandoned                   ; [CAMBIO Menu principal] el rival ya habia abandonado
    cmp  eax, SYNC_BADREMOTE
    jne  pushDone                       ; SYNC_OK: aceptada
    mov  syncNotice, OFFSET msgBadRemote
    jmp  pushDone
pushOffline:                            ; timeout: la jugada queda pendiente (diagrama de falla)
    mov  syncNotice, OFFSET msgOffline
    mov  offlineShown, 1                ; ya avisado: la espera no lo repite
    jmp  pushDone
pushRetry:                              ; conflicto: jugada revalidada y aplicada otra vez
    mov  syncNotice, OFFSET msgRetry
    mov  pushNow, 1                     ; [CAMBIO Reenvio manual] el diagrama de conflicto reintenta solo
    INVOKE UI_MarkLastMove
    jmp  gameLoop                       ; guardar y enviar con la version nueva
pushDrop:                               ; conflicto: la jugada ya no es legal
    mov  syncNotice, OFFSET msgDrop
    INVOKE UI_MarkLastMove
    jmp  gameLoop                       ; redibujar con el estado remoto
pushDone:                               ; envio resuelto
    mov  eax, gameStatus                ; recuperar el estado (EAX se perdio)
    ; <<< FIN CAMBIO [Juego en linea] ----------------------------------

    mov  ebx, 0                         ; EBX = showCheck (0 = no pintar jaque)
    cmp  eax, GS_CHECK
    je   markCheck
    cmp  eax, GS_CHECKMATE
    jne  drawBoard
markCheck:                              ; hay jaque (o mate): pintar al rey
    mov  ebx, 1
drawBoard:                              ; EBX ya indica si se pinta el jaque
    INVOKE UI_DrawBoard, ebx
    call Crlf
    ; >>> INICIO CAMBIO [Historial y archivos] -------------------------
    cmp  saveOk, 0
    jne  saveReported                   ; se guardo bien: nada que avisar
    INVOKE UI_ShowStatus, OFFSET msgSaveFail, MSG_WARN
saveReported:                           ; aviso de guardado ya resuelto
    ; <<< FIN CAMBIO [Historial y archivos] ----------------------------
    ; >>> INICIO CAMBIO [Aviso de historial lleno] ---------------------
    cmp  historyFull, 0
    je   histReported                   ; el historial todavia tiene espacio
    INVOKE UI_ShowStatus, OFFSET msgHistFull, MSG_WARN
histReported:                           ; aviso de historial ya resuelto
    ; <<< FIN CAMBIO [Aviso de historial lleno] ------------------------
    ; >>> INICIO CAMBIO [Juego en linea] -------------------------------
    cmp  syncNotice, 0
    je   noticeShown                    ; no hay aviso de sincronizacion
    INVOKE UI_ShowStatus, syncNotice, MSG_WARN
    mov  syncNotice, 0                  ; cada aviso se muestra una vez
noticeShown:                            ; aviso de sincronizacion ya resuelto
    ; <<< FIN CAMBIO [Juego en linea] ----------------------------------
    cmp  gameAbandoned, 1               ; [CAMBIO Menu principal] tablero al dia: mostrar
    je   onAbandoned                    ;   el resultado del abandono
    mov  eax, gameStatus                ; recuperar el estado para decidir
    ; <<< FIN CAMBIO [Personalizacion visual] --------------------------
    cmp  eax, GS_CHECKMATE
    je   onCheckmate
    cmp  eax, GS_STALEMATE
    je   onStalemate
    ; >>> INICIO CAMBIO [Tablas por material insuficiente] -------------
    ; Nuevo fin de partida: si Game_Status detecta que nadie puede dar
    ; mate (ej. rey vs rey), se termina en tablas en vez de seguir sin fin.
    cmp  eax, GS_INSUFFICIENT
    je   onInsufficient
    ; <<< FIN CAMBIO [Tablas por material insuficiente] ----------------

    ; >>> INICIO CAMBIO [Juego en linea] -------------------------------
    ; En linea, si el turno es del rival, este cliente no lee jugadas:
    ; consulta cada WAIT_POLL_MS si el rival ya jugo (Sync_Poll). Si se
    ; cae la conexion, se avisa una vez y se sigue consultando.
    ; [CAMBIO Reenvio manual] Una jugada pendiente ya no se reenvia sola:
    ; se reenvia cuando el jugador presiona 'r'.
    cmp  gameMode, MODE_ONLINE
    jne  myTurn
    movzx eax, sideToMove
    cmp  eax, myColor
    je   myTurn                         ; le toca a este cliente
    INVOKE UI_ShowMessage, OFFSET msgWaiting
    mov  badShown, 0                    ; (offlineShown sigue como quedo al enviar)
    INVOKE UI_ClockStartTurn           ; [CAMBIO Blitz en linea] arranca el reloj del rival
waitLoop:                               ; consulta al rival
    INVOKE Sync_Poll
    cmp  eax, SYNC_NEWMOVES
    je   waitNewMoves
    cmp  eax, SYNC_OFFLINE
    je   waitOffline
    cmp  eax, SYNC_BADREMOTE
    je   waitBad
    cmp  eax, SYNC_CONFLICT_RETRY
    je   waitRetry
    cmp  eax, SYNC_CONFLICT_DROP
    je   waitDrop
    cmp  eax, SYNC_ABANDONED
    je   gotAbandoned                   ; [CAMBIO Menu principal] el rival abandono
    cmp  offlineShown, 1                ; SYNC_NOCHANGE (o SYNC_OK): hay conexion
    jne  waitPause
    INVOKE UI_ShowStatus, OFFSET msgReconn, MSG_INFO  ; se habia perdido: avisar que volvio
    mov  offlineShown, 0
    ; [CAMBIO Reenvio manual] si quedo una jugada sin enviar, recordarlo
    INVOKE Sync_HasPending
    cmp  eax, 1
    jne  waitPause
    INVOKE UI_ShowStatus, OFFSET msgPendHint, MSG_WARN
    jmp  waitPause
waitOffline:                            ; sin conexion: avisar una sola vez
    cmp  offlineShown, 1
    je   waitPause
    INVOKE UI_ShowStatus, OFFSET msgConnLost, MSG_WARN ; [CAMBIO Reenvio manual] (consultar, no enviar)
    mov  offlineShown, 1
    jmp  waitPause
waitBad:                                ; estado remoto invalido: avisar una sola vez
    cmp  badShown, 1
    je   waitPause
    INVOKE UI_ShowStatus, OFFSET msgBadRemote, MSG_WARN
    mov  badShown, 1
waitPause:                              ; esperar antes de volver a consultar
    INVOKE UI_ClockRefresh             ; [CAMBIO Blitz en linea] muestra el reloj del rival corriendo
    ; >>> INICIO CAMBIO [Menu principal] -------------------------------
    ; Mientras espera, este cliente no lee jugadas, pero si las dos
    ; teclas: 'x' abandona y 'm' vuelve al menu (la partida queda en pausa).
    INVOKE UI_CheckKey
    cmp  eax, 'x'
    je   resign
    cmp  eax, 'm'
    je   menuLoop
    ; <<< FIN CAMBIO [Menu principal] ----------------------------------
    cmp  eax, 'r'
    je   resend                         ; [CAMBIO Reenvio manual]
waitDelay:                              ; pausa entre consultas
    mov  eax, WAIT_POLL_MS
    call Delay
    jmp  waitLoop
    ; >>> INICIO CAMBIO [Reenvio manual] -------------------------------
    ; Problema: la jugada pendiente se reenviaba sola en cada consulta.
    ; Solucion: se reenvia solo cuando el jugador presiona 'r' (diagrama
    ; de falla del Hito 2: "Conexion perdida. Jugada guardada offline").
resend:                                 ; el jugador pidio reenviar
    INVOKE Sync_HasPending
    cmp  eax, 1
    jne  waitDelay                      ; no hay nada pendiente
    INVOKE Sync_Push
    cmp  eax, SYNC_OK
    je   resendOk
    cmp  eax, SYNC_CONFLICT_RETRY
    je   waitRetry
    cmp  eax, SYNC_CONFLICT_DROP
    je   waitDrop
    cmp  eax, SYNC_ABANDONED
    je   gotAbandoned
    cmp  eax, SYNC_BADREMOTE
    je   waitBad
    INVOKE UI_ShowStatus, OFFSET msgOffline, MSG_WARN ; SYNC_OFFLINE: sigue pendiente
    mov  offlineShown, 1
    jmp  waitDelay
resendOk:                               ; Firebase ya tiene la jugada
    INVOKE UI_ShowStatus, OFFSET msgResent, MSG_INFO
    mov  offlineShown, 0
    jmp  waitDelay
    ; <<< FIN CAMBIO [Reenvio manual] ----------------------------------
waitRetry:                              ; conflicto al reenviar: jugada revalidada
    mov  syncNotice, OFFSET msgRetry
    mov  pushNow, 1                     ; [CAMBIO Reenvio manual] se envia con la version nueva
    jmp  waitNewMoves
waitDrop:                               ; conflicto al reenviar: jugada descartada
    mov  syncNotice, OFFSET msgDrop
waitNewMoves:                           ; el tablero cambio: redibujar
    mov  offlineShown, 0                ; si llego algo, hay conexion
    ; [CAMBIO Blitz en linea] cobrar al rival el tiempo que tardo en jugar
    mov  eax, myColor
    cmp  eax, COLOR_WHITE
    jne  wnm_oppWhite
    INVOKE UI_ClockCommitColor, COLOR_BLACK   ; soy blancas -> el rival es negras
    jmp  wnm_marked
wnm_oppWhite:                           ; soy negras -> el rival es blancas
    INVOKE UI_ClockCommitColor, COLOR_WHITE
wnm_marked:
    INVOKE UI_MarkLastMove
    jmp  gameLoop
myTurn:                                 ; turno de este cliente (o modo local)
    ; <<< FIN CAMBIO [Juego en linea] ----------------------------------
    INVOKE UI_ShowMessage, OFFSET msgMouse  ; [CAMBIO Movimiento con mouse] como mover con clics

    ; --- mostrar de quien es el turno ---
    movzx eax, sideToMove
    cmp  eax, COLOR_WHITE
    jne  showBlack
    INVOKE UI_ShowMessage, OFFSET msgTurnW
    jmp  afterTurn
showBlack:                              ; turno de las negras
    INVOKE UI_ShowMessage, OFFSET msgTurnB
afterTurn:                              ; ya se mostro de quien es el turno
    ; --- si el rey esta en jaque, avisarlo ---
    cmp  gameStatus, GS_CHECK
    jne  readMove
    INVOKE UI_ShowStatus, OFFSET msgCheck, MSG_WARN   ; [CAMBIO Personalizacion visual] aviso en color

readMove:                               ; leer y procesar la jugada del usuario
    ; [CAMBIO Movimiento con mouse] UI_ReadMove acepta teclado o clics; en
    ; ambos casos deja el mismo texto ("e2e4") en moveBuf.
    INVOKE UI_ReadMove, OFFSET moveBuf
    ; >>> INICIO CAMBIO [Blitz / reloj] --------------------------------
    cmp  eax, UI_TIMEOUT                 ; el reloj del jugador en turno llego a 0
    je   onFlagFall
    ; <<< FIN CAMBIO [Blitz / reloj] -----------------------------------

    ; >>> INICIO CAMBIO [Menu principal] -------------------------------
    ; Antes 'q' cerraba el programa. Ahora: 'm' = volver al menu (en
    ; linea la partida queda en pausa; en local se descarta) y 'x' =
    ; abandonar (solo en linea). Ninguna es una columna valida.
    movzx eax, BYTE PTR moveBuf         ; primer caracter tecleado
    cmp  al, 'm'
    je   menuLoop
    cmp  al, 'M'
    je   menuLoop
    cmp  al, 'x'
    je   resign
    cmp  al, 'X'
    je   resign
    ; <<< FIN CAMBIO [Menu principal] ----------------------------------
    ; >>> INICIO CAMBIO [Personalizacion visual] -----------------------
    ; 't' o 'T' abre el menu de temas en plena partida (no es una columna
    ; valida, asi que no choca con ninguna jugada).
    cmp  al, 't'
    je   changeTheme
    cmp  al, 'T'
    je   changeTheme
    ; <<< FIN CAMBIO [Personalizacion visual] --------------------------
    ; [CAMBIO Juego en linea] 's' o 'S' = sugerencias de los dos motores
    ; ('s' tampoco es una columna valida).
    cmp  al, 's'
    je   suggest
    cmp  al, 'S'
    je   suggest

    ; --- interpretar la jugada ---
    INVOKE Move_Parse, OFFSET moveBuf, OFFSET fromRow, OFFSET fromCol, \
                       OFFSET toRow, OFFSET toCol, OFFSET promo
    cmp  eax, 1
    jne  badFormat

    ; --- validar (legalidad completa, incluida la seguridad del rey) ---
    INVOKE Move_IsLegal, fromRow, fromCol, toRow, toCol, promo
    cmp  eax, 1
    jne  illegalMove

    ; >>> INICIO CAMBIO [Historial y archivos] -------------------------
    ; El texto de la jugada se arma ANTES de aplicarla: Move_Format mira
    ; la pieza en el origen para saber si es una promocion ("e7e8q").
    INVOKE Move_Format, fromRow, fromCol, toRow, toCol, promo, OFFSET moveText
    ; <<< FIN CAMBIO [Historial y archivos] ----------------------------

    ; --- aplicar y continuar ---
    INVOKE Move_Apply, fromRow, fromCol, toRow, toCol, promo
    ; [CAMBIO Historial y archivos] registrar la jugada (se guarda en disco
    ; en el siguiente File_SaveState, al inicio del proximo turno)
    INVOKE File_RecordMove, OFFSET moveText
    ; >>> INICIO CAMBIO [Aviso de historial lleno] ---------------------
    ; Problema: si el historial se llena (mas de 300 jugadas), File_RecordMove
    ; devuelve 0 y antes ese resultado se ignoraba: la partida seguia, pero
    ; moves.log, el panel de historial y "version" quedaban congelados sin
    ; que nadie se enterara.
    ; Solucion: se guarda el resultado y, si fallo, se avisa en cada turno.
    cmp  eax, 1
    je   recorded                       ; jugada registrada: todo normal
    mov  historyFull, 1                 ; ya no hay espacio: avisar
recorded:                               ; resultado del registro ya revisado
    ; <<< FIN CAMBIO [Aviso de historial lleno] ------------------------
    ; [CAMBIO Personalizacion visual] recordar la jugada para resaltarla
    INVOKE UI_SetLastMove, fromRow, fromCol, toRow, toCol
    mov  pushNow, 1                     ; [CAMBIO Reenvio manual] en linea: enviarla al guardar el turno
    jmp  gameLoop                       ; siguiente turno (Move_Apply ya cambio el turno)

badFormat:                              ; Move_Parse rechazo el texto tecleado
    INVOKE UI_ShowStatus, OFFSET msgBadFmt, MSG_ERROR    ; [CAMBIO] error en color
    call WaitMsg                        ; pausa "Presione una tecla..."
    jmp  gameLoop                       ; repite el mismo turno

illegalMove:                            ; formato valido, pero Move_IsLegal la rechazo
    INVOKE UI_ShowStatus, OFFSET msgIllegal, MSG_ERROR   ; [CAMBIO] error en color
    call WaitMsg
    jmp  gameLoop                       ; repite el mismo turno

; >>> INICIO CAMBIO [Personalizacion visual] ---------------------------
changeTheme:                            ; el jugador escribio 't'
    INVOKE UI_ChooseTheme
    jmp  gameLoop                       ; redibuja con el tema nuevo (mismo turno)
; <<< FIN CAMBIO [Personalizacion visual] ------------------------------

; >>> INICIO CAMBIO [Juego en linea] -----------------------------------
; Seccion 2.4: comparar la recomendacion del motor propio (Opcion C) con
; la del motor externo (Opcion B). Si el externo no responde a tiempo se
; informa y el juego sigue. Luego se vuelve a pedir la jugada.
suggest:                                ; el jugador escribio 's'
    INVOKE UI_ShowMessage, OFFSET msgThinking
    INVOKE Engine_Suggest, OFFSET ownSug            ; [CAMBIO Motor propio]
    mov  ownValue, eax
    INVOKE EngineConn_GetHint, OFFSET extSug, OFFSET extScore, OFFSET extDepth ; [CAMBIO Motor externo]
    mov  extOk, eax
    INVOKE UI_ShowSuggestions, OFFSET ownSug, ownValue, OFFSET extSug, \
                               extOk, extScore, extDepth
    jmp  readMove                       ; mismo turno: leer la jugada
; <<< FIN CAMBIO [Juego en linea] --------------------------------------

; --- fin de partida: el jugador en turno esta mateado (gana el otro) ---
; [CAMBIO Personalizacion visual] los mensajes de fin usan MSG_END (color).
onCheckmate:                            ; Game_Status devolvio GS_CHECKMATE
    movzx eax, sideToMove
    cmp  eax, COLOR_WHITE
    je   mateWhiteMated                 ; blancas en turno y sin salida
    INVOKE UI_ShowStatus, OFFSET msgMateW, MSG_END   ; negras mateadas -> ganan blancas
    jmp  endGame
mateWhiteMated:                         ; las blancas estan mateadas
    INVOKE UI_ShowStatus, OFFSET msgMateB, MSG_END   ; blancas mateadas -> ganan negras
    jmp  endGame

onStalemate:                            ; Game_Status devolvio GS_STALEMATE
    INVOKE UI_ShowStatus, OFFSET msgStale, MSG_END
    jmp  endGame

; >>> INICIO CAMBIO [Blitz / reloj] fin por tiempo ---------------------
onFlagFall:                             ; el reloj del jugador en turno llego a 0
    ; [CAMBIO Blitz en linea] en linea, avisar al rival (perdi por tiempo)
    ; con el mismo mecanismo de abandono: el rival lo vera y gana.
    cmp  gameMode, MODE_ONLINE
    jne  ff_show
    INVOKE Sync_Resign
ff_show:                                ; mostrar quien se quedo sin tiempo
    movzx eax, sideToMove
    cmp  eax, COLOR_WHITE
    je   flagWhite
    INVOKE UI_ShowStatus, OFFSET msgTimeB, MSG_END   ; negras sin tiempo -> ganan blancas
    jmp  flagEnd
flagWhite:                              ; a las blancas se les acabo el tiempo
    INVOKE UI_ShowStatus, OFFSET msgTimeW, MSG_END   ; -> ganan negras
flagEnd:                                ; mostrar el resultado y volver al menu
    call WaitMsg
    jmp  menuLoop
; <<< FIN CAMBIO [Blitz / reloj] ---------------------------------------

; >>> INICIO CAMBIO [Tablas por material insuficiente] -----------------
onInsufficient:                         ; Game_Status devolvio GS_INSUFFICIENT
    INVOKE UI_ShowStatus, OFFSET msgInsuf, MSG_END
    jmp  endGame
; <<< FIN CAMBIO [Tablas por material insuficiente] --------------------

endGame:                                ; pausa para leer el resultado antes de salir
    ; >>> INICIO CAMBIO [Juego en linea] -------------------------------
    ; Si la jugada final no se pudo enviar (sin conexion), el rival nunca
    ; veria el final: se avisa y [CAMBIO Reenvio manual] el jugador la
    ; reenvia con 'r' (o vuelve al menu con 'm'; queda guardada offline).
    cmp  gameMode, MODE_ONLINE
    jne  endPause
    INVOKE Sync_HasPending
    cmp  eax, 1
    jne  endPause                       ; la jugada final ya esta en Firebase
    INVOKE UI_ShowStatus, OFFSET msgEndPend, MSG_WARN
endKey:                                 ; esperar 'r' o 'm'
    INVOKE UI_CheckKey
    cmp  eax, 'm'
    je   menuLoop
    cmp  eax, 'r'
    je   endResend
    mov  eax, 100
    call Delay
    jmp  endKey
endResend:                              ; reenviar la jugada final
    INVOKE Sync_Push
    cmp  eax, SYNC_OK
    je   endResent
    cmp  eax, SYNC_CONFLICT_RETRY
    je   pushRetry                      ; conflicto: se trata igual que en el turno
    cmp  eax, SYNC_CONFLICT_DROP
    je   pushDrop
    cmp  eax, SYNC_ABANDONED
    je   gotAbandoned                   ; [CAMBIO Menu principal]
    INVOKE UI_ShowStatus, OFFSET msgEndPend, MSG_WARN ; sigue sin conexion
    jmp  endKey
endResent:                              ; ya enviada
    INVOKE UI_ShowStatus, OFFSET msgResent, MSG_INFO
endPause:                               ; resultado a la vista
    ; <<< FIN CAMBIO [Juego en linea] ----------------------------------
    call WaitMsg
    jmp  menuLoop                       ; [CAMBIO Menu principal] (antes: salia del programa)

; >>> INICIO CAMBIO [Menu principal] -----------------------------------
; ---- Abandonar ('x', solo en linea) ----
resign:                                 ; el jugador escribio 'x'
    cmp  gameMode, MODE_ONLINE
    jne  badFormat                      ; en local no existe: se toma como texto invalido
    INVOKE Sync_Resign
    cmp  eax, SYNC_OK
    jne  resignFail
    INVOKE UI_ShowStatus, OFFSET msgYouResigned, MSG_END
    jmp  endPause
resignFail:                             ; sin conexion: la partida sigue
    INVOKE UI_ShowStatus, OFFSET msgResignFail, MSG_ERROR
    call WaitMsg
    jmp  gameLoop

; ---- La partida en linea fue abandonada (SYNC_ABANDONED) ----
; Primero se redibuja (las jugadas pudieron llegar junto con el
; abandono) y, ya con el tablero al dia, se muestra el resultado.
gotAbandoned:                           ; se detecto el abandono
    mov  gameAbandoned, 1
    INVOKE UI_MarkLastMove
    jmp  gameLoop
onAbandoned:                            ; ¿quien abandono?
    INVOKE Sync_GetAbandonedBy
    cmp  eax, myColor
    je   abandonedByMe
    INVOKE UI_ShowStatus, OFFSET msgRivalResigned, MSG_END
    jmp  endPause
abandonedByMe:                          ; este cliente la habia abandonado antes
    INVOKE UI_ShowStatus, OFFSET msgYouResigned, MSG_END
    jmp  endPause
; <<< FIN CAMBIO [Menu principal] --------------------------------------

quit:                                   ; [CAMBIO Menu principal] opcion "Salir" del menu
    INVOKE UI_ShowMessage, OFFSET msgBye
    exit                                ; macro de Irvine: termina el proceso
main ENDP
; [CAMBIO Menu principal] Main_MarkLastMove se movio a ui_console.asm
; como UI_MarkLastMove (ahora tambien lo usa el modo espectador).

END main
