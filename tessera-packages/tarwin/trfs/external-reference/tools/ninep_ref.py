#!/usr/bin/env python3
"""A second, dependency-free implementation of the 9P2000/9P2000.L server side.

This module is deliberately small and uses only Python's standard library.  It
speaks real wire frames on stdin/stdout: size[4] type[1] tag[2] payload, all
little-endian.  It shares no code with the Swift client or volume; the 9P2000
and 9P2000.L protocol descriptions are its input.  The exported tree is an
in-memory object store; nothing here is a third-party protocol authority, it
is implementation diversity inside the repository for wire interoperability
evidence.

Usage: ninep_ref.py          (serves until EOF on stdin)
"""

import struct
import sys

# Message types.
R_LERROR = 7
T_STATFS, R_STATFS = 8, 9
T_LOPEN, R_LOPEN = 12, 13
T_LCREATE, R_LCREATE = 14, 15
T_SYMLINK, R_SYMLINK = 16, 17
T_MKNOD, R_MKNOD = 18, 19
T_RENAME, R_RENAME = 20, 21
T_READLINK, R_READLINK = 22, 23
T_GETATTR, R_GETATTR = 24, 25
T_SETATTR, R_SETATTR = 26, 27
T_XATTRWALK, R_XATTRWALK = 30, 31
T_XATTRCREATE, R_XATTRCREATE = 32, 33
T_READDIR, R_READDIR = 40, 41
T_FSYNC, R_FSYNC = 50, 51
T_LOCK, R_LOCK = 52, 53
T_GETLOCK, R_GETLOCK = 54, 55
T_LINK, R_LINK = 70, 71
T_MKDIR, R_MKDIR = 72, 73
T_RENAMEAT, R_RENAMEAT = 74, 75
T_UNLINKAT, R_UNLINKAT = 76, 77
T_VERSION, R_VERSION = 100, 101
T_ATTACH, R_ATTACH = 104, 105
R_ERROR = 107
T_FLUSH, R_FLUSH = 108, 109
T_WALK, R_WALK = 110, 111
T_OPEN, R_OPEN = 112, 113
T_CREATE, R_CREATE = 114, 115
T_READ, R_READ = 116, 117
T_WRITE, R_WRITE = 118, 119
T_CLUNK, R_CLUNK = 120, 121
T_REMOVE, R_REMOVE = 122, 123
T_STAT, R_STAT = 124, 125
T_WSTAT, R_WSTAT = 126, 127

DM_DIR = 0x80000000
DM_SYMLINK = 0x02000000
NO_TOUCH_16 = 0xFFFF
NO_TOUCH_32 = 0xFFFFFFFF
NO_TOUCH_64 = 0xFFFFFFFFFFFFFFFF

# Linux mode type bits and errno values as they appear in 9P2000.L.
S_IFMT = 0o170000
S_IFDIR = 0o040000
S_IFREG = 0o100000
S_IFLNK = 0o120000
O_EXCL = 0o200
O_TRUNC = 0o1000
O_APPEND = 0o2000
O_DIRECTORY = 0o200000
AT_REMOVEDIR = 0x200
XATTR_CREATE = 1
XATTR_REPLACE = 2
EPERM = 1
ENOENT = 2
EIO = 5
EBADF = 9
EEXIST = 17
EINVAL = 22
ENOSPC = 28
ENOTDIR = 20
EISDIR = 21
ENOTEMPTY = 39
ENODATA = 61
E2BIG = 7
XATTR_SIZE_MAX = 65536
LOCK_TYPE_UNLCK = 2
LOCK_SUCCESS = 0
LOCK_FLAGS_BLOCK = 1
ENOTSUP = 95

# 9P2000.L operation numbers have no meaning after a base 9P2000 version
# negotiation. Keeping this boundary explicit prevents Linux-only frames
# from acquiring accidental semantics on a base mount.
DOTL_TYPES = {
    T_STATFS, T_LOPEN, T_LCREATE, T_SYMLINK, T_MKNOD, T_RENAME, T_READLINK,
    T_GETATTR, T_SETATTR, T_XATTRWALK, T_XATTRCREATE, T_READDIR, T_FSYNC,
    T_LOCK, T_GETLOCK, T_LINK, T_MKDIR, T_RENAMEAT, T_UNLINKAT,
}


