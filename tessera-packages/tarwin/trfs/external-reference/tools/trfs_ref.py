#!/usr/bin/env python3
"""A second, dependency-free reading of the TRFS v1 disk format.

This module is deliberately small and uses only Python's standard library.  It
authenticates anchors, records, data references and index nodes, replays the
record chain, enforces the namespace's single live link for each object,
requires nonzero bytes beyond a file end to be absent, rejects a shrink that
leaves backing able to reappear beyond its end, requires the index rooted at
the selected head to answer exactly what the chain answers, and independently
resolves confined byte paths by the section 20.4 walk.  It shares no code
with the Swift implementation; TRFS.md is its input.
"""

import hashlib
from bisect import bisect_left, bisect_right

SECTOR = 4096
ANCHOR_MAGIC = bytes.fromhex("5452465300000100")
RECORD_MAGIC = bytes.fromhex("5452464e00000100")
INDEX_MAGIC = bytes.fromhex("5452465800000100")
EMPTY_REF = bytes(40)
MASK64 = (1 << 64) - 1


class Damage(Exception):
    pass


def u16(b, o):
    return int.from_bytes(b[o:o + 2], "little")


def u64(b, o):
    return int.from_bytes(b[o:o + 8], "little")


def key_order(obj, tag, key):
    return (obj, tag, key)


def key_precedes(a, b):
    return key_order(*a) < key_order(*b)


def ref_bytes(index, digest):
    return index.to_bytes(8, "little") + digest


def parse_ref(b, offset):
    return (u64(b, offset), bytes(b[offset + 8:offset + 40]))


def empty_ref(ref):
    return ref[0] == 0 and ref[1] == bytes(32)


def valid_name(name):
    if not 1 <= len(name) <= 255 or name in (b".", b".."):
        return False
    return not any(c < 32 or c == 47 for c in name)


def valid_link_target(target):
    if not 1 <= len(target) <= 4096 or target.startswith(b"/"):
        return False
    for component in target.split(b"/"):
        if len(component) == 0 or len(component) > 255:
            return False
        if any(c < 32 for c in component):
            return False
    return True


class Image:
    def __init__(self, data):
        if len(data) < 2 * SECTOR or len(data) % SECTOR:
            raise Damage("image is not a positive number of TRFS sectors")
        self.data = data
        self.sectors = len(data) // SECTOR
        # The first use authentication proves for a sector.  Reusing a file
        # page is required (a clone shares immutable pages), and index nodes
        # are shared between retained roots; reusing a sector across those
        # roles is an overwritten or type-confused committed sector.
        self.uses = {}

    def sector(self, index):
        if not 0 <= index < self.sectors:
            raise Damage(f"sector {index} outside image")
        return self.data[index * SECTOR:(index + 1) * SECTOR]

    def deref(self, ref, before=None, what="reference", use=None):
        index, digest = ref
        if index < 2 or index >= self.sectors or digest == bytes(32):
            raise Damage(f"{what}: empty or out-of-range reference")
        if before is not None and index >= before:
            raise Damage(f"{what}: reference to sector {index} is not strictly before {before}")
        sector = self.sector(index)
        if hashlib.sha256(sector).digest() != digest:
            raise Damage(f"{what}: sector {index} hash mismatch")
        if use is not None:
            earlier = self.uses.setdefault(index, use)
            if earlier != use:
                raise Damage(f"{what}: sector {index} is already used as {earlier}")
        return index, sector


