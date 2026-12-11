#!/usr/bin/env python3
"""A dependency-free TRFS v1 image writer written from TRFS.md.

This is deliberately a second writer, not a transliteration of the Swift
implementation.  It keeps the live namespace in Python dictionaries, rebuilds
the whole copy-on-write index for each transaction, and publishes that index
in the transaction's last metadata record.  Rebuilding is not the kernel
writer's scaling design; it is the simplest independently checkable way to
make the index exactly the chain's answer for the small conformance corpus.
"""

import copy
import hashlib
import os

SECTOR = 4096
ANCHOR_MAGIC = bytes.fromhex("5452465300000100")
RECORD_MAGIC = bytes.fromhex("5452464e00000100")
INDEX_MAGIC = bytes.fromhex("5452465800000100")
MASK64 = (1 << 64) - 1


class WriteError(Exception):
    pass


def sha256(data):
    return hashlib.sha256(data).digest()


def le16(value):
    return value.to_bytes(2, "little")


def le64(value):
    return value.to_bytes(8, "little")


def ref_bytes(ref):
    if ref is None:
        return bytes(40)
    return le64(ref[0]) + ref[1]


def valid_name(name):
    if not 1 <= len(name) <= 255 or name in (b".", b".."):
        return False
    return not any(byte < 32 or byte == 47 for byte in name)


def valid_link_target(target):
    if not 1 <= len(target) <= SECTOR or target.startswith(b"/"):
        return False
    for component in target.split(b"/"):
        if not 1 <= len(component) <= 255:
            return False
        if any(byte < 32 for byte in component):
            return False
    return True


def hash_key(name):
    return int.from_bytes(sha256(name)[:8], "little")


def dirent_find(state, name):
    key = hash_key(name)
    first_free = None
    for _ in range(len(state) + 1):
        entry = state.get(key)
        if entry is None:
            return "absent", first_free if first_free is not None else key, None
        if entry["child"] == 0:
            if first_free is None:
                first_free = key
        elif entry["name"] == name:
            return "found", key, entry
        key = (key + 1) & MASK64
    raise WriteError("directory hash keys wrap")


def dirent_remove(state, key):
    if ((key + 1) & MASK64) in state:
        state[key] = {"name": None, "child": 0}
        return
    del state[key]
    previous = (key - 1) & MASK64
    while previous in state and state[previous]["child"] == 0:
        del state[previous]
        previous = (previous - 1) & MASK64


def dirent_insert(state, name, child):
    outcome, key, _ = dirent_find(state, name)
    if outcome == "found":
        raise WriteError("destination name exists")
    state[key] = {"name": name, "child": child}
    return key


def dirent_take(state, name):
    outcome, key, entry = dirent_find(state, name)
    if outcome != "found":
        raise WriteError("source name is absent")
    dirent_remove(state, key)
    return entry["child"]


class State:
    def __init__(self):
        # object -> {subtype, value, blob}; blob is (sector, digest) or None.
        self.inodes = {}
        # (file object, logical page) -> (sector, digest).
        self.pages = {}
        # file object -> (first sector, sector count).
        self.extents = {}
        # directory object -> hash key -> {name, child}; child zero is a gap.
        self.dirents = {}

    def copy(self):
        return copy.deepcopy(self)


def record_spec(obj, key, value, tag, subtype=0, name=b"", blob=None):
    return {
        "object": obj, "key": key, "value": value, "tag": tag,
        "subtype": subtype, "name": bytes(name), "blob": blob,
    }


def record_sector(spec, previous, index_ref):
    name = spec["name"]
    if len(name) > 255:
        raise WriteError("record name is too long")
    sector = bytearray(SECTOR)
    sector[0:8] = RECORD_MAGIC
    sector[8:16] = le64(spec["object"])
    sector[16:24] = le64(spec["key"])
    sector[24:32] = le64(spec["value"])
    sector[32:72] = ref_bytes(previous)
    sector[72:112] = ref_bytes(spec["blob"])
    sector[112] = spec["tag"]
    sector[113] = spec["subtype"]
    sector[114] = len(name)
    sector[128:128 + len(name)] = name
    sector[4056:4096] = ref_bytes(index_ref)
    return bytes(sector)


