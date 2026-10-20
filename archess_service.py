"""arChess 4.0 - Servicio puente (Python 3, solo biblioteca estandar).

ADR2: toda la logica del juego esta en MASM. Este servicio SOLO mueve datos:
  - lee/escribe los archivos locales del cliente MASM (JSON y logs), y
  - los sube/baja de Firebase Realtime Database (ADR3) o consulta la API de
    analisis en la nube (ADR4, Opcion B: chess-api.com).
No valida jugadas ni decide nada del ajedrez.

Protocolo con el cliente MASM (network_connector.asm), en la carpeta del juego:
  net_request.json   MASM -> Python   {"id": 12345, "op": "push"}
  net_response.json  Python -> MASM   {"id": 12345, "result": "ok", ...}
  result: "ok" | "outdated" (version desactualizada) | "error"

Operaciones:
  join  -> responde gameId y color de este cliente; crea la partida en
           Firebase si todavia no existe (version 0).
  push  -> sube game_state.json + moves.log SOLO si la version remota es
           la anterior a la local (control de version, ADR3). Si no:
           "outdated". Se usa el ETag de Firebase para que dos escrituras
           simultaneas no se pisen.
  pull  -> escribe remote_moves.log con las jugadas de Firebase y responde
           su version, su status y, si fue abandonada, quien la abandono.
  resign-> marca la partida como abandonada ("status": "abandoned",
           "abandonedBy": color). La version no cambia.
  list  -> escribe games_list.txt con las partidas sin terminar
           ("<gameId> <version>" por linea) para el espectador.
  watch -> (con "arg": gameId) cambia la partida que usan join y pull.
  hint  -> consulta la API con el FEN de game_state.json y escribe
           hint.json (formato del enunciado, seccion 4.3).

Uso (un servicio por cliente, en la carpeta donde corre el juego):
  python archess_service.py --db https://<proyecto>-default-rtdb.firebaseio.com --game partida1 --color w
  python archess_service.py --db ... --game partida1 --color b --dir "C:\\otra\\carpeta"
  python archess_service.py --db ... --color s   (espectador: elige la partida en el juego)
Sin --db solo funciona "hint" (motor externo en el modo local).
"""
import argparse
import json
import os
import time
import urllib.error
import urllib.request

REQUEST_FILE = "net_request.json"
RESPONSE_FILE = "net_response.json"
STATE_FILE = "game_state.json"
MOVES_FILE = "moves.log"
REMOTE_MOVES_FILE = "remote_moves.log"
HINT_FILE = "hint.json"
GAMES_LIST_FILE = "games_list.txt"

POLL_SECONDS = 0.05          # cada cuanto se revisa si MASM hizo una solicitud
HTTP_TIMEOUT = 4             # Firebase (el cliente MASM espera 5 s)
API_TIMEOUT = 6              # API de analisis (el cliente MASM espera 8 s)
API_URL = "https://chess-api.com/v1"
API_DEPTH = 12               # profundidad de analisis pedida a la API
PV_LENGTH = 3                # jugadas de "pv" que se guardan en hint.json
FILE_RETRIES = 25            # el juego abre los archivos sin compartir: reintentar


# ---------------------------------------------------------------- archivos
def read_text(path):
    """Lee un archivo completo (abrir, leer y cerrar rapido). None si no se pudo."""
    for _ in range(FILE_RETRIES):
        try:
            with open(path, "r", encoding="utf-8") as f:
                return f.read()
        except FileNotFoundError:
            return None
        except OSError:                  # el juego lo tiene abierto: reintentar
            time.sleep(0.02)
    return None


def write_text(path, text):
    """Escribe a un temporal y lo reemplaza de una vez, para que MASM nunca
    lea un archivo a medio escribir."""
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8", newline="") as f:
        f.write(text)
    for _ in range(FILE_RETRIES):
        try:
            os.replace(tmp, path)
            return
        except OSError:                  # MASM lo esta leyendo: reintentar
            time.sleep(0.02)
    raise OSError("no se pudo reemplazar " + path)


def read_moves_log(text):
    """moves.log ("1. e2e4" / "... e7e5") -> lista de jugadas."""
    return [line.split()[-1] for line in text.splitlines() if line.strip()]


