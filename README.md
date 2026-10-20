# arChess 4.0 — Cliente MASM (Irvine32)

Proyecto de IC-3101 (Arquitectura de Computadoras, TEC). Cliente de ajedrez de
consola en ensamblador x86 con la librería Irvine32, con partidas en línea
sincronizadas por Firebase, modo espectador y dos motores de recomendación.

## Estado actual (Incremento 4)

Al iniciar aparece el **menú principal**: 1) Local · 2) En línea · 3) Espectador ·
4) Salir. Al terminar o dejar una partida se vuelve siempre a este menú.

**Reglas**
- Movimiento legal de las 6 piezas, turnos, capturas y camino libre.
- **Legalidad completa:** no se puede dejar el propio rey en jaque, mover una pieza
  clavada ni meter el rey en una casilla atacada.
- **Reglas avanzadas obligatorias:** enroque (corto y largo), captura al paso y
  promoción (`e7e8q`; sin letra, promueve a dama) esto refiriéndose a que, cuando estemos apunto
  de promocionar a un peón debemos especificar al final del movimiento en que pieza deseamos que
  se convierta.
- **Fin de partida:** jaque mate, ahogado, **tablas por material insuficiente**
  (rey contra rey, rey y alfil o caballo contra rey, alfiles del mismo color) y,
  en línea, **abandono**.

**Juego en línea** (Firebase Realtime Database, a través del servicio Python)
- Cada jugador corre su propio cliente y su propio servicio; el color se elige al
  lanzar el servicio (`--color w` / `--color b`).
- Control de **versión**: una jugada solo se acepta si la versión remota es la
  anterior. Si otro cliente escribió primero, se trae el último estado, se
  **revalida** la jugada y se reenvía (o se descarta si ya no es legal).
- **Falla de conexión:** la jugada queda guardada offline y se avisa
  "Conexión perdida. Jugada guardada offline. 'r' = reenviar". El reenvío es
  **manual** (tecla `r`).
- **Reconexión:** al volver a entrar a una partida se reconstruye desde Firebase
  (validando cada jugada). Si el juego se cerró con una jugada propia sin enviar,
  se recupera y se ofrece reenviarla.
- **Pausa y abandono:** `m` vuelve al menú y la partida queda en pausa; `x`
  abandona y el rival gana.

**Modo espectador**
- Muestra la lista de partidas en línea que no han terminado; se elige una y se
  ve en vivo (solo lectura, se actualiza sola). `m` vuelve al menú.

**Recomendación de jugadas** (`s` en cualquier turno)
- **Motor propio** (Opción C): captura de mayor valor material (P=1, N/B=3, R=5,
  Q=9); empate → la primera encontrada; sin capturas → la primera jugada legal.
- **Motor externo** (Opción B): API en la nube (chess-api.com) consultada por el
  servicio Python; si no responde a tiempo se informa y el juego sigue.
- Las dos sugerencias se muestran una debajo de la otra para compararlas.

**Interfaz y personalización**
- **4 temas visuales** (Clásico, Alto contraste, Monocromo y **Piezas de ajedrez**,
  que dibuja figuras ♚♛♜♝♞♙ en vez de letras): se eligen al empezar cada partida y
  se cambian en cualquier turno con `t`. Las figuras se ven bien en Windows
  Terminal; el tablero sigue guardando letras FEN.
- Tablero ajedrezado, piezas coloreadas por bando, coordenadas a color, **última
  jugada** y **rey en jaque** resaltados, y mensajes con color según su tipo.
- **Movimiento con mouse:** clic en la pieza y luego en la casilla destino; se
  puede mezclar con el teclado (escribir `e2` y hacer clic en el destino).
- **Historial visual:** a la derecha del tablero, en dos columnas (**Blancas** /
  **Negras**) con las últimas 6 jugadas.

**Registro de la partida** (se reescribe en cada turno)
- `moves.log`: una jugada por línea (`1. e2e4` / `... e7e5`).
- `game_state.json`: gameId, version, turno, posición en FEN, última jugada, hora
  UTC y estado (`ongoing`, `check`, `checkmate`, `stalemate`,
  `insufficient_material`).
- Se crean en la carpeta desde donde se ejecuta el juego (desde Visual Studio, la
  carpeta del proyecto).

## Cómo se juega

| Tecla / entrada | Acción |
|---|---|
| `e2e4` | Mover de e2 a e4 (origen + destino) |
| `e7e8q` | Promover a dama (`r` torre, `b` alfil, `n` caballo) |
| `e1g1` / `e1c1` | Enroque corto / largo (se escribe como la jugada del rey) |
| Clic en una pieza propia y luego en el destino | Mover con el mouse (la pieza elegida se resalta; clic otra vez en ella = cancelar; al promover con el mouse se elige dama) |
| `s` | Sugerencias del motor propio y del motor externo |
| `t` | Cambiar el tema visual |
| `m` | Volver al menú (en línea la partida queda en pausa; en local se descarta) |
| `x` | Abandonar (solo en línea) |
| `r` | Reenviar una jugada que no llegó a Firebase (solo en línea) |