def anchors(image):
    found = []
    for slot in (0, 1):
        sector = image.sector(slot)
        digest = hashlib.sha256(sector[:4064]).digest()
        authentic_shape = digest == sector[4064:]
        if sector == bytes(SECTOR):
            continue
        if sector[:8] != ANCHOR_MAGIC or not authentic_shape:
            # A checksum-invalid anchor may be a torn publication and is ignored.
            # A checksum-authentic sector in an anchor slot that does not have the
            # one supported shape is malformed or unsupported and fails the mount.
            if authentic_shape:
                raise Damage(f"anchor {slot}: unsupported or malformed authentic anchor")
            continue
        generation = u64(sector, 8)
        tail = u64(sector, 16)
        size = u64(sector, 24)
        if generation == 0 or generation & 1 != slot:
            raise Damage(f"anchor {slot}: bad generation")
        if tail < 2 or tail > image.sectors or size != image.sectors:
            raise Damage(f"anchor {slot}: bad geometry")
        head = parse_ref(sector, 32)
        if generation == 1 and (tail != 2 or not empty_ref(head)):
            raise Damage(f"anchor {slot}: generation 1 is not the empty formatted head")
        if any(sector[72:4064]):
            raise Damage(f"anchor {slot}: nonzero reserved bytes")
        found.append((generation, tail, head))
    if not found:
        raise Damage("no valid anchor")
    if len(found) == 2:
        first, second = sorted(found)
        if second[1] < first[1]:
            # The first-unused sector is append-only evidence.  A newer
            # generation must never move it backward, even though branch
            # rollback may select an older head at the same high-water mark.
            raise Damage("newer anchor moves the high-water mark backward")
    return max(found, key=lambda a: a[0])


