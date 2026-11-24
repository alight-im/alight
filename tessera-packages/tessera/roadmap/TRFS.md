# TRFS 1 — Tarwin snapshot volume

This is a new native format, not an interpretation of btrfs, FAT or an earlier
TRFS format. It fixes the storage contract for Tarwin §§6.4–6.5, 13.3, 20.3–5,
24.3, 25.7 and 29. Recovery stays a small, auditable algorithm: the record
chain is the history, and an index beside it answers lookups without walking
that history. Numeric fields are unsigned little-endian;
unassigned fields are zero. No native structs are serialized.

## Storage, keys and trust

The kernel addresses 4096-byte logical sectors in one partition. All offsets
below are bytes within a sector. Hash means SHA-256 of the exact plaintext
bytes; byte strings, including hashes, retain byte order. A reference is an
8-byte partition-relative sector index followed by the 32-byte hash. The empty
reference is forty zeros. Every nonempty record or data reference points strictly
backward (sector ≥2); no circular chains. A reference between index nodes is
bounded by the node levels instead (see Index). Reject unexpected versions, out of
bounds or forward references and malformed records. A failed authenticated
read cannot supply even a prefix of a user page.

The volume is above the **trusted** storage transform. For encrypted volumes
the security service derives a distinct, nonexportable AES-256-XTS key pair per
volume and key epoch; the XTS data unit is one 4096-byte sector and its tweak
input is the 128-bit little-endian partition-relative sector index. Encrypt
anchors, metadata and file data. Bind geometry, key epoch and partition to the
mount from trusted configuration. Use the existing kernel ciphertext staging
path or controller inline encryption with hardware-wrapped keys. Never stage
plaintext in driver-owned DMA, disclose raw keys, or fall back to unencrypted I/O.
Read, write and flush completion must include terminal DMA retirement. XTS and
an unkeyed anchor hash do not authenticate a writable disk against an attacker.

For a system image, authenticate the nonempty selected root digest against the
signed boot set, measure it into PCR 11 before mount and expose a read-only
snapshot. Verify each traversed child before using it. Do not accept a different
root to recover from verification failure. Boot policy (including switching
A/B slots, rollback counters and measurement) belongs to tarboot. The root is
the hash of a complete metadata record, including its predecessor and data
references, not the hash of an anchor. An untrusted generation number cannot
authorize an image.

The kernel's system mount supplies the digest from that verified boot set and
a measurement provider. It authenticates the selected head before calling
the provider; it exposes no snapshot until both the PCR extension and log
record succeed. An uncertain extension consumes that mount attempt: do not
retry it or fall back to an ordinary mount on the same volume instance.

The opt-in system-root boot profile passes exactly 32 raw bytes from the
verified immutable boot-set object to `mountSystem(bootSetRoot:measure:)`.
There is no sector number, hex encoding, terminator or second hash. Wrong
length, zero, stale and mismatching roots cannot authorize measurement or
mount. Never reopen a root file by name at kernel mount; the independently
generated test fixture is not a source of boot authority.

## Publication

Sectors 0 and 1 alternate by generation parity. In an anchor the magic at 0
is bytes `54 52 46 53 00 00 01 00`; u64 generation at 8, first unused sector
at 16, volume size in sectors at 24, head reference at 32, zeros at 72…4063,
hash of bytes 0…4063 at 4064. A formatter accepts only two readable all-zero
anchors. Generation 1 (slot 1) starts with empty head, tail 2; directory 1 is
implicit. Never wrap generation or allocate past the partition.

1. Append data and metadata, never overwriting objects in a committed snapshot.
2. Flush all appended sectors to stable storage.
3. Write the complete other anchor, flush it, then acknowledge the operation.
   A failed or uncertain publication fences the writer until remount.
   One forced-unit-access write of the anchor is its write and flush.

A formatter may discard every sector after the anchors before it writes the
first anchor. No sector a snapshot names is ever discarded. A failed discard
is not an error.