def expected_entries(state):
    entries = {}

    def put(obj, tag, key, subtype, name_length, value, payload):
        entries[(obj, tag, key)] = (subtype, name_length, value, payload)

    for parent, table in state.dirents.items():
        for key, entry in table.items():
            if entry["child"] == 0:
                put(parent, 1, key, 0, 0, 0, b"")
                continue
            child = entry["child"]
            inode = state.inodes[child]
            name = entry["name"]
            padding = (8 - len(name) % 8) % 8
            put(parent, 1, key, inode["subtype"], len(name), child, name + bytes(padding))

    directory_links = {}
    for parent, table in state.dirents.items():
        for key, entry in table.items():
            child = entry["child"]
            if child and state.inodes.get(child, {}).get("subtype") == 2:
                directory_links[child] = (parent, key)

    for obj, inode in state.inodes.items():
        subtype = inode["subtype"]
        if subtype == 1:
            payload = bytes(40)
        elif subtype == 2:
            parent, key = directory_links.get(obj, (0, 0))
            payload = le64(parent) + le64(key) + bytes(24)
        else:
            payload = ref_bytes(inode["blob"])
        put(obj, 2, 0, subtype, 0, inode["value"], payload)

    for (obj, page), blob in state.pages.items():
        put(obj, 3, page, 0, 0, 0, ref_bytes(blob))
    for obj, (first, count) in state.extents.items():
        put(obj, 5, 0, 0, 0, count, le64(first) + bytes(32))
    return entries


def entry_size(item):
    (obj, tag, key), (subtype, name_length, value, payload) = item
    del obj, key, subtype, value
    wanted = ((name_length + 7) & ~7) if tag == 1 else 40
    if tag == 1 and name_length == 0:
        wanted = 0
    if len(payload) != wanted:
        raise WriteError("internal entry payload shape")
    return 32 + wanted


def leaf_entry_bytes(item):
    (obj, tag, key), (subtype, name_length, value, payload) = item
    return (
        le64(obj) + le64(key) + bytes([tag, subtype, name_length]) + bytes(5)
        + le64(value) + payload
    )


def build_index(entries):
    """Return index nodes in child-before-parent order, or [] for no entries."""
    items = sorted(entries.items())
    if not items:
        return []
    leaves = []
    at = 0
    while at < len(items):
        used = 0
        end = at
        while end < len(items) and used + entry_size(items[end]) <= 4064:
            used += entry_size(items[end])
            end += 1
        if end == at:
            raise WriteError("one index entry does not fit a leaf")
        chunk = items[at:end]
        leaves.append({
            "level": 0, "entries": chunk, "used": used,
            "min_key": chunk[0][0], "position": 0, "digest": None,
        })
        at = end

    nodes = list(leaves)
    level_nodes = leaves
    level = 0
    while len(level_nodes) > 1:
        parents = []
        for first in range(0, len(level_nodes), 63):
            children = level_nodes[first:first + 63]
            parents.append({
                "level": level + 1, "children": children, "used": 0,
                "min_key": children[0]["min_key"], "position": 0, "digest": None,
            })
        nodes.extend(parents)
        level_nodes = parents
        level += 1
        if level > 15:
            raise WriteError("index is deeper than version 1 allows")
    return nodes


def leaf_sector(node):
    sector = bytearray(SECTOR)
    sector[0:8] = INDEX_MAGIC
    sector[8] = 0
    sector[10:12] = le16(len(node["entries"]))
    sector[12:14] = le16(node["used"])
    at = 32
    for item in node["entries"]:
        encoded = leaf_entry_bytes(item)
        sector[at:at + len(encoded)] = encoded
        at += len(encoded)
    if at != 32 + node["used"]:
        raise WriteError("leaf encoding length mismatch")
    return bytes(sector)


def internal_sector(node):
    sector = bytearray(SECTOR)
    sector[0:8] = INDEX_MAGIC
    sector[8] = node["level"]
    sector[10:12] = le16(len(node["children"]))
    at = 32
    for slot, child in enumerate(node["children"]):
        obj, tag, key = (0, 0, 0) if slot == 0 else child["min_key"]
        sector[at:at + 8] = le64(obj)
        sector[at + 8:at + 16] = le64(key)
        sector[at + 16] = tag
        sector[at + 24:at + 64] = le64(child["position"]) + child["digest"]
        at += 64
    return bytes(sector)