def parse_record(image, index, sector, before):
    if sector[:8] != RECORD_MAGIC:
        raise Damage(f"record {index}: bad magic")
    if any(sector[115:128]):
        raise Damage(f"record {index}: nonzero reserved bytes")
    obj = u64(sector, 8)
    key = u64(sector, 16)
    value = u64(sector, 24)
    previous = parse_ref(sector, 32)
    blob = parse_ref(sector, 72)
    tag = sector[112]
    subtype = sector[113]
    name_length = sector[114]
    name = bytes(sector[128:128 + name_length])
    if obj == 0 or tag not in (1, 2, 3, 4, 5):
        raise Damage(f"record {index}: invalid object or tag")
    if any(sector[128 + name_length:4056]):
        raise Damage(f"record {index}: nonzero name padding")
    index_ref = parse_ref(sector, 4056)
    if not empty_ref(index_ref):
        image.deref(index_ref, before=index, what=f"record {index} index", use="index node")
    if not empty_ref(previous):
        # The walk itself authenticates the predecessor; only its ordering is here.
        if previous[0] >= index:
            raise Damage(f"record {index}: forward predecessor")

    if tag == 1:
        if key != 0 or subtype != 0 or not empty_ref(blob) or not valid_name(name):
            raise Damage(f"record {index}: malformed directory entry")
    elif tag == 2:
        if key != 0 or name_length != 0 or subtype not in (1, 2, 3):
            raise Damage(f"record {index}: malformed inode")
        if subtype == 1 and not empty_ref(blob):
            raise Damage(f"record {index}: file inode carries a blob")
        if subtype == 2 and (value != 0 or not empty_ref(blob)):
            raise Damage(f"record {index}: malformed directory inode")
        if subtype == 3:
            if not 1 <= value <= SECTOR or empty_ref(blob):
                raise Damage(f"record {index}: malformed link inode")
            blob_index, target_sector = image.deref(
                blob, before=index, what=f"record {index} link target", use="link target")
            del blob_index
            if any(target_sector[value:]) or not valid_link_target(target_sector[:value]):
                raise Damage(f"record {index}: invalid link target")
    elif tag == 3:
        # A page key is the page number of a byte offset representable in
        # the format's 64-bit byte positions.  Greater keys cannot name a
        # byte range TRFS can address.
        if (subtype != 0 or value != 0 or name_length != 0 or empty_ref(blob)
                or key > MASK64 // SECTOR):
            raise Damage(f"record {index}: malformed page mapping")
        image.deref(blob, before=index, what=f"record {index} page", use="file page")
    elif tag == 4:
        # A barrier key is one past the greatest page index whose byte offset
        # is representable in the format's 64-bit byte positions.  Beyond
        # that the key cannot mean a page boundary TRFS can address.
        if (value != 0 or subtype != 0 or name_length != 0 or not empty_ref(blob)
                or key > MASK64 // SECTOR + 1):
            raise Damage(f"record {index}: malformed truncate barrier")
    else:
        if subtype != 0 or name_length != 0 or not empty_ref(blob):
            raise Damage(f"record {index}: malformed reserved extent")
        if key < 2 or value == 0 or key + value - 1 > MASK64 or key + value - 1 >= index:
            raise Damage(f"record {index}: extent does not lie wholly before its record")

    return {
        "index": index, "object": obj, "key": key, "value": value,
        "previous": previous, "blob": blob, "tag": tag, "subtype": subtype,
        "name": name, "index_ref": index_ref,
    }


def chain(image, head, tail):
    result = []
    ref = head
    before = tail
    while not empty_ref(ref):
        index, sector = image.deref(ref, before=before, what="metadata chain", use="metadata record")
        record = parse_record(image, index, sector, before)
        result.append(record)
        ref = record["previous"]
        before = index
    return result


def dirent_find(state, name):
    key = int.from_bytes(hashlib.sha256(name).digest()[:8], "little")
    first_free = None
    for _ in range(len(state) + 1):
        entry = state.get(key)
        if entry is None:
            return ("absent", first_free if first_free is not None else key, None)
        if entry["child"] == 0:
            if first_free is None:
                first_free = key
        elif entry["name"] == name:
            return ("found", key, entry)
        key = (key + 1) & MASK64
    raise Damage("directory hash-collision chain wraps the key space")


def dirent_remove(state, key):
    if ((key + 1) & MASK64) in state:
        state[key] = {"name": None, "child": 0}
    else:
        del state[key]
        previous = (key - 1) & MASK64
        steps = 0
        while previous in state and state[previous]["child"] == 0:
            del state[previous]
            previous = (previous - 1) & MASK64
            steps += 1
            if steps > len(state) + 1:
                raise Damage("gap-marker chain wraps the key space")


def replay(image, records):
    """Replay oldest-first and return (live index state, reserved extents)."""
    inodes = {}
    pages = {}
    extents = {}
    dirents = {}
    # File object -> sorted live page keys.  Besides making a barrier's
    # suffix removal proportional to what it removes, the highest remaining
    # key is the exact evidence for whether a shrink leaves backing that a
    # later sparse growth would revive.
    page_keys = {}
    # File object -> sorted live page keys whose sector contains any nonzero
    # byte.  Zero backing may validly be preallocated beyond EOF; nonzero
    # backing may not, because later sparse growth would expose it.
    nonzero_keys = {}

    def insert_page(obj, key, blob):
        if (obj, key) not in pages:
            keys = page_keys.setdefault(obj, [])
            keys.insert(bisect_left(keys, key), key)
        sector = image.sector(blob[0])
        nonzero = any(sector)
        nonzero_for_file = nonzero_keys.setdefault(obj, [])
        at = bisect_left(nonzero_for_file, key)
        present = at < len(nonzero_for_file) and nonzero_for_file[at] == key
        if nonzero and not present:
            nonzero_for_file.insert(at, key)
        elif not nonzero and present:
            del nonzero_for_file[at]
        pages[(obj, key)] = blob

    def cut_pages(obj, first):
        keys = page_keys.get(obj)
        if keys is None:
            return
        cut = bisect_left(keys, first)
        for key in keys[cut:]:
            del pages[(obj, key)]
        del keys[cut:]
        nonzero_for_file = nonzero_keys.get(obj)
        if nonzero_for_file is not None:
            del nonzero_for_file[bisect_left(nonzero_for_file, first):]

    def check_nonzero_beyond_eof(obj, length, where):
        first = length // SECTOR
        tail = length % SECTOR
        keys = nonzero_keys.get(obj, [])
        at = bisect_left(keys, first)
        if at == len(keys):
            return
        key = keys[at]
        bad = key > first or tail == 0
        if not bad:
            blob = pages[(obj, key)]
            bad = any(image.sector(blob[0])[tail:]) or at + 1 < len(keys)
        if bad:
            raise Damage(f"{where}: nonzero bytes beyond file end")

    for record in reversed(records):
        obj = record["object"]
        tag = record["tag"]
        if obj != 1 and obj not in inodes and not (tag == 2 and record["index"] == obj):
            raise Damage(f"record {record['index']}: object {obj} is used before its creation inode")

        if tag == 2:
            if obj == 1:
                raise Damage(f"record {record['index']}: directory 1 has an inode record")
            if obj not in inodes and record["index"] != obj:
                raise Damage(f"record {record['index']}: creation inode is not at its allocation index")
            old = inodes.get(obj)
            if old is not None and old["subtype"] != record["subtype"]:
                raise Damage(f"record {record['index']}: inode subtype changed")
            if old is not None and record["subtype"] == 1 and record["value"] < old["value"]:
                first_removed = (record["value"] + SECTOR - 1) // SECTOR
                keys = page_keys.get(obj, [])
                if keys and keys[-1] >= first_removed:
                    raise Damage(
                        f"record {record['index']}: file shrink leaves backing beyond its end")
            inodes[obj] = {
                "subtype": record["subtype"], "value": record["value"], "blob": record["blob"],
            }
            if record["subtype"] == 1:
                check_nonzero_beyond_eof(obj, record["value"], f"record {record['index']}")
        elif tag == 1:
            parent_kind = 2 if obj == 1 else inodes.get(obj, {}).get("subtype")
            if parent_kind != 2:
                raise Damage(f"record {record['index']}: entry in a non-directory")
            state = dirents.setdefault(obj, {})
            if record["value"] != 0 and record["value"] not in inodes:
                raise Damage(f"record {record['index']}: entry points at an object before its inode")
            if record["value"] == 0:
                outcome, key, _ = dirent_find(state, record["name"])
                if outcome != "found":
                    raise Damage(f"record {record['index']}: whiteout of an absent name")
                dirent_remove(state, key)
            else:
                outcome, key, _ = dirent_find(state, record["name"])
                state[key] = {"name": record["name"], "child": record["value"]}
        elif tag == 3:
            if inodes.get(obj, {}).get("subtype") != 1:
                raise Damage(f"record {record['index']}: page of a non-file")
            insert_page(obj, record["key"], record["blob"])
        elif tag == 4:
            if inodes.get(obj, {}).get("subtype") != 1:
                raise Damage(f"record {record['index']}: truncate barrier of a non-file")
            cut_pages(obj, record["key"])
        else:
            if inodes.get(obj, {}).get("subtype") != 1:
                raise Damage(f"record {record['index']}: extent of a non-file")
            if obj in extents:
                raise Damage(f"record {record['index']}: second reserved extent")
            first, count = record["key"], record["value"]
            end = first + count
            for other, (other_first, other_count) in extents.items():
                if first < other_first + other_count and other_first < end:
                    raise Damage(
                        f"record {record['index']}: reserved extent overlaps object {other}'s extent")
            extents[obj] = (first, count)

    # A retained or corrupted head can name any immutable record, including
    # one a well-formed writer uses only inside a larger transaction.  The
    # selected state's own EOF invariant is therefore checked after replay as
    # well as at every inode record.
    for obj, inode in inodes.items():
        if inode["subtype"] == 1:
            check_nonzero_beyond_eof(obj, inode["value"], f"object {obj}")

    expected = {}

    def put(obj, tag, key, subtype, name_length, value, payload):
        expected[(obj, tag, key)] = (subtype, name_length, value, payload)

    for parent, state in dirents.items():
        for key, entry in state.items():
            if entry["child"] == 0:
                put(parent, 1, key, 0, 0, 0, b"")
            else:
                child = entry["child"]
                inode = inodes.get(child)
                if inode is None:
                    raise Damage(f"directory {parent}: live entry has no inode")
                name = entry["name"]
                payload = name + bytes((8 - len(name) % 8) % 8)
                put(parent, 1, key, inode["subtype"], len(name), child, payload)

    directory_links = {}
    object_links = {}
    for parent, state in dirents.items():
        for key, entry in state.items():
            child = entry["child"]
            if not child:
                continue
            if child in object_links:
                raise Damage(f"object {child}: two live directory entries")
            object_links[child] = (parent, key)
            if inodes.get(child, {}).get("subtype") == 2:
                directory_links[child] = (parent, key)

    # A directory has at most one live parent entry, so the parent edges are
    # a forest in a valid chain.  Remove leaf parents once each: anything left
    # has a child in what remains and therefore lies on a cycle.  Walking every
    # parent chain separately would cost the square of a deep tree.
    child_counts = {obj: 0 for obj in directory_links}
    for parent, _ in directory_links.values():
        if parent in child_counts:
            child_counts[parent] += 1
    leaves = [obj for obj, count in child_counts.items() if count == 0]
    removed = 0
    while leaves:
        obj = leaves.pop()
        removed += 1
        parent = directory_links[obj][0]
        if parent in child_counts:
            child_counts[parent] -= 1
            if child_counts[parent] == 0:
                leaves.append(parent)
    if removed != len(directory_links):
        raise Damage("directory parent chain cycles")

    for obj, inode in inodes.items():
        subtype = inode["subtype"]
        if subtype == 1:
            payload = bytes(40)
        elif subtype == 2:
            parent, key = directory_links.get(obj, (0, 0))
            payload = parent.to_bytes(8, "little") + key.to_bytes(8, "little") + bytes(24)
        else:
            payload = ref_bytes(*inode["blob"])
        put(obj, 2, 0, subtype, 0, inode["value"], payload)

    for (obj, page), blob in pages.items():
        put(obj, 3, page, 0, 0, 0, ref_bytes(*blob))
    for obj, (first, count) in extents.items():
        put(obj, 5, 0, 0, 0, count, first.to_bytes(8, "little") + bytes(32))
    return expected, extents


def parse_index_node(image, ref, level, before):
    index, sector = image.deref(ref, what="index node", use="index node")
    if index >= before:
        raise Damage(f"index node {index}: outside the publishing record's history")
    if sector[:8] != INDEX_MAGIC or sector[9] != 0 or any(sector[14:32]):
        raise Damage(f"index node {index}: bad header")
    node_level = sector[8]
    if node_level != level or node_level > 15:
        raise Damage(f"index node {index}: bad level")
    count = u16(sector, 10)
    used = u16(sector, 12)
    return index, sector, count, used


def leaf_entries(image, index, sector, count, used, tail, before):
    # Index nodes written earlier in one unpublished transaction may be
    # revised in place as later entries arrive, so a leaf sector can predate
    # a data or link-target sector committed by the same anchor.  The
    # ordering bound is therefore the publishing head record rather than the
    # leaf sector.
    if used > 4064 or any(sector[32 + used:]):
        raise Damage(f"index leaf {index}: bad used bytes or nonzero tail")
    result = {}
    offset = 32
    previous = None
    for _ in range(count):
        if offset + 32 > 32 + used:
            raise Damage(f"index leaf {index}: truncated entry")
        obj = u64(sector, offset)
        key = u64(sector, offset + 8)
        tag = sector[offset + 16]
        subtype = sector[offset + 17]
        name_length = sector[offset + 18]
        value = u64(sector, offset + 24)
        if any(sector[offset + 19:offset + 24]) or obj == 0 or tag not in (1, 2, 3, 5):
            raise Damage(f"index leaf {index}: malformed entry header")
        ordered = (obj, tag, key)
        if previous is not None and not key_precedes(previous, ordered):
            raise Damage(f"index leaf {index}: entries out of order")
        payload_length = ((name_length + 7) & ~7) if tag == 1 else 40
        end = offset + 32 + payload_length
        if end > 32 + used:
            raise Damage(f"index leaf {index}: truncated payload")
        payload = bytes(sector[offset + 32:end])

        if tag == 1:
            if value == 0:
                if subtype != 0 or name_length != 0 or payload:
                    raise Damage(f"index leaf {index}: malformed gap marker")
            else:
                name = payload[:name_length]
                if subtype not in (1, 2, 3) or not valid_name(name):
                    raise Damage(f"index leaf {index}: malformed name")
                if any(payload[name_length:]):
                    raise Damage(f"index leaf {index}: nonzero name padding")
        elif tag == 2:
            if key != 0 or name_length != 0 or obj <= 1:
                raise Damage(f"index leaf {index}: malformed inode entry")
            if subtype == 1:
                if payload != bytes(40):
                    raise Damage(f"index leaf {index}: nonzero file payload")
            elif subtype == 2:
                if value != 0 or payload[16:] != bytes(24):
                    raise Damage(f"index leaf {index}: malformed directory payload")
            elif subtype == 3:
                if not 1 <= value <= SECTOR:
                    raise Damage(f"index leaf {index}: bad link length")
                image.deref(
                    parse_ref(payload, 0), before=before,
                    what=f"index leaf {index} link target", use="link target")
            else:
                raise Damage(f"index leaf {index}: bad inode subtype")
        elif tag == 3:
            if subtype != 0 or name_length != 0 or value != 0 or key > MASK64 // SECTOR:
                raise Damage(f"index leaf {index}: malformed page entry")
            image.deref(
                parse_ref(payload, 0), before=before,
                what=f"index leaf {index} page", use="file page")
        else:
            first = u64(payload, 0)
            if key != 0 or subtype != 0 or name_length != 0 or obj <= 1 or value == 0:
                raise Damage(f"index leaf {index}: malformed extent entry")
            if first < 2 or first + value - 1 > MASK64 or first + value > tail or payload[8:] != bytes(32):
                raise Damage(f"index leaf {index}: extent outside the volume")
        result[ordered] = (subtype, name_length, value, payload)
        previous = ordered
        offset = end
    if offset != 32 + used:
        raise Damage(f"index leaf {index}: entry bytes do not equal used bytes")
    return result


def check_bounds(entries, lower, upper, where):
    for key in entries:
        if lower is not None and key_precedes(key, lower):
            raise Damage(f"{where}: entry below its parent's bound")
        if upper is not None and not key_precedes(key, upper):
            raise Damage(f"{where}: entry above its parent's bound")


def read_index(image, root, tail, before):
    """Validate the tree and return exactly the leaf entries it holds."""
    entries = {}
    seen = set()

    def walk(ref, level, lower, upper):
        if ref in seen:
            raise Damage("index node has two parents")
        seen.add(ref)
        node_index, sector, count, used = parse_index_node(image, ref, level, before)
        if level == 0:
            leaf = leaf_entries(image, node_index, sector, count, used, tail, before)
            check_bounds(leaf, lower, upper, f"index leaf {node_index}")
            for key, value in leaf.items():
                if key in entries:
                    raise Damage("index holds one key twice")
                entries[key] = value
            return

        if not 1 <= count <= 63 or used != 0 or any(sector[32 + 64 * count:]):
            raise Damage(f"index node {node_index}: bad internal shape")
        separators = []
        children = []
        previous = (0, 0, 0)
        for slot in range(count):
            offset = 32 + 64 * slot
            separator = (u64(sector, offset), sector[offset + 16], u64(sector, offset + 8))
            if any(sector[offset + 17:offset + 24]):
                raise Damage(f"index node {node_index}: nonzero separator padding")
            child = parse_ref(sector, offset + 24)
            if empty_ref(child):
                raise Damage(f"index node {node_index}: empty child reference")
            if slot == 0:
                if separator != (0, 0, 0):
                    raise Damage(f"index node {node_index}: first separator is not zero")
            else:
                if separator[0] == 0 or separator[1] not in (1, 2, 3, 5) or not key_precedes(previous, separator):
                    raise Damage(f"index node {node_index}: bad separator order")
            separators.append(separator)
            children.append(child)
            previous = separator
        for slot, child in enumerate(children):
            child_lower = separators[slot] if slot else lower
            child_upper = separators[slot + 1] if slot + 1 < count else upper
            # The zero first separator is a sentinel, not a lower bound.
            if slot and child_lower == (0, 0, 0):
                raise Damage(f"index node {node_index}: nonzero slot has a zero separator")
            walk(child, level - 1, child_lower, child_upper)

    if empty_ref(root):
        if entries:
            raise Damage("empty index root with entries")
        return entries
    root_index, root_sector = image.deref(root, what="index root", use="index node")
    del root_sector
    if root_index >= before:
        raise Damage("index root outside the publishing record's history")
    root_level = image.sector(root_index)[8]
    if root_level > 15:
        raise Damage("index root level above 15")
    walk(root, root_level, None, None)
    return entries


def check_reserved_extents(image, extents):
    """Refuse overlapping or authenticated uses inside reserved extents.

    `extents` is a sequence of `(object, first, count)` tuples.  It may span
    several retained branches: branch rollback never lowers the volume's
    allocation high-water mark, so independently reserved extents remain
    disjoint even when two snapshots answer the same object differently.
    Reservation takes unused sectors and version 1 never recycles them, so a
    metadata, index, link or file-page reference into one is always reuse,
    however old the reference is.  File-page clones may share a reference;
    they may not share the file's rewriteable extent.
    """
    ranges = sorted((first, first + count, obj) for obj, first, count in extents)
    for earlier, later in zip(ranges, ranges[1:]):
        if later[0] < earlier[1]:
            raise Damage(
                f"reserved extents of objects {earlier[2]} and {later[2]} overlap")
    starts = [first for first, _, _ in ranges]
    for sector, use in image.uses.items():
        at = bisect_right(starts, sector) - 1
        if at >= 0 and sector < ranges[at][1]:
            raise Damage(
                f"sector {sector} used as {use} lies inside object {ranges[at][2]}'s reserved extent")


def namespace_state(records):
    """Index the newest directory-entry and inode records of a valid chain."""
    dirents = {}
    inodes = {}
    for record in records:
        if record["tag"] == 1:
            key = (record["object"], record["name"])
            if key not in dirents:
                dirents[key] = record
        elif record["tag"] == 2 and record["object"] not in inodes:
            inodes[record["object"]] = record
    return (dirents, inodes)


def namespace_entry(records, image, parent, name, state=None):
    """Answer one exact name lookup from a validated newest-first chain.

    The result is `(kind, object, target)`, where kind is `missing`, `file`,
    `directory`, `symlink` or `damaged`.  A symlink target is returned as its
    exact authenticated bytes.  Damage cannot occur in a chain that
    `validate_head` has accepted; the answer exists so this lookup has the
    same total shape as the kernel's volume callback.  `state` is the
    newest-record index made by `namespace_state` when several lookups use
    one chain.
    """
    if state is None:
        state = namespace_state(records)
    dirents, inodes = state
    dirent = dirents.get((parent, name))
    if dirent is None or dirent["value"] == 0:
        return ("missing", 0, b"")
    obj = dirent["value"]
    inode = inodes.get(obj)
    if inode is None:
        return ("damaged", 0, b"")
    if inode["subtype"] == 1:
        return ("file", obj, b"")
    if inode["subtype"] == 2:
        return ("directory", obj, b"")
    if inode["subtype"] == 3:
        _, target_sector = image.deref(
            inode["blob"], before=inode["index"], what=f"object {obj} link target",
            use="link target")
        return ("symlink", obj, bytes(target_sector[:inode["value"]]))
    return ("damaged", 0, b"")


def resolve_scoped_path(records, image, relative, follow_links=False, root=1, state=None):
    """Resolve one public relative path by TRFS's confined-walk rule.

    `records` is a validated newest-first chain and `relative` is the exact
    byte path.  The result is `(walk, object)` with walk one of `found`,
    `notFound`, `notDirectory`, `invalid`, `escape`, `loop` or `damaged`.
    The walk starts at `root`, never rises above it, expands relative symbolic
    links in the directory containing the link when `follow_links` is true,
    treats an absolute target as an escape, follows at most forty links and
    keeps every expanded path inside the format's 4096-byte bound.  This is
    an independent implementation of the same section 20.4 contract as
    `ScopedWalk`; it deliberately uses ordinary Python values rather than
    sharing that implementation's buffer state.
    `state` is the newest-record index made by `namespace_state` when several
    paths use one chain.
    """
    if state is None:
        state = namespace_state(records)
    if root == 1:
        root_kind = 2
    else:
        root_inode = state[1].get(root)
        if root_inode is None:
            return ("damaged", 0)
        root_kind = root_inode["subtype"]
    if len(relative) == 0:
        return ("found", root)
    if root_kind != 2:
        return ("notDirectory", 0)
    if len(relative) > 4096 or relative.startswith(b"/"):
        return ("invalid", 0)
    for component in relative.split(b"/"):
        if (len(component) == 0 or len(component) > 255
                or component in (b".", b"..") or any(c < 32 for c in component)):
            return ("invalid", 0)

    path = bytes(relative)
    parents = [root]
    links = 0
    at = 0
    while at < len(path):
        start = at
        while at < len(path) and path[at] != 47:
            at += 1
        last = at == len(path)
        component = path[start:at]
        at += 1
        if len(component) == 0 or len(component) > 255 or any(c < 32 for c in component):
            return ("invalid", 0)
        if component == b".":
            continue
        if component == b"..":
            if len(parents) == 1:
                return ("escape", 0)
            parents.pop()
            continue

        kind, obj, target = namespace_entry(records, image, parents[-1], component, state=state)
        if kind == "damaged":
            return ("damaged", 0)
        if kind == "missing":
            return ("notFound", 0)
        if kind == "file":
            return ("found", obj) if last else ("notDirectory", 0)
        if kind == "directory":
            if last:
                return ("found", obj)
            if len(parents) >= 2048:
                return ("invalid", 0)
            parents.append(obj)
            continue

        # A no-follow lookup names a terminal link itself; an interior link
        # still cannot be traversed without following it.
        if not follow_links:
            return ("found", obj) if last else ("notDirectory", 0)
        if links >= 40:
            return ("loop", 0)
        links += 1
        if target.startswith(b"/"):
            return ("escape", 0)
        if not valid_link_target(target):
            return ("invalid", 0)
        remainder = b"" if last else path[at:]
        expanded = len(target) if last else len(target) + 1 + len(remainder)
        if expanded > 4096:
            return ("invalid", 0)
        path = bytes(target) if last else bytes(target) + b"/" + remainder
        at = 0
    return ("found", parents[-1])


def validate_head(image, head, tail):
    """Validate one authenticated head and return its records and extents."""
    records = chain(image, head, tail)
    extents = {}
    if records:
        expected, extents = replay(image, records)
        head_index = records[0]["index_ref"]
        if empty_ref(head_index):
            if any(not empty_ref(r["index_ref"]) for r in records):
                raise Damage("a chain-volume history contains an index")
        else:
            indexed = read_index(image, head_index, tail, records[0]["index"])
            if indexed != expected:
                only_index = sorted(set(indexed) - set(expected))[:4]
                only_chain = sorted(set(expected) - set(indexed))[:4]
                different = sorted(k for k in set(indexed) & set(expected) if indexed[k] != expected[k])[:4]
                raise Damage(
                    "index and chain answers differ: "
                    f"index-only={only_index} chain-only={only_chain} different={different}"
                )
    return records, extents


def check_image(data, root_digest_hex, retained_refs=()):
    """Authenticate one plaintext image and return (generation, tail, records).

    The selected head must have the externally supplied root digest.  If its
    record carries an index, the tree is validated and must equal the chain's
    live state exactly.  A chain volume must remain a chain volume throughout.

    `retained_refs` are `(sector, digest hexadecimal)` pairs of older snapshot
    heads a client pinned before a branch.  They are validated against the
    same role-use universe: shared chain records, cloned pages and shared
    index nodes are legal, while a sector changing roles in any retained
    branch is reuse.  Reserved extents from every validated head are then
    checked together, because a reservation is proof that its sectors were
    unused wherever the reserving transaction was committed.
    """
    image = Image(data)
    generation, tail, head = anchors(image)
    if head[1].hex() != root_digest_hex:
        raise Damage("head digest differs from the writer's root")

    primary_records, extents = validate_head(image, head, tail)
    all_extents = set((obj, first, count) for obj, (first, count) in extents.items())
    seen = {head}
    for sector, digest_hex in retained_refs:
        try:
            digest = bytes.fromhex(digest_hex)
        except ValueError:
            raise Damage("retained root is not hexadecimal") from None
        if len(digest) != 32:
            raise Damage("retained root digest is not 32 bytes")
        ref = (sector, digest)
        if ref in seen:
            continue
        seen.add(ref)
        if sector < 2 or sector >= tail:
            raise Damage(f"retained root sector {sector} is outside the committed chain")
        _, extents = validate_head(image, ref, tail)
        all_extents.update((obj, first, count) for obj, (first, count) in extents.items())
    check_reserved_extents(image, sorted(all_extents))
    return generation, tail, primary_records, image
