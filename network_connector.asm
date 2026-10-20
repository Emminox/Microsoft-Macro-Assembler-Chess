; =====================================================================
;  network_connector.asm  -  Capa de red hacia los servicios externos
;  [CAMBIO Juego en linea] modulo nuevo.
;
;  MASM no tiene HTTP (ADR2): la comunicacion con Firebase y con la API
;  del motor externo la hace el servicio Python. Este modulo es el unico
;  que habla con ese servicio, por medio de dos archivos:
;    net_request.json  (MASM -> Python): {"id": 12345, "op": "push"}
;    net_response.json (Python -> MASM): {"id": 12345, "result": "ok", ...}
;  Operaciones: "join", "push", "pull", "resign", [CAMBIO Lista de
;  partidas] "list" y "watch" (sync_manager) y "hint" (engine_connector).
;  Cada solicitud lleva un "id" nuevo; una respuesta solo cuenta si trae
;  ese mismo id (asi no se confunde con una respuesta vieja). Si no llega
;  a tiempo -> NET_FAIL (timeout), como en el diagrama de secuencia de
;  falla del Hito 2.
;
;  Quien usa este modulo: sync_manager.asm y engine_connector.asm.
;  Llama a: file_manager.asm (File_WriteNetRequest, File_ReadText,
;  File_JsonGetInt, File_JsonGetStr) e Irvine32 (GetMseconds, Delay,
;  Str_compare).
; =====================================================================

INCLUDE Irvine32.inc
INCLUDE archess.inc

PUBLIC Net_Request, Net_GetResponse
PUBLIC Net_StartService                 ; [CAMBIO Crear/Unirse desde el juego]
PUBLIC Net_StartHintService             ; [CAMBIO Sugerencias en local]

; WinExec (kernel32): lanza un comando. Se usa para abrir el servicio
; Python en su propia ventana sin tener que usar la terminal a mano.
; No esta en SmallWin.inc, por eso se declara aqui. kernel32.lib (que ya
; enlaza el proyecto) provee la implementacion.
WinExec PROTO, lpCmdLine:PTR BYTE, uCmdShow:DWORD

NET_POLL_MS    EQU 50                   ; cada cuanto se revisa si llego la respuesta
MS_PER_DAY     EQU 86400000             ; GetMseconds vuelve a 0 a medianoche
RESP_BUF_SIZE  EQU 512                  ; las respuestas son JSON cortos

.data
respFile    BYTE "net_response.json",0
respBuf     BYTE RESP_BUF_SIZE DUP(0)   ; texto de la ultima respuesta valida
requestId   DWORD 0                     ; id de la ultima solicitud (0 = ninguna aun)
respId      DWORD 0                     ; "id" leido de la respuesta
resultText  BYTE 12 DUP(0)              ; "result" leido de la respuesta
keyId       BYTE "id",0
keyResult   BYTE "result",0
resOk       BYTE "ok",0
resOutdated BYTE "outdated",0

; >>> INICIO CAMBIO [Crear/Unirse desde el juego] ----------------------
; Comando que lanza el servicio en una ventana aparte. Se usa comillas
; simples para poder incluir las comillas dobles del titulo de 'start'.
; La URL de Firebase del equipo queda como valor por defecto aqui.
; svcCmd se arma en Net_StartService: prefijo + gameId + " --color " + w/b.
;
; IMPORTANTE: primero se CIERRA cualquier servicio anterior (taskkill por el
; titulo de su ventana "arChess service"). Si no, al empezar una segunda
; partida quedaban DOS servicios en la misma carpeta peleando por
; net_request/net_response.json (timeouts, "entra a la partida vieja",
; errores). Con esto siempre corre uno solo. Luego 'start' abre el nuevo.
svcPrefix   BYTE 'cmd /c taskkill /F /FI "WINDOWTITLE eq arChess service*" >nul 2>&1 & start "arChess service" py archess_service.py --db https://TU-PROYECTO-default-rtdb.firebaseio.com --game ',0
svcColorOpt BYTE " --color ",0
svcCmd      BYTE 400 DUP(0)             ; linea de comando final (se arma en tiempo de ejecucion)
; [CAMBIO Sugerencias en local] servicio SOLO-sugerencias (sin --db): en el
; modo local no hay Firebase, pero el motor externo ('s') igual funciona
; porque el servicio atiende "hint" con la API en la nube. Tambien cierra
; el anterior para no apilar.
svcHintCmd  BYTE 'cmd /c taskkill /F /FI "WINDOWTITLE eq arChess service*" >nul 2>&1 & start "arChess service" py archess_service.py',0
; <<< FIN CAMBIO [Crear/Unirse desde el juego] -------------------------