Mount reads **both** anchors. An I/O failure is not a zero or torn anchor.
Ignore blank anchors and checksum-invalid torn anchors; a checksum-valid
unsupported or malformed anchor fails the mount. Select the highest valid
generation, verify its head, then demand-verify older records and data. A
pre-publication crash can leak only unreachable sectors; a post-publication
crash cannot expose partial state if the device honors flush. No reliance on
4 KiB write atomicity. If neither anchor is valid do not autoformat.
The mount owner serializes reads, transactions and access to the scratch page.

## Records and namespace

A metadata record is one sector:

| Offset | Type | Meaning |
|---:|---|---|
|0|8 bytes|`54 52 46 4e 00 00 01 00`|
|8, 16, 24|u64 each|object, key, value|
|32, 72|40 bytes each|previous metadata, data blob|
|112, 113, 114|u8 each|tag, subtype, name length|
|115…127|zero|reserved|
|128…4055|bytes|name followed by zeros|
|4056|40 bytes|index reference: empty, or the root node of the index of this record's state|

The newest matching record in the selected head chain wins. Walking the chain
uses a fixed scratch page and no recursion. Object 0 is invalid. File and
directory IDs are the allocation index of their creation inode and not
capabilities. Directory 1 is the root; clients cannot supply arbitrary IDs.

| Tag | Record |
|---:|---|
|1|Directory entry keyed by (parent object, name); value = child inode ID or 0 (unlink); key, subtype and blob zero. Names are 1…255 bytes; disallow slash, bytes <32, `.` and `..`. Compare exact bytes.|
|2|Inode keyed by object; subtype 1 = regular file, 2 = directory, 3 = symbolic link. Value = byte length (0 for directories); key and name zero. Only links have a required blob reference: one authenticated target sector.|
|3|File page keyed by (file object, logical page index); required blob reference to exactly 4096 bytes; subtype, value and name zero.|
|4|Truncate barrier: object = file, key = first removed whole page (ceiling of new length / 4096); value, blob, subtype and name zero. While walking backwards for this file, an older mapping at or above this key is a hole, not data.|
|5|Reserved extent: object = regular file, key = first sector, value = sector count (at least 1); the extent lies at sector 2 or above and wholly before this record; blob, subtype and name zero. A file has at most one.|

Growing publishes only the new length. Shrinking needs Write authority and
excludes VM mappings of the removed byte range until commit. If the last
surviving page is partial and allocated, authenticate it, zero its suffix,
and store a new copy. Publish that mapping, the barrier and the new length in
one transaction. This does not scan sparse address space or change old roots.
Readers that do not understand tag 4 must reject it rather than skip it.

Unwritten file pages read as zeros. Bytes beyond EOF in the last page are
zero and never disclosed. No unwritten inline tails. Whole-page writes or an
EOF fragment atomically publish blob, mapping and length. Creation publishes
inode and directory entry together. Moving a file or link publishes source
whiteout and destination entry together: no-replace requires an absent
destination, replace accepts an absent destination or another file/link.
Exchange requires two existing file/link names and swaps their inode IDs
under one anchor. Neither operation moves or truncates the underlying data.
The namespace layer enforces source Delete and destination Create, plus
Delete on displaced entries. Unlink removes a name, not an already-open inode.
Namespace service resolution starts at an authorized
Node, never at a process-global root. The caller checks rights, mount identity
and object generation before lookup, write or enumeration. Never treat an I/O
or integrity failure as absence to authorize a create.

A symbolic link holds 1…4096 bytes of relative path followed by zero padding
in its target sector. Components have 1…255 bytes, no control bytes below 32,
and may be `.` or `..`. Reject absolute paths, empty components and invalid
padding. Publish target, inode and name in one anchor transaction. Renaming
and unlinking act on the link, never its target. Read links from the same
immutable snapshot throughout lookup; start each expansion in the containing
directory, never walk above the original Node, bound the expanded path to
4096 bytes and follow at most 40 links. Corruption is not a missing target.

## Index

