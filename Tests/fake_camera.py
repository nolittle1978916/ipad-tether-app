#!/usr/bin/env python3
"""動作確認用の「にせのカメラ」(本物のカメラではありません)。富士フイルム式の挨拶で答える。

- 1回目の接続は、挨拶を読んだあと、何も返さずに閉じる(本物のカメラが最初は返事をしなかったことの再現と、つなぎ直しの確認)。
- 2回目の接続は、最初の2回の挨拶に「使用中(Init_Fail 0x2019)」と返し、3回目の挨拶で受け入れる。
- 2回目からは、「版(0x8F53E4F2)、GUID、名前(54バイト)」で全体82バイトの挨拶だけを受け付ける。標準の書き方は無視して閉じる。
- OpenSession は、番号(トランザクション)が 1 のときだけ成功にする。
- 挨拶のあとの命令と返事は、PTP/IP の形ではなく、USB と同じ形のコンテナ(長さ4+種類2+コード2+番号4)で行う。
- --no-getobject を付けると、GetObject(0x1009)には「未対応」と返し、GetPartialObject(0x101B)で1MBずつ渡す。
- --live を付けると、InitiateOpenCapture(0x101C)を受け入れ、通知の入口・映像の入口(--event-port / --video-port)を開く。
  映像の入口は「18バイトの頭(先頭4バイトが全体の長さ)+JPEG」を繰り返し送る。TerminateOpenCapture(0x1018)は、
  InitiateOpenCapture の命令番号と同じ番号が渡されたときだけ成功にする。--live なしでは、InitiateOpenCapture は「未対応(0x2005)」と返す。
- 設定項目 0xDF00/0xDF01/0xDF24/0xDF25 は、「未対応(0x200A)」と返す。
- --drop-after 秒 を付けると、最初のセッションを開いてからその秒数で、接続を切る(切れたときの再現。テスト10)。
  --shot-while-down を付けると、切れている間に1枚撮ったことにする。--renumber-on-drop を付けると、
  切れたあと写真の番号を付け直す(番号が変わっても、同じ写真を二度受け取らないかを確かめる)。
- 写真のファイル名は、撮った順に DSCF0001.JPG、DSCF0002.JPG…。

このにせカメラは、私(作った側)の理解どおりに答えるだけなので、確かめられるのは
「アプリの読み書きの部品にまちがいがないか」まで。本物の X-H2 が同じように答える保証ではない。
"""
import argparse
import socket
import struct
import threading
import time


def u16(v): return struct.pack('<H', v)
def u32(v): return struct.pack('<I', v)
def u64(v): return struct.pack('<Q', v)
def pkt(t, payload=b''): return u32(8 + len(payload)) + u32(t) + payload


def ptp_str(s):
    if not s:
        return b'\x00'
    return bytes([len(s) + 1]) + (s + '\x00').encode('utf-16-le')


def arr16(vals): return u32(len(vals)) + b''.join(u16(v) for v in vals)
def arr32(vals): return u32(len(vals)) + b''.join(u32(v) for v in vals)


def make_jpeg(n=300_000):
    return b'\xff\xd8' + bytes(((i * 7 + 3) & 0xff) for i in range(n - 4)) + b'\xff\xd9'


JPEG = make_jpeg()

OPS = [0x1001, 0x1002, 0x1003, 0x1004, 0x1007, 0x1008, 0x1009, 0x1015, 0x1016, 0x9801, 0x9802]
EVENTS = [0x4002, 0x4006, 0x400D]
PROPS = [0x5001, 0xD173, 0xD174, 0xD20C, 0xD212]


def device_info():
    return (u16(100) + u32(0x0000000E) + u16(100) + ptp_str('') + u16(0)
            + arr16(OPS) + arr16(EVENTS) + arr16(PROPS) + arr16([]) + arr16([0x3801])
            + ptp_str('FUJIFILM') + ptp_str('X-H2 (fake)') + ptp_str('Ver.0.00'))


def object_info(n=1):
    return (u32(0x00010001) + u16(0x3801) + u16(0) + u32(len(JPEG)) + u16(0x3808) + u32(5000)
            + u32(160) + u32(120) + u32(6000) + u32(4000) + u32(24) + u32(0) + u16(0) + u32(0) + u32(1)
            + ptp_str('DSCF%04d.JPG' % n) + ptp_str('20261130T1200%02d' % n) + ptp_str('') + ptp_str(''))


