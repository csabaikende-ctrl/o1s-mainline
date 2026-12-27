#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""o1s-modemd: boot the Galaxy S21 (o1s) Shannon modem from Linux and serve it.

Experimental. Runs as root on the phone, with the samsung-shannon-e2100
module loaded (kernel built with O1S_MODEM=1). See docs/MODEM.md.

  o1s-modemd.py prepare-nv     copy nv_data.bin from efs (mounted read-only,
                               no journal replay) to the working copy
  o1s-modemd.py run            boot the CP, then serve RFS and the AT socket
  o1s-modemd.py plan           print the boot steps for this phone's radio
                               partition and NV copy, touching no device
  o1s-modemd.py at <command>   send an AT command to a running daemon
  o1s-modemd.py status         ask a running daemon for its state

Boot sequence (stock cbd on this phone, recorded in docs/MODEM.md):
  MODEM_ON (power, or reset if powered) -> secure re-init (mode 2) ->
  load TOC, BOOT, MAIN, VSS, NV -> secure checks TOC (7), VSS (12),
  BOOT+MAIN (0) -> boot magic (DL_START) -> AP2CP_CFG and wait for the CP
  bootloader (BOOT_ON) -> handshake 0x900d, 0x9f00 -> wait for PHONE_START
  (BOOT_OFF, needs umts_ipc0 and umts_rfs0 open).

Safety:
  - The radio partition is opened read-only. Nothing is ever written to a
    block device.
  - efs is only ever mounted read-only with noload. The CP's NV writes go to
    the working copy (NV_COPY), never back to efs.
  - This is not a phone stack: emergency calls must not be relied on.

The RFS and AT handling follow the Samsung protocols as Samsung's cpif and
the S8+ mainline port (proshiv85-byte/exynos8895-mainline) use them; this
file is written for the S21 and shares no code with that port's daemon.
"""
import ctypes
import fcntl
import os
import select
import socket
import struct
import subprocess
import sys
import tempfile
import time

RADIO = os.environ.get('RADIO', '/dev/disk/by-partlabel/radio')
EFS = os.environ.get('EFS', '/dev/disk/by-partlabel/efs')
STATE_DIR = os.environ.get('STATE_DIR', '/var/lib/o1s-modem')
NV_COPY = os.environ.get('NV_COPY', os.path.join(STATE_DIR, 'nv_data.bin'))
SOCK = os.environ.get('SOCK', '/run/o1s-modem.sock')
LOG_PATH = os.environ.get('LOG', '/var/log/o1s-modemd.log')
AT_TIMEOUT = float(os.environ.get('AT_TIMEOUT', '20'))
DEV = os.environ.get('DEV_DIR', '/dev')

CP_BASE = 0x40000000            # CP-side address of the start of cp_rmem
NV_SIZE = 0x100000
VSS_SIZE = 0x800000             # the driver fills the high half of p3 itself

# ioctls of the samsung-shannon(-e2100) driver, _IO('o', nr)
IOCTL_MODEM_ON = 0x6f19
IOCTL_MODEM_OFF = 0x6f20
IOCTL_MODEM_BOOT_ON = 0x6f22
IOCTL_MODEM_BOOT_OFF = 0x6f23
IOCTL_MODEM_STATUS = 0x6f27
IOCTL_MODEM_DL_START = 0x6f28
IOCTL_MODEM_XMIT_BOOT = 0x6f40
IOCTL_SECURITY_REQ = 0x6f53

SEC_NORMAL, SEC_RE_INIT, SEC_MANUAL, SEC_VSS = 0, 2, 7, 12
HANDSHAKES = ((0x900d, 0xa00d), (0x9f00, 0xaf00))

t0 = time.time()
_log = None


def log(*a):
    global _log
    line = '%9.3f %s' % (time.time() - t0, ' '.join(str(x) for x in a))
    if _log is None:
        try:
            _log = open(LOG_PATH, 'a', buffering=1)
        except OSError:
            _log = sys.stderr
    _log.write(line + '\n')


def die(msg):
    sys.stderr.write('o1s-modemd: %s\n' % msg)
    sys.exit(1)


# ------------------------------------------------------------ TOC and plan
def read_toc(path):
    """32-byte entries: name[12], file offset, CP address, size, crc, index."""
    with open(path, 'rb') as f:
        d = f.read(0x400)
    if d[:4] != b'TOC\0':
        raise ValueError('%s does not start with a modem TOC' % path)
    toc = {}
    for i in range(0, len(d), 32):
        name = d[i:i + 12].split(b'\0')[0].decode('ascii', 'replace')
        if not name:
            break
        off, addr, size, crc, idx = struct.unpack('<5I', d[i + 12:i + 32])
        toc[name] = {'off': off, 'addr': addr, 'size': size, 'crc': crc}
    for need in ('TOC', 'BOOT', 'MAIN', 'VSS', 'NV'):
        if need not in toc:
            raise ValueError('modem TOC has no %s entry' % need)
    return toc


def boot_plan(toc):
    """The boot as a list of steps, in stock cbd's order."""
    def mo(name):
        return toc[name]['addr'] - CP_BASE
    steps = [('ioctl', 'MODEM_ON'),
             ('security', SEC_RE_INIT, 0, 0)]
    for name in ('TOC', 'BOOT', 'MAIN', 'VSS'):
        steps.append(('load', name, toc[name]['off'], mo(name), toc[name]['size']))
    steps.append(('load_nv', mo('NV'), toc['NV']['size']))
    steps += [('security', SEC_MANUAL, mo('TOC'), toc['TOC']['size']),
              ('security', SEC_VSS, mo('VSS'), toc['VSS']['size']),
              ('security', SEC_NORMAL, toc['BOOT']['size'], toc['MAIN']['size']),
              ('ioctl', 'DL_START'),
              ('ioctl', 'BOOT_ON')]
    steps += [('handshake', q, r) for q, r in HANDSHAKES]
    steps.append(('ioctl', 'BOOT_OFF'))
    return steps


