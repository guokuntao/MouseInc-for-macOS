#!/usr/bin/env python3
"""模拟原版 MouseInc.Settings 前端：HTTP 取界面 + WebSocket 跑完整协议"""
import base64, json, os, socket, struct, sys, time

HOST, PORT = "127.0.0.1", int(sys.argv[1] if len(sys.argv) > 1 else 46321)

def http_get(path):
    s = socket.create_connection((HOST, PORT), timeout=5)
    s.sendall(f"GET {path} HTTP/1.1\r\nHost: {HOST}\r\nConnection: close\r\n\r\n".encode())
    data = b""
    while True:
        chunk = s.recv(65536)
        if not chunk:
            break
        data += chunk
    s.close()
    head, _, body = data.partition(b"\r\n\r\n")
    return head.split(b"\r\n")[0].decode(), body

def ws_connect():
    s = socket.create_connection((HOST, PORT), timeout=5)
    key = base64.b64encode(os.urandom(16)).decode()
    req = (f"GET /ws HTTP/1.1\r\nHost: {HOST}:{PORT}\r\nUpgrade: websocket\r\n"
           f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n")
    s.sendall(req.encode())
    buf = b""
    while b"\r\n\r\n" not in buf:
        buf += s.recv(4096)
    head, _, rest = buf.partition(b"\r\n\r\n")
    assert b"101" in head.split(b"\r\n")[0], head[:200]
    return s, rest

def send_text(s, text):
    payload = text.encode()
    header = bytearray([0x81])
    n = len(payload)
    if n < 126:
        header.append(0x80 | n)
    elif n <= 0xFFFF:
        header.append(0x80 | 126); header += struct.pack(">H", n)
    else:
        header.append(0x80 | 127); header += struct.pack(">Q", n)
    mask = os.urandom(4)
    header += mask
    masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    s.sendall(bytes(header) + masked)

def recv_frame(s, buf=b""):
    while True:
        if len(buf) >= 2:
            op = buf[0] & 0x0F
            ln = buf[1] & 0x7F
            off = 2
            if ln == 126:
                if len(buf) < 4: pass
                else:
                    ln = struct.unpack(">H", buf[2:4])[0]; off = 4
            elif ln == 127:
                if len(buf) < 10: pass
                else:
                    ln = struct.unpack(">Q", buf[2:10])[0]; off = 10
            if off and len(buf) >= off + ln:
                return buf[off:off + ln], buf[off + ln:]
        chunk = s.recv(65536)
        if not chunk:
            raise RuntimeError("socket closed")
        buf += chunk

status, body = http_get("/mouseinc/index.html")
print("HTTP index:", status, "bytes:", len(body))
status2, body2 = http_get("/mouseinc/vendor-LaPGyULL.js")
print("HTTP vendor:", status2, "bytes:", len(body2))

s, rest = ws_connect()
print("WS handshake: OK")
send_text(s, json.dumps({"type": "load_settings"}))
frame, rest = recv_frame(s, rest)
msg = json.loads(frame)
print("load_settings ->", msg["type"], "| cfg keys:", len(msg["data"]["cfg"]),
      "| gestures:", len(msg["data"]["gestures"]), "| version:", msg["data"]["version"])
print("   MatchGlobal:", [m["Sign"] + "=" + m["Name"] for m in msg["data"]["cfg"]["MatchGlobal"][:4]])
print("   preview uri sample:", msg["data"]["gestures"].get("UP", "")[:60])

# 模拟界面保存：改一个字段再存回（测完立刻还原，避免污染用户配置）
cfg = msg["data"]["cfg"]
orig_color = cfg["MouseGesture"].get("DrawColor")
cfg["MouseGesture"]["DrawColor"] = "#FF00AA"
text = json.dumps(cfg, indent="\t", ensure_ascii=False)
send_text(s, json.dumps({"type": "save_settings", "config": text}))
frame, rest = recv_frame(s, rest)
msg2 = json.loads(frame)
print("save_settings ->", msg2["type"], "| color:",
      msg2["data"]["cfg"]["MouseGesture"]["DrawColor"])

path = os.path.expanduser("~/Library/Application Support/MouseIncMac/MouseInc.json")
disk = open(path, encoding="utf-8").read()
print("disk color persisted:", '"DrawColor": "#FF00AA"' in disk or 'DrawColor": "#FF00AA"' in disk)

if orig_color:
    cfg["MouseGesture"]["DrawColor"] = orig_color
    send_text(s, json.dumps({"type": "save_settings",
                             "config": json.dumps(cfg, indent="\t", ensure_ascii=False)}))
    _, rest = recv_frame(s, rest)
    print("DrawColor 已还原为:", orig_color)

# reset（会清空用户配置，默认跳过；需要时显式加 --reset）
if "--reset" in sys.argv:
    send_text(s, json.dumps({"type": "reset_settings"}))
    frame, rest = recv_frame(s, rest)
    msg3 = json.loads(frame)
    print("reset_settings ->", msg3["type"], "| color:",
          msg3["data"]["cfg"]["MouseGesture"]["DrawColor"])
else:
    print("reset_settings -> 跳过（如需执行请加 --reset）")
s.close()
print("ALL OK")