class State:
    def __init__(self, shot_delay):
        self.handles = []
        self.event_socks = []
        self.lock = threading.Lock()
        self.shot_delay = shot_delay
        self.shot_scheduled = False
        self.no_getobject = False
        # 0xD20C(SDカードへの記録)。本物の X-T2 の記録では 4(記録しない)だった
        self.card_record = 4
        self.connections = 0
        self.changes_sent = False
        self.live = False
        self.event_port = 0
        self.video_port = 0
        self.open_tid = None
        self.live_servers_started = False
        self.names = {}  # 写真の番号 -> 撮った順(1, 2, ...)
        self.drop_after = 0.0
        self.dropped = False
        self.shot_while_down = False
        self.renumber_on_drop = False
        # テスト11: 電源スイッチを切った様子の再現(何秒後か。0 なら使わない)。
        # 本物のカメラが何を送るかは分からないので、仮に「定期確認に 0x2019(使用中)を返す」「0xD212 に 0xD20E=1 を1回出す」とする
        self.poweroff_after = 0.0
        self.poweroff_at = None
        self.poweroff_change_sent = False
        # True: 本物の X-H2 と同じく、電源を切ると 0xD212 の読み取りに「使用中(0x2019)」を返す(テスト11の実機の結果、2026-12-01)
        self.busy_poweroff = False
        self.close_session_received = False


def recv_exact(sock, n):
    buf = b''
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError('closed')
        buf += chunk
    return buf


def read_packet(sock):
    head = recv_exact(sock, 8)
    length, typ = struct.unpack('<II', head)
    return typ, recv_exact(sock, length - 8)


def usb_container(ctype, code, tid, payload=b''):
    return u32(12 + len(payload)) + u16(ctype) + u16(code) + u32(tid) + payload


def send_usb_data(sock, op, tid, data):
    sock.sendall(usb_container(2, op, tid, data))


def send_data_phase(sock, tid, data):
    sock.sendall(pkt(9, u32(tid) + u64(len(data))))
    chunk = 60000
    pieces = [data[i:i + chunk] for i in range(0, len(data), chunk)] or [b'']
    for p in pieces[:-1]:
        sock.sendall(pkt(10, u32(tid) + p))
    sock.sendall(pkt(12, u32(tid) + pieces[-1]))


def schedule_shot(state):
    with state.lock:
        if state.shot_scheduled:
            return
        state.shot_scheduled = True

    def shoot():
        time.sleep(state.shot_delay)
        with state.lock:
            state.handles.append(1)
            state.names[1] = 1
            socks = list(state.event_socks)
        for s in socks:
            try:
                s.sendall(pkt(8, u16(0x4002) + u32(0) + u32(1) + u32(0) + u32(0)))
            except OSError:
                pass

    threading.Thread(target=shoot, daemon=True).start()


def schedule_drop(state, sock):
    with state.lock:
        if state.drop_after <= 0 or state.dropped:
            return
        state.dropped = True

    def drop():
        time.sleep(state.drop_after)
        print('fake camera: dropping the connection', flush=True)
        try:
            sock.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        sock.close()
        with state.lock:
            if state.shot_while_down:
                n = len(state.names) + 1
                h = max(state.handles or [0]) + 1
                state.handles.append(h)
                state.names[h] = n
            if state.renumber_on_drop:
                state.names = {h + 100: n for h, n in state.names.items()}
                state.handles = [h + 100 for h in state.handles]
            print('fake camera: photos now', state.names, flush=True)

    threading.Thread(target=drop, daemon=True).start()


def make_frame_jpeg(i):
    # 簡単な JPEG もどき(開始 FFD8 と終わり FFD9 だけ本物)。大きさは毎回少し変える
    return b'\xff\xd8' + bytes(((j * 5 + i) & 0xff) for j in range(3000 + 17 * i)) + b'\xff\xd9'