def fmt_step(s):
    if s[0] == 'load':
        return 'load %-4s radio+%#010x -> cp_rmem+%#010x (%#x bytes)' % s[1:]
    if s[0] == 'load_nv':
        return 'load NV   %s -> cp_rmem+%#010x (%#x bytes)' % (NV_COPY, s[1], s[2])
    if s[0] == 'security':
        return 'security mode %d (%#x, %#x)' % s[1:]
    if s[0] == 'handshake':
        return 'handshake %#06x, expect %#06x' % s[1:]
    return 'ioctl %s' % s[1]


# ------------------------------------------------------------ NV copy
def prepare_nv():
    if os.path.exists(NV_COPY):
        die('%s exists already; remove it first to copy again' % NV_COPY)
    real = os.path.realpath(EFS)
    if not os.path.exists(real):
        die('no efs partition at %s' % EFS)
    os.makedirs(STATE_DIR, mode=0o700, exist_ok=True)
    mnt = tempfile.mkdtemp(prefix='o1s-efs-')
    try:
        # ro + noload: no journal replay, so the filesystem is not written
        r = subprocess.run(['mount', '-t', 'ext4', '-o', 'ro,noload,nosuid,nodev,noexec',
                            real, mnt], capture_output=True, text=True)
        if r.returncode:
            die('mounting efs read-only failed: %s' % r.stderr.strip())
        try:
            src = os.path.join(mnt, 'nv_data.bin')
            with open(src, 'rb') as f:
                data = f.read()
        finally:
            subprocess.run(['umount', mnt])
    finally:
        os.rmdir(mnt)
    if len(data) != NV_SIZE:
        die('nv_data.bin is %d bytes, expected %d' % (len(data), NV_SIZE))
    fd = os.open(NV_COPY, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, 'wb') as f:
        f.write(data)
    print('NV copy written to %s (efs untouched)' % NV_COPY)


def check_nv_copy():
    real = os.path.realpath(NV_COPY)
    if real.startswith('/dev/') or not os.path.isfile(real):
        die('NV_COPY must be a regular file: %s' % NV_COPY)
    if os.path.getsize(real) != NV_SIZE:
        die('%s is not %d bytes' % (NV_COPY, NV_SIZE))
    return real


# ------------------------------------------------------------ boot
def xmit(boot, data, m_off):
    buf = ctypes.create_string_buffer(data, len(data))
    # struct modem_firmware: u64 binary, u32 size, m_offset, b_offset, mode, len
    arg = struct.pack('<QIIIII', ctypes.addressof(buf), len(data), m_off, 0, 0, len(data))
    fcntl.ioctl(boot, IOCTL_MODEM_XMIT_BOOT, arg)


def security(boot, mode, a, b):
    # struct modem_sec_req: mode, size_boot, size_main, dummy
    ret = fcntl.ioctl(boot, IOCTL_SECURITY_REQ, struct.pack('<IIII', mode, a, b, 0))
    log('security mode %d (%#x, %#x)' % (mode, a, b))
    return ret