def format_moves_log(moves):
    """Lista de jugadas -> texto con el formato de moves.log (CRLF)."""
    lines = []
    for i, move in enumerate(moves):
        prefix = "%d. " % (i // 2 + 1) if i % 2 == 0 else "... "
        lines.append(prefix + move)
    return "".join(line + "\r\n" for line in lines)


# ---------------------------------------------------------------- Firebase
class Firebase:
    """Acceso REST a Firebase Realtime Database: /games/<gameId>."""

    def __init__(self, db_url, game_id):
        self.base = db_url.rstrip("/")
        self.set_game(game_id)

    def set_game(self, game_id):
        """Cambia la partida con la que se trabaja (espectador: operacion watch)."""
        self.url = "%s/games/%s.json" % (self.base, game_id)

    def list_games(self):
        """-> {gameId: datos} de todas las partidas guardadas."""
        with urllib.request.urlopen(self.base + "/games.json", timeout=HTTP_TIMEOUT) as r:
            return json.loads(r.read().decode("utf-8")) or {}

    def get(self):
        """-> (datos o None, etag). El ETag identifica la version exacta del nodo."""
        req = urllib.request.Request(self.url, headers={"X-Firebase-ETag": "true"})
        with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT) as r:
            return json.loads(r.read().decode("utf-8")), r.headers.get("ETag")

    def put_if_match(self, data, etag):
        """Escribe solo si nadie cambio el nodo desde get(). False si cambio (412)."""
        req = urllib.request.Request(self.url, data=json.dumps(data).encode("utf-8"),
                                     method="PUT",
                                     headers={"Content-Type": "application/json",
                                              "if-match": etag})
        try:
            with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT):
                return True
        except urllib.error.HTTPError as e:
            if e.code == 412:            # Precondition Failed: otro cliente escribio antes
                return False
            raise


# ---------------------------------------------------------------- operaciones
def op_join(args, fb):
    remote, etag = fb.get()
    if remote is None:                   # partida nueva: version 0, sin jugadas
        start = {"gameId": args.game, "version": 0, "turn": "w",
                 "fen": "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
                 "lastMove": "", "updatedAt": "", "status": "ongoing", "moves": []}
        if not fb.put_if_match(start, etag):
            remote, etag = fb.get()      # el otro cliente la creo primero
        else:
            remote = start
    return {"result": "ok", "gameId": args.game, "color": args.color,
            "version": remote.get("version", 0)}


def op_push(args, fb):
    state = json.loads(read_text(os.path.join(args.dir, STATE_FILE)))
    moves = read_moves_log(read_text(os.path.join(args.dir, MOVES_FILE)) or "")
    remote, etag = fb.get()
    remote_version = remote.get("version", 0) if remote else 0
    remote_moves = remote.get("moves", []) if remote else []
    if remote and remote.get("status") == "abandoned":
        # partida abandonada: ya no se aceptan jugadas (MASM lo ve al pedir el estado)
        return {"result": "outdated", "version": remote_version}
    if remote_version == state["version"] and remote_moves == moves:
        # ya estaba subida (la respuesta anterior se perdio por timeout)
        return {"result": "ok", "version": remote_version}
    if remote_version != state["version"] - 1:
        return {"result": "outdated", "version": remote_version}
    data = dict(state)
    data["gameId"] = args.game
    data["moves"] = moves
    if not fb.put_if_match(data, etag):
        return {"result": "outdated", "version": remote_version}
    return {"result": "ok", "version": state["version"]}


def op_pull(args, fb):
    remote, _ = fb.get()
    moves = remote.get("moves", []) if remote else []
    version = remote.get("version", 0) if remote else 0
    write_text(os.path.join(args.dir, REMOTE_MOVES_FILE), format_moves_log(moves))
    response = {"result": "ok", "version": version,
                "status": remote.get("status", "ongoing") if remote else "ongoing"}
    if remote and "abandonedBy" in remote:
        response["abandonedBy"] = remote["abandonedBy"]
    return response


def op_resign(args, fb):
    for _ in range(3):                   # si otro cliente escribio justo antes, reintentar
        remote, etag = fb.get()
        if remote is None:
            return {"result": "error"}
        remote["status"] = "abandoned"
        remote["abandonedBy"] = args.color
        if fb.put_if_match(remote, etag):
            return {"result": "ok"}
    return {"result": "error"}


FINISHED = {"checkmate", "stalemate", "insufficient_material", "abandoned"}
MAX_LISTED = 20                          # igual que MAX_LISTED en sync_manager.asm


def op_list(args, fb):
    """Partidas en linea sin terminar, la mas reciente primero, en
    games_list.txt: una linea "<gameId> <version>" por partida."""
    games = fb.list_games()
    ongoing = [(data.get("updatedAt", ""), game_id, data.get("version", 0))
               for game_id, data in games.items()
               if isinstance(data, dict) and data.get("status") not in FINISHED]
    ongoing.sort(reverse=True)
    lines = ["%s %d\r\n" % (game_id, version) for _, game_id, version in ongoing[:MAX_LISTED]]
    write_text(os.path.join(args.dir, GAMES_LIST_FILE), "".join(lines))
    return {"result": "ok", "count": len(lines)}