Walking the chain costs the whole history, so a writer keeps an index: a
search tree of the live state at one record. The index reference of a record
names the root node of the tree that describes the chain ending at that
record, and it points strictly backward. A head whose record carries an index
is answered from the index; a head whose record carries none is answered by
walking its chain, and a writer continuing such a head writes records without
an index, so a chain volume stays one. An empty head has an empty index: the
first transaction on a blank volume starts one. A transaction's last record
carries the index; its earlier records carry the empty reference. The root
digest covers the record and therefore its index.

The index holds exactly what the chain answers, and a writer MUST keep the
two equal: for every key, the entry is the newest matching record that no
whiteout or truncate barrier suppresses. A checker verifies an index by
replaying the chain.

An index node is one sector:

| Offset | Type | Meaning |
|---:|---|---|
|0|8 bytes|`54 52 46 58 00 00 01 00`|
|8|u8|level: 0 = leaf, at most 15|
|9|zero|reserved|
|10|u16|entry count|
|12|u16|leaf: bytes of entries; internal node: zero|
|14…31|zero|reserved|
|32…|entries|in strictly increasing order, followed by zeros|

Entries order by object, then tag, then key, each unsigned. An internal node
has 1…63 entries of 64 bytes: object (u64 at 0), key (u64 at 8), tag (u8 at
16), zeros at 17…23 and a child reference at 24. A child is exactly one level
lower. The first entry's object, key and tag are zero; every other entry's
are the smallest that its child may hold, and each child holds only entries
from its own up to the next entry's. A node that breaks its parents' bounds
is malformed.

A leaf entry is object (u64 at 0), key (u64 at 8), tag (u8 at 16), subtype
(u8 at 17), name length (u8 at 18), zeros at 19…23, value (u64 at 24) and a
payload at 32. A leaf holds at most 4064 bytes of entries.

| Tag | Leaf entry |
|---:|---|
|1|Name in directory `object`. Value = child inode ID, subtype = the child's inode subtype, payload = the name padded with zeros to a multiple of 8 bytes. The key is the first 8 bytes of the name's SHA-256 as a little-endian u64; when another name of the directory holds that key, the name takes the next key (wrapping) that is free. A removed name leaves no entry, except that it stays as a gap marker (value, subtype and name length zero, no payload) while the following key is in use; a new name may take a marker's key. Lookup walks from the name's key until it finds the name or a missing key.|
|2|Inode of `object`; key zero; subtype as in the record. File: value = byte length, 40 zero payload bytes. Link: value = target length, payload = the target reference. Directory: value zero, payload = parent directory ID (u64), key of its name there (u64) and 24 zeros; both are zero once the directory has no name. Directory 1 has no entry.|
|3|Page `key` of file `object`; subtype, name length and value zero; payload = the data reference.|
|5|Reserved extent of file `object`; key, subtype and name length zero; value = sector count; payload = first sector (u64) and 32 zeros.|

Removing a name removes its entry; a truncate barrier removes the file's page
entries at or above its key; a clone removes the destination's page entries
and adds one per live source page. Inode and page entries of an object stay
after its last name is removed, as its records do. Enumeration reads a
directory's tag 1 entries, which are adjacent and carry the child's kind; its
order is the key order and carries no meaning. A directory's parent comes
from its inode entry, so the cycle check of a directory move and a recursive
removal walk the tree and not the chain.

Nodes are copy-on-write. A node that a committed anchor can reach is never
written again. A node written by the transaction in progress is in no
snapshot, and the transaction may rewrite it in place before its flush;
sectors a failed transaction wrote stay unreachable and the next transaction
writes over them. Because a rewritten node keeps its sector, a reference
between index nodes may point forward; the levels bound every descent, and a
hash-checked tree cannot form a cycle. Readers verify each node's hash,
shape, order and bounds before using it, and treat a failure as damage,
never as absence. Readers that do not understand the index reference must
reject a record that carries one.

## Reserved extents