class Writer:
    def __init__(self, sectors, indexed=True):
        if sectors < 16:
            raise WriteError("corpus volumes are at least 16 sectors")
        self.data = bytearray(sectors * SECTOR)
        self.sector_count = sectors
        self.indexed = indexed
        self.state = State()
        self.generation = 1
        self.tail = 2
        self.head = None
        # digest -> (head reference, live state at that head).  Branching is
        # a rollback of the head, never of the append-only tail, so the states
        # of abandoned alternatives remain pinned here exactly as a kernel
        # client could pin their digest while the volume keeps allocating.
        self.snapshots = {}
        self.pinned = []
        self._anchor(self.generation, self.tail, self.head)

    def _write_sector(self, index, content):
        if len(content) != SECTOR:
            raise WriteError("sector write is not one sector")
        if not 0 <= index < self.sector_count:
            raise WriteError("volume capacity exceeded")
        start = index * SECTOR
        self.data[start:start + SECTOR] = content

    def _anchor(self, generation, tail, head):
        slot = generation & 1
        sector = bytearray(SECTOR)
        sector[0:8] = ANCHOR_MAGIC
        sector[8:16] = le64(generation)
        sector[16:24] = le64(tail)
        sector[24:32] = le64(self.sector_count)
        sector[32:72] = ref_bytes(head)
        sector[4064:4096] = sha256(bytes(sector[:4064]))
        self._write_sector(slot, bytes(sector))

    def root_digest(self):
        if self.head is None:
            return None
        return self.head[1]

    def root_index_level(self):
        if self.head is None:
            return -1
        head_sector = self.data[self.head[0] * SECTOR:(self.head[0] + 1) * SECTOR]
        index = int.from_bytes(head_sector[4056:4064], "little")
        if index == 0:
            return -1
        return self.data[index * SECTOR + 8]

    def commit(self, pre, post, final, skip=0):
        """Publish pre-records/raw sectors, a rebuilt index, then final.

        `skip` reserves unwritten sectors before the transaction's first written
        object; reserved extents use it.  Every pre item is one sector.  A
        chain-mode writer emits no index sectors and no index reference: as
        TRFS requires of a volume written before the index, it remains a chain
        volume for its whole history rather than changing read representations
        underneath retained roots.
        """
        position = self.tail + skip
        if position >= self.sector_count:
            raise WriteError("volume capacity exceeded")
        previous = self.head
        for item in pre:
            if item[0] == "raw":
                content = item[1]
            else:
                content = record_sector(item[1], previous, None)
            self._write_sector(position, content)
            if item[0] == "record":
                previous = (position, sha256(content))
            position += 1

        nodes = build_index(expected_entries(post)) if self.indexed else []
        for offset, node in enumerate(nodes):
            node["position"] = position + offset
        for node in nodes:
            content = leaf_sector(node) if node["level"] == 0 else internal_sector(node)
            self._write_sector(node["position"], content)
            node["digest"] = sha256(content)
        position += len(nodes)
        index_root = None
        if nodes:
            root = nodes[-1]
            index_root = (root["position"], root["digest"])

        content = record_sector(final, previous, index_root)
        self._write_sector(position, content)
        self.head = (position, sha256(content))
        self.tail = position + 1
        self.generation += 1
        self._anchor(self.generation, self.tail, self.head)
        self.state = post

    def snapshot(self):
        """Pin the current head and return its digest form.

        Pinning is explicit, as it is for a kernel client: the writer retains
        the live-state answer of exactly the roots its caller asked to keep,
        rather than every head the history ever published.
        """
        if self.head is None:
            raise WriteError("the empty root has no digest to pin")
        self.snapshots[self.head[1]] = (self.head, self.state.copy())
        digest = self.head[1].hex()
        if all(row["root"] != digest for row in self.pinned):
            self.pinned.append({"sector": self.head[0], "root": digest})
        return digest

    def branch(self, root_hex):
        """Republish a retained snapshot head without moving the tail.

        This is the writer-side form of the format's copy-on-write branch: the
        next anchor selects the older chain and live-state answers, while its
        unchanged high-water mark keeps sectors of every alternative history
        out of later allocation.  No metadata record is needed because the
        head itself is already authenticated and immutable.
        """
        try:
            digest = bytes.fromhex(root_hex)
        except ValueError:
            raise WriteError("branch root is not hexadecimal") from None
        found = self.snapshots.get(digest)
        if found is None:
            raise WriteError("branch root is not a retained snapshot of this volume")
        head, state = found
        self.head = head
        self.state = state.copy()
        self.generation += 1
        self._anchor(self.generation, self.tail, self.head)

    def branch_empty(self):
        """Republish the empty root without moving the tail.

        The empty root needs no retained digest or record.  A later commit
        starts a new backward chain at the append-only frontier; it must not
        rewrite or reinterpret sectors of the history it diverged from.
        """
        self.head = None
        self.state = State()
        self.generation += 1
        self._anchor(self.generation, self.tail, self.head)

    def _require_file(self, state, obj):
        inode = state.inodes.get(obj)
        if inode is None or inode["subtype"] != 1:
            raise WriteError("object is not a regular file")
        return inode

    def create(self, parent, name, kind, target=b""):
        if not valid_name(name):
            raise WriteError("invalid name")
        if parent != 1 and self.state.inodes.get(parent, {}).get("subtype") != 2:
            raise WriteError("parent is not a directory")
        subtype = {"file": 1, "directory": 2, "symlink": 3}[kind]
        post = self.state.copy()
        pre = []
        cursor = self.tail
        blob = None
        value = 0
        if subtype == 3:
            if not valid_link_target(target):
                raise WriteError("invalid link target")
            target_sector = target + bytes(SECTOR - len(target))
            pre.append(("raw", target_sector))
            blob = (cursor, sha256(target_sector))
            cursor += 1
            value = len(target)
        inode_position = cursor
        obj = inode_position
        pre.append(("record", record_spec(obj, 0, value, 2, subtype=subtype, blob=blob)))
        post.inodes[obj] = {"subtype": subtype, "value": value, "blob": blob}
        table = post.dirents.setdefault(parent, {})
        dirent_insert(table, name, obj)
        final = record_spec(parent, 0, obj, 1, name=name)
        self.commit(pre, post, final)
        return obj

    def write_page(self, obj, page, content):
        if not 1 <= len(content) <= SECTOR:
            raise WriteError("a page write is 1…4096 bytes")
        if page < 0 or page > (MASK64 - len(content)) // SECTOR:
            raise WriteError("page write exceeds the representable byte space")
        inode = self._require_file(self.state, obj)
        post = self.state.copy()
        sector = bytes(content) + bytes(SECTOR - len(content))
        position = self.tail
        blob = (position, sha256(sector))
        pre = [
            ("raw", sector),
            ("record", record_spec(obj, page, 0, 3, blob=blob)),
        ]
        end = page * SECTOR + len(content)
        length = max(inode["value"], end)
        post.pages[(obj, page)] = blob
        post.inodes[obj]["value"] = length
        final = record_spec(obj, 0, length, 2, subtype=1)
        self.commit(pre, post, final)

    def unlink(self, parent, name):
        post = self.state.copy()
        table = post.dirents.setdefault(parent, {})
        dirent_take(table, name)
        final = record_spec(parent, 0, 0, 1, name=name)
        self.commit([], post, final)

    def _require_directory(self, state, obj):
        if obj == 1:
            return
        if state.inodes.get(obj, {}).get("subtype") != 2:
            raise WriteError("object is not a directory")

    def _directory_parent(self, state, obj):
        for parent, table in state.dirents.items():
            for entry in table.values():
                if entry["child"] == obj:
                    return parent
        return 0

    def move(self, parent, source, destination_parent, destination, mode="noReplace"):
        self._require_directory(self.state, parent)
        self._require_directory(self.state, destination_parent)
        if mode not in ("noReplace", "replace", "exchange"):
            raise WriteError("unknown rename mode")
        outcome, _, source_entry = dirent_find(self.state.dirents.get(parent, {}), source)
        if outcome != "found":
            raise WriteError("source name is absent")
        child = source_entry["child"]
        kind = self.state.inodes[child]["subtype"]

        if parent == destination_parent and source == destination:
            if kind == 2 or mode == "noReplace":
                raise WriteError("destination name exists")
            # Replacing or exchanging a file or link with itself is already in
            # its only possible final state, so it publishes no transaction.
            return

        replacement = 0
        if kind == 2:
            if mode != "noReplace":
                raise WriteError("directories use no-replace moves")
            # A directory is a tree node.  Walk the destination's live parent
            # lineage before publishing so a move cannot make the moved
            # directory its own ancestor.
            current = destination_parent
            while current != 1:
                if current == child:
                    raise WriteError("directory move would create a cycle")
                above = self._directory_parent(self.state, current)
                if above == 0:
                    break
                if above == current:
                    raise WriteError("directory parent chain cycles")
                current = above
        else:
            outcome, _, destination_entry = dirent_find(
                self.state.dirents.get(destination_parent, {}), destination)
            found_kind = None
            if outcome == "found":
                found_kind = self.state.inodes[destination_entry["child"]]["subtype"]
            if mode == "noReplace":
                if outcome == "found":
                    raise WriteError("destination name exists")
            elif mode == "replace":
                if found_kind == 2:
                    raise WriteError("a file or link cannot replace a directory")
            else:
                if outcome != "found" or found_kind == 2:
                    raise WriteError("exchange needs a file or link destination")
                replacement = destination_entry["child"]
                if replacement == child:
                    raise WriteError("exchange needs two objects")

        post = self.state.copy()
        source_table = post.dirents.setdefault(parent, {})
        if replacement == 0:
            dirent_take(source_table, source)
        else:
            outcome, _, changing = dirent_find(source_table, source)
            if outcome != "found":
                raise WriteError("source name is absent")
            changing["child"] = replacement

        destination_table = post.dirents.setdefault(destination_parent, {})
        outcome, _, existing = dirent_find(destination_table, destination)
        if outcome == "found":
            existing["child"] = child
        else:
            dirent_insert(destination_table, destination, child)
        pre = [("record", record_spec(parent, 0, replacement, 1, name=source))]
        final = record_spec(destination_parent, 0, child, 1, name=destination)
        self.commit(pre, post, final)

    def resize(self, obj, length):
        """Resize a file, growing sparsely or truncating under one anchor.

        Growth publishes only the inode's new length: every uncovered page is
        the format's canonical hole, while backing already preallocated beyond
        EOF becomes visible exactly where the new length covers it.  Shrinking
        is the truncate operation below.  Repeating the current length is
        already in its final state and publishes no transaction.
        """
        inode = self._require_file(self.state, obj)
        if not 0 <= length <= MASK64:
            raise WriteError("file length is outside the representable byte space")
        old_length = inode["value"]
        if length == old_length:
            return
        post = self.state.copy()
        pre = []
        cursor = self.tail
        if length < old_length:
            first_removed = (length + SECTOR - 1) // SECTOR
            if length % SECTOR:
                partial = length // SECTOR
                old = post.pages.get((obj, partial))
                if old is not None:
                    start = old[0] * SECTOR
                    sector = bytearray(self.data[start:start + SECTOR])
                    sector[length % SECTOR:] = bytes(SECTOR - length % SECTOR)
                    sector = bytes(sector)
                    blob = (cursor, sha256(sector))
                    pre.append(("raw", sector))
                    cursor += 1
                    pre.append(("record", record_spec(obj, partial, 0, 3, blob=blob)))
                    post.pages[(obj, partial)] = blob
            for page_obj, page in list(post.pages):
                if page_obj == obj and page >= first_removed:
                    del post.pages[(page_obj, page)]
            pre.append(("record", record_spec(obj, first_removed, 0, 4)))
        post.inodes[obj]["value"] = length
        final = record_spec(obj, 0, length, 2, subtype=1)
        self.commit(pre, post, final)

    def truncate(self, obj, length):
        inode = self._require_file(self.state, obj)
        if length > inode["value"]:
            raise WriteError("truncate does not grow")
        self.resize(obj, length)

    def clone_file(self, source, destination):
        source_inode = self._require_file(self.state, source)
        self._require_file(self.state, destination)
        post = self.state.copy()
        for page_obj, page in list(post.pages):
            if page_obj == destination:
                del post.pages[(page_obj, page)]
        # A barrier at key zero retires every older destination mapping;
        # the cloned mappings published after it are newer and survive.
        pre = [("record", record_spec(destination, 0, 0, 4))]
        for (page_obj, page), blob in sorted(post.pages.items()):
            if page_obj != source:
                continue
            post.pages[(destination, page)] = blob
            pre.append(("record", record_spec(destination, page, 0, 3, blob=blob)))
        length = source_inode["value"]
        post.inodes[destination]["value"] = length
        final = record_spec(destination, 0, length, 2, subtype=1)
        self.commit(pre, post, final)

    def reserve_extent(self, obj, count):
        self._require_file(self.state, obj)
        if count < 1:
            raise WriteError("an extent is at least one sector")
        if obj in self.state.extents:
            raise WriteError("a file has at most one reserved extent")
        post = self.state.copy()
        first = self.tail
        post.extents[obj] = (first, count)
        final = record_spec(obj, first, count, 5)
        self.commit([], post, final, skip=count)

    def allocate(self, obj, first, last):
        """Preallocate zero pages in every unmapped page of [first, last].

        This is the kernel preallocation operation's independent form: pages
        that already have backing keep their contents, holes gain one ordinary
        immutable zero page each, and the inode's byte length never moves, so
        backing published beyond EOF stays invisible unless a later write or
        resize covers it.  The terminal inode record repeats the length
        unchanged because a transaction's index reference belongs on its last
        record; it is not a size mutation.  A range without holes publishes no
        transaction at all, as the kernel writer's early return does not.
        """
        self._require_file(self.state, obj)
        if not 0 <= first <= last or last > MASK64 // SECTOR:
            raise WriteError("invalid allocation page range")
        post = self.state.copy()
        pre = []
        cursor = self.tail
        wrote = False
        for page in range(first, last + 1):
            if (obj, page) in post.pages:
                continue
            sector = bytes(SECTOR)
            blob = (cursor, sha256(sector))
            pre.append(("raw", sector))
            cursor += 1
            pre.append(("record", record_spec(obj, page, 0, 3, blob=blob)))
            cursor += 1
            post.pages[(obj, page)] = blob
            wrote = True
        if not wrote:
            return
        length = post.inodes[obj]["value"]
        final = record_spec(obj, 0, length, 2, subtype=1)
        self.commit(pre, post, final)

    def zero_range(self, obj, start, count):
        """Publish canonical zeros over the existing bytes [start, start+count).

        TRFS v1 has no interior extent deletion, so punch-hole and zero-range
        are the one logical zeroing operation this writes.  Pages the range
        covers whole become zero pages; partial leading and trailing pages
        keep their committed bytes outside the range through the same
        read-modify-write merge the kernel's range writer performs, keeping
        the file's committed prefix of the page and the bytes written rather
        than what an unbacked hole page held past both.  EOF never moves.
        """
        inode = self._require_file(self.state, obj)
        size = inode["value"]
        if count < 1 or start > MASK64 - count or start + count > size:
            raise WriteError("zero range outside the file")
        post = self.state.copy()
        pre = []
        cursor = self.tail
        done = 0
        while done < count:
            position = start + done
            page = position // SECTOR
            interior = position % SECTOR
            part = min(SECTOR - interior, count - done)
            if part == SECTOR:
                sector = bytes(SECTOR)
            else:
                old = post.pages.get((obj, page))
                if old is not None:
                    source = bytes(self.data[old[0] * SECTOR:(old[0] + 1) * SECTOR])
                else:
                    # An unbacked hole reads as canonical zeros.
                    source = bytes(SECTOR)
                merged = bytearray(source)
                merged[interior:interior + part] = bytes(part)
                live = max(0, min(SECTOR, size - page * SECTOR))
                keep = max(interior + part, live)
                sector = bytes(merged[:keep]) + bytes(SECTOR - keep)
            blob = (cursor, sha256(sector))
            pre.append(("raw", sector))
            cursor += 1
            pre.append(("record", record_spec(obj, page, 0, 3, blob=blob)))
            cursor += 1
            post.pages[(obj, page)] = blob
            done += part
        final = record_spec(obj, 0, size, 2, subtype=1)
        self.commit(pre, post, final)


