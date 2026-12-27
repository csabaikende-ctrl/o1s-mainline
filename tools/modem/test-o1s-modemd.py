#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Laptop test for o1s-modemd.py: runs its boot, RFS and AT code against a
fake driver (no phone, no root). The boot calls are checked against what
stock cbd does on the phone (docs/MODEM.md).

  python3 -I tools/modem/test-o1s-modemd.py [radio-image-or-toc]

Without an argument a synthetic radio image with the phone's TOC values is
used. A real radio image only needs its first 0x4254460 bytes."""
import importlib.util
import os
import struct
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('modemd', os.path.join(HERE, 'o1s-modemd.py'))
md = importlib.util.module_from_spec(spec)
spec.loader.exec_module(md)

# the phone's TOC (radio partition, 2026-12-27)
TOC = [('TOC', 0x0, 0x40008000, 0x410), ('BOOT', 0x420, 0x40000000, 0x3b3c),
       ('MAIN', 0x3f60, 0x40010000, 0x3cffd70), ('VSS', 0x3d03ce0, 0x4d000000, 0x550474),
       ('NV', 0x0, 0x49a00000, 0x100000), ('OFFSET', 0x80000, 0x0, 0x80000),
       ('INFO', 0x4254160, 0x40009000, 0x2dc)]
# what stock cbd sent on the phone, from the kernel log of a CP restart
STOCK = [('ioctl', md.IOCTL_MODEM_ON), ('sec', 2, 0, 0),
         ('xmit', 0x8000, 0x410), ('xmit', 0x0, 0x3b3c), ('xmit', 0x10000, 0x3cffd70),
         ('xmit', 0xd000000, 0x550474), ('xmit', 0x9a00000, 0x100000),
         ('sec', 7, 0x8000, 0x410), ('sec', 12, 0xd000000, 0x550474),
         ('sec', 0, 0x3b3c, 0x3cffd70),
         ('ioctl', md.IOCTL_MODEM_DL_START), ('ioctl', md.IOCTL_MODEM_BOOT_ON),
         ('hs', 0x900d), ('hs', 0x9f00), ('ioctl', md.IOCTL_MODEM_BOOT_OFF)]


def synth_radio(path):
    with open(path, 'wb') as f:
        hdr = b''
        for i, (n, off, addr, size) in enumerate(TOC):
            hdr += n.encode().ljust(12, b'\0') + struct.pack('<5I', off, addr, size, 0, i)
        f.write(hdr.ljust(0x420, b'\0'))
        f.truncate(0x4254160 + 0x2dc)
        for n, off, addr, size in TOC:
            if n in ('BOOT', 'MAIN', 'VSS'):       # a marker at each image start
                f.seek(off)
                f.write(n.encode())


class FakeDriver:
    """Stands in for fcntl.ioctl and the boot channel reads/writes."""

    def __init__(self, radio):
        self.calls, self.pending, self.radio = [], [], radio

    def ioctl(self, fd, req, arg=0):
        if req == md.IOCTL_MODEM_XMIT_BOOT:
            addr, size, m_off, b_off, mode, ln = struct.unpack('<QIIIII', arg)
            self.calls.append(('xmit', m_off, size))
            import ctypes
            head = ctypes.string_at(addr, min(size, 4))
            self.heads = getattr(self, 'heads', {})
            self.heads[m_off] = head
        elif req == md.IOCTL_SECURITY_REQ:
            mode, a, b, _ = struct.unpack('<IIII', arg)
            self.calls.append(('sec', mode, a, b))
        elif req == md.IOCTL_MODEM_STATUS:
            return 4
        else:
            self.calls.append(('ioctl', req))
        return 0

    def write(self, fd, data):
        if len(data) == 4 and fd == self.boot_fd:
            q = struct.unpack('<I', data)[0]
            self.calls.append(('hs', q))
            self.pending.append(struct.pack('<I', q + 0x1000))
            return 4
        return real_write(fd, data)

    def read(self, fd, n):
        if fd == self.boot_fd and self.pending:
            return self.pending.pop(0)
        return real_read(fd, n)


real_write, real_read, real_open = os.write, os.read, os.open


def main():
    ok = True
    with tempfile.TemporaryDirectory() as tmp:
        radio = sys.argv[1] if len(sys.argv) > 1 else os.path.join(tmp, 'radio.img')
        if len(sys.argv) <= 1:
            synth_radio(radio)
        nv = os.path.join(tmp, 'nv_data.bin')
        with open(nv, 'wb') as f:
            f.write(bytes(range(256)) * (md.NV_SIZE // 256))
        dev = os.path.join(tmp, 'dev')
        os.mkdir(dev)
        open(os.path.join(dev, 'umts_boot0'), 'wb').close()
        md.RADIO, md.NV_COPY, md.DEV, md.LOG_PATH = radio, nv, dev, os.path.join(tmp, 'log')

        fake = FakeDriver(radio)
        md.fcntl.ioctl = fake.ioctl
        orig_open = os.open

        def fake_open(path, flags, *a):
            fd = orig_open(path, flags, *a)
            if path.endswith('umts_boot0'):
                fake.boot_fd = fd
            return fd
        md.os.open = fake_open
        md.os.write = fake.write
        md.os.read = fake.read
        toc = md.read_toc(radio)
        boot = md.boot_cp(toc, md.check_nv_copy())
        md.os.open, md.os.write, md.os.read = real_open, real_write, real_read

        if fake.calls != STOCK:
            ok = False
            print('FAIL boot sequence differs from stock:')
            for i in range(max(len(fake.calls), len(STOCK))):
                a = fake.calls[i] if i < len(fake.calls) else None
                b = STOCK[i] if i < len(STOCK) else None
                print('  %s %s | stock %s' % ('  ' if a == b else '!!', a, b))
        else:
            print('ok   boot sequence = stock cbd (%d steps)' % len(STOCK))
        if len(sys.argv) <= 1:
            heads = fake.heads
            want = {0x0: b'BOOT', 0x10000: b'MAIN', 0xd000000: b'VSS\0', 0x8000: b'TOC\0',
                    0x9a00000: bytes([0, 1, 2, 3])}
            bad = {k: (heads.get(k), v) for k, v in want.items() if heads.get(k) != v}
            print(('ok   image data lands at the right offsets' if not bad
                   else 'FAIL image data: %s' % bad))
            ok &= not bad

        # RFS: NV read, NV write, open, out of range
        r, w = os.pipe()
        rfs = md.Rfs(w, nv)
        rfs.feed(struct.pack('<IBBII', 14, 1, 7, 0x10, 4))
        resp = real_read(r, 100)
        exp = struct.pack('<IBBBII', 6 + 9 + 4, 1, 7, 1, 0x10, 4) + bytes([16, 17, 18, 19])
        t1 = resp == exp
        msg = struct.pack('<IBBII', 14 + 3, 2, 8, 0x20, 3) + b'xyz'
        rfs.feed(msg[:5])            # split across two reads
        rfs.feed(msg[5:])
        real_read(r, 100)
        with open(nv, 'rb') as f:
            f.seek(0x20)
            t2 = f.read(3) == b'xyz'
        rfs.feed(struct.pack('<IBBII', 14, 1, 9, md.NV_SIZE - 2, 4))
        t3 = real_read(r, 100)[6:7] == b'\0'
        print('%s RFS NV read / split write / range check' % ('ok  ' if t1 and t2 and t3 else 'FAIL'))
        ok &= t1 and t2 and t3

        # AT: response assembled across reads, queued second command
        r2, w2 = os.pipe()
        at = md.At(w2)
        out = []
        md.reply = lambda conn, text: out.append((conn, text))
        at.submit('c1', 'AT+CGMI')
        at.submit('c2', 'AT')
        at.feed(b'\r\nSAMSUNG\r\n')
        at.feed(b'\r\nOK\r\n')
        at.feed(b'\r\nOK\r\n')
        sent = real_read(r2, 100)
        t4 = out == [('c1', 'SAMSUNG\nOK'), ('c2', 'OK')] and sent == b'AT+CGMI\rAT\r'
        print('%s AT replies and queueing' % ('ok  ' if t4 else 'FAIL %r %r' % (out, sent)))
        ok &= t4
    print('ALL OK' if ok else 'FAILED')
    sys.exit(0 if ok else 1)


if __name__ == '__main__':
    main()
