#!/usr/bin/env python3
"""Dependency-free independent 9P client used to test the Swift server.

The protocol stream is the process's stdin/stdout pair, reversed from a
server process: request frames are written to stdout and reply frames are
read from stdin.  This file intentionally shares no code with the Swift
client or server.  It implements just enough of 9P2000 and 9P2000.L to drive
behavioral filesystem scenarios and validates the wire shapes it depends on.
It is implementation diversity inside the repository, not a third-party
protocol authority.
"""

import struct
import sys

R_LERROR = 7
T_STATFS, R_STATFS = 8, 9
T_LOPEN, R_LOPEN = 12, 13
T_LCREATE, R_LCREATE = 14, 15
T_SYMLINK, R_SYMLINK = 16, 17
T_READLINK, R_READLINK = 22, 23
T_GETATTR, R_GETATTR = 24, 25
T_SETATTR, R_SETATTR = 26, 27
T_XATTRWALK, R_XATTRWALK = 30, 31
T_XATTRCREATE, R_XATTRCREATE = 32, 33
T_READDIR, R_READDIR = 40, 41
T_FSYNC, R_FSYNC = 50, 51
T_LINK, R_LINK = 70, 71
T_MKDIR, R_MKDIR = 72, 73
T_RENAMEAT, R_RENAMEAT = 74, 75
T_UNLINKAT, R_UNLINKAT = 76, 77
T_VERSION, R_VERSION = 100, 101
T_ATTACH, R_ATTACH = 104, 105
R_ERROR = 107
T_WALK, R_WALK = 110, 111
T_OPEN, R_OPEN = 112, 113
T_CREATE, R_CREATE = 114, 115
T_READ, R_READ = 116, 117
T_WRITE, R_WRITE = 118, 119
T_CLUNK, R_CLUNK = 120, 121
T_REMOVE, R_REMOVE = 122, 123
T_STAT, R_STAT = 124, 125

DM_DIR = 0x80000000
NOFID = 0xFFFFFFFF
MSIZE = 8192

stdin = sys.stdin.buffer
stdout = sys.stdout.buffer


def fail(message):
    raise AssertionError(message)


def u16(b, offset):
    return struct.unpack_from("<H", b, offset)[0]


def u32(b, offset):
    return struct.unpack_from("<I", b, offset)[0]


def u64(b, offset):
    return struct.unpack_from("<Q", b, offset)[0]


def p16(v):
    return struct.pack("<H", v)


def p32(v):
    return struct.pack("<I", v)


def p64(v):
    return struct.pack("<Q", v)


def pstr(value):
    if len(value) > 0xFFFF:
        fail("string too long")
    return p16(len(value)) + value


def read_exact(count):
    result = bytearray()
    while len(result) < count:
        piece = stdin.read(count - len(result))
        if not piece:
            fail("stdin closed during a reply")
        result += piece
    return bytes(result)


def qid_path(qid):
    if len(qid) != 13:
        fail("bad qid length")
    return u64(qid, 5)


