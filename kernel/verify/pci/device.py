"""Minimal vfio-user test fixture for QEMU. No DMA or physical device."""
import array
import os
import socket
from struct import pack, unpack_from


class Dock:
    """Healthy 100 MHz board with two synthetic rising edges on channel 8."""
    def __init__(self):
        self.irq = None
        self.cfg = bytearray(256)
        for off, value in [(0, 0x4d4322c2), (4, 0x100000), (8, 0x05800001),
                           (0x34, 0x40), (0x40, 0x00800005)]:  # 64-bit MSI
            self.cfg[off:off+4] = pack("<I", value)
        self.reg = {
            0: 0x4d435431, 4: 0xb0060b, 8: 100000000, 12: 0x101, 0x1c: 1024, 0x68: 0x300,
            0x84: 2047, 0x80: 3, 0x90: 14, 0x100: 0x4d534931, 0x104: 1,
            0x110: 0x01234567, 0x114: 0x89abcdef, 0x118: 0x76543210, 0x11c: 0xfedcba98,
        }
        for i, word in enumerate(unpack_from("<4I", b"bin_centers".ljust(16, b"\0"))):
            self.reg[0xac + 4*i] = word
        self.events = []
        self.div = {}

    def write(self, off, value):
        r = self.reg
        r[off] = value
        if off == 0x94:
            assert r[0x8c] in (8, 9) and r[0x84] & (1 << r[0x8c])
            self.div[r[0x8c]] = value
        if off == 0x98:  # CAL completes immediately
            r[off] = 1024 | (value & 31)
        if off == 0x18:
            r[0x84] = 2047 & ~value
            if value == 256:
                assert self.div == {8: 9999, 9: 9999999}
                self.events = [(0x80084000, r[32]+500), (0x80082000, r[32]+600)]
        if self.irq is not None and self.events and r.get(0x108) and r.get(16):
            r[0x108] = 0
            os.eventfd_write(self.irq, 1)

    def read(self, off):
        if off == 0x94:
            return self.div.get(self.reg[0x8c], 0)
        if off == 12:
            return self.reg[12] | len(self.events) << 16
        if off == 32:
            self.reg[32] = self.reg.get(32, 0) + 100000
        if off == 0x28 and self.events:
            header, self.reg[0x2c] = self.events.pop(0)
            return header
        return self.reg.get(off, 0)

    def request(self, cmd, req, fds):
        if cmd == 1:  # version
            return req[:4] + b'{"capabilities":{"max_msg_fds":1}}\0'
        if cmd == 3:  # DMA unmap
            return req[:24]
        if cmd == 4:  # resettable PCI device
            return pack("<4I", 16, 3, 9, 5)
        if cmd in (5, 7):
            index = unpack_from("<I", req, 8)[0]
            if cmd == 5:  # BAR0 and configuration space
                size = {0: 1 << 20, 7: 256}.get(index, 0)
                return pack("<4IQQ", 32, 3 if size else 0, index, 0, size, index << 40)
            return pack("<4I", 16, int(index == 1), index, int(index == 1))
        if cmd == 8:  # attach the one MSI eventfd
            if unpack_from("<I", req, 8)[0] == 1:
                if self.irq is not None:
                    os.close(self.irq)
                self.irq = fds.pop(0) if fds else None
        elif cmd in (9, 10):
            off, index, size = unpack_from("<QII", req)
            data = b""
            if index == 7:
                if cmd == 9:
                    data = self.cfg[off:off+size]
                elif off >= 4:
                    self.cfg[off:off+size] = req[16:]
            else:
                assert index == 0 and size == 4 and not off % 4
                if cmd == 9:
                    data = pack("<I", self.read(off))
                else:
                    self.write(off, unpack_from("<I", req, 16)[0])
            return req[:16] + data
        elif cmd not in (2, 13):  # no DMA or reset state needed
            return None
        return b""


def serve(conn):
    device = Dock()
    while True:
        header, anc, _, _ = conn.recvmsg(16, 4096, socket.MSG_WAITALL)
        if not header:
            return
        seq, cmd, size, flags, _ = unpack_from("<HHIII", header)
        req = conn.recv(size-16, socket.MSG_WAITALL) if size > 16 else b""
        fds = []
        for _, kind, data in anc:
            if kind == socket.SCM_RIGHTS:
                fds.extend(array.array("i", data))
        response = device.request(cmd, req, fds)
        for fd in fds:
            os.close(fd)
        if not flags & 16:  # posted writes need no reply
            error = 22 if response is None else 0
            body = response or b""
            conn.sendall(pack("<HHIII", seq, cmd, 16+len(body), 33 if error else 1, error) + body)


with socket.socket(socket.AF_UNIX) as listener:
    listener.bind("device.sock")
    listener.listen()
    client, _ = listener.accept()
    os.unlink("device.sock")
    with client:
        serve(client)