.code

; ---------------------------------------------------------------------
;  Net_Request(pOpName, pArg, timeoutMs)  ->  EAX = NET_OK / NET_OUTDATED / NET_FAIL
;  [CAMBIO Lista de partidas] pArg: argumento de la operacion (ej. el id
;  de la partida a mirar) o 0 si no lleva.
;  Escribe la solicitud y espera la respuesta con el mismo id, revisando
;  cada NET_POLL_MS. Si pasan timeoutMs milisegundos sin respuesta (el
;  servicio no esta corriendo o no hay Internet) retorna NET_FAIL.
;  La respuesta queda en respBuf para leer sus otros campos
;  (Net_GetResponse).
;  Lo llaman: Sync_Join, Sync_Push, Sync_Pull, Sync_Resign,
;  Sync_ListGames, Sync_Watch y EngineConn_GetHint.
; ---------------------------------------------------------------------
Net_Request PROC, pOpName:PTR BYTE, pArg:PTR BYTE, timeoutMs:DWORD
    LOCAL startMs:DWORD                 ; hora (ms) en que se envio la solicitud

    ; ---- id nuevo: el primero sale de la hora, para no repetir el de
    ;      una ejecucion anterior que el servicio ya atendio ----
    cmp  requestId, 0
    jne  nr_nextId
    call GetMseconds                    ; EAX = milisegundos desde medianoche
    mov  requestId, eax
nr_nextId:                              ; cada solicitud usa el siguiente numero
    inc  requestId

    INVOKE File_WriteNetRequest, requestId, pOpName, pArg
    cmp  eax, 1
    jne  nr_fail                        ; no se pudo escribir la solicitud
    call GetMseconds
    mov  startMs, eax

nr_poll:                                ; ¿ya respondio el servicio?
    mov  eax, NET_POLL_MS
    call Delay
    INVOKE File_ReadText, OFFSET respFile, OFFSET respBuf, RESP_BUF_SIZE
    cmp  eax, 0
    jle  nr_checkTime                   ; no existe todavia (-1) o esta vacio
    INVOKE File_JsonGetInt, OFFSET respBuf, OFFSET keyId, OFFSET respId
    cmp  eax, 1
    jne  nr_checkTime                   ; incompleta: se revisa otra vez
    mov  eax, respId
    cmp  eax, requestId
    je   nr_answered                    ; es la respuesta a ESTA solicitud

nr_checkTime:                           ; sin respuesta: ¿se acabo el tiempo?
    call GetMseconds
    sub  eax, startMs                   ; EAX = milisegundos transcurridos
    jns  nr_elapsed
    add  eax, MS_PER_DAY                ; paso la medianoche: corregir
nr_elapsed:                             ; EAX = tiempo transcurrido
    cmp  eax, timeoutMs
    jb   nr_poll                        ; todavia hay tiempo
    jmp  nr_fail                        ; timeout

nr_answered:                            ; leer el resultado
    INVOKE File_JsonGetStr, OFFSET respBuf, OFFSET keyResult, \
                            OFFSET resultText, SIZEOF resultText
    INVOKE Str_compare, OFFSET resultText, OFFSET resOk
    je   nr_ok
    INVOKE Str_compare, OFFSET resultText, OFFSET resOutdated
    je   nr_outdated
    jmp  nr_fail                        ; "error" (u otro): el servicio no pudo