class NinePError(Exception):
    def __init__(self, errno, message):
        super().__init__(message)
        self.errno = errno
        self.message = message


def u16(b, o):
    return struct.unpack_from("<H", b, o)[0]


def u32(b, o):
    return struct.unpack_from("<I", b, o)[0]


def u64(b, o):
    return struct.unpack_from("<Q", b, o)[0]


def p16(v):
    return struct.pack("<H", v)


def p32(v):
    return struct.pack("<I", v)


def p64(v):
    return struct.pack("<Q", v)


def pstr(b):
    if len(b) > 0xFFFF:
        raise NinePError(EINVAL, b"string too long")
    return p16(len(b)) + b


def read_str(b, o):
    if len(b) - o < 2:
        raise NinePError(EIO, b"short string")
    n = u16(b, o)
    if len(b) - o - 2 < n:
        raise NinePError(EIO, b"short string")
    return bytes(b[o + 2:o + 2 + n]), o + 2 + n


class Node:
    __slots__ = ("path", "name", "kind", "data", "target", "xattrs", "children", "order", "parent")

    def __init__(self, path, name, kind, parent=None):
        self.path = path
        self.name = name
        self.kind = kind  # "dir", "file" or "symlink"
        self.data = bytearray()
        self.xattrs = {}
        self.children = {}
        self.order = []
        self.parent = parent

    def is_dir(self):
        return self.kind == "dir"

    def size(self):
        if self.kind == "dir":
            return 0
        if self.kind == "symlink":
            return len(self.target)
        return len(self.data)


def valid_xattr_name(name):
    return 0 < len(name) <= 255 and b"\0" not in name