def serve_video(port):
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(('127.0.0.1', port))
    srv.listen(5)

    def one(c):
        try:
            for i in range(60):
                body = make_frame_jpeg(i)
                head = u32(18 + len(body)) + b'\x00' * 12 + b'\xfe\x7f'
                frame = head + body
                # わざと2つに分けて送り、受け取る側がつなぎ合わせられるかを確かめる
                cut = 7 + (i % 5) * 1000
                c.sendall(frame[:cut])
                time.sleep(0.02)
                c.sendall(frame[cut:])
                time.sleep(0.08)
        except OSError:
            pass
        finally:
            c.close()

    while True:
        c, _ = srv.accept()
        threading.Thread(target=one, args=(c,), daemon=True).start()


def serve_events(port):
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(('127.0.0.1', port))
    srv.listen(5)

    def one(c):
        try:
            time.sleep(0.3)
            c.sendall(usb_container(4, 0xC001, 0, u32(1)))
            time.sleep(10)
        except OSError:
            pass
        finally:
            c.close()

    while True:
        c, _ = srv.accept()
        threading.Thread(target=one, args=(c,), daemon=True).start()


def start_live_servers(state):
    with state.lock:
        if state.live_servers_started:
            return
        state.live_servers_started = True
    threading.Thread(target=serve_video, args=(state.video_port,), daemon=True).start()
    threading.Thread(target=serve_events, args=(state.event_port,), daemon=True).start()
    time.sleep(0.2)


