; =====================================================================
;  security.asm  -  Seguridad basica: cifrado XOR de archivos
;  [CAMBIO Seguridad] modulo nuevo (seccion 7 del enunciado).
;
;  Mecanismo simple pedido por la rubrica: proteger los archivos de estado
;  con cifrado XOR. Se guarda una copia CIFRADA del historial de la
;  partida (partida.sec) y el modo Replay la vuelve a leer descifrandola,
;  de modo que el archivo de la partida queda protegido en disco.
;
;  Por que XOR: es reversible con la MISMA clave (dato XOR clave XOR clave
;  = dato), asi que un solo procedimiento sirve para cifrar y descifrar.
;  Es un mecanismo BASICO (ofuscacion), justo lo que permite el enunciado.
;
;  IMPORTANTE: NO se cifran moves.log ni game_state.json "en vivo", porque
;  el servicio Python los necesita en texto plano para la sincronizacion.
;  Se cifra una copia aparte (partida.sec), que Python no usa.
;
;  Quien usa este modulo: main.asm (cifra tras cada jugada) y
;  replay_manager.asm (descifra para reproducir).
;  Llama a: file_manager.asm (File_ReadText) e Irvine32 (CreateOutputFile,
;  WriteToFile, CloseFile).
; =====================================================================

INCLUDE Irvine32.inc
INCLUDE archess.inc

PUBLIC Sec_EncryptFile, Sec_DecryptFile

; Ayudante privado (cifrar y descifrar son la MISMA operacion XOR).
Sec_XorCopy PROTO, pSrc:PTR BYTE, pDst:PTR BYTE

SEC_KEY      EQU 5Ah                    ; clave XOR (la letra 'Z'); no aparece en moves.log
SEC_BUF_SIZE EQU 8192                   ; igual que el buffer de archivos de file_manager

.data
secBuf   BYTE SEC_BUF_SIZE DUP(?)       ; contenido del archivo mientras se procesa

.code

; ---------------------------------------------------------------------
;  Sec_EncryptFile(pSrc, pDst)  ->  EAX = 1 ok / 0 error
;  Sec_DecryptFile(pSrc, pDst)  ->  EAX = 1 ok / 0 error
;  Cifran/descifran: leen pSrc, aplican XOR con SEC_KEY y escriben pDst.
;  Como XOR es simetrico, ambas son la misma operacion.
; ---------------------------------------------------------------------
Sec_EncryptFile PROC, pSrc:PTR BYTE, pDst:PTR BYTE
    INVOKE Sec_XorCopy, pSrc, pDst
    ret
Sec_EncryptFile ENDP

Sec_DecryptFile PROC, pSrc:PTR BYTE, pDst:PTR BYTE
    INVOKE Sec_XorCopy, pSrc, pDst
    ret
Sec_DecryptFile ENDP

; ---------------------------------------------------------------------
;  Sec_XorCopy(pSrc, pDst)  (privado)  ->  EAX = 1 ok / 0 error
;  Lee todo pSrc en secBuf, aplica XOR byte a byte con SEC_KEY, y escribe
;  el resultado en pDst. EAX = 0 si pSrc no existe/esta vacio o si no se
;  pudo crear pDst.
; ---------------------------------------------------------------------
Sec_XorCopy PROC USES esi, pSrc:PTR BYTE, pDst:PTR BYTE
    LOCAL nbytes:DWORD, hFile:DWORD

    ; ---- leer el archivo de origen ----
    INVOKE File_ReadText, pSrc, OFFSET secBuf, SEC_BUF_SIZE
    cmp  eax, 0
    jle  sx_fail                        ; -1 (no existe) o 0 (vacio)
    mov  nbytes, eax

    ; ---- XOR de cada byte con la clave ----
    mov  esi, OFFSET secBuf
    mov  ecx, nbytes
sx_loop:                                ; un byte por vuelta
    xor  BYTE PTR [esi], SEC_KEY
    inc  esi
    loop sx_loop

    ; ---- escribir el archivo de destino ----
    mov  edx, pDst
    call CreateOutputFile               ; Irvine: EAX = handle o INVALID_HANDLE_VALUE
    cmp  eax, INVALID_HANDLE_VALUE
    je   sx_fail
    mov  hFile, eax
    mov  eax, hFile
    mov  edx, OFFSET secBuf
    mov  ecx, nbytes
    call WriteToFile                    ; escribe exactamente nbytes
    mov  eax, hFile
    call CloseFile
    mov  eax, 1
    ret
sx_fail:                                ; no se pudo leer o escribir
    mov  eax, 0
    ret
Sec_XorCopy ENDP

END