Swap (Tarwin section 13.7) rewrites the same sectors for as long as the
system runs, and its contents mean nothing after the boot that wrote them. A
transaction per frame would spend the volume, and a snapshot must not
describe bytes that change under it. A regular file may therefore reserve
one extent: a run of sectors that belongs to the file and is in no snapshot's
contents.

Reserving takes the sectors from the unused end of the volume in the
transaction that publishes the tag 5 record, and writes none of them, so its
cost does not follow the extent's length. A snapshot holds the extent's place
and length and nothing about its bytes: they are not hashed, not flushed, and
unspecified after a crash or a remount. They are read and written in place,
outside transactions. Reading the file, its length, a clone and the pager do
not see the extent; a clone does not copy the reservation.

Only the writable mount that looked an extent up may read or write it, and
only inside its bounds; the binding ends with the mount incarnation. A
read-only or measured mount describes the extent and refuses access to it. A
writer fenced by a failed publication keeps access, because no anchor it left
behind lets anything allocate those sectors. Later transactions allocate
after the extent, also after a fork from a snapshot older than the
reservation, since a fork keeps the high-water mark. Version 1 does not
recycle an extent whose file is gone.

Whoever writes an extent MUST encrypt and authenticate what it stores under a
key that does not outlive the boot: the extent has no integrity of its own
and, on an unencrypted volume, no confidentiality either. On an encrypted
volume extent sectors pass through the volume's media like any other sector.
The swap file is one such file: fixed-length slots in sector order, a slot's
position computed from its number. A boot opens the extent the last boot
reserved when it is long enough, so swap does not spend sectors per boot.
Nothing in it outlives a boot, so a writable mount may discard the whole
extent before the boot's first write to it.
Readers that do not understand tag 5 must reject it rather than skip it.

## Snapshots, clone and pager

A snapshot is an immutable head reference scoped to the volume. Holding it
pins every referenced older block. Forking the writable head from a retained
snapshot publishes its head in a **new** anchor, keeping the current high-water
mark. Old readers continue to see their original contents. Slot-specific boot
sets retain their root digests; disk images and updates can branch by reference.
V1 does not recycle committed sectors; at capacity return an error, not a
destructive overwrite. Reclamation and compaction are future compatible
optimizations only if all retained roots remain readable. Every retained
root keeps its own index: index nodes are shared between roots and never
changed.

VM mapping uses the kernel's existing shared file pager, keyed by snapshot
file object and byte offset. A 4 or 16 KiB mapping is filled from one or four
authenticated sectors before publish; a partially read frame is scrubbed, never
installed. A measured snapshot refuses writes. Writeback on a mutable object
must commit before clearing dirty state. Mutable mappings bind to a mount
incarnation and anchor generation, not merely a digest: republishing an old
snapshot or reopening after a failed flush does not revive an old writer.
Other filesystems use the A.5 server ring, not this disk format.

## Acceptance boundary

Tests must include malformed geometry and refs, a pinned system hash, page
corruption, sparse EOF, isolation of old roots after a branch and power loss
on either side of both flushes. For the index they must include equality of
index and chain answers under random operations, colliding name keys, splits
and range removals across levels, a damaged node, power loss during a
transaction that rewrites its own nodes, chain volumes without an index, and
a benchmark showing that reads do not grow with history. For reserved extents
they must include equality of index and chain answers, an extent that reaches
its own record, allocation after an extent across a fork, refusal on a
read-only mount and after a remount, power loss while reserving, swap frames
that round-trip with no plaintext on the media, and a benchmark showing that
reserving and slot I/O do not grow with the extent or with history. Recovery is a storage-protocol result, not a
claim about real media, a booted kernel, controller keyslots,
concurrent multiwriter operation or §34 performance. The q35 storage test
extends the verified head into a software TPM's SHA-256 PCR 11, checks the
event and independently replays its digest. Its two modes take either a raw
fixture pin or the verified head of a signed host-test boot set. Neither
executes the signed kernel or establishes production key provisioning.
