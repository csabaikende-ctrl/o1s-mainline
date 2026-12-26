#!/usr/bin/env python3
"""o1s-nbd-server - serve the o1s root image to a tethered phone over NBD.

Pure Python 3 standard library, so the same file runs on Windows, Linux and
macOS. It is the Windows replacement for qemu-nbd in tools/tether-root.sh.

The base image stays read-only. Everything the phone writes goes to an
overlay next to it (two files, IMAGE.ovl.idx and IMAGE.ovl.dat), the same idea
as tether-root.sh's qcow2 overlay, so the image can always be reset or merged.

  serve   o1s-nbd-server.py serve rootfs-o1s.img [--bind 10.21.0.1] [--port 10809]
  import  o1s-nbd-server.py import SOURCE.img DEST.img
          copy a raw image, skipping zero blocks (sparse on NTFS too)
  info    o1s-nbd-server.py info rootfs-o1s.img     show overlay use
  merge   o1s-nbd-server.py merge rootfs-o1s.img    write the overlay into the
          image and delete it (phone off, server stopped)

Speaks the fixed-newstyle NBD handshake (NBD_OPT_EXPORT_NAME and NBD_OPT_GO),
which busybox nbd-client, the Linux kernel client and qemu all use.
"""
import argparse
import array
import errno
import os
import socket
import struct
import sys
import threading

EXPORT = "o1s"
CLUSTER = 64 * 1024
IDX_MAGIC = b"O1SOVL1\0"
IDX_HDR = struct.Struct(">8sQI")          # magic, image size, cluster size

NBDMAGIC = b"NBDMAGIC"
IHAVEOPT = b"IHAVEOPT"
REPLY_MAGIC = 0x3E889045565A9
REQ_MAGIC = 0x25609513
SIMPLE_REPLY = 0x67446698
FLAG_FIXED_NEWSTYLE, FLAG_NO_ZEROES = 1, 2
OPT_EXPORT_NAME, OPT_ABORT, OPT_LIST, OPT_INFO, OPT_GO = 1, 2, 3, 6, 7
REP_ACK, REP_SERVER, REP_INFO = 1, 2, 3
REP_ERR_UNSUP, REP_ERR_INVALID, REP_ERR_UNKNOWN = 2**31 + 1, 2**31 + 3, 2**31 + 6
INFO_EXPORT = 0
TF_HAS_FLAGS, TF_READ_ONLY, TF_SEND_FLUSH, TF_SEND_FUA, TF_SEND_TRIM = 1, 2, 4, 8, 32
CMD_READ, CMD_WRITE, CMD_DISC, CMD_FLUSH, CMD_TRIM = 0, 1, 2, 3, 4
CMDFLAG_FUA = 1
EIO, EPERM, EINVAL, ENOSPC = 5, 1, 22, 28
MAX_REQ = 32 * 1024 * 1024


def log(msg):
    print(msg, flush=True)


def set_sparse(f):
    """Mark a file sparse on Windows (NTFS). Linux/macOS files are sparse anyway."""
    if os.name != "nt":
        return True
    try:
        import ctypes
        import msvcrt
        from ctypes import wintypes
        h = msvcrt.get_osfhandle(f.fileno())
        ret = wintypes.DWORD()
        ok = ctypes.windll.kernel32.DeviceIoControl(
            wintypes.HANDLE(h), 0x000900C4, None, 0, None, 0, ctypes.byref(ret), None)
        return bool(ok)
    except Exception:
        return False


