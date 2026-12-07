#!/usr/bin/env python3
# Dependency-free independent FUSE 7.34 server used by TRFS interoperability
# tests. It implements an in-memory folder over exact byte frames on stdin and
# stdout. It shares no code with the Swift client; it is implementation
# diversity inside the repository, not a third-party protocol authority.
import os
import struct
import sys

U32 = lambda x: struct.pack('<I', x & 0xffffffff)
U64 = lambda x: struct.pack('<Q', x & 0xffffffffffffffff)

def ru32(b, o): return struct.unpack_from('<I', b, o)[0]
def ru64(b, o): return struct.unpack_from('<Q', b, o)[0]

FILE, DIRECTORY, SYMLINK = 1, 2, 3

class Object:
    def __init__(self, kind):
        self.kind = kind
        self.data = bytearray()
        self.children = {}
        self.target = b''
        self.xattrs = {}

objects = {1: Object(DIRECTORY)}
handles = {}
references = {}
next_node = 2
next_handle = 1

def cstring(payload, start):
    end = payload.find(b'\0', start)
    if end < 0 or end + 1 != len(payload):
        raise ValueError('shape')
    return payload[start:end]

def two_strings(payload, start):
    first_end = payload.find(b'\0', start)
    if first_end < 0:
        raise ValueError('shape')
    second_start = first_end + 1
    second_end = payload.find(b'\0', second_start)
    if second_end < 0 or second_end + 1 != len(payload):
        raise ValueError('shape')
    return payload[start:first_end], payload[second_start:second_end]

def link_count(node):
    return sum(1 for obj in objects.values() for child in obj.children.values() if child == node)

