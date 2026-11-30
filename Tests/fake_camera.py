#!/usr/bin/env python3
"""動作確認用の「にせのカメラ」(本物のカメラではありません)。富士フイルム式の挨拶で答える。

- 1回目の接続は、挨拶を読んだあと、何も返さずに閉じる(本物のカメラが最初は返事をしなかったことの再現と、つなぎ直しの確認)。
- 2回目の接続は、最初の2回の挨拶に「使用中(Init_Fail 0x2019)」と返し、3回目の挨拶で受け入れる。
- 2回目からは、「版(0x8F53E4F2)、GUID、名前(54バイト)」で全体82バイトの挨拶だけを受け付ける。標準の書き方は無視して閉じる。
- OpenSession は、番号(トランザクション)が 1 のときだけ成功にする。
- 挨拶のあとの命令と返事は、PTP/IP の形ではなく、USB と同じ形のコンテナ(長さ4+種類2+コード2+番号4)で行う。
- --no-getobject を付けると、GetObject(0x1009)には「未対応」と返し、GetPartialObject(0x101B)で1MBずつ渡す。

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

OPS = [0x1001, 0x1002, 0x1003, 0x1004, 0x1007, 0x1008, 0x1009, 0x1015, 0x9801, 0x9802]
EVENTS = [0x4002, 0x4006, 0x400D]
PROPS = [0x5001, 0xD173, 0xD174, 0xD212]


def device_info():
    return (u16(100) + u32(0x0000000E) + u16(100) + ptp_str('') + u16(0)
            + arr16(OPS) + arr16(EVENTS) + arr16(PROPS) + arr16([]) + arr16([0x3801])
            + ptp_str('FUJIFILM') + ptp_str('X-H2 (fake)') + ptp_str('Ver.0.00'))


def object_info():
    return (u32(0x00010001) + u16(0x3801) + u16(0) + u32(len(JPEG)) + u16(0x3808) + u32(5000)
            + u32(160) + u32(120) + u32(6000) + u32(4000) + u32(24) + u32(0) + u16(0) + u32(0) + u32(1)
            + ptp_str('DSCF0001.JPG') + ptp_str('20261130T120000') + ptp_str('') + ptp_str(''))


class State:
    def __init__(self, shot_delay):
        self.handles = []
        self.event_socks = []
        self.lock = threading.Lock()
        self.shot_delay = shot_delay
        self.shot_scheduled = False
        self.no_getobject = False
        self.connections = 0
        self.changes_sent = False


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
            socks = list(state.event_socks)
        for s in socks:
            try:
                s.sendall(pkt(8, u16(0x4002) + u32(0) + u32(1) + u32(0) + u32(0)))
            except OSError:
                pass

    threading.Thread(target=shoot, daemon=True).start()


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
                if op == 0x1002:
                    if tid != 1:
                        code = 0x2005
                    else:
                        schedule_shot(state)
                elif op == 0x1001:
                    send_usb_data(sock, op, tid, device_info())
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
                    send_usb_data(sock, op, tid, object_info())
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
    args = ap.parse_args()
    state = State(args.shot_delay)
    state.no_getobject = args.no_getobject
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