Mientras se espera la jugada del rival también funcionan `x`, `m` y `r`.

## Cómo jugar en línea

Requisitos: Python 3 (solo biblioteca estándar) y una base de datos **Firebase
Realtime Database** (no Firestore) en modo de prueba. Cada cliente necesita **su
propia carpeta** (ahí quedan sus archivos de intercambio) y **su propio servicio**.

```
python archess_service.py --db https://<proyecto>-default-rtdb.firebaseio.com --game partida1 --color w
python archess_service.py --db https://<proyecto>-default-rtdb.firebaseio.com --game partida1 --color b --dir "C:\carpeta\del\otro\cliente"
python archess_service.py --db https://<proyecto>-default-rtdb.firebaseio.com --color s --dir "C:\carpeta\del\espectador"
```

Luego se abre el juego en esa carpeta y se elige **2) En línea** (jugadores) o
**3) Espectador**. Sin `--db` el servicio solo atiende al motor externo (útil en
el modo local).

## Archivos

| Archivo | Responsabilidad |
|---|---|
| `archess.inc` | Constantes, datos compartidos, prototipos y **convenciones del proyecto** |
| `main.asm` | Punto de entrada, menú principal y ciclo de la partida (contiene `END main`) |
| `board.asm` | Matriz 8×8, acceso a casillas, rey, respaldo y contadores del FEN |
| `move_validator.asm` | `Move_Parse`, `Move_Format`, `Move_IsLegal`, `Move_Apply`, `Game_Status` |
| `ui_console.asm` | Dibujo del tablero, temas, historial visual, teclado y mouse, menús y mensajes |
| `file_manager.asm` | Historial, `moves.log` / `game_state.json`, lectura de archivos y JSON |
| `network_connector.asm` | Solicitudes al servicio Python con timeout (`net_request.json` / `net_response.json`) |
| `sync_manager.asm` | Sincronización con Firebase: versión, conflicto, reconexión, abandono, lista de partidas |
| `spectator_mode.asm` | Modo espectador (solo lectura) |
| `engine_own.asm` | Motor propio de recomendación (Opción C) |
| `engine_connector.asm` | Motor externo (Opción B) a través del servicio (`hint.json`) |
| `archess_service.py` | Servicio puente Python: Firebase y API de análisis (no tiene lógica del juego) |

## Requisito: instalar la librería Irvine32

El proyecto usa la librería **Irvine32** de Kip Irvine, autor del libro
*Assembly Language for x86 Processors*. La librería no se incluye en este repositorio pero
se descarga gratis desde su repositorio oficial: [github.com](https://github.com/surferkip/asmbook), enlazado en su
sitio [asmirvine.com](http://asmirvine.com).

1. Entra a **https://github.com/surferkip/asmbook**.
2. Haz clic en el archivo **`Irvine.zip`** y luego en el botón **Download raw file**
   (ícono de flecha hacia abajo, a la derecha).
   - No hace falta descargar los archivos `Project32_...zip` ni `Project64_...zip`:
     este repositorio ya trae el proyecto de Visual Studio configurado.
3. Haz clic derecho en `Irvine.zip` → **Extraer todo...**
4. Deja la librería en la carpeta **`C:\Irvine`**, exactamente esa ruta, porque el
   proyecto la busca ahí. Los archivos deben quedar directamente adentro:
   ```
   C:\Irvine\Irvine32.inc
   C:\Irvine\Irvine32.lib
   C:\Irvine\SmallWin.inc
   C:\Irvine\VirtualKeys.inc
   ```
   Si al extraer quedó una carpeta de más (por ejemplo `C:\Irvine\Irvine\Irvine32.inc`),
   mueve el contenido de esa subcarpeta a `C:\Irvine`.
5. Para comprobarlo, abre PowerShell y ejecuta:
   ```
   Test-Path C:\Irvine\Irvine32.inc
   ```
   Debe responder `True`. Si responde `False`, revisa el paso 4.

> Los archivos de Irvine32 son propiedad de Kip Irvine y se usan con fines
> educativos; no forman parte de este repositorio ni de su licencia.

## Cómo compilarlo en Visual Studio 2026

El proyecto `ajedrezVersión1.0.vcxproj` ya incluye los 10 `.asm` y está
configurado. Solo abrir la solución, elegir **x86 / Win32** y compilar (Ctrl+Shift+B)
o ejecutar (Ctrl+F5).

Si se arma un proyecto nuevo: activar **Build Customizations → masm**; cada `.asm`
como *Microsoft Macro Assembler*; Include Paths y Library Directories en
`C:\Irvine`; dependencias `Irvine32.lib kernel32.lib user32.lib`; SubSystem
**Console**; y **Linker → Advanced → Image Has Safe Exception Handlers = No
(`/SAFESEH:NO`)**. Solo `main.asm` termina con `END main`.