def namespace_pattern(index):
    return (index * 7 + 3) & 0xff


def tail_pattern(index):
    return (index * 13 + 1) & 0xff


def wide_pattern(index, seed):
    return (index * 11 + seed * 17 + index // 23) & 0xff


def scenario_namespace():
    writer = Writer(192)
    docs = writer.create(1, b"docs", "directory")
    report = writer.create(docs, b"report.bin", "file")
    writer.write_page(report, 0, bytes(namespace_pattern(i) for i in range(4096)))
    writer.write_page(report, 2, bytes(tail_pattern(i) for i in range(1000)))
    writer.create(1, b"latest", "symlink", b"docs/paper.bin")
    clone = writer.create(1, b"copy.bin", "file")
    writer.write_page(clone, 0, bytes((i * 5 + 9) & 0xff for i in range(4096)))
    writer.clone_file(report, clone)
    writer.truncate(clone, 5000)
    writer.move(docs, b"report.bin", docs, b"paper.bin")
    obsolete = writer.create(1, b"obsolete", "file")
    writer.write_page(obsolete, 0, bytes((i * 3 + 1) & 0xff for i in range(4096)))
    writer.unlink(1, b"obsolete")
    replacement = writer.create(1, b"replacement.bin", "file")
    writer.write_page(replacement, 0, bytes((i * 3 + 7) & 0xff for i in range(4096)))
    victim = writer.create(1, b"victim.bin", "file")
    writer.write_page(victim, 0, bytes((i * 5 + 1) & 0xff for i in range(4096)))
    writer.move(1, b"replacement.bin", 1, b"victim.bin", mode="replace")
    left = writer.create(1, b"left.bin", "file")
    writer.write_page(left, 0, bytes((i * 7 + 2) & 0xff for i in range(4096)))
    right = writer.create(1, b"right.bin", "file")
    writer.write_page(right, 0, bytes((i * 11 + 4) & 0xff for i in range(4096)))
    writer.move(1, b"left.bin", 1, b"right.bin", mode="exchange")
    writer.reserve_extent(clone, 2)
    archive = writer.create(1, b"archive", "directory")
    writer.move(1, b"docs", archive, b"documents")
    return writer


def scenario_wide():
    writer = Writer(1024)
    directory = writer.create(1, b"data", "directory")
    wide = writer.create(directory, b"wide.bin", "file")
    for page in range(100):
        seed = page + 1
        writer.write_page(wide, page, bytes(wide_pattern(i, seed) for i in range(4096)))
    writer.truncate(wide, 50 * 4096)
    for page in range(50, 90):
        seed = 100 + page
        writer.write_page(wide, page, bytes(wide_pattern(i, seed) for i in range(4096)))
    return writer


def branch_pattern(index, seed):
    return (index * seed + index // 19 + seed * 31) & 0xff


def scenario_branch():
    """Write one branch whose chain skips an abandoned alternative.

    The abandoned half writes both a new name and a newer page of the retained
    file.  Rolling the head back must hide both, while allocation after the
    branch still starts beyond the volume's high-water mark rather than at the
    branch point.  Each half also reserves a different extent for the same
    file, as independent snapshots of that file may.  The final chain
    therefore shares its base page with the earlier snapshot and carries a
    hole where the abandoned chain physically sits in the image.
    """
    writer = Writer(256)
    directory = writer.create(1, b"branch", "directory")
    base = writer.create(directory, b"base.bin", "file")
    writer.write_page(base, 0, bytes(branch_pattern(i, 3) for i in range(4096)))
    retained = writer.snapshot()

    writer.reserve_extent(base, 1)
    abandoned = writer.create(directory, b"abandoned.bin", "file")
    writer.write_page(abandoned, 0, bytes(branch_pattern(i, 5) for i in range(4096)))
    writer.write_page(base, 1, bytes(branch_pattern(i, 7) for i in range(4096)))
    # Keep the alternative head as well: the checker validates every pinned
    # branch in one role-use universe, not only the branch the last anchor
    # selects.  Its sectors are not garbage to be overwritten; they are the
    # immutable history of a snapshot a client may still hold.
    writer.snapshot()

    writer.branch(retained)
    writer.reserve_extent(base, 1)
    forked = writer.create(directory, b"fork.bin", "file")
    writer.write_page(forked, 0, bytes(branch_pattern(i, 11) for i in range(4096)))
    writer.write_page(base, 1, bytes(branch_pattern(i, 13) for i in range(4096)))
    fork_head = writer.snapshot()

    # A branch to the empty root starts a disconnected namespace chain at the
    # same append-only frontier. Pin its written head as a fourth validated
    # snapshot, then return to the forked namespace for the image's final head.
    writer.branch_empty()
    empty_file = writer.create(1, b"empty-branch.bin", "file")
    writer.write_page(empty_file, 0, bytes(branch_pattern(i, 23) for i in range(4096)))
    writer.snapshot()
    writer.branch(fork_head)
    return writer


def scenario_chain():
    """Write a valid pre-index chain volume.

    Chain mode is not merely an indexed image with its tree sectors erased:
    every final record carries an empty index reference and the read side
    answers namespace, inode, page, truncation, link and reservation state by
    replaying the record history.  Keeping this image small is intentional;
    the format's indexed corpus covers scale.
    """
    writer = Writer(224, indexed=False)
    directory = writer.create(1, b"chain", "directory")
    original = writer.create(directory, b"original.bin", "file")
    writer.write_page(original, 0, bytes(branch_pattern(i, 17) for i in range(4096)))
    writer.write_page(original, 2, bytes(branch_pattern(i, 19) for i in range(900)))
    copy_file = writer.create(directory, b"copy.bin", "file")
    writer.clone_file(original, copy_file)
    writer.truncate(copy_file, 4200)
    writer.create(directory, b"link", "symlink", b"original.bin")
    writer.reserve_extent(original, 1)
    writer.move(directory, b"copy.bin", directory, b"truncated.bin")
    return writer


def allocate_pattern(index, seed):
    return (index * seed + index // 13 + seed * 7) & 0xff


def scenario_allocate():
    """Write one preallocation and zero-range history.

    The file grows sparsely to 8,892 bytes — a full first page, a hole and a
    partial third page — before preallocation publishes backing for every
    unmapped page of pages 0…5.  Pages 0 and 2 keep their committed contents,
    hole page 1 and the beyond-EOF pages 3, 4 and 5 gain zero pages whose
    backing stays invisible while the length is unchanged.  The zero range
    [100, 8400) then crosses the first three pages with partial edges, so the
    leading hundred bytes of page 0 and the tail of page 2's live prefix keep
    their committed pattern while everything between reads as zeros.  A second
    file keeps never-backed holes at pages 1 and 2, so the mounted volume can
    distinguish preallocated backing from an ordinary sparse hole.  Neither
    operation moves the byte length.
    """
    writer = Writer(192)
    directory = writer.create(1, b"backing", "directory")
    backing = writer.create(directory, b"backing.bin", "file")
    writer.write_page(backing, 0, bytes(allocate_pattern(i, 3) for i in range(4096)))
    writer.write_page(backing, 2, bytes(allocate_pattern(i, 5) for i in range(700)))
    writer.allocate(backing, 0, 5)
    writer.zero_range(backing, 100, 8300)
    sparse = writer.create(directory, b"sparse.bin", "file")
    writer.write_page(sparse, 0, bytes(allocate_pattern(i, 11) for i in range(4096)))
    writer.write_page(sparse, 3, bytes(allocate_pattern(i, 13) for i in range(4096)))
    return writer


def boundary_pattern(index, seed):
    return (index * seed + index // 7 + seed * 19) & 0xff


def scenario_boundary():
    """Write sparse resize growth and the last representable byte page.

    `hole.bin` grows directly to `UInt64.max` without publishing backing, so
    its final partial page is a hole whose 4,095 readable bytes are canonical
    zeros.  `edge.bin` grows to the same length and then backs both page zero
    and the boundary page; the boundary write is exactly 4,095 bytes because
    `UInt64.max` is the greatest representable byte length and a full final
    page would end one past it.  `backing.bin` first receives zero-page
    backing beyond its EOF through preallocation, then grows over pages one
    and two.  That backing becomes visible zeros without a data write, while
    page three remains mapped but invisible beyond the new EOF.
    """
    writer = Writer(192)
    directory = writer.create(1, b"boundary", "directory")
    hole = writer.create(directory, b"hole.bin", "file")
    writer.resize(hole, MASK64)
    edge = writer.create(directory, b"edge.bin", "file")
    writer.resize(edge, MASK64)
    writer.write_page(edge, 0, bytes(boundary_pattern(i, 3) for i in range(SECTOR)))
    writer.write_page(
        edge, MASK64 // SECTOR,
        bytes(boundary_pattern(i, 5) for i in range(SECTOR - 1)))
    backing = writer.create(directory, b"backing.bin", "file")
    writer.write_page(backing, 0, bytes(boundary_pattern(i, 7) for i in range(SECTOR)))
    writer.allocate(backing, 0, 3)
    writer.resize(backing, 3 * SECTOR)
    return writer


def write_corpus(directory):
    os.makedirs(directory, exist_ok=True)
    rows = []
    for name, make in (
        ("namespace.img", scenario_namespace), ("wide.img", scenario_wide),
        ("branch.img", scenario_branch), ("chain.img", scenario_chain),
        ("allocate.img", scenario_allocate), ("boundary.img", scenario_boundary),
    ):
        writer = make()
        path = os.path.join(directory, name)
        with open(path, "wb") as output:
            output.write(writer.data)
        rows.append({
            "name": name, "path": path, "root": writer.root_digest().hex(),
            "generation": writer.generation, "tail": writer.tail,
            "index_level": writer.root_index_level(), "pinned": writer.pinned,
        })
    return rows