class Disk:
    """Read-only base image plus a cluster overlay (index + appended data)."""

    def __init__(self, image, readonly=False):
        self.lock = threading.Lock()
        self.readonly = readonly
        self.base = open(image, "rb")
        self.base.seek(0, 2)
        self.size = self.base.tell()
        if self.size % 512:
            raise SystemExit(f"{image}: size {self.size} is not a multiple of 512")
        self.nclusters = (self.size + CLUSTER - 1) // CLUSTER
        self.idx_path, self.dat_path = image + ".ovl.idx", image + ".ovl.dat"
        exists = os.path.exists(self.idx_path)
        if exists != os.path.exists(self.dat_path):
            raise SystemExit(f"only one of {self.idx_path} / {self.dat_path} exists: overlay is broken, delete both")
        if not exists:
            if readonly:
                self.map = array.array("I", bytes(4 * self.nclusters))
                self.idx = self.dat = None
                self.next_slot = 0
                return
            with open(self.idx_path, "wb") as f:
                f.write(IDX_HDR.pack(IDX_MAGIC, self.size, CLUSTER))
                f.truncate(IDX_HDR.size + 4 * self.nclusters)
            open(self.dat_path, "wb").close()
        mode = "rb" if readonly else "r+b"
        self.idx = open(self.idx_path, mode)
        self.dat = open(self.dat_path, mode)
        magic, size, cl = IDX_HDR.unpack(self.idx.read(IDX_HDR.size))
        if magic != IDX_MAGIC or cl != CLUSTER:
            raise SystemExit(f"{self.idx_path} is not an o1s overlay index")
        if size != self.size:
            raise SystemExit(f"overlay was made for a {size}-byte image, image is now {self.size} bytes: "
                             f"merge or delete {self.idx_path} and {self.dat_path}")
        self.map = array.array("I")
        self.map.frombytes(self.idx.read(4 * self.nclusters))
        if len(self.map) != self.nclusters:
            raise SystemExit(f"{self.idx_path} is truncated")
        if sys.byteorder == "little":
            self.map.byteswap()          # stored big-endian
        self.dat.seek(0, 2)
        self.next_slot = self.dat.tell() // CLUSTER
        used = max(self.map) if self.map else 0
        if used > self.next_slot:
            raise SystemExit(f"{self.dat_path} is shorter than its index: overlay is broken")

    def used_clusters(self):
        return sum(1 for s in self.map if s)

    def _base_read(self, off, n):
        self.base.seek(off)
        b = self.base.read(n)
        return b + bytes(n - len(b))

    def _cluster(self, c):
        """Current content of one whole cluster."""
        slot = self.map[c]
        n = min(CLUSTER, self.size - c * CLUSTER)
        if slot:
            self.dat.seek((slot - 1) * CLUSTER)
            b = self.dat.read(n)
            return b + bytes(n - len(b))
        return self._base_read(c * CLUSTER, n)

    def read(self, off, n):
        out = bytearray()
        with self.lock:
            while n:
                c, o = divmod(off, CLUSTER)
                k = min(n, CLUSTER - o, self.size - off)
                slot = self.map[c]
                if slot:
                    self.dat.seek((slot - 1) * CLUSTER + o)
                    b = self.dat.read(k)
                    out += b + bytes(k - len(b))
                else:
                    out += self._base_read(off, k)
                off += k
                n -= k
        return bytes(out)

    def write(self, off, data):
        with self.lock:
            pos = 0
            while pos < len(data):
                c, o = divmod(off, CLUSTER)
                k = min(len(data) - pos, CLUSTER - o)
                slot = self.map[c]
                if not slot:
                    # Copy-up: the cluster's old content, then this write on top.
                    whole = bytearray(self._cluster(c))
                    whole[o:o + k] = data[pos:pos + k]
                    slot = self.next_slot + 1
                    self.dat.seek((slot - 1) * CLUSTER)
                    self.dat.write(whole)
                    self.next_slot += 1
                    self.map[c] = slot
                    self.idx.seek(IDX_HDR.size + 4 * c)
                    self.idx.write(struct.pack(">I", slot))
                else:
                    self.dat.seek((slot - 1) * CLUSTER + o)
                    self.dat.write(data[pos:pos + k])
                off += k
                pos += k

    def flush(self):
        with self.lock:
            # Data before index, so a crash never leaves the index pointing at
            # clusters that were not written yet.
            for f in (self.dat, self.idx):
                f.flush()
                os.fsync(f.fileno())


def recv_exact(sock, n):
    buf = bytearray()
    while len(buf) < n:
        b = sock.recv(min(n - len(buf), 1 << 20))
        if not b:
            raise ConnectionError("client closed the connection")
        buf += b
    return bytes(buf)


def opt_reply(sock, opt, rtype, data=b""):
    sock.sendall(struct.pack(">QIII", REPLY_MAGIC, opt, rtype, len(data)) + data)


