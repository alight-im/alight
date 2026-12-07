import DocKit

/// User-space filesystem servers, removable media and host-folder volumes.
@DocPage(title: "TRFS server volumes and removable media", path: "tarwin/trfs/server-volumes")
enum TrfsServerVolumesGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin puts non-native filesystems in user space behind the Appendix A.5 ring protocol. The kernel still presents their contents as Node, File and Watch objects with the same capability semantics as TRFS. The server owns a backing format; it never receives a process capability, a path namespace or authority outside the granted volume.
        """#)

        DocText("A.5 ring protocol").docHeading(1).tocID("a5-ring-protocol")

        DocText(#"""
        Every mounted server volume owns a fresh ring pair and nonzero epoch. Requests carry an operation, monotonically assigned ID, volume-local primary and optional secondary node, offset and exact input/output share IDs. Shares are request-exclusive memory intervals vouched for by the kernel. Peers exchange little-endian words and no raw process authority.
        """#)

        DocText(#"""
        A successful completion's count is produced output bytes for output-producing operations and consumed input bytes for write. Error completions carry zero. A malformed reply stops issuance and requires disconnect. Ring-full commits nothing and takes no ownership. Revocation is terminal: output is not delivered to the client and input staging is not dropped until the server's access is withdrawn.
        """#)

        DocText(#"""
        Rename carries its mode in the offset field: no-replace, replace or exchange. Allocate carries exact length and options in a twelve-byte input payload. Clone names destination and source files directly. These are server operations, not kernel emulations, because only the server can make the backing namespace change atomically. A backing filesystem that cannot truthfully perform one answers unsupported.
        """#)

        DocText("Kernel-mediated lookup").docHeading(1).tocID("kernel-mediated-lookup")

        DocText(#"""
        The server never receives a path. The kernel resolves one component at a time with `lookup`, validates the answer with `getAttributes` and reads a link target only when the walk chooses to follow it. This keeps confinement in the kernel: dot-dot cannot escape the starting Node, absolute links are escapes and rights are checked before each descent.
        """#)

        DocText(#"""
        `ServerNamespace` applies the same capability rules as `TrfsNamespace` before issuing requests. Rights therefore mean the same thing on a server volume even though backing formats differ. Truthful unsupported answers are part of the contract; silently emulating exchange, holes, clone or links would make the same capability mean different things on different mounts.
        """#)

        DocText(#"""
        Symlink creation and target reading are wire operations of their own rather than path resolution delegated to the server. Creation sends one exact `name 0 target` input after the namespace admits a relative target and Create right; reading requires Read on the link node and copies exact target bytes without following them. The link target never grants authority over the object it names.
        """#)

        DocText("Atomic append and data movement").docHeading(1).tocID("atomic-append-data")

        DocText(#"""
        Offset `UInt64.max` is the server-atomic append position. Scatter buffers and memory-object input are first gathered into the mount's contiguous bounce storage and then sent as one write whose offset remains the sentinel. An append too large for that single atomic request fails before the server is asked, so no prefix publishes and no other append can interleave.
        """#)

        DocText(#"""
        Server file data is cached in memory objects. Because A.5 has no snapshot operation, an uncached fault shows the file as the server has it then. Writeback never extends the file beyond its current server-reported end, while File calls flush written mappings before mutation. Exact server-originated modified or attribute events end that object's current memory version, and overflow crosses the mount's constant-time coherence generation: mappings already made keep their versions, but no new mapping shares a pre-overflow cached version whose object may have changed. This is the strongest truthful behaviour the wire supports and is documented rather than hidden as TRFS snapshot semantics.
        """#)

        DocText("Server-originated watches").docHeading(1).tocID("server-watches")

        DocText(#"""
        A server with outside knowledge of changes may offer one volume-wide long-poll `watch` request over a dedicated stage. Minting the first kernel Watch arms it lazily. Event records are validated before delivery; malformed bytes end the volume, an overflow record asks watches to rescan, and unsupported or empty completion merely ends the optional service.
        """#)

        DocText(#"""
        Because the wire does not provide a parent chain for arbitrary outside events, recursive watches rescan unless the implementation can prove exact ancestry. Correctness prefers rescan over invented precision. A server with nothing outside kernel mediation to report answers unsupported once, as FAT and exFAT normally do when they own the medium exclusively.
        """#)

        DocText(#"""
        `FsWatchableRequestServer` is the shared writable-server implementation of that long poll. It keeps ordinary requests flowing while one watch is parked, validates the watch's exact shape, answers unsupported when the backing volume has no outside-change signal or the output cannot hold even one overflow record, and completes the parked request only when an `FsWatchOverflowSource` takes a batch. The answer is the overflow record rather than invented exact events unless a server has stronger evidence. Host-folder volumes use this same implementation instead of a parallel ring loop, and `FuseFileServer` is the virtio-fs composition of a `WritableRequestHandler<FuseVolume>` with the volume's notification-derived overflow source.
        """#)

        DocText("9P network volumes").docHeading(1).tocID("ninep-network-volumes")

        DocText(#"""
        Network filesystems are user-space filesystem servers too, not kernel exceptions. The 9P volume implementation in `TarwinNetFS` attaches one authenticated byte stream chosen by its host process, offers 9P2000.L and accepts the server's selected 9P2000.L or base-9P2000 dialect before exposing the remote tree as volume-local A.5 nodes. The kernel still performs one-component lookup and capability checks; the network peer never sees a Tarwin path, process capability or namespace authority.
        """#)

        DocText(#"""
        9P fids are protocol capabilities with strict state rules. Attached and walked fids are kept unopened so they can be walked again; data operations clone one with a zero-component walk, open the clone and clunk it after the operation. Create consumes a cloned directory fid because base 9P creates in place, after which the volume reacquires the normal unopened representation. Base `Tremove` likewise consumes its fid even when removal fails, so the implementation never sends a second clunk for it. Enumeration acquires an unopened child fid before publishing the child as an A.5 node, so a directory answer never contains a dangling qid number. Canonical retained fids live in an indexed set beside temporary operation fids, so choosing a fresh fid does not scan every published object as directory history grows. This prevents a local optimization from turning one A.5 node operation into corrupted state for another.
        """#)

        DocText(#"""
        Qid paths are server object-identity keys, not safe local node numbers. Zero is a valid qid path and a server may use values that collide with any synthetic local scheme, so the volume allocates A.5 ids independently and deduplicates objects through a qid-keyed map. Hard links then share file contents and node identity without confusing distinct directory entries. Mutations that act on one link name that exact entry: 9P2000.L removal is `Tunlinkat` and rename is `Trenameat` even within one directory, never `Tremove`/`Trename` through whichever alias first established the object fid. Removing a name does not invalidate a node the volume already published; the surviving fid keeps the open object usable after unlink, matching the A.5 inode rule.
        """#)

        DocText(#"""
        The implementation distinguishes what the negotiated dialect can express from what it cannot. Under 9P2000.L, attributes use `Tgetattr`, enumeration uses `Treaddir`, resize uses `Tsetattr`, directories use `Tmkdir`, files use `Tlcreate`, exact-entry rename uses `Trenameat`, capacity uses `Tstatfs`, sync uses `Tfsync`, hard links use `Tlink`, symbolic links use `Tsymlink`/`Treadlink` and extended attributes use `Txattrwalk` reads and staged `Txattrcreate` write streams; Linux errno replies map to exact A.5 statuses. Atomic append is real only in this dialect: the operation fid is opened with Linux `O_APPEND` and the request is issued as one write, so the server chooses the live end rather than trusting a length the client read first. A short answer to that write is already-mutating damage and closes the mount rather than being completed by a second racing transaction. A hard-linked name resolves to the same A.5 node identity because qid paths are stable object identities, symbolic-link targets stay opaque bytes the volume never resolves or opens (positional I/O and resize reject the link object rather than following those bytes), and an attribute is published only when exactly its declared byte count arrived before the clunk, so a partial value can never become visible. Because 9P2000.L has no remove-xattr transaction, attribute removal stays unsupported rather than being emulated by rewriting sibling attributes. Under base 9P2000 the volume keeps the honest smaller surface: reads, positional writes, create, remove, stat-record enumeration and same-directory no-replace metadata rename are real protocol operations, while atomic append, statfs, fsync, cross-directory rename, replacing rename, links, symlink creation and xattrs stay unsupported rather than emulated with a race-prone positioned write, a copy/delete window, invented capacity or a false durability claim.
        """#)

        DocText(#"""
        Transport security is composition policy. `NinePVolume` depends only on an ordered exact-byte transport interface, so a host may place it behind TCP, a mutually authenticated secure channel or a future Tarwin network service without changing filesystem semantics. `NinePFileDescriptorTransport` supplies the hosted POSIX endpoint primitive for one full-duplex descriptor or separate subprocess pipes: it completes short reads and writes, retries interrupted calls and treats end of stream as transport loss rather than a short frame.

        `NinePAuthenticatedTransport` is the record-protection adapter a network service can put between that endpoint stream and the 9P client after it has run authenticated key establishment. Tarwin's architecture deliberately keeps TLS, QUIC and VPN protocols in user space; this object does not replace their peer authentication or key schedule. It consumes fresh directional session keys plus a 32-byte channel binding, protects stream bytes as ChaCha20/Poly1305 records, authenticates sequence and length with the channel binding, hides record boundaries from the exact-byte 9P client and terminates the stream after any authentication or transport failure. Reordered, replayed, reflected, truncated or edited records produce no plaintext prefix. Endpoint identity, certificates or other peer proof, endpoint selection, reconnect policy and key erasure remain composition responsibilities; putting them inside the volume would make an unauthenticated test transport look like a security boundary.
        """#)

        DocText("9P network servers").docHeading(1).tocID("ninep-network-servers")

        DocText(#"""
        `NinePServer` is the reverse composition: it exports one `WritableVolume` over one connected ordered exact-byte transport for a client that may be Linux, QEMU, another Tarwin process or the production `NinePVolume` client. The hosting network service remains responsible for accepting endpoints, authenticating peers, establishing keys and choosing concurrency. The server therefore composes with the same authenticated record transport and has no socket, DNS, certificate or ambient-user policy of its own.
        """#)

        DocText(#"""
        The server implements strict fid state rather than translating paths: attach creates the root fid, walks keep exact parent/name lineage for entry mutation, dot and dot-dot walks use that lineage while root dot-dot remains the export root, zero-component walks clone, create consumes the parent fid into the new open object, xattr write fids apply only an exactly complete byte stream at clunk, and base removal clunks even on failure. Entry mutation first proves that the fid's remembered parent/name still names the same object, so unlinking or replacing a name cannot turn an old object fid into authority over its replacement. Directory rename rewrites the matching component throughout descendant fid lineage, preserving exact object authority across the move. Qid paths are volume-local object ids and qid versions are mutation generations under the server's exclusive ownership of the volume. Directory byte streams are cached by namespace generation and bounded across directories, so positioned reads of a large directory do not rescan every entry for every fragment while every namespace mutation invalidates stale ordering.
        """#)

        DocText(#"""
        Dialect support is truthful rather than emulated. Base 9P2000 and 9P2000.L both carry the attach authentication fid, while Linux's numeric user is the final Linux-only field. Base 9P2000 serves version, attach, walk, open/create, read/write, clunk/remove, stat, same-directory metadata rename, resize and no-touch sync; operations the dialect cannot express are unsupported. 9P2000.L serves Linux open/create/mkdir, statfs, getattr/setattr-size, readdir, fsync, replacement and cross-directory rename, unlinkat, hard links, symlinks and xattr streams. Backing volume errors map to Linux errno in that dialect and to exact string errors in base 9P. Timestamps and permission mutation are not invented because `WritableVolume` carries no such truthful metadata.

        Interoperability evidence runs in both directions. The production client mounts an independent Python server implementation, while `tools/ninep_client_ref.py` is a second implementation of the client side that drives the production `NinePServer` through real socket-pair frames in both dialects. That harness shares no Swift protocol code and exercises creation, positional I/O, resize, directory enumeration, hard-link identity, symlinks, staged xattrs, exact rename/unlink, dot-dot lineage, stale fid refusal, statfs and fsync. It is implementation diversity inside this repository, still short of executing a third-party virtio-9p server such as QEMU.
        """#)

        DocText("Virtio 9P device transport").docHeading(1).tocID("virtio-ninep-transport")

        DocText(#"""
        QEMU-compatible virtio 9P devices are another transport beneath the same volume implementation, not a separate filesystem semantic. Device ID 9 has one virtqueue and a mount tag in device configuration. `TarwinVirtioNineP` covers both modern virtio transports used by QEMU: PCI capability discovery, common-configuration negotiation, queue memory, MSI-X ordering and doorbell calculation, and MMIO negotiation and queue installation. It acknowledges only the required split-ring evidence and mount-tag feature, reads the tag byte-exactly under a generation-consistent snapshot and an explicit length bound, and refuses empty, truncated, zero-containing or unstable configuration. The tag remains evidence for export selection; it is never a credential.
        """#)

        DocText(#"""
        Although `NinePClient` uses an exact-byte transport abstraction, virtio 9P is framed. Each transaction is a descriptor chain whose device-read-only prefix is one complete request frame and whose device-writable suffix is reply capacity. The synchronous transport owns one such transaction at a time because `NinePClient` is serialized and the staging pins are exclusive. It publishes device IOVAs, never host addresses; bracketing cache-maintenance closures are part of the trusted composition boundary, as are pin construction, IOMMU translation, interrupt waiting, reset, draining and erasure.
        """#)

        DocText(#"""
        The adapter's failure rule is intentionally strict. A request whose length word does not equal its byte count is never published. After publication, timeout, removal, queue damage, cache-maintenance failure, a completion outside the writable grant, a completion shorter than the fixed 9P header or a reply whose internal length differs from the virtio used length terminates the transport. No prefix is exposed and no retry guesses the outcome. The implementation currently has host descriptor-memory evidence driving the production client and volume through real split-ring state, including damage and scale tests; it is not yet evidence from booting QEMU's virtio-9p device inside a Tarwin guest.
        """#)

        DocText("Virtio-fs host folders").docHeading(1).tocID("virtiofs-host-folders")

        DocText(#"""
        Tarwin's picker-granted host folders use virtio-fs rather than virtio-9p. `TarwinVirtioFS` implements the guest half as a strict FUSE 7.34 client and an A.5 `WritableVolume`. The wire is framed, not streamed: every request carries exact length, opcode, unique transaction id, nodeid and payload; every completion carries the same unique id and either negative Linux errno or an exactly shaped reply. INIT's max_write byte limit always bounds READ and WRITE, and when the server negotiates FUSE_MAX_PAGES its max_pages count is a second 4 KiB-page payload limit; an unnegotiated max_pages field is ignored rather than treated as either authority or damage. Tarwin uses little-endian frames because every supported processor is little-endian, while INIT remains the protocol's endian self-description point.
        """#)

        DocText(#"""
        Server nodeids are not exposed as kernel object identities. `FuseVolume` allocates volume-local nonzero A.5 nodes keyed by server nodeid and keeps exact parent/name lineage for hard-linked paths. Lookup and enumeration reacquire exact names one component at a time; READDIR inode fields are never trusted as FUSE nodeids. File handles are opened for one serialized read, write or allocation operation and released in `defer`, preserving access through an unlinked volume capability without turning a forgotten close into an ambient host resource. Directory results are invalidated by exact publication scope: a namespace mutation refreshes only its source and destination directories, while a write or resize refreshes every cached hard-link parent whose entry carries that object's size. Unrelated cached directories therefore do not make one mutation cost more, and xattrs or backing-only allocation do not invalidate listing bytes they cannot change. Lookup-like FUSE operations each consume a server reference; `FuseVolume` keeps the first reference pinning a live volume-local object and immediately sends exact FORGET traffic for duplicates, so a repeated fixed lookup remains fixed-cost in server memory rather than growing without bound. Destroying the volume issues FUSE DESTROY, which is the session edge that releases the first references retained for surviving object capabilities.
        """#)

        DocText(#"""
        Filesystem semantics remain truthful. RENAME2 carries replace, no-replace and exchange inside the server operation; hard links, symlinks, exact byte xattrs, STATFS and native FALLOCATE are exposed where the server implements them. Host-only special objects such as FIFOs, sockets and devices are never misreported as regular files: lookup refuses them, enumeration omits them and exact-entry plain rename or unlink can still move or remove such a name without publishing an A.5 capability. Remove and rename resolve unseen exact names because those requests carry parent and name rather than a previously looked-up child capability; the resolution reference is transient, so repeated mutation of unknown names cannot grow server memory. Rename applies the A.5 type rules before the wire—a directory moves only to an absent destination, directories are never displaced, and exchange names two non-directory file or link objects—even when POSIX would permit a weaker shape. Hard-link creation is likewise restricted to regular files before the wire because host POSIX can otherwise alias a symlink object itself. Xattr names and values stay exact bytes; the volume sorts list answers bytewise and treats duplicate keys from a server as damage rather than publishing impossible filesystem state. Before a rename, an unresolved destination is looked up so POSIX's successful no-op for two hard links to one object cannot be mistaken for a move in Tarwin's lineage table; that preflight lookup is transient and its reference is dropped with FORGET immediately rather than becoming a hidden pinned destination capability. Atomic append opens its short-lived file handle with Linux `O_APPEND`; the size query used for overflow preflight is not the position authority, so a concurrent host append cannot cause Tarwin's write to overwrite it. Once sized to one maximum-sized FUSE WRITE it is issued exactly once; a short server answer is an already-mutating protocol failure and fences the writable server rather than being completed by a second append. Allocation always uses KEEP_SIZE because A.5 allocation never changes logical length, and the preallocate, punch-hole and zero-range modes map to the corresponding Linux fallocate bits. Whole-volume sync uses FUSE SYNCFS. Clone is currently unsupported rather than approximated with copy-file-range, because A.5 requires the destination's contents to become the source's atomically; a server without that atomic operation must let the caller copy. The generic A.5 writable boundary forwards the requested rename mode, so a backing format—not shared wire glue—decides truthfully whether atomic exchange exists.

        `VirtioFSSynchronousTransport` puts one ordinary request queue beneath the framed client. It publishes two-descriptor chains containing only pinned device IOVAs: one complete readonly request frame followed by bounded writable reply capacity. Completion length, cookie, cache maintenance and the frame's internal length must all agree before any reply byte is exposed; timeout, reset, removal, queue damage or overrun terminates the transport rather than guessing whether a mutation happened. Queue zero is separate ownership, not an alternate lane for ordinary work: `VirtioFSHighPriorityTransport` accepts only FORGET, BATCH_FORGET and INTERRUPT traffic, publishes one readonly descriptor with no writable reply authority and waits for a zero-length used completion before the request pin may be retired. That completion is the DMA ownership edge; one-way FUSE semantics do not make the pin fire-and-forget. `VirtioFSLaneRouter` is the exact composition object that gives one serialized client both lanes without fallback or retry: its routing bit is authority, so one-way traffic reaches only queue zero and ordinary traffic reaches only the ordinary queue transport.

        Virtio 1.3 cache coherence is explicit as well. When composition negotiates `VIRTIO_FS_F_NOTIFICATION`, device configuration grows by `notify_buf_size` (and a tag filling all 36 bytes is valid without a NUL terminator), queue one is notification authority and ordinary request queues begin at two; without the feature queue one remains the first ordinary request lane. `VirtioFSNotificationQueue` continuously posts enough whole-device-writable receptacles, each at least `notify_buf_size`, as one-descriptor chains over pinned device IOVAs. Initial population is atomic at the DMA boundary: if validation or cache preparation fails partway, no earlier receptacle is left visible to the device. Address-range validation itself is hostile-geometry arithmetic, so wrapping request, reply or notification IOVA spans are rejected without trapping or aliasing. A completion first crosses the DMA ownership edge, must decode as one complete `fuse_out_header` with unique zero and a positive notification code, and is republished at an interrupt-time servicing edge separate from serialized volume consumption. Malformed ring state, overrun, cache-maintenance failure or malformed FUSE bytes close the volume instead of silently losing coherence. `FuseVolume` polls before reusing cached directory entries or mutation lineage, drops exact parent/name evidence for INVAL_ENTRY and DELETE, and drops both cached attributes and size-bearing directory listings for INVAL_INODE. Those invalidations also latch one coalesced outside-change batch for the A.5 watch overflow service, including a parent server node the client has never looked up; consuming them in an ordinary operation never loses the watch signal. STORE and POLL are not namespace evidence in a volume without a writeback page cache. RETRIEVE, RESEND, post-7.34 epoch/prune forms and unknown future forms are terminal because they are protocol obligations, outside the negotiated minor or unknowable rather than passive cache hints; interrupts and machine reset ownership remain composition responsibilities.

        DAX is also explicit ownership rather than a transparent cache. PCI discovery accepts shared-memory region zero only as a unique exact `virtio_pci_cap64`, page-aligned, contained in its BAR and ordered after the transport registers through arithmetic that rejects unrepresentable or wrapping window extents without trapping; absence is the ordinary READ/WRITE fallback while malformed capability evidence is damage. `VirtioFSSession` is the mount composition: it joins the ordinary and hiprio lanes before INIT, offers `FUSE_MAP_ALIGNMENT` only when both a validated window length and CPU map/unmap operations exist, constructs the negotiated window owner when the server accepts and otherwise leaves the truthful READ/WRITE fallback. `VirtioFSDaxWindow` allocates disjoint window ranges through a height-balanced best-fit extent tree with constant-time boundary coalescing, so setup and removal cost tree height rather than scanning accumulated fragmentation; it installs the exact CPU translation before SETUPMAPPING and revokes that translation before REMOVEMAPPING. `FuseVolume.setupDaxMapping` is the volume-mediated file boundary: the kernel's already authorized access chooses read-only or read-write, the volume opens a matching FUSE handle, preflights the aligned range inside the file's current size and transfers that authorizing handle to the mapping for exactly the mapping's server lifetime, because VM-020 forbids a pinned host extent from outliving its authorizing handle. Removal names the exact mapping capability and intentionally does not resolve a pathname, so memory may outlive unlink. A failed setup cannot expose file bytes through an unmappable range, a failed removal never restores CPU access, the server-side removal can be retried exactly, and session teardown revokes every CPU translation before DESTROY while device reset revokes them without inventing a frame on retired queues. Machine composition still owns BAR placement, CPU translation, cache attributes, memory-object truncation/writeback exclusion and the reset operation itself; QEMU boot evidence remains composition work rather than a fact claimed by this host descriptor-memory evidence.
        """#)

        DocText("Writable FAT").docHeading(1).tocID("writable-fat")

        DocText(#"""
        The removable FAT server implements FAT12, FAT16 and FAT32 with VFAT long names. Mount reads geometry and a bounded start of the allocation table; directories, chains and table blocks are read on demand through bounded caches. Names compare case-insensitively by the format's Unicode rules and both long name and short alias are accepted.
        """#)

        DocText(#"""
        FAT has no journal. Write ordering therefore reserves clusters before naming them, frees them after nothing names them, writes new entries before removing old names in a rename and leaves only checker-reclaimable clusters or duplicated rename names after a power cut. A dirty or error-marked volume mounts read-only and is never repaired in place.
        """#)

        DocText("Writable exFAT").docHeading(1).tocID("writable-exfat")

        DocText(#"""
        The exFAT server implements single-table exFAT volumes. It validates both boot regions, the allocation bitmap, up-case table, stream entry sets, name hashes and case-folded uniqueness. Files are represented as runs, so contiguous no-chain files do not cost table scans. New allocation first tries space behind the file's last cluster to preserve that layout.
        """#)

        DocText(#"""
        ValidDataLength is honored: extending a file does not zero it, bytes past the valid length read as zero, and a later write zeroes only the gap it crosses. Entry-set metadata changes are confined to one sector where the implementation writes them. TexFAT and two-table volumes are refused rather than being handled approximately.
        """#)

        DocText("Host folders and archives").docHeading(1).tocID("host-folders-archives")

        DocText(#"""
        A host-folder volume is confined to a granted directory descriptor. Every lookup opens one component at a time with no-follow semantics; symbolic links are metadata-only objects and never a path escape. The server implements real host atomic rename modes, xattrs where the host supports them, hard links inside the grant where permitted, writes, allocation and clone or truthful unsupported answers.
        """#)

        DocText(#"""
        Archive views serve immutable ustar images. They validate checksums, extents, PAX and GNU long-string records, duplicate or colliding paths, hard-link targets and the archive trailer. Symlink bytes are exposed exactly but never followed or extracted by the server. Unsupported sparse or special-file semantics reject the mount rather than being flattened into ordinary files.

        `ZipVolume` serves immutable single-disk ZIP and ZIP64 archives. Mount validation authenticates the end records, central directory, local-header commitments, ZIP64 replacement fields, entry paths and non-overlapping structural extents before any name is published. Stored and raw-DEFLATE members are supported; encryption, data descriptors, multi-disk archives, patched or strengthened compression, reserved flags and unknown methods reject the view rather than producing approximate files. UTF-8 names are validated and unmarked names are decoded as CP437, while Unix mode bits are interpreted only for creator systems that define them. File bytes and symlink targets are served only after the whole-member CRC agrees, lookups and enumeration use the mount-time index, and repeated deflate reads use a bounded authenticated cache. The same canonical stored ZIP64 spelling written for macOS release transport mounts through this path, though installation trust remains the release layout's signatures rather than ZIP CRCs.
        """#)
    }
}