def op_watch(args, fb):
    """El espectador eligio una partida: desde ahora join/pull usan esa."""
    if not args.arg:
        return {"result": "error"}
    args.game = args.arg
    fb.set_game(args.arg)
    return {"result": "ok"}


def call_api(fen):
    req = urllib.request.Request(API_URL,
                                 data=json.dumps({"fen": fen, "depth": API_DEPTH}).encode("utf-8"),
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=API_TIMEOUT) as r:
        return json.loads(r.read().decode("utf-8"))


def op_hint(args, fb):
    state = json.loads(read_text(os.path.join(args.dir, STATE_FILE)))
    fen = state["fen"]
    answer = call_api(fen)
    if answer.get("type") == "error":
        # El juego escribe la casilla al paso tras TODO avance doble (FEN
        # clasico); la API solo la acepta si la captura es posible. Si la
        # rechaza, se reenvia con "-" (sin captura al paso posible).
        fields = fen.split()
        if fields[3] == "-":
            return {"result": "error"}
        fields[3] = "-"
        answer = call_api(" ".join(fields))
        if answer.get("type") == "error":
            return {"result": "error"}
    if answer.get("mate") is not None:   # mate forzado: se expresa como +/-10000 cp
        score = 10000 if answer["mate"] > 0 else -10000
    else:
        score = int(answer.get("centipawns") or 0)
    best = answer["move"]
    hint = {"gameId": state["gameId"], "basedOnVersion": state["version"],
            "bestMove": best, "scoreCp": score, "depth": answer.get("depth", API_DEPTH),
            "pv": [best] + list(answer.get("continuationArr") or [])[:PV_LENGTH - 1]}
    write_text(os.path.join(args.dir, HINT_FILE), json.dumps(hint, indent=2))
    return {"result": "ok"}


OPERATIONS = {"join": op_join, "push": op_push, "pull": op_pull,
              "resign": op_resign, "list": op_list, "watch": op_watch, "hint": op_hint}
NEEDS_FIREBASE = {"join", "push", "pull", "resign", "list", "watch"}


# ---------------------------------------------------------------- ciclo principal
def main():
    parser = argparse.ArgumentParser(description="Servicio puente de arChess 4.0")
    parser.add_argument("--db", help="URL de Firebase Realtime Database")
    parser.add_argument("--game", default="partida1", help="id de la partida en linea")
    parser.add_argument("--color", choices=["w", "b", "s"], default="w",
                        help="color de este cliente (s = espectador)")
    parser.add_argument("--dir", default=".", help="carpeta donde corre el juego")
    args = parser.parse_args()
    fb = Firebase(args.db, args.game) if args.db else None

    print("arChess service: partida=%s color=%s carpeta=%s firebase=%s"
          % (args.game, args.color, os.path.abspath(args.dir), args.db or "(sin --db)"))
    last_id = None
    request_path = os.path.join(args.dir, REQUEST_FILE)
    # Ignorar una solicitud VIEJA que haya quedado de una ejecucion anterior
    # (p.ej. un "resign" del juego pasado): si no, este servicio la atenderia
    # al arrancar y responderia "error" sobre una partida que aun no existe.
    # Se toma su id como "ya atendida" para saltarla; solo se procesan las
    # solicitudes NUEVAS (con un id distinto) que escriba el cliente.
    stale = read_text(request_path)
    if stale:
        try:
            last_id = json.loads(stale).get("id")
        except ValueError:
            pass
    while True:
        time.sleep(POLL_SECONDS)
        text = read_text(request_path)
        if not text:
            continue
        try:
            request = json.loads(text)
        except ValueError:               # MASM lo esta escribiendo: se lee en la siguiente vuelta
            continue
        if request.get("id") == last_id:
            continue                     # ya atendida
        last_id = request.get("id")
        op = request.get("op")
        args.arg = request.get("arg")    # argumento opcional (watch: id de la partida)
        try:
            if op not in OPERATIONS or (op in NEEDS_FIREBASE and fb is None):
                response = {"result": "error"}
            else:
                response = OPERATIONS[op](args, fb)
        except (OSError, ValueError, KeyError, TypeError) as e:   # red caida, timeout, datos invalidos
            print("  %s -> error: %s" % (op, e))
            response = {"result": "error"}
        response = dict({"id": last_id}, **response)
        write_text(os.path.join(args.dir, RESPONSE_FILE), json.dumps(response, indent=2))
        print("  %s -> %s" % (op, response["result"]))


if __name__ == "__main__":
    main()