def handle(sock, state):
    try:
        typ, payload = read_packet(sock)
        with state.lock:
            state.connections += 1
            nth = state.connections
        if typ == 1:  # Init_Command_Request
            if nth == 1:
                time.sleep(1.0)
                sock.close()
                return
            version = struct.unpack('<I', payload[:4])[0] if len(payload) >= 4 else 0
            if len(payload) + 8 != 82 or version != 0x8F53E4F2:
                time.sleep(1.0)
                sock.close()
                return
            guid = payload[4:20]
            # 2回目の接続では、最初の2回は「使用中(0x2019)」と返す(カメラの画面で人が OK を押すのを待つ様子の再現)
            if nth == 2:
                for _ in range(2):
                    sock.sendall(pkt(5, u32(0x2019)))
                    typ, payload = read_packet(sock)
            sock.sendall(pkt(2, u32(7) + guid + 'FakeX-H2'.encode('utf-16-le') + b'\x00\x00'))
            while True:
                typ, payload = read_packet(sock)
                ctype = typ & 0xFFFF
                op = typ >> 16
                if ctype != 1:
                    continue
                tid = struct.unpack('<I', payload[:4])[0]
                params = [struct.unpack('<I', payload[4 + 4 * i:8 + 4 * i])[0] for i in range((len(payload) - 4) // 4)]
                code = 0x2001
                with state.lock:
                    powered_off = state.poweroff_at is not None and time.time() >= state.poweroff_at
                if op == 0x1002:
                    if tid != 1:
                        code = 0x2005
                    else:
                        schedule_shot(state)
                        schedule_drop(state, sock)
                        if state.poweroff_after > 0:
                            with state.lock:
                                state.poweroff_at = time.time() + state.poweroff_after
                elif op == 0x1003:
                    with state.lock:
                        state.close_session_received = True
                    print('fake camera: CloseSession received', flush=True)
                    sock.sendall(usb_container(3, 0x2001, tid))
                    time.sleep(0.2)
                    sock.close()
                    return
                elif op == 0x1015 and params and params[0] == 0xD212 and powered_off and state.busy_poweroff:
                    code = 0x2019
                elif op == 0x1007 and powered_off and not state.busy_poweroff:
                    code = 0x2019
                elif op == 0x1015 and params and params[0] == 0xD212 and powered_off:
                    with state.lock:
                        first = not state.poweroff_change_sent
                        state.poweroff_change_sent = True
                    if first:
                        send_usb_data(sock, op, tid, u16(1) + u16(0xD20E) + u32(1))
                    else:
                        send_usb_data(sock, op, tid, u16(0))
                elif op == 0x1001:
                    send_usb_data(sock, op, tid, device_info())
                elif op == 0x1015 and params and params[0] in (0xDF00, 0xDF01, 0xDF24, 0xDF25):
                    code = 0x200A
                elif op == 0x101C and state.live:
                    with state.lock:
                        state.open_tid = tid
                    start_live_servers(state)
                elif op == 0x1018 and state.live:
                    with state.lock:
                        expected = state.open_tid
                    if not params or params[0] != expected:
                        code = 0x201D
                elif op == 0x1009 and params and params[0] == 0x80000001:
                    code = 0x2009
                elif op == 0x100B and params and params[0] == 0x80000001:
                    code = 0x2009
                elif op == 0x1016:
                    # SetDevicePropValue: 命令のすぐあとに、値の入った「データ」コンテナが来る
                    dtyp, dpayload = read_packet(sock)
                    if (dtyp & 0xFFFF) != 2 or (dtyp >> 16) != 0x1016:
                        code = 0x2002
                    elif params and params[0] == 0xD20C and len(dpayload) >= 6:
                        v = struct.unpack('<H', dpayload[4:6])[0]
                        with state.lock:
                            state.card_record = v
                        print('fake camera: 0xD20C set to %d' % v, flush=True)
                    else:
                        code = 0x2005
                elif op == 0x1015 and params and params[0] == 0xD20C:
                    with state.lock:
                        v = state.card_record
                    send_usb_data(sock, op, tid, u16(v))
                elif op == 0x1015:
                    if params and params[0] == 0xD212:
                        with state.lock:
                            sent = state.changes_sent
                            ready = state.shot_scheduled
                            if ready and not sent:
                                state.changes_sent = True
                        if ready and not sent:
                            # 1件: 項目 0xD21C が 0x2 に変わった
                            send_usb_data(sock, op, tid, u16(1) + u16(0xD21C) + u32(2))
                        else:
                            send_usb_data(sock, op, tid, u16(0))
                    else:
                        send_usb_data(sock, op, tid, u16(0x0002))
                elif op == 0x1004:
                    send_usb_data(sock, op, tid, arr32([0x00010001]))
                elif op == 0x1007:
                    with state.lock:
                        hs = list(state.handles)
                    send_usb_data(sock, op, tid, arr32(hs))
                elif op == 0x1008:
                    with state.lock:
                        n = state.names.get(params[0] if params else 1, 1)
                    send_usb_data(sock, op, tid, object_info(n))
                elif op == 0x1009:
                    if state.no_getobject:
                        code = 0x2005
                    else:
                        send_usb_data(sock, op, tid, JPEG)
                elif op == 0x101B:
                    off, size = params[1], params[2]
                    send_usb_data(sock, op, tid, JPEG[off:off + size])
                else:
                    code = 0x2005
                sock.sendall(usb_container(3, code, tid))
        elif typ == 3:  # Init_Event_Request
            sock.sendall(pkt(4))
            with state.lock:
                state.event_socks.append(sock)
            while sock.recv(1024):
                pass
    except (ConnectionError, OSError):
        pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--port', type=int, default=25740)
    ap.add_argument('--shot-delay', type=float, default=4.0)
    ap.add_argument('--no-getobject', action='store_true')
    ap.add_argument('--live', action='store_true')
    ap.add_argument('--event-port', type=int, default=25743)
    ap.add_argument('--video-port', type=int, default=25744)
    ap.add_argument('--drop-after', type=float, default=0.0)
    ap.add_argument('--shot-while-down', action='store_true')
    ap.add_argument('--renumber-on-drop', action='store_true')
    ap.add_argument('--poweroff-after', type=float, default=0.0)
    ap.add_argument('--busy-poweroff', action='store_true')
    args = ap.parse_args()
    state = State(args.shot_delay)
    state.no_getobject = args.no_getobject
    state.live = args.live
    state.event_port = args.event_port
    state.video_port = args.video_port
    state.drop_after = args.drop_after
    state.shot_while_down = args.shot_while_down
    state.renumber_on_drop = args.renumber_on_drop
    state.poweroff_after = args.poweroff_after
    state.busy_poweroff = args.busy_poweroff
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(('127.0.0.1', args.port))
    srv.listen(5)
    print('fake camera listening on', args.port, flush=True)
    while True:
        c, _ = srv.accept()
        c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        threading.Thread(target=handle, args=(c, state), daemon=True).start()


if __name__ == '__main__':
    main()