def read_exact(fd, n, timeout):
    end = time.time() + timeout
    out = b''
    while len(out) < n:
        if time.time() > end:
            raise TimeoutError('no answer from the CP')
        d = os.read(fd, n - len(out))     # the driver returns 0 after 100 ms
        out += d
    return out


def boot_cp(toc, nv_path):
    ioctls = {'MODEM_ON': IOCTL_MODEM_ON, 'DL_START': IOCTL_MODEM_DL_START,
              'BOOT_ON': IOCTL_MODEM_BOOT_ON, 'BOOT_OFF': IOCTL_MODEM_BOOT_OFF}
    boot = os.open(os.path.join(DEV, 'umts_boot0'), os.O_RDWR)
    radio = os.open(RADIO, os.O_RDONLY)
    try:
        for s in boot_plan(toc):
            log(fmt_step(s))
            if s[0] == 'ioctl':
                fcntl.ioctl(boot, ioctls[s[1]])
            elif s[0] == 'security':
                security(boot, *s[1:])
            elif s[0] == 'load':
                data = os.pread(radio, s[4], s[2])
                if len(data) != s[4]:
                    raise IOError('short read of %s' % s[1])
                xmit(boot, data, s[3])
            elif s[0] == 'load_nv':
                with open(nv_path, 'rb') as f:
                    xmit(boot, f.read(s[2]), s[1])
            elif s[0] == 'handshake':
                os.write(boot, struct.pack('<I', s[1]))
                got = struct.unpack('<I', read_exact(boot, 4, 5))[0]
                if got != s[2]:
                    raise RuntimeError('handshake %#x: got %#x' % (s[1], got))
    finally:
        os.close(radio)
    log('CP online')
    return boot


# ------------------------------------------------------------ RFS (NV)
class Rfs:
    """The CP's file access. Only NV reads and writes are served, against the
    working copy; any other request is answered 'no such file'."""
    NV_READ, NV_WRITE, OPEN = 0x01, 0x02, 0x11

    def __init__(self, fd, nv_path):
        self.fd, self.nv, self.buf = fd, nv_path, b''

    def feed(self, data):
        self.buf += data
        while len(self.buf) >= 6:
            length = struct.unpack('<I', self.buf[:4])[0]
            if length < 6 or length > 0x200000:
                log('rfs: bad length %d, dropping %d bytes' % (length, len(self.buf)))
                self.buf = b''
                return
            if len(self.buf) < length:
                return
            msg, self.buf = self.buf[:length], self.buf[length:]
            self.handle(msg)

    def handle(self, msg):
        _, cmd, rid = struct.unpack('<IBB', msg[:6])
        data = msg[6:]
        if cmd in (self.NV_READ, self.NV_WRITE) and len(data) >= 8:
            off, ln = struct.unpack('<II', data[:8])
            if off + ln > NV_SIZE:
                log('rfs: NV access out of range %#x+%#x' % (off, ln))
                body = struct.pack('<BII', 0, off, 0)
            elif cmd == self.NV_READ:
                with open(self.nv, 'rb') as f:
                    f.seek(off)
                    d = f.read(ln)
                body = struct.pack('<BII', 1, off, len(d)) + d
                log('rfs: NV read %#x+%#x' % (off, ln))
            else:
                d = data[8:8 + ln]
                with open(self.nv, 'r+b') as f:
                    f.seek(off)
                    f.write(d)
                    f.flush()
                    os.fsync(f.fileno())
                body = struct.pack('<BII', 1, off, len(d))
                log('rfs: NV write %#x+%#x' % (off, len(d)))
        elif cmd == self.OPEN and len(data) >= 8:
            _, plen = struct.unpack('<II', data[:8])
            log('rfs: open %r -> ENOENT' % data[8:8 + plen])
            body = struct.pack('<iI', -1, 2)
        else:
            log('rfs: unhandled cmd %#x id %d len %d' % (cmd, rid, len(msg)))
            return
        os.write(self.fd, struct.pack('<IBB', 6 + len(body), cmd, rid) + body)


