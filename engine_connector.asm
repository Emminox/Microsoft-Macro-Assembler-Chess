; =====================================================================
;  engine_connector.asm  -  Comunicacion con el motor externo (Opcion B)
;  [CAMBIO Motor externo] modulo nuevo.
;
;  ADR4: el motor externo es un servicio/API en la nube. MASM no tiene
;  HTTP, asi que la consulta pasa por network_connector hacia el
;  servicio Python, que llama a la API y deja el resultado en hint.json
;  con el formato del enunciado (seccion 4.3):
;    { "gameId": "...", "basedOnVersion": 12, "bestMove": "g1f3",
;      "scoreCp": 24, "depth": 3, "pv": ["g1f3", "g8f6", "d2d4"] }
;  Manejo de fallas (seccion 2.4): si el servicio o la API no responden
;  a tiempo (timeout) o hint.json corresponde a otra posicion
;  (basedOnVersion distinta de la version actual), no hay sugerencia
;  externa y el juego sigue normalmente.
;
;  Quien usa este modulo: main.asm (comando 's').
;  Llama a: network_connector.asm (Net_Request) y file_manager.asm
;  (File_ReadText, File_JsonGetInt, File_JsonGetStr, File_GetMoveCount).
; =====================================================================

INCLUDE Irvine32.inc
INCLUDE archess.inc

PUBLIC EngineConn_GetHint

HINT_TIMEOUT_MS EQU 8000                ; la API tarda ~1 s; el servicio corta a los 6 s
HINT_BUF_SIZE   EQU 512                 ; hint.json es corto

.data
opHint       BYTE "hint",0
hintFile     BYTE "hint.json",0
hintBuf      BYTE HINT_BUF_SIZE DUP(0)  ; texto de hint.json
basedOn      DWORD 0                    ; "basedOnVersion" leido
keyBasedOn   BYTE "basedOnVersion",0
keyBestMove  BYTE "bestMove",0
keyScoreCp   BYTE "scoreCp",0
keyDepth     BYTE "depth",0

.code

; ---------------------------------------------------------------------
;  EngineConn_GetHint(pBuf, pScoreCp, pDepth)  ->  EAX = 1 / 0
;  Pide la recomendacion del motor externo para la posicion actual (la
;  de game_state.json, que main guarda al inicio de cada turno).
;  Si todo sale bien: pBuf = jugada ("g1f3"), [pScoreCp] = evaluacion
;  en centipeones (positiva = ventaja de las blancas), [pDepth] =
;  profundidad del analisis, y EAX = 1.
;  EAX = 0 si hubo timeout, error del servicio o la respuesta no es de
;  esta posicion.
;  Lo llama: main (comando 's').
; ---------------------------------------------------------------------
EngineConn_GetHint PROC, pBuf:PTR BYTE, pScoreCp:PTR DWORD, pDepth:PTR DWORD
    mov  edx, pBuf
    mov  BYTE PTR [edx], 0              ; sin jugada por defecto
    INVOKE Net_Request, OFFSET opHint, 0, HINT_TIMEOUT_MS
    cmp  eax, NET_OK
    jne  eh_fail                        ; timeout o error de la API

    INVOKE File_ReadText, OFFSET hintFile, OFFSET hintBuf, HINT_BUF_SIZE
    cmp  eax, 0
    jle  eh_fail                        ; no se pudo leer hint.json
    ; ---- ¿la sugerencia es de la posicion actual? ----
    INVOKE File_JsonGetInt, OFFSET hintBuf, OFFSET keyBasedOn, OFFSET basedOn
    cmp  eax, 1
    jne  eh_fail
    INVOKE File_GetMoveCount            ; EAX = version actual
    cmp  eax, basedOn
    jne  eh_fail                        ; es de otra posicion: se descarta
    ; ---- leer los campos que se muestran ----
    INVOKE File_JsonGetStr, OFFSET hintBuf, OFFSET keyBestMove, pBuf, MOVE_TEXT_SIZE
    cmp  eax, 1
    jne  eh_fail
    INVOKE File_JsonGetInt, OFFSET hintBuf, OFFSET keyScoreCp, pScoreCp
    cmp  eax, 1
    jne  eh_fail
    INVOKE File_JsonGetInt, OFFSET hintBuf, OFFSET keyDepth, pDepth
    cmp  eax, 1
    jne  eh_fail
    mov  eax, 1
    ret
eh_fail:                                ; sin sugerencia externa
    mov  edx, pBuf
    mov  BYTE PTR [edx], 0
    mov  eax, 0
    ret
EngineConn_GetHint ENDP

END