class Client:
    def __init__(self):
        self.tag = 0
        self.linux = False

    def rpc(self, message_type, payload, expect, allow_error=False):
        self.tag += 1
        tag = self.tag
        frame = p32(7 + len(payload)) + bytes([message_type]) + p16(tag) + payload
        stdout.write(frame)
        stdout.flush()
        head = read_exact(4)
        length = u32(head, 0)
        if length < 7 or length > MSIZE:
            fail("bad reply frame length")
        rest = read_exact(length - 4)
        if len(rest) != length - 4 or rest[1:3] != p16(tag):
            fail("reply tag mismatch")
        reply_type = rest[0]
        reply = rest[3:]
        if reply_type == R_LERROR or reply_type == R_ERROR:
            if allow_error:
                return reply_type, reply
            if reply_type == R_LERROR and len(reply) == 4:
                fail("unexpected Linux error %d" % u32(reply, 0))
            fail("unexpected base error %r" % (reply,))
        if reply_type != expect:
            fail("reply type %d, expected %d" % (reply_type, expect))
        return reply_type, reply

    def version(self, linux):
        version = b"9P2000.L" if linux else b"9P2000"
        _, reply = self.rpc(T_VERSION, p32(MSIZE) + pstr(version), R_VERSION)
        if len(reply) < 6 or u32(reply, 0) > MSIZE:
            fail("bad version reply")
        count = u16(reply, 4)
        if len(reply) != 6 + count or reply[6:] != version:
            fail("server did not select requested dialect")
        self.linux = linux

    def attach(self, fid):
        payload = p32(fid) + p32(NOFID) + pstr(b"independent") + pstr(b"")
        if self.linux:
            payload += p32(0)
        _, reply = self.rpc(T_ATTACH, payload, R_ATTACH)
        if len(reply) != 13:
            fail("bad attach qid")
        return reply

    def walk(self, fid, newfid, names, allow_error=False):
        if len(names) > 16:
            fail("too many walk names")
        payload = p32(fid) + p32(newfid) + p16(len(names)) + b"".join(pstr(x) for x in names)
        reply_type, reply = self.rpc(T_WALK, payload, R_WALK, allow_error=allow_error)
        if reply_type != R_WALK:
            return reply_type, reply
        if len(reply) < 2:
            fail("short walk reply")
        count = u16(reply, 0)
        if len(reply) != 2 + count * 13:
            fail("bad walk qid array")
        return reply_type, [reply[2 + i * 13:2 + (i + 1) * 13] for i in range(count)]

    def clunk(self, fid):
        _, reply = self.rpc(T_CLUNK, p32(fid), R_CLUNK)
        if reply:
            fail("nonempty clunk reply")

    def lopen(self, fid, flags):
        _, reply = self.rpc(T_LOPEN, p32(fid) + p32(flags), R_LOPEN)
        if len(reply) != 17:
            fail("bad lopen reply")
        return reply[:13]

    def mkdir(self, directory, name):
        payload = p32(directory) + pstr(name) + p32(0o755) + p32(0)
        _, reply = self.rpc(T_MKDIR, payload, R_MKDIR)
        if len(reply) != 13:
            fail("bad mkdir reply")
        return reply

    def lcreate(self, directory, name, flags=2):
        payload = p32(directory) + pstr(name) + p32(flags) + p32(0o644) + p32(0)
        _, reply = self.rpc(T_LCREATE, payload, R_LCREATE)
        if len(reply) != 17:
            fail("bad lcreate reply")
        return reply[:13]

    def create(self, directory, name, directory_mode, mode):
        permissions = (DM_DIR if directory_mode else 0) | (0o755 if directory_mode else 0o644)
        payload = p32(directory) + pstr(name) + p32(permissions) + bytes([mode])
        _, reply = self.rpc(T_CREATE, payload, R_CREATE)
        if len(reply) != 17:
            fail("bad create reply")
        return reply[:13]

    def write(self, fid, offset, data):
        payload = p32(fid) + p64(offset) + p32(len(data)) + data
        _, reply = self.rpc(T_WRITE, payload, R_WRITE)
        if len(reply) != 4 or u32(reply, 0) != len(data):
            fail("short or malformed write reply")

    def read(self, fid, offset, count):
        _, reply = self.rpc(T_READ, p32(fid) + p64(offset) + p32(count), R_READ)
        if len(reply) < 4 or len(reply) != 4 + u32(reply, 0):
            fail("malformed read reply")
        return reply[4:]

    def symlink(self, directory, name, target):
        payload = p32(directory) + pstr(name) + pstr(target) + p32(0)
        _, reply = self.rpc(T_SYMLINK, payload, R_SYMLINK)
        if len(reply) != 13:
            fail("bad symlink reply")
        return reply

    def readlink(self, fid):
        _, reply = self.rpc(T_READLINK, p32(fid), R_READLINK)
        if len(reply) < 2 or len(reply) != 2 + u16(reply, 0):
            fail("bad readlink reply")
        return reply[2:]

    def link(self, directory, target_fid, name):
        payload = p32(directory) + p32(target_fid) + pstr(name)
        _, reply = self.rpc(T_LINK, payload, R_LINK)
        if reply:
            fail("nonempty link reply")

    def renameat(self, source, old_name, destination, new_name):
        payload = p32(source) + pstr(old_name) + p32(destination) + pstr(new_name)
        _, reply = self.rpc(T_RENAMEAT, payload, R_RENAMEAT)
        if reply:
            fail("nonempty renameat reply")

    def unlinkat(self, directory, name, directory_target=False):
        payload = p32(directory) + pstr(name) + p32(0x200 if directory_target else 0)
        _, reply = self.rpc(T_UNLINKAT, payload, R_UNLINKAT)
        if reply:
            fail("nonempty unlinkat reply")

    def setattr_size(self, fid, size):
        payload = p32(fid) + p32(8) + p32(0) + p32(0) + p32(0) + p64(size) + b"\0" * 32
        _, reply = self.rpc(T_SETATTR, payload, R_SETATTR)
        if reply:
            fail("nonempty setattr reply")

    def xattrcreate(self, fid, name, size):
        payload = p32(fid) + pstr(name) + p64(size) + p32(0)
        _, reply = self.rpc(T_XATTRCREATE, payload, R_XATTRCREATE)
        if reply:
            fail("nonempty xattrcreate reply")

    def xattrwalk(self, fid, newfid, name):
        payload = p32(fid) + p32(newfid) + pstr(name)
        _, reply = self.rpc(T_XATTRWALK, payload, R_XATTRWALK)
        if len(reply) != 8:
            fail("bad xattrwalk reply")
        return u64(reply, 0)

    def statfs(self, fid):
        _, reply = self.rpc(T_STATFS, p32(fid), R_STATFS)
        if len(reply) != 60:
            fail("bad statfs reply")
        return reply

    def fsync(self, fid):
        _, reply = self.rpc(T_FSYNC, p32(fid) + p32(0), R_FSYNC)
        if reply:
            fail("nonempty fsync reply")

    def readdir_names(self, fid):
        names = []
        offset = 0
        while True:
            _, reply = self.rpc(T_READDIR, p32(fid) + p64(offset) + p32(2048), R_READDIR)
            if len(reply) < 4 or len(reply) != 4 + u32(reply, 0):
                fail("bad readdir frame")
            end = len(reply)
            at = 4
            if at == end:
                return names
            while at < end:
                if end - at < 24:
                    fail("short readdir entry")
                next_offset = u64(reply, at + 13)
                count = u16(reply, at + 22)
                if count == 0 or end - at < 24 + count:
                    fail("bad readdir name")
                names.append(reply[at + 24:at + 24 + count])
                at += 24 + count
                offset = next_offset

    def remove(self, fid):
        _, reply = self.rpc(T_REMOVE, p32(fid), R_REMOVE)
        if reply:
            fail("nonempty remove reply")