def handshake(sock, disk, export):
    """Option haggling. Returns True when transmission should start."""
    sock.sendall(NBDMAGIC + IHAVEOPT + struct.pack(">H", FLAG_FIXED_NEWSTYLE | FLAG_NO_ZEROES))
    cflags, = struct.unpack(">I", recv_exact(sock, 4))
    tflags = TF_HAS_FLAGS | TF_SEND_FLUSH | TF_SEND_FUA | TF_SEND_TRIM | (TF_READ_ONLY if disk.readonly else 0)
    while True:
        magic, opt, length = struct.unpack(">8sII", recv_exact(sock, 16))
        if magic != IHAVEOPT:
            raise ConnectionError("bad option magic")
        if length > 4096:
            raise ConnectionError("option too long")
        data = recv_exact(sock, length)
        if opt == OPT_EXPORT_NAME:
            name = data.decode("utf-8", "replace")
            if name not in (export, ""):
                raise ConnectionError(f"unknown export {name!r}")
            sock.sendall(struct.pack(">QH", disk.size, tflags) +
                         (b"" if cflags & FLAG_NO_ZEROES else bytes(124)))
            return True
        if opt in (OPT_GO, OPT_INFO):
            if length < 6:
                opt_reply(sock, opt, REP_ERR_INVALID)
                continue
            nlen, = struct.unpack(">I", data[:4])
            name = data[4:4 + nlen].decode("utf-8", "replace")
            if name not in (export, ""):
                opt_reply(sock, opt, REP_ERR_UNKNOWN)
                continue
            opt_reply(sock, opt, REP_INFO, struct.pack(">HQH", INFO_EXPORT, disk.size, tflags))
            opt_reply(sock, opt, REP_ACK)
            if opt == OPT_GO:
                return True
            continue
        if opt == OPT_LIST:
            e = export.encode()
            opt_reply(sock, opt, REP_SERVER, struct.pack(">I", len(e)) + e)
            opt_reply(sock, opt, REP_ACK)
            continue
        if opt == OPT_ABORT:
            opt_reply(sock, opt, REP_ACK)
            return False
        opt_reply(sock, opt, REP_ERR_UNSUP)


def transmission(sock, disk):
    hdr = struct.Struct(">IHHQQI")
    while True:
        magic, cflags, cmd, handle, off, length = hdr.unpack(recv_exact(sock, hdr.size))
        if magic != REQ_MAGIC:
            raise ConnectionError("bad request magic")
        err, payload = 0, b""
        if cmd == CMD_WRITE:
            if length > MAX_REQ:
                raise ConnectionError("write too large")
            data = recv_exact(sock, length)
            if disk.readonly:
                err = EPERM
            elif off + length > disk.size:
                err = ENOSPC
            else:
                try:
                    disk.write(off, data)
                    if cflags & CMDFLAG_FUA:
                        disk.flush()
                except OSError as e:
                    log(f"!! write at {off} failed: {e}")
                    err = ENOSPC if e.errno == errno.ENOSPC else EIO
        elif cmd == CMD_READ:
            if length > MAX_REQ or off + length > disk.size:
                err = EINVAL
            else:
                try:
                    payload = disk.read(off, length)
                except OSError as e:
                    log(f"!! read at {off} failed: {e}")
                    err = EIO
        elif cmd == CMD_FLUSH:
            try:
                if not disk.readonly:
                    disk.flush()
            except OSError as e:
                log(f"!! flush failed: {e}")
                err = EIO
        elif cmd == CMD_TRIM:
            pass                          # advisory: keeping the data is allowed
        elif cmd == CMD_DISC:
            if not disk.readonly:
                disk.flush()
            return
        else:
            err = EINVAL
        sock.sendall(struct.pack(">IIQ", SIMPLE_REPLY, err, handle) + payload)


def client(sock, addr, disk, export):
    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
    log(f"== phone connected from {addr[0]}")
    try:
        if handshake(sock, disk, export):
            transmission(sock, disk)
            log(f"== {addr[0]} disconnected cleanly")
    except (ConnectionError, OSError) as e:
        log(f"== {addr[0]}: {e}")
    finally:
        try:
            if not disk.readonly:
                disk.flush()
        except OSError:
            pass
        sock.close()