# ------------------------------------------------------------ AT
class At:
    """One AT command at a time on umts_router; answers go back to the client."""

    def __init__(self, fd):
        self.fd, self.queue, self.buf, self.deadline = fd, [], b'', 0

    def submit(self, conn, cmd):
        self.queue.append((conn, cmd))
        if len(self.queue) == 1:
            self._send()

    def _send(self):
        self.buf = b''
        self.deadline = time.time() + AT_TIMEOUT
        os.write(self.fd, self.queue[0][1].encode() + b'\r')

    def _finish(self, text):
        conn, _ = self.queue.pop(0)
        reply(conn, text)
        if self.queue:
            self._send()

    def feed(self, data):
        if not self.queue:
            for line in data.decode(errors='replace').split('\r\n'):
                if line.strip():
                    log('at unsolicited:', line.strip())
            return
        self.buf += data
        text = self.buf.decode(errors='replace')
        lines = [x.strip() for x in text.replace('\r', '\n').split('\n') if x.strip()]
        if lines and (lines[-1] in ('OK', 'ERROR') or lines[-1].startswith('+CME ERROR')
                      or lines[-1].startswith('+CMS ERROR')):
            self._finish('\n'.join(lines))

    def tick(self):
        if self.queue and time.time() > self.deadline:
            self._finish('TIMEOUT')


def reply(conn, text):
    try:
        conn.sendall(text.encode() + b'\n.\n')
    except OSError:
        pass


# ------------------------------------------------------------ main loop
def run():
    nv_path = check_nv_copy()
    toc = read_toc(RADIO)
    log('radio', RADIO, ' '.join('%s@%#x' % (n, e['addr']) for n, e in toc.items()))
    # the CP sends PHONE_START only once both of these are open
    ipc = os.open(os.path.join(DEV, 'umts_ipc0'), os.O_RDWR | os.O_NONBLOCK)
    rfs_fd = os.open(os.path.join(DEV, 'umts_rfs0'), os.O_RDWR | os.O_NONBLOCK)
    boot = boot_cp(toc, nv_path)
    router = os.open(os.path.join(DEV, 'umts_router'), os.O_RDWR | os.O_NONBLOCK)
    rfs, at = Rfs(rfs_fd, nv_path), At(router)

    try:
        os.unlink(SOCK)
    except FileNotFoundError:
        pass
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(SOCK)
    os.chmod(SOCK, 0o600)
    srv.listen(4)
    clients = {}
    ipc_count = 0
    while True:
        rl = [ipc, rfs_fd, router, srv] + list(clients)
        r, _, _ = select.select(rl, [], [], 0.5)
        at.tick()
        for x in r:
            if x is srv:
                c, _ = srv.accept()
                clients[c] = b''
            elif x in clients:
                d = x.recv(4096)
                if not d:
                    del clients[x]
                    x.close()
                    continue
                clients[x] += d
                while b'\n' in clients[x]:
                    line, clients[x] = clients[x].split(b'\n', 1)
                    command(x, line.decode(errors='replace').strip(), at, boot, ipc_count)
            else:
                try:
                    d = os.read(x, 65536)
                except BlockingIOError:
                    continue
                if not d:
                    continue
                if x == rfs_fd:
                    rfs.feed(d)
                elif x == router:
                    at.feed(d)
                else:
                    ipc_count += 1
                    if ipc_count <= 50:
                        log('ipc rx', d[:32].hex(' '))


def command(conn, line, at, boot, ipc_count):
    if line.startswith('at '):
        at.submit(conn, line[3:].strip())
    elif line == 'status':
        st = fcntl.ioctl(boot, IOCTL_MODEM_STATUS)
        reply(conn, 'modem state %d, ipc messages %d' % (st, ipc_count))
    else:
        reply(conn, 'commands: at <command>, status')


def client(cmd):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(SOCK)
    s.sendall(cmd.encode() + b'\n')
    buf = b''
    while not buf.endswith(b'\n.\n'):
        d = s.recv(65536)
        if not d:
            break
        buf += d
    print(buf[:-3].decode(errors='replace').strip())


def main():
    if len(sys.argv) < 2:
        die(__doc__.split('\n\n')[1])
    cmd = sys.argv[1]
    if cmd == 'plan':
        toc = read_toc(RADIO)
        for n, e in toc.items():
            print('TOC %-6s off %#010x addr %#010x size %#010x' % (n, e['off'], e['addr'], e['size']))
        for s in boot_plan(toc):
            print(fmt_step(s))
    elif cmd == 'prepare-nv':
        prepare_nv()
    elif cmd == 'run':
        if os.geteuid():
            die('run needs root')
        run()
    elif cmd == 'at':
        client('at ' + ' '.join(sys.argv[2:]))
    elif cmd == 'status':
        client('status')
    else:
        die('unknown command %r' % cmd)


if __name__ == '__main__':
    main()