def linux_scenario(client):
    client.version(True)
    root_qid = client.attach(1)
    client.mkdir(1, b"dir")
    walk_type, dir_walk = client.walk(1, 2, [b"dir"])
    if len(dir_walk) != 1:
        fail("directory walk incomplete")

    # Dot-dot is a protocol walk operation. It returns to the export root and
    # never becomes a backing-store name lookup.
    _, normalized = client.walk(1, 3, [b"dir", b"..", b"."])
    if len(normalized) != 3 or qid_path(normalized[1]) != qid_path(root_qid) or qid_path(normalized[2]) != qid_path(root_qid):
        fail("dot/dot-dot walk did not remain at the export root")

    client.walk(1, 10, [])
    file_qid = client.lcreate(10, b"file")
    client.write(10, 0, b"hello")
    if client.read(10, 1, 3) != b"ell":
        fail("file read disagrees with write")
    client.setattr_size(10, 4)
    if client.read(10, 0, 16) != b"hell":
        fail("setattr size did not resize the file")

    target = b"dir/file"
    client.symlink(1, b"sym", target)
    client.walk(1, 20, [b"sym"])
    if client.readlink(20) != target:
        fail("symlink target changed on the wire")

    client.link(1, 10, b"hard")
    _, hard = client.walk(1, 21, [b"hard"])
    if len(hard) != 1 or qid_path(hard[0]) != qid_path(file_qid):
        fail("hard link did not preserve qid object identity")

    # xattrcreate requires an unopened object fid; the staged writes and
    # committing clunk happen on that separate fid, never on the open file.
    client.clunk(10)
    client.walk(1, 11, [b"file"])
    client.xattrcreate(11, b"user.value", 3)
    client.write(11, 0, b"a")
    client.write(11, 1, b"bc")
    client.clunk(11)
    # The object remains nameable after the create fid is clunked. Acquire a
    # fresh unopened fid for xattr and rename operations.
    client.walk(1, 12, [b"file"])
    size = client.xattrwalk(12, 30, b"user.value")
    if size != 3 or client.read(30, 0, 3) != b"abc":
        fail("staged xattr bytes were not exact")
    list_size = client.xattrwalk(12, 31, b"")
    listed = client.read(31, 0, list_size)
    if listed != b"user.value\0":
        fail("xattr list was not the Linux NUL-terminated-name format")

    client.walk(1, 50, [])
    client.lopen(50, 0)
    names = client.readdir_names(50)
    client.clunk(50)
    for required in (b"dir", b"file", b"sym", b"hard"):
        if required not in names:
            fail("readdir omitted %r" % required)
    if len(client.statfs(1)) != 60:
        fail("statfs shape mismatch")
    client.renameat(1, b"file", 1, b"moved")
    client.unlinkat(1, b"hard")
    client.walk(1, 40, [b"moved"])
    client.lopen(40, 0)
    if client.read(40, 0, 4) != b"hell":
        fail("opened moved file fid did not read object bytes")
    client.fsync(40)

    # An unlinked fid remains object authority, but it must not become
    # authority over a different replacement later created at the same name.
    # Rremove clunks the stale fid even while answering the exact-entry error.
    client.walk(1, 41, [b"moved"])
    client.unlinkat(1, b"moved")
    client.walk(1, 42, [])
    replacement_qid = client.lcreate(42, b"moved", 2)
    reply_type, _ = client.rpc(T_REMOVE, p32(41), R_REMOVE, allow_error=True)
    if reply_type != R_LERROR:
        fail("stale fid remove did not fail")
    _, replacement_walk = client.walk(1, 43, [b"moved"])
    if len(replacement_walk) != 1 or qid_path(replacement_walk[0]) != qid_path(replacement_qid):
        fail("stale fid removed the replacement object")


def base_scenario(client):
    client.version(False)
    root_qid = client.attach(1)
    client.walk(1, 10, [])
    client.create(10, b"dir", True, 0)
    client.clunk(10)

    _, normalized = client.walk(1, 11, [b"dir", b"..", b"dir"])
    if len(normalized) != 3 or qid_path(normalized[1]) != qid_path(root_qid) or qid_path(normalized[0]) != qid_path(normalized[2]):
        fail("base dot/dot-dot walk did not normalize within the root")

    client.walk(1, 12, [b"dir"])
    client.walk(12, 13, [])
    client.create(13, b"file", False, 2)
    client.write(13, 0, b"base")
    if client.read(13, 1, 3) != b"ase":
        fail("base file read disagrees with write")
    client.remove(13)
    reply_type, _ = client.walk(12, 14, [b"file"], allow_error=True)
    if reply_type != R_ERROR:
        fail("removed base file remained walkable")


def main():
    client = Client()
    if "--base" in sys.argv:
        base_scenario(client)
    else:
        linux_scenario(client)
    print("independent 9P client scenario passed", file=sys.stderr)


if __name__ == "__main__":
    main()