class Server:
    def __init__(self):
        self.root = Node(1, b"", "dir")
        self.base_only = "--base-only" in sys.argv
        self.next_path = 2
        self.fids = {}
        self.open_fids = set()
        self.append_fids = set()
        self.xattr_read_fids = {}
        self.xattr_write_fids = {}
        self.msize = 64 * 1024
        self.linux = False

    def qid(self, node):
        if node.kind == "dir":
            type_byte = 0x80
        elif node.kind == "symlink":
            type_byte = 0x02
        else:
            type_byte = 0
        return bytes([type_byte]) + p32(0) + p64(node.path)

    def fid(self, payload, offset=0):
        node = self.fids.get(u32(payload, offset))
        if node is None:
            raise NinePError(EIO, b"bad fid")
        return node

    def mode(self, node):
        if node.kind == "dir":
            return S_IFDIR | 0o755
        if node.kind == "symlink":
            return S_IFLNK | 0o777
        return S_IFREG | 0o644

    def stat_bytes(self, node):
        # The canonical machine-independent stat record: the leading size
        # counts every following byte.
        if node.kind == "dir":
            mode = DM_DIR | 0o755
        elif node.kind == "symlink":
            mode = DM_SYMLINK | 0o777
        else:
            mode = 0o644
        body = (
            p16(0) + p32(0) + self.qid(node) + p32(mode) + p32(0) + p32(0)
            + p64(node.size()) + pstr(node.name) + pstr(b"u") + pstr(b"g") + pstr(b"u")
        )
        return p16(len(body)) + body

    def getattr_bytes(self, node):
        # valid[8] qid[13] mode[4] uid[4] gid[4] nlink[8] rdev[8] size[8]
        # blksize[8] blocks[8] then ten further u64 fields: 153 bytes total.
        out = p64(0x00003FFF) + self.qid(node)
        out += p32(self.mode(node)) + p32(0) + p32(0)
        out += p64(1) + p64(0)
        out += p64(node.size()) + p64(4096) + p64((node.size() + 511) // 512)
        out += p64(0) * 10
        return out

    def link_child(self, parent, name, node):
        parent.children[name] = node
        parent.order.append(name)

    def new_node(self, parent, name, kind):
        if name in parent.children:
            raise NinePError(EEXIST, b"file exists")
        node = Node(self.next_path, name, kind, parent)
        self.next_path += 1
        self.link_child(parent, name, node)
        return node

    def move(self, source_parent, old_name, dest_parent, new_name):
        child = source_parent.children.get(old_name)
        if child is None:
            raise NinePError(ENOENT, b"not found")
        existing = dest_parent.children.get(new_name)
        if existing is not None:
            if existing.kind == "dir" and existing.children:
                raise NinePError(ENOTEMPTY, b"not empty")
            del dest_parent.children[new_name]
            dest_parent.order.remove(new_name)
        del source_parent.children[old_name]
        source_parent.order.remove(old_name)
        child.name = new_name
        child.parent = dest_parent
        self.link_child(dest_parent, new_name, child)

    def serve(self, type_byte, payload):
        if not self.linux and type_byte in DOTL_TYPES:
            raise NinePError(ENOTSUP, b"9P2000.L operation on base mount")
        if type_byte == T_VERSION:
            self.msize = min(u32(payload, 0), 64 * 1024)
            version, end = read_str(payload, 4)
            if version == b"9P2000.L" and self.base_only:
                return R_VERSION, p32(self.msize) + pstr(b"unknown")
            if version in (b"9P2000.L", b"9P2000"):
                self.linux = version == b"9P2000.L"
                return R_VERSION, p32(self.msize) + pstr(version)
            return R_VERSION, p32(self.msize) + pstr(b"unknown")

        if type_byte == T_ATTACH:
            self.fids[u32(payload, 0)] = self.root
            return R_ATTACH, self.qid(self.root)

        if type_byte == T_FLUSH:
            # oldtag[2]. Frames are served synchronously, so there is no
            # active request left to cancel; as in QEMU this is successful
            # even when the tag was never active.
            if len(payload) != 2:
                raise NinePError(EINVAL, b"bad flush")
            return R_FLUSH, b""

        if type_byte == T_WALK:
            fid = u32(payload, 0)
            newfid = u32(payload, 4)
            node = self.fids.get(fid)
            if node is None or fid in self.open_fids:
                raise NinePError(EIO, b"bad fid")
            count = u16(payload, 8)
            at = 10
            qids = b""
            walked = 0
            for _ in range(count):
                name, at = read_str(payload, at)
                child = node.children.get(name)
                if child is None:
                    # A partial walk answers the qids reached so far.
                    return R_WALK, p16(walked) + qids
                node = child
                qids += self.qid(node)
                walked += 1
            self.fids[newfid] = node
            return R_WALK, p16(walked) + qids

        if type_byte == T_OPEN:
            fid = u32(payload, 0)
            node = self.fid(payload)
            if fid in self.open_fids or node.kind != "file" and node.kind != "dir":
                raise NinePError(EIO, b"bad fid")
            self.open_fids.add(fid)
            return R_OPEN, self.qid(node) + p32(8192)

        if type_byte == T_LOPEN:
            fid = u32(payload, 0)
            node = self.fid(payload)
            if len(payload) != 8 or fid in self.open_fids:
                raise NinePError(EIO, b"bad fid")
            flags = u32(payload, 4)
            if flags & 3 == 3:
                raise NinePError(EINVAL, b"bad access mode")
            if flags & O_DIRECTORY and not node.is_dir():
                raise NinePError(ENOTDIR, b"not a directory")
            if node.is_dir():
                if flags & 3 or flags & O_TRUNC:
                    raise NinePError(EINVAL, b"bad directory open")
            elif flags & O_TRUNC:
                node.data = b""
            self.open_fids.add(fid)
            if flags & O_APPEND:
                self.append_fids.add(fid)
            return R_LOPEN, self.qid(node) + p32(8192)

        if type_byte == T_CREATE:
            fid = u32(payload, 0)
            parent = self.fid(payload)
            if not parent.is_dir() or fid in self.open_fids:
                raise NinePError(EIO, b"bad fid")
            name, at = read_str(payload, 4)
            perm = u32(payload, at)
            node = self.new_node(parent, name, "dir" if perm & DM_DIR else "file")
            self.fids[fid] = node
            self.open_fids.add(fid)
            return R_CREATE, self.qid(node) + p32(8192)

        if type_byte == T_LCREATE:
            fid = u32(payload, 0)
            parent = self.fid(payload)
            if not parent.is_dir() or fid in self.open_fids:
                raise NinePError(EIO, b"bad fid")
            name, at = read_str(payload, 4)
            if len(payload) != at + 12:
                raise NinePError(EINVAL, b"bad lcreate")
            flags = u32(payload, at)
            if flags & 3 == 3:
                raise NinePError(EINVAL, b"bad access mode")
            # Linux lcreate is open-or-create. Without O_EXCL an existing
            # regular file is opened and O_TRUNC applies to it; O_DIRECTORY
            # creates a missing regular file but the open then fails ENOTDIR,
            # matching the host syscall QEMU forwards these flags to.
            existing = parent.children.get(name)
            if existing is not None:
                if flags & O_EXCL:
                    raise NinePError(EEXIST, b"file exists")
                if existing.is_dir():
                    raise NinePError(EISDIR, b"is a directory")
                if existing.kind != "file":
                    raise NinePError(EINVAL, b"not a regular file")
                if flags & O_DIRECTORY:
                    raise NinePError(ENOTDIR, b"not a directory")
                node = existing
                created = False
            else:
                node = self.new_node(parent, name, "file")
                created = True
            if created and flags & O_DIRECTORY:
                raise NinePError(ENOTDIR, b"not a directory")
            if not created and flags & O_TRUNC:
                node.data = b""
            self.fids[fid] = node
            self.open_fids.add(fid)
            if flags & O_APPEND:
                self.append_fids.add(fid)
            return R_LCREATE, self.qid(node) + p32(8192)

        if type_byte == T_MKDIR:
            parent = self.fid(payload)
            if not parent.is_dir():
                raise NinePError(ENOTDIR, b"not a directory")
            name, at = read_str(payload, 4)
            node = self.new_node(parent, name, "dir")
            return R_MKDIR, self.qid(node)

        if type_byte == T_SYMLINK:
            parent = self.fid(payload)
            if not parent.is_dir():
                raise NinePError(ENOTDIR, b"not a directory")
            name, at = read_str(payload, 4)
            target, at = read_str(payload, at)
            node = self.new_node(parent, name, "symlink")
            node.target = target
            return R_SYMLINK, self.qid(node)

        if type_byte == T_MKNOD:
            parent = self.fid(payload)
            fid = u32(payload, 0)
            if not parent.is_dir() or fid in self.open_fids:
                raise NinePError(EIO, b"bad fid")
            name, at = read_str(payload, 4)
            if len(payload) != at + 16:
                raise NinePError(EINVAL, b"bad mknod")
            mode = u32(payload, at)
            if mode & S_IFMT == 0:
                raise NinePError(EINVAL, b"missing node type")
            if mode & S_IFMT != S_IFREG:
                raise NinePError(ENOTSUP, b"unsupported node type")
            node = self.new_node(parent, name, "file")
            return R_MKNOD, self.qid(node)

        if type_byte == T_READLINK:
            fid = u32(payload, 0)
            node = self.fid(payload)
            if node.kind != "symlink" or fid in self.open_fids:
                raise NinePError(EINVAL, b"not a symlink")
            return R_READLINK, pstr(node.target)

        if type_byte == T_LINK:
            directory = self.fid(payload, 0)
            target = self.fid(payload, 4)
            if not directory.is_dir():
                raise NinePError(ENOTDIR, b"not a directory")
            if target.kind != "file":
                raise NinePError(EPERM, b"not a regular file")
            name, end = read_str(payload, 8)
            if end != len(payload):
                raise NinePError(EINVAL, b"trailing bytes")
            if name in directory.children:
                raise NinePError(EEXIST, b"file exists")
            self.link_child(directory, name, target)
            return R_LINK, b""

        if type_byte == T_READ:
            fid = u32(payload, 0)
            offset = u64(payload, 4)
            count = u32(payload, 12)
            if fid in self.xattr_read_fids:
                name, value = self.xattr_read_fids[fid]
                piece = bytes(value[offset:offset + count]) if offset <= len(value) else b""
                return R_READ, p32(len(piece)) + piece
            node = self.fid(payload)
            if fid not in self.open_fids:
                raise NinePError(EIO, b"bad fid")
            if node.kind == "dir":
                if self.linux:
                    raise NinePError(EINVAL, b"use readdir")
                data = b""
                position = 0
                for child_name in node.order:
                    child = node.children[child_name]
                    record = self.stat_bytes(child)
                    end = position + len(record)
                    if position >= offset and len(data) + len(record) <= count:
                        data += record
                    position = end
                return R_READ, p32(len(data)) + data
            piece = bytes(node.data[offset:offset + count]) if offset <= len(node.data) else b""
            return R_READ, p32(len(piece)) + piece

        if type_byte == T_WRITE:
            fid = u32(payload, 0)
            offset = u64(payload, 4)
            count = u32(payload, 12)
            if len(payload) != 16 + count:
                raise NinePError(EINVAL, b"bad count")
            if fid in self.xattr_write_fids:
                node, name, size, flags, data, covered = self.xattr_write_fids[fid]
                if offset > size:
                    raise NinePError(ENOSPC, b"past end")
                accepted = min(count, size - offset)
                end = offset + accepted
                while len(data) < end:
                    data.append(0)
                data[offset:end] = payload[16:16 + accepted]
                covered.update(range(offset, end))
                return R_WRITE, p32(accepted)
            node = self.fid(payload)
            if fid not in self.open_fids or node.kind != "file":
                raise NinePError(EIO, b"bad fid")
            if fid in self.append_fids:
                offset = len(node.data)
            while len(node.data) < offset + count:
                node.data.append(0)
            node.data[offset:offset + count] = payload[16:]
            return R_WRITE, p32(count)

        if type_byte == T_CLUNK:
            fid = u32(payload, 0)
            commit_failure = None
            if fid in self.xattr_write_fids:
                node, name, size, flags, data, covered = self.xattr_write_fids.pop(fid)
                # The clunk carries the result of xattrcreate staging. A
                # short stream is invalid rather than a silent no-op, and a
                # declared length of zero is the dialect's remove operation.
                if len(covered) != size:
                    commit_failure = NinePError(EINVAL, b"partial xattr write")
                elif size == 0:
                    if name not in node.xattrs:
                        commit_failure = NinePError(ENODATA, b"xattr not found")
                    else:
                        del node.xattrs[name]
                else:
                    exists = name in node.xattrs
                    if flags & XATTR_CREATE and exists:
                        commit_failure = NinePError(EEXIST, b"xattr exists")
                    elif flags & XATTR_REPLACE and not exists:
                        commit_failure = NinePError(ENODATA, b"xattr not found")
                    else:
                        node.xattrs[name] = bytes(data)
            # Even a failing xattr commit clunks its fid, as Tremove does
            # for a failing object removal.
            self.xattr_read_fids.pop(fid, None)
            self.fids.pop(fid, None)
            self.open_fids.discard(fid)
            self.append_fids.discard(fid)
            if commit_failure is not None:
                raise commit_failure
            return R_CLUNK, b""

        if type_byte == T_REMOVE:
            fid = u32(payload, 0)
            node = self.fid(payload)
            # Tremove is also a clunk even when removal itself fails.
            self.fids.pop(fid, None)
            self.open_fids.discard(fid)
            self.append_fids.discard(fid)
            if node.kind == "dir" and node.children:
                raise NinePError(ENOTEMPTY, b"not empty")
            if node.parent is not None and node.parent.children.get(node.name) is node:
                del node.parent.children[node.name]
                node.parent.order.remove(node.name)
            return R_REMOVE, b""

        if type_byte == T_STAT:
            node = self.fid(payload)
            record = self.stat_bytes(node)
            # Outside directory data the stat is a variable-length datum and
            # the size is repeated.
            return R_STAT, p16(len(record)) + record

        if type_byte == T_WSTAT:
            node = self.fid(payload)
            stat = payload[4:]
            if u16(stat, 0) != len(stat) - 2 or u16(stat, 2) != len(stat) - 4:
                raise NinePError(EINVAL, b"bad stat")
            # Fixed fields: outer count[2] inner size[2] type[2] dev[4]
            # qid[13] mode[4] atime[4] mtime[4] length[8] then four strings.
            at = 2 + 2 + 2 + 4 + 13 + 4 + 4 + 4
            length = u64(stat, at)
            at += 8
            name, at = read_str(stat, at)
            if length != NO_TOUCH_64:
                if node.kind != "file":
                    raise NinePError(EINVAL, b"bad length")
                if length > len(node.data):
                    node.data.extend(bytes(length - len(node.data)))
                else:
                    del node.data[length:]
            if name and node.parent is not None:
                parent = node.parent
                existing = parent.children.get(name)
                if existing is not None and existing is not node:
                    raise NinePError(EEXIST, b"file exists")
                del parent.children[node.name]
                parent.order[parent.order.index(node.name)] = name
                node.name = name
                parent.children[name] = node
            return R_WSTAT, b""

        if type_byte == T_GETATTR:
            node = self.fid(payload)
            return R_GETATTR, self.getattr_bytes(node)

        if type_byte == T_SETATTR:
            node = self.fid(payload)
            valid = u32(payload, 4)
            if valid & 0x8:
                if node.kind != "file":
                    raise NinePError(EINVAL, b"bad size")
                size = u64(payload, 20)
                if size > len(node.data):
                    node.data.extend(bytes(size - len(node.data)))
                else:
                    del node.data[size:]
            return R_SETATTR, b""

        if type_byte == T_READDIR:
            fid = u32(payload, 0)
            node = self.fid(payload)
            if fid not in self.open_fids or not node.is_dir():
                raise NinePError(EIO, b"bad fid")
            offset = u64(payload, 4)
            count = u32(payload, 12)
            data = b""
            index = 0
            for child_name in node.order:
                child = node.children[child_name]
                if index >= offset:
                    type_byte_dt = 4 if child.kind == "dir" else 10 if child.kind == "symlink" else 8
                    entry = self.qid(child) + p64(index + 1) + bytes([type_byte_dt]) + pstr(child_name)
                    if len(data) + len(entry) <= count:
                        data += entry
                index += 1
            return R_READDIR, p32(len(data)) + data

        if type_byte == T_RENAME:
            moving = self.fid(payload, 0)
            destination = self.fid(payload, 4)
            if moving.parent is None or not destination.is_dir():
                raise NinePError(EIO, b"bad fid")
            name, end = read_str(payload, 8)
            if end != len(payload):
                raise NinePError(EINVAL, b"trailing bytes")
            self.move(moving.parent, moving.name, destination, name)
            return R_RENAME, b""

        if type_byte == T_RENAMEAT:
            source = self.fid(payload, 0)
            old_name, at = read_str(payload, 4)
            destination = self.fid(payload, at)
            new_name, end = read_str(payload, at + 4)
            if end != len(payload) or not source.is_dir() or not destination.is_dir():
                raise NinePError(EINVAL, b"bad renameat")
            self.move(source, old_name, destination, new_name)
            return R_RENAMEAT, b""

        if type_byte == T_UNLINKAT:
            parent = self.fid(payload, 0)
            name, at = read_str(payload, 4)
            if at + 4 != len(payload):
                raise NinePError(EINVAL, b"bad unlinkat")
            flags = u32(payload, at)
            if flags & ~AT_REMOVEDIR:
                raise NinePError(EINVAL, b"unknown unlinkat flags")
            child = parent.children.get(name)
            if child is None:
                raise NinePError(ENOENT, b"not found")
            if (flags == AT_REMOVEDIR) != (child.kind == "dir"):
                raise NinePError(EINVAL, b"unlinkat kind mismatch")
            if child.kind == "dir" and child.children:
                raise NinePError(ENOTEMPTY, b"not empty")
            del parent.children[name]
            parent.order.remove(name)
            return R_UNLINKAT, b""

        if type_byte == T_STATFS:
            self.fid(payload)
            out = p32(0x01021997) + p32(4096)
            for value in (1024, 512, 500, 1000, 900, 42):
                out += p64(value)
            return R_STATFS, out + p32(255)

        if type_byte == T_FSYNC:
            self.fid(payload)
            return R_FSYNC, b""

        if type_byte == T_LOCK:
            if len(payload) < 31:
                raise NinePError(EINVAL, b"bad lock")
            fid = u32(payload, 0)
            self.fid(payload)
            flags = u32(payload, 5)
            client_id, end = read_str(payload, 29)
            if end != len(payload) or flags & ~LOCK_FLAGS_BLOCK:
                raise NinePError(EINVAL, b"bad lock flags")
            if fid not in self.open_fids:
                raise NinePError(EBADF, b"bad file handle")
            return R_LOCK, bytes([LOCK_SUCCESS])

        if type_byte == T_GETLOCK:
            if len(payload) < 27:
                raise NinePError(EINVAL, b"bad getlock")
            fid = u32(payload, 0)
            self.fid(payload)
            start = u64(payload, 5)
            length = u64(payload, 13)
            proc_id = u32(payload, 21)
            client_id, end = read_str(payload, 25)
            if end != len(payload):
                raise NinePError(EINVAL, b"trailing bytes")
            if fid not in self.open_fids:
                raise NinePError(EBADF, b"bad file handle")
            return (R_GETLOCK, bytes([LOCK_TYPE_UNLCK]) + p64(start) + p64(length)
                    + p32(proc_id) + pstr(client_id))

        if type_byte == T_XATTRWALK:
            node = self.fid(payload, 0)
            newfid = u32(payload, 4)
            name, end = read_str(payload, 8)
            if end != len(payload):
                raise NinePError(EINVAL, b"trailing bytes")
            if (newfid in self.fids or newfid in self.open_fids
                    or newfid in self.xattr_read_fids or newfid in self.xattr_write_fids):
                raise NinePError(EINVAL, b"fid in use")
            if name != b"" and not valid_xattr_name(name):
                raise NinePError(EINVAL, b"bad xattr name")
            if name == b"":
                if any(not valid_xattr_name(n) for n in node.xattrs):
                    raise NinePError(EIO, b"unrepresentable xattr name")
                value = b"".join(n + b"\0" for n in sorted(node.xattrs))
            elif name in node.xattrs:
                value = node.xattrs[name]
            else:
                raise NinePError(ENODATA, b"no data")
            self.xattr_read_fids[newfid] = (name, value)
            return R_XATTRWALK, p64(len(value))

        if type_byte == T_XATTRCREATE:
            fid = u32(payload, 0)
            node = self.fids.get(fid)
            if node is None:
                raise NinePError(EIO, b"bad fid")
            name, at = read_str(payload, 4)
            if len(payload) != at + 12:
                raise NinePError(EINVAL, b"bad xattrcreate")
            if not valid_xattr_name(name):
                raise NinePError(EINVAL, b"bad xattr name")
            size = u64(payload, at)
            if fid in self.open_fids or fid in self.xattr_read_fids or fid in self.xattr_write_fids:
                raise NinePError(EINVAL, b"busy xattrcreate fid")
            if size > XATTR_SIZE_MAX:
                raise NinePError(E2BIG, b"xattr too large")
            flags = u32(payload, at + 8)
            if flags & ~(XATTR_CREATE | XATTR_REPLACE) or flags & (XATTR_CREATE | XATTR_REPLACE) == (XATTR_CREATE | XATTR_REPLACE):
                raise NinePError(EINVAL, b"bad xattr flags")
            self.xattr_write_fids[fid] = (node, name, size, flags, bytearray(), set())
            return R_XATTRCREATE, b""

        raise NinePError(ENOTSUP, b"unsupported")


def main():
    server = Server()
    inp = sys.stdin.buffer
    out = sys.stdout.buffer
    while True:
        head = inp.read(4)
        if len(head) < 4:
            return
        size = struct.unpack("<I", head)[0]
        rest = inp.read(size - 4)
        if len(rest) < size - 4:
            return
        type_byte = rest[0]
        tag = rest[1:3]
        payload = rest[3:]
        try:
            reply_type, reply = server.serve(type_byte, payload)
            frame = struct.pack("<I", 7 + len(reply)) + bytes([reply_type]) + tag + reply
        except NinePError as failure:
            if server.linux:
                body = p32(failure.errno)
                frame = struct.pack("<I", 7 + len(body)) + bytes([R_LERROR]) + tag + body
            else:
                body = pstr(failure.message)
                frame = struct.pack("<I", 7 + len(body)) + bytes([R_ERROR]) + tag + body
        out.write(frame)
        out.flush()


if __name__ == "__main__":
    main()