nr_ok:                                  ; operacion atendida
    mov  eax, NET_OK
    ret
nr_outdated:                            ; rechazo por version desactualizada
    mov  eax, NET_OUTDATED
    ret
nr_fail:                                ; timeout o error
    mov  eax, NET_FAIL
    ret
Net_Request ENDP

; ---------------------------------------------------------------------
;  Net_GetResponse  ->  EAX = puntero al texto JSON de la ultima respuesta
;  Lo llaman: Sync_Join (gameId, color) y Sync_Pull (version).
; ---------------------------------------------------------------------
Net_GetResponse PROC
    mov  eax, OFFSET respBuf
    ret
Net_GetResponse ENDP

; ---------------------------------------------------------------------
;  Net_StartService(pGameId, colorChar)  ->  EAX = 1 lanzado / 0 fallo
;  [CAMBIO Crear/Unirse desde el juego]
;  Arma la linea de comando "cmd /c start ... py archess_service.py --db
;  <URL> --game <id> --color <w|b>" y la ejecuta con WinExec. Como no se
;  indica carpeta, el servicio hereda la del juego (misma carpeta -> los
;  archivos net_request/response coinciden). 'start' le da su ventana.
;  Lo llama: main (al crear o unirse a una partida en linea).
; ---------------------------------------------------------------------
Net_StartService PROC USES esi edi, pGameId:PTR BYTE, colorChar:DWORD
    cld
    mov  edi, OFFSET svcCmd

    ; ---- prefijo fijo (cmd + start + py + --db URL + " --game ") ----
    mov  esi, OFFSET svcPrefix
ns_pre:
    mov  al, [esi]
    cmp  al, 0
    je   ns_preEnd
    mov  [edi], al
    inc  esi
    inc  edi
    jmp  ns_pre
ns_preEnd:

    ; ---- id de la partida ----
    mov  esi, pGameId
ns_id:
    mov  al, [esi]
    cmp  al, 0
    je   ns_idEnd
    mov  [edi], al
    inc  esi
    inc  edi
    jmp  ns_id
ns_idEnd:

    ; ---- " --color " ----
    mov  esi, OFFSET svcColorOpt
ns_col:
    mov  al, [esi]
    cmp  al, 0
    je   ns_colEnd
    mov  [edi], al
    inc  esi
    inc  edi
    jmp  ns_col
ns_colEnd:

    ; ---- caracter de color ('w' / 'b') y cierre de la cadena ----
    mov  eax, colorChar
    mov  [edi], al
    inc  edi
    mov  BYTE PTR [edi], 0

    ; ---- lanzar; 0 = SW_HIDE para el cmd host (start abre su ventana) ----
    INVOKE WinExec, OFFSET svcCmd, 0
    cmp  eax, 31                        ; WinExec: <=31 es codigo de error
    jbe  ns_fail
    mov  eax, 1
    ret
ns_fail:                                ; no se pudo lanzar el servicio
    mov  eax, 0
    ret
Net_StartService ENDP

; ---------------------------------------------------------------------
;  Net_StartHintService  ->  EAX = 1 lanzado / 0 fallo
;  [CAMBIO Sugerencias en local]
;  Lanza el servicio en modo SOLO-sugerencias (sin --db) para que el motor
;  externo ('s') funcione tambien en el modo local, sin abrir la terminal.
;  Lo llama: main (al entrar a una partida local).
; ---------------------------------------------------------------------
Net_StartHintService PROC
    INVOKE WinExec, OFFSET svcHintCmd, 0
    cmp  eax, 31
    jbe  nh_fail
    mov  eax, 1
    ret
nh_fail:                                ; no se pudo lanzar
    mov  eax, 0
    ret
Net_StartHintService ENDP

END
