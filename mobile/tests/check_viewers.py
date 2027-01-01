"""Read only. Hold two concurrent client connections beside an existing Mac viewer."""
import contextlib
import json
from pathlib import Path
import socket
import struct
import sys
import time

ROOT = Path.home() / ".smux"
sys.path.insert(0, str(ROOT / "bin"))
from peer_transport import CodexClient
from sm_session import holder_status, codex_ready


def receive(sock, count):
    data = bytearray()
    while len(data) < count:
        part = sock.recv(count - len(data))
        if not part:
            raise EOFError()
        data += part
    return bytes(data)


def probe(row):
    kind = row.get('driver') or row['kind']
    before = holder_status(row)
    stable = ('active', 'cols', 'rows', 'child')
    if not before.get('active') and kind != 'claude':
        return False
    with contextlib.ExitStack() as opened:
        results = []
        for _ in range(2):
            if kind == 'codex':
                ready = codex_ready(row)
                client = opened.enter_context(CodexClient(ready["socket"]))
                thread = client.call("thread/read", {"threadId": ready["thread"]})["thread"]
                assert thread["id"] == ready["thread"]
                results.append(thread["id"])
            else:
                sock = opened.enter_context(socket.socket(socket.AF_UNIX))
                sock.settimeout(3)
                sock.connect(row["hold"])
                if kind == 'agy':
                    code, payload = 20, json.dumps({"proto": 1, "cols": 39, "rows": 27, "passive": True}).encode()
                else:
                    code, payload = 1, bytes(4)
                sock.sendall(struct.pack(">BI", code, len(payload)) + payload)
                tag, size = struct.unpack(">BI", receive(sock, 5))
                data = receive(sock, size)
                assert tag == (21 if kind == "agy" else 10) and size
                results.append(json.loads(data)['state']['sid'] if kind == 'agy' else 'screen')
        during = holder_status(row)
        assert results[0] == results[1] and results[0]
        if kind != 'codex':
            assert during['viewers'] >= before['viewers'] + 2
    time.sleep(.15)
    after = holder_status(row)
    for key in stable:
        assert before.get(key) == during.get(key) == after.get(key), key
    print(kind, "2 concurrent reads OK, active =", before["active"],
          "dimensions =", (before["cols"], before["rows"]), "holder viewer counts =",
          [t["viewers"] for t in (before, during, after)])
    return True


if __name__ == "__main__":
    needed = {"agy", "codex", "claude"}
    for file in (ROOT/"state/sm/sessions").glob("*.json"):
        row = json.loads(file.read_bytes())
        driver = row.get("driver") or ("claude" if row.get("kind") == "claude" else None)
        if driver in needed and Path(row["hold"]).is_socket() and probe(row):
            needed.remove(driver)
        if not needed:
            break
    if needed:
        print("No active Mac viewer to test:", sorted(needed))