def cmd_serve(a):
    disk = Disk(a.image, readonly=a.read_only)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        srv.bind((a.bind, a.port))
    except OSError as e:
        raise SystemExit(f"cannot listen on {a.bind}:{a.port}: {e} "
                         f"(is the phone's USB network up with that address?)")
    srv.listen(4)
    log(f"== serving {a.image} ({disk.size / 2**30:.1f} GiB, overlay {disk.used_clusters() * CLUSTER / 2**20:.1f} MiB"
        f"{', read-only' if disk.readonly else ''}) on {a.bind}:{a.port} export {a.export}")
    log("   Ctrl-C here only after shutting the phone down")
    # A short timeout keeps Ctrl-C working: on Windows it cannot interrupt a
    # blocking accept().
    srv.settimeout(1.0)
    try:
        while True:
            try:
                s, addr = srv.accept()
            except socket.timeout:
                continue
            s.settimeout(None)
            threading.Thread(target=client, args=(s, addr, disk, a.export), daemon=True).start()
    except KeyboardInterrupt:
        log("== stopping")
        if not disk.readonly:
            disk.flush()


def cmd_import(a):
    if os.path.exists(a.dest) and not a.force:
        raise SystemExit(f"{a.dest} exists (use --force to overwrite)")
    if os.path.exists(a.dest + ".ovl.idx") or os.path.exists(a.dest + ".ovl.dat"):
        raise SystemExit(f"{a.dest} has an overlay: merge or delete it first")
    chunk = 1 << 20
    zero = bytes(chunk)
    with open(a.src, "rb") as src, open(a.dest, "wb") as dst:
        sparse = set_sparse(dst)
        src.seek(0, 2)
        size = src.tell()
        src.seek(0)
        done = written = 0
        while True:
            b = src.read(chunk)
            if not b:
                break
            if b != zero[:len(b)]:
                dst.seek(done)
                dst.write(b)
                written += len(b)
            done += len(b)
            if done % (1 << 30) < chunk:
                print(f"\r   {done / 2**30:.1f} / {size / 2**30:.1f} GiB", end="", flush=True)
        # Grow the file by writing its last byte. truncate() would work on
        # Linux, but on Windows the C runtime grows a file by writing zeros,
        # which takes real disk space even in a sparse file.
        dst.seek(0, 2)
        if dst.tell() < size:
            dst.seek(size - 1)
            dst.write(b"\0")
    print()
    log(f"== {a.dest}: {size / 2**30:.1f} GiB, {written / 2**30:.2f} GiB of data"
        + ("" if sparse else " (file system could not mark it sparse: it uses the full size on disk)"))


def cmd_info(a):
    disk = Disk(a.image, readonly=True)
    log(f"{a.image}: {disk.size / 2**30:.1f} GiB, overlay {disk.used_clusters() * CLUSTER / 2**20:.1f} MiB "
        f"in {disk.used_clusters()} clusters" + ("" if disk.idx else " (no overlay)"))


def cmd_merge(a):
    disk = Disk(a.image, readonly=True)
    if not disk.idx:
        log("no overlay to merge")
        return
    with open(a.image, "r+b") as img:
        for c, slot in enumerate(disk.map):
            if slot:
                img.seek(c * CLUSTER)
                img.write(disk._cluster(c))
        img.flush()
        os.fsync(img.fileno())
    disk.idx.close()
    disk.dat.close()
    os.remove(disk.idx_path)
    os.remove(disk.dat_path)
    log(f"== merged {disk.used_clusters()} clusters into {a.image} and removed the overlay")


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("serve", help="serve the image to the phone")
    s.add_argument("image")
    s.add_argument("--bind", default="10.21.0.1")
    s.add_argument("--port", type=int, default=10809)
    s.add_argument("--export", default=EXPORT)
    s.add_argument("--read-only", action="store_true")
    s.set_defaults(func=cmd_serve)
    s = sub.add_parser("import", help="copy a raw image sparsely")
    s.add_argument("src")
    s.add_argument("dest")
    s.add_argument("--force", action="store_true")
    s.set_defaults(func=cmd_import)
    s = sub.add_parser("info", help="show overlay use")
    s.add_argument("image")
    s.set_defaults(func=cmd_info)
    s = sub.add_parser("merge", help="write the overlay into the image")
    s.add_argument("image")
    s.set_defaults(func=cmd_merge)
    a = p.parse_args()
    a.func(a)


if __name__ == "__main__":
    main()