def attrs(obj, inode):
    size = len(obj.target) if obj.kind == SYMLINK else len(obj.data)
    if obj.kind == DIRECTORY:
        mode = 0o040777
    elif obj.kind == SYMLINK:
        mode = 0o120777
    else:
        mode = 0o100666
    out = bytearray()
    for value in (inode, size, (size + 511) // 512, 0, 0, 0):
        out += U64(value)
    out += U32(0) * 3
    out += U32(mode) + U32(max(1, link_count(inode))) + U32(0) + U32(0) + U32(0) + U32(512) + U32(0)
    assert len(out) == 88
    return bytes(out)

def getattr_answer(obj, inode):
    return U64(1) + U32(0) + U32(0) + attrs(obj, inode)

def entry_answer(node, obj):
    references[node] = references.get(node, 0) + 1
    return U64(node) + U64(0) + U64(1) + U64(1) + U32(0) + U32(0) + attrs(obj, node)

def adopt(kind, parent, name):
    global next_node
    node = next_node
    next_node += 1
    obj = Object(kind)
    objects[node] = obj
    objects[parent].children[name] = node
    return node, obj

def child(parent, name):
    obj = objects.get(parent)
    return None if obj is None else obj.children.get(name)

def set_child(parent, name, node):
    if node is None:
        objects[parent].children.pop(name, None)
    else:
        objects[parent].children[name] = node

def init_reply():
    out = bytearray()
    out += U32(7) + U32(34) + U32(0) + U32(0)
    out += bytes((64, 0, 48, 0))
    out += U32(128 * 1024) + U32(1)
    out += bytes((8, 0, 0, 0))
    out += bytes(32)
    assert len(out) == 64
    return bytes(out)

def error_reply(unique, errno):
    return U32(16) + U32((-errno) & 0xffffffff) + U64(unique)

def reply(unique, answer):
    return U32(16 + len(answer)) + U32(0) + U64(unique) + answer

def read_exact(count):
    data = sys.stdin.buffer.read(count)
    return data if len(data) == count else None

def serve(frame):
    global next_handle
    if len(frame) < 40 or ru32(frame, 0) != len(frame):
        return None
    opcode = ru32(frame, 4)
    unique = ru64(frame, 8)
    node = ru64(frame, 16)
    payload = frame[40:]

    if opcode in (2, 36, 42):
        # One-way traffic. FORGET accounting is deliberately exact even though
        # DESTROY is the only operation the volume relies on for retained refs.
        if opcode == 2:
            if len(payload) != 8:
                return None
            count = ru64(payload, 0)
            have = references.get(node, 0)
            if count == 0 or have < count:
                return None
            if have == count:
                references.pop(node, None)
            else:
                references[node] = have - count
        elif opcode == 42:
            if len(payload) < 8:
                return None
            entries = ru32(payload, 0)
            if entries == 0 or ru32(payload, 4) != 0 or len(payload) != 8 + entries * 16:
                return None
            for index in range(entries):
                at = 8 + index * 16
                forgotten = ru64(payload, at)
                count = ru64(payload, at + 8)
                have = references.get(forgotten, 0)
                if count == 0 or have < count:
                    return None
                if have == count:
                    references.pop(forgotten, None)
                else:
                    references[forgotten] = have - count
        elif len(payload) != 8:
            return None
        return b''

    errno = 0
    answer = b''
    try:
        if opcode == 26:  # INIT
            if len(payload) != 16 or ru32(payload, 0) != 7 or ru32(payload, 4) < 34:
                errno = 22
            else:
                answer = init_reply()
        elif opcode == 3:  # GETATTR
            obj = objects.get(node)
            if len(payload) != 16 or obj is None:
                errno = 2 if obj is None else 22
            else:
                answer = getattr_answer(obj, node)
        elif opcode == 4:  # SETATTR, size only
            obj = objects.get(node)
            if len(payload) != 88 or obj is None or ru32(payload, 0) != 8 or obj.kind != FILE:
                errno = 22
            else:
                size = ru64(payload, 16)
                if size > 16 * 1024 * 1024:
                    errno = 27
                else:
                    count = int(size)
                    if len(obj.data) < count:
                        obj.data.extend(bytes(count - len(obj.data)))
                    else:
                        del obj.data[count:]
                    answer = getattr_answer(obj, node)
        elif opcode == 1:  # LOOKUP
            name = cstring(payload, 0)
            found = child(node, name)
            obj = objects.get(found) if found is not None else None
            if obj is None:
                errno = 2
            else:
                answer = entry_answer(found, obj)
        elif opcode == 9:  # MKDIR
            name = cstring(payload, 8)
            if objects.get(node, Object(FILE)).kind != DIRECTORY or child(node, name) is not None:
                errno = 17
            else:
                made, obj = adopt(DIRECTORY, node, name)
                answer = entry_answer(made, obj)
        elif opcode == 35:  # CREATE
            name = cstring(payload, 16)
            if objects.get(node, Object(FILE)).kind != DIRECTORY or child(node, name) is not None:
                errno = 17
            else:
                made, obj = adopt(FILE, node, name)
                handle = next_handle
                next_handle += 1
                flags = ru32(payload, 0)
                handles[handle] = (made, False, flags)
                answer = entry_answer(made, obj) + U64(handle) + U64(0)
        elif opcode == 6:  # SYMLINK: name then target, both NUL terminated
            name, target = two_strings(payload, 0)
            if not target or objects.get(node, Object(FILE)).kind != DIRECTORY or child(node, name) is not None:
                errno = 17
            else:
                made, obj = adopt(SYMLINK, node, name)
                obj.target = target
                answer = entry_answer(made, obj)
        elif opcode == 5:  # READLINK
            obj = objects.get(node)
            if payload or obj is None or obj.kind != SYMLINK:
                errno = 22
            else:
                answer = obj.target
        elif opcode in (14, 27):  # OPEN/OPENDIR
            obj = objects.get(node)
            directory = opcode == 27
            if len(payload) != 8 or obj is None or (obj.kind == DIRECTORY) != directory:
                errno = 2 if obj is None else 22
            elif not directory and obj.kind != FILE:
                errno = 22
            else:
                handle = next_handle
                next_handle += 1
                handles[handle] = (node, directory, ru32(payload, 0))
                answer = U64(handle) + U64(0)
        elif opcode in (18, 29):  # RELEASE/RELEASEDIR
            if len(payload) != 24 or handles.pop(ru64(payload, 0), None) is None:
                errno = 9
        elif opcode == 15:  # READ
            if len(payload) != 40:
                errno = 22
            else:
                held = handles.get(ru64(payload, 0))
                if held is None or held[1] or held[0] != node or held[2] & 3 == 1:
                    errno = 9
                else:
                    obj = objects[node]
                    offset = ru64(payload, 8)
                    count = ru32(payload, 16)
                    start = int(offset)
                    answer = bytes(obj.data[start:min(len(obj.data), start + count)]) if start <= len(obj.data) else b''
        elif opcode == 16:  # WRITE
            if len(payload) < 40:
                errno = 22
            else:
                held = handles.get(ru64(payload, 0))
                count = ru32(payload, 16)
                if held is None or held[1] or held[0] != node or len(payload) != 40 + count:
                    errno = 9 if held is None else 22
                elif held[2] & 3 == 0:
                    errno = 9
                else:
                    obj = objects[node]
                    flags = held[2]
                    offset = len(obj.data) if flags & 0o2000 else ru64(payload, 8)
                    start = int(offset)
                    if start > len(obj.data):
                        obj.data.extend(bytes(start - len(obj.data)))
                    end = start + count
                    if end > len(obj.data):
                        obj.data.extend(bytes(end - len(obj.data)))
                    obj.data[start:end] = payload[40:]
                    answer = U32(count) + U32(0)
        elif opcode == 28:  # READDIR
            if len(payload) != 40:
                errno = 22
            else:
                held = handles.get(ru64(payload, 0))
                if held is None or not held[1]:
                    errno = 9
                else:
                    obj = objects[held[0]]
                    names = sorted(obj.children) if ru64(payload, 8) == 0 else []
                    out = bytearray()
                    following = 1
                    for name in names:
                        child_node = obj.children[name]
                        child_obj = objects[child_node]
                        padded = (24 + len(name) + 7) & ~7
                        kind = 4 if child_obj.kind == DIRECTORY else 10 if child_obj.kind == SYMLINK else 8
                        out += U64(child_node) + U64(following) + U32(len(name)) + U32(kind)
                        out += name + bytes(padded - 24 - len(name))
                        following += 1
                    answer = bytes(out)
        elif opcode in (10, 11):  # UNLINK/RMDIR
            name = cstring(payload, 0)
            found = child(node, name)
            obj = objects.get(found) if found is not None else None
            want_dir = opcode == 11
            if obj is None or (obj.kind == DIRECTORY) != want_dir:
                errno = 2 if obj is None else 22
            elif want_dir and obj.children:
                errno = 39
            else:
                set_child(node, name, None)
        elif opcode == 13:  # LINK
            if len(payload) <= 8:
                errno = 22
            else:
                source_node = ru64(payload, 0)
                source = objects.get(source_node)
                name = cstring(payload, 8)
                if source is None or source.kind != FILE or objects.get(node, Object(FILE)).kind != DIRECTORY or child(node, name) is not None:
                    errno = 22
                else:
                    set_child(node, name, source_node)
                    answer = entry_answer(source_node, source)
        elif opcode == 45:  # RENAME2
            old, new = two_strings(payload, 16)
            destination = ru64(payload, 0)
            flags = ru32(payload, 8)
            found = child(node, old)
            if found is None or objects.get(destination, Object(FILE)).kind != DIRECTORY or flags > 2:
                errno = 2 if found is None else 22
            else:
                displaced = child(destination, new)
                if flags == 1 and displaced is not None:
                    errno = 17
                elif flags != 1 and displaced == found and displaced is not None:
                    pass  # POSIX hard-link identity rename is a successful no-op.
                elif flags == 2:
                    if displaced is None:
                        errno = 2
                    else:
                        set_child(node, old, displaced)
                        set_child(destination, new, found)
                else:
                    set_child(node, old, None)
                    set_child(destination, new, found)
        elif opcode == 17:  # STATFS
            if payload:
                errno = 22
            else:
                answer = U64(1000) + U64(500) + U64(400) + U64(100) + U64(50) + U32(512) + U32(255) + U32(512) + bytes(28)
        elif opcode in (20, 30):  # FSYNC/FSYNCDIR
            if len(payload) != 16 or ru64(payload, 0) not in handles:
                errno = 9
        elif opcode == 21:  # SETXATTR: size, flags, name\0value
            obj = objects.get(node)
            if len(payload) <= 8 or obj is None:
                errno = 22
            else:
                length = ru32(payload, 0)
                end = payload.find(b'\0', 8)
                if end < 0 or end + 1 + length != len(payload) or ru32(payload, 4) != 0:
                    errno = 22
                else:
                    obj.xattrs[payload[8:end]] = payload[end + 1:]
        elif opcode == 22:  # GETXATTR: size, padding, name\0
            obj = objects.get(node)
            end = payload.find(b'\0', 8)
            if obj is None or end < 0 or end + 1 != len(payload):
                errno = 22
            else:
                value = obj.xattrs.get(payload[8:end])
                capacity = ru32(payload, 0)
                if value is None:
                    errno = 61
                elif capacity == 0:
                    answer = U32(len(value)) + U32(0)
                elif capacity < len(value):
                    errno = 34
                else:
                    answer = bytes(value)
        elif opcode == 23:  # LISTXATTR
            obj = objects.get(node)
            if len(payload) != 8 or obj is None:
                errno = 22
            else:
                packed = b''.join(key + b'\0' for key in sorted(obj.xattrs))
                capacity = ru32(payload, 0)
                if capacity == 0:
                    answer = U32(len(packed)) + U32(0)
                elif capacity < len(packed):
                    errno = 34
                else:
                    answer = packed
        elif opcode == 24:  # REMOVEXATTR
            obj = objects.get(node)
            name = cstring(payload, 0)
            if obj is None or name not in obj.xattrs:
                errno = 61 if obj is not None else 22
            else:
                del obj.xattrs[name]
        elif opcode == 43:  # FALLOCATE; the in-memory server accepts exact modes.
            if len(payload) != 32 or ru64(payload, 0) not in handles:
                errno = 22
            else:
                mode = ru32(payload, 24)
                if mode & ~0x13 or mode & 1 == 0:
                    errno = 95
        elif opcode == 50:  # SYNCFS
            if len(payload) != 8:
                errno = 22
        elif opcode == 38:  # DESTROY
            if payload:
                errno = 22
            else:
                references.clear()
                handles.clear()
        else:
            errno = 38
    except (ValueError, IndexError, struct.error, KeyError):
        errno = 22

    return error_reply(unique, errno) if errno else reply(unique, answer)

def main():
    while True:
        prefix = read_exact(4)
        if prefix is None:
            return 0
        length = struct.unpack('<I', prefix)[0]
        if length < 40 or length > 2 * 1024 * 1024:
            return 2
        rest = read_exact(length - 4)
        if rest is None:
            return 0
        answer = serve(prefix + rest)
        if answer is None:
            return 3
        if answer:
            sys.stdout.buffer.write(answer)
            sys.stdout.buffer.flush()

if __name__ == '__main__':
    sys.exit(main())
