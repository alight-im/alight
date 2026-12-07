import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/trfs/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "trfs", path: "tarwin/trfs/operator-contract")
enum TarwinTrfsOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The [TRFS v1 format](TRFS.md) defines native snapshot volumes. `TrfsVolume` uses immutable backward-linked records, authenticated file pages and alternating flush-ordered anchors. Anchor recovery rejects a newer generation whose append-only high-water mark moves backward. Every record is also ordered after the objects it uses: only an object's creation inode may sit at its allocation index. The volume supports regular files, directories with snapshot-scoped enumeration and atomic recursive removal, relative symbolic links, atomic file/link rename and unlink, sparse pages, block-sharing file clone, read-only measured-root mounts and copy-on-write snapshot branches. Resolve links inside the starting Node and the same snapshot. Lookups, enumeration, inode and page reads are answered from the volume's index, a copy-on-write search tree whose root each transaction's last record names (`SnapshotIndex.swift`), so they read a path of the tree and not the history; the record chain is still written and remains the history. A volume written before the index has none: it is answered by walking its chain and stays a chain volume. `IndexScaleBenchmarkTests` counts the sector reads of each operation as history and directories grow. There is no space reclamation yet.

        Authentication is inside TRFS: `TrfsSHA256` is a fixed-storage, non-allocating FIPS 180-4 implementation used for every anchor and reference. `TrfsMedia` only reads, writes and flushes sectors, writes an anchor durably and passes on an advisory discard; encrypted-media transports additionally erase their private staging pins. Neither block media nor a driver chooses or supplies the digest primitive.

        `external-reference/tools/trfs_ref.py` is a dependency-free second implementation of the format's read side. It authenticates anchors, records and data references, validates the index tree, replays the chain (including directory hash-key gap markers, truncate barriers and reserved extents), refuses cross-role reuse of a committed sector, authenticated reuse inside a reserved extent and directory parent cycles, and requires index and chain answers to be equal. `ReferenceLayoutTests` writes a volume through `TrfsVolume` with clones, truncation, rename, unlink, a sparse EOF, a reservation and enough long names to split leaves into an internal index node, then requires that checker to accept the exact pinned root, reject another root, reject a corrupted chain sector and reject a metadata sector reused as file data while accepting the corresponding well-formed chains. `external-reference/tools/trfs_write.py` is a dependency-free second writer. It emits deterministic images covering clone-shared pages, holes, truncation, replacing and exchanging renames, a moved directory, a symlink and a reserved extent; the reader validates them and `IndependentWriterTests` mounts them in Swift. This is implementation diversity inside the repository, not a third-party format authority.

        Run only filtered package tests on the host. For Embedded Swift object-only checks, run `sh tests/XtsProfile/check.sh` and `sh tests/EarlyRootProfile/check.sh` (with `SWIFTC` set when the desired compiler is not first on `PATH`). Host tests and cross-compiled objects do not demonstrate a booted Tarwin kernel.

        Build the virtio driver's BlockQTest in release mode. From its package directory,
        run `sh test-measured-volume.sh /path/to/BlockQTest /path/to/qemu-system-x86_64`
        with `swtpm` on PATH. This verifies the encrypted snapshot after an NVMe cold
        restart, checks the exact TPM event, and compares PCR 11 against independent
        SHA-256 replay. The wrapper generates a reference image and 32-byte root
        independently of the filesystem writer. To supply another test pin, set
        `TARWIN_QTEST_ROOT` to a raw 32-byte file; a malformed or mismatched value
        fails the test, never falling back to the root on disk. This host file is not
        a boot authority. Kernel composition should pass the verified object's digest
        bytes directly to `mountSystem(bootSetRoot:measure:)`, without reopening a path.

        To exercise the signed host regression instead, leave `TARWIN_QTEST_ROOT`
        unset and set `TARWIN_QTEST_SIGNED_SET` to the directory containing Execution's
        `TEST-ONLY.TIR` and matching `TEST-ONLY.SIG`. The same wrapper uses the loader's
        test enrollments, SDK receipt and historical fixture time. It copies only the
        32-byte head returned by the five-member verifier. Signed mode has no raw-root
        fallback. The AArch64 fixture kernel does not execute: q35 supplies the NVMe,
        VT-d and software TPM, not a signed guest launch or hardware attestation.

        In signed mode, set `TARWIN_QTEST_DISK_OUT` to a **new file** to retain the
        1 MiB ciphertext image after successful measured remount. On a later run
        set `TARWIN_QTEST_DISK_IN` instead: no writer or formatter runs, the model sees
        only a private copy, and every byte must remain unchanged. The disposable
        image uses the harness's published test-vector cipher, not production keys.
        """#)

        DocText("Kernel Node and File capabilities").docHeading(1).tocID("kernel-node-and-file-capabilities")

        DocMarkdown(#"""
        `TrfsNamespace` is the TRFS payload enforcement boundary behind the object layer's handle tables. A Node payload binds a nonzero volume identity, a fresh mount incarnation, a volume-local object ID and a rights mask; a File payload is nameless and cannot be converted back to a Node. Lookup starts only at an authorized Node, caps requested rights by that Node, requires Traverse for descent and follows relative symlinks without escaping the starting capability. Enumeration, creation, deletion, rename, open, contiguous and scatter/gather positional I/O, resize, clone, sync and info each check their independent rights before touching media. Open File capabilities remain usable after unlink because TRFS v1 never reuses inode IDs or committed data sectors. Sync is a fixed-cost acknowledgement check rather than another device flush: a mutation was already durable when its publication returned, so a later media-cache failure cannot retroactively make it unsynchronized. Positional writes, resize and clone receive the composing system's maximum file size explicitly; an out-of-range operation fails before publication rather than committing a prefix. Scatter/gather writes concatenate their buffers for this preflight, including the atomic append position. Exhaustion of TRFS v1's never-reused append capacity is surfaced as NoSpace, distinct from media or integrity operation failure; neither case publishes a partial record chain. Namespace protected-object membership borrows composition-pinned immutable storage rather than allocating a set, path admission validation does not materialize component arrays, and confined resolution uses caller-pinned exact walk scratch for its parent stack, current path and symlink-target expansion. Namespace lookup, confined resolution and symlink-target reading have borrowed-byte kernel spellings (`lookupBytes`, `resolveBytes`, `scopedLookupBytes` and `readLinkBytes`); array forms are compatibility wrappers. Creation, symlink creation, deletion and rename, in the namespace and in the volume, take names and link targets as borrowed bytes too (`nameBytes:`, `targetBytes:`, `asBytes:`, `fromNameBytes:`, `toNameBytes:`); their array forms forward to them. The borrowed bytes must not lie in the volume's scratch page. A kernel caller therefore changes the namespace without building an array.

        Directory moves publish source whiteout and destination entry in one anchor and reject moves beneath their own subtree. Replace or exchange of an existing directory is outside the v1 format; file/link replace and exchange follow the normative atomic rules. The byte-level confinement layer does not implement user-visible NFC normalization or namespace-service grant policy: those belong to the service/composition layer before a path reaches the kernel object.
        """#)

        DocText("Node, File and Watch objects in the native kernel").docHeading(1).tocID("node-file-and-watch-objects-in-the-native-kernel")

        DocMarkdown(#"""
        `trfs/kernel` (`TRFSKernel`) owns the kernel objects of Tarwin section 20.4 for mounted TRFS volumes. `KernelFileSpace` keeps them in storage composition pins: each object is a header in the kernel object space plus the payload `TrfsNamespace` checks (volume, mount incarnation, object ID, rights, open mode). `create` makes an object with its creator's reference, `publish` drops that reference once a handle is installed, `destroy` runs when the last reference went (it releases the File's locks, ends its waiting locks as `Cancelled` and returns a Watch's queue), and `reclaim` frees the slot after a grace period of the object space's read epoch. Only the registered `Namespace` resource authorizes minting (`authorizesNamespace`).

        Byte-range locks: `lock` either takes the range, or keeps the caller's completion reservation and returns `waiting`; `unlock`, a close and `cancelLock` hand each finished reservation back to the caller to post. Watches: `post` routes one event to the watches of a node (or to the mount's recursive watches), raising `Readable`; `overflowRecursive` marks events that could not be routed; `drain` and `finishDrain` bracket a `Watch.read` so the copy to user memory runs outside the space's lock. `KernelMount` bundles a volume, its namespace and the working storage one operation needs.

        `KernelFileContext` is the kernel's side of the namespace and file providers (`NamespaceCalls`, `FileIoCalls` in tarwin-syscall): it conforms to `NamespaceContext` and `FileIoContext`. A call resolves its Node, File or Watch name and its port in the caller's handle table, reserves the completion (a port without room refuses the call before anything changed), runs on the mount through `TrfsNamespace` with the rights of the handle, and posts the completion (kind Namespace or Io). New Node, File and Watch handles are installed in the caller's table; successful changes post watch events to the directory's watches and to recursive watches above it (both halves of a rename share a cookie). File data moves through the mount's bounce buffer, between the file and the caller's buffers one scatter entry at a time, or a Memory object. Only a conflicting `File.lock` outlives its call. `mintRoot` gives the holder of the `Namespace` resource the root Node of a mount.

        The kernel supplies a `FileCallMachine`: the completion ports (`IoPorts`), exclusive use of a `KernelMount` (`withMount`), whether a file's pages are mapped, the copy to and from a Memory object, and the Namespace service's shared containers and display paths. It routes `CallMachine.destroy` of a Node, File or Watch header to `KernelFileSpace.destroy` and a port's cancellation to `KernelFileContext.cancel`. TRFS stores no timestamps or attribute bits: `NodeInfo`, `DirEntry` and `FileInfo` report them as zero and `Node.setAttributes` completes `Unsupported` (ST-061).

        `sh kernel/check-embedded.sh` compiles TRFS and `TRFSKernel` as allocation-free Embedded Swift for the three targets. `FileSpaceBenchmarkTests` shows object churn, locking and event delivery cost the same with 16 and with 16,384 live objects. `FileContextBenchmarkTests` runs lookup, open, close, write, read and list calls beside 128 and beside 2,048 other open files of the same directory.
        """#)

        DocText("Positional file data I/O").docHeading(1).tocID("positional-file-data-i-o")

        DocMarkdown(#"""
        `TrfsFileData` composes the volume's authenticated page operations into positional contiguous and scatter/gather File-like byte ranges. Writes grow sparsely beyond EOF, merge unaligned edge pages through a caller-owned private 4 KiB page and publish the whole range, contiguous or scatter/gather, under one anchor: a failure before it publishes none of the write, and a write costs two flushes whatever its size. Offset `UInt64.max` is the normative append position and uses the serialized EOF as its atomic reservation. Reads are short only at true EOF; media or integrity damage is never converted into EOF, zeros or a prefix of the failing page. A multi-page read is not one transaction; a multi-page write is.

        `File.allocate` is supported without moving EOF: preallocation publishes authenticated zero-page mappings only in holes, while punch-hole and zero-range copy-on-write canonical zeros over the in-file range. Every allocate call is one anchor transaction however many holes or pages it covers, so a crash or backend failure exposes the operation whole or not at all. TRFS v1 has no interior extent deletion or sector reclamation, so punch-hole is a logical zeroing operation rather than physical reclamation.
        """#)

        DocText("Advisory byte-range locks").docHeading(1).tocID("advisory-byte-range-locks")

        DocMarkdown(#"""
        `TrfsFileLockTable` is the allocation-free lock substrate a File-object implementation serializes behind its object lock. The owner key is the individual File handle identity (so duplicated handles conflict), never a process id or the underlying inode. Length zero means through EOF; overlapping requests by different owners conflict when either side is exclusive, while a lock by the owner overlays and canonically splits/replaces its existing coverage. Unlocking overlays absence, close drops all of that owner's locks and pending requests, and waiters are promoted in ticket order as far as the remaining conflict graph allows. Waiting tickets are private synchronization cookies: cancellation works only before acquisition, and polling consumes one successful acquisition without deleting the acquired byte-range ownership. Both slabs are fixed caller-owned storage; exhaustion fails atomically rather than partially changing lock coverage.
        """#)

        DocText("VM file-cache binding").docHeading(1).tocID("vm-file-cache-binding")

        DocMarkdown(#"""
        `TrfsFilePager` implements `TarwinMM.FilePager`. Its page and lease tables use fixed storage supplied by the kernel. VM faults on the same snapshot object and aligned offset lease the same physical frame; a writable lease is exclusive. The tables index themselves (ST-062): a fault, a release, an eviction and a flush of one object cost the same whatever the cache holds, a miss with no free slot reuses the clean page released longest ago, and `abandon(object:)` drops the dirty pages of a file version that can no longer be written back. The final-page tail is zeroed at load and again when a writable mapping is released. Dirty data stays pinned in the cache until checked writeback succeeds. The VM releases a lease only after removing the mapping and completing the required TLB invalidation.

        The volume-specific `TrfsPageStore` must resolve the immutable file object/extent map, authorize writable faults, supply frames from the VM, read/write only valid bytes, scrub released frames and use the encrypted staging path where applicable. Neither keys nor plaintext cache frames are passed to a block driver.

        `TrfsSnapshotStore` fills 4 KiB and 16 KiB VM pages from an immutable root. Its exclusive writer binding commits the entire dirty frame with one anchor flip, rejects stale heads, checks write rights and never extends a file past its mapped EOF. The frame allocator, per-object rights and mount lock remain kernel composition inputs.

        Over mounted volumes the kernel's store is `KernelFilePageStore` (`kernel/`, ST-063). `KernelFileMemory` holds one record per mapped *version* of a file: `KernelFileContext.acquireFileMemory` gives a `Memory.map` of a File the version's identity and size, mappings of an unchanged file share it and its cached pages, a File call that changes the file ends it for new mappings, and `releaseFileMemory` flushes and returns it. A version acquired with Write stores its changed pages into the file as it then is; File calls flush a file's written mappings before they run, and a file is not cut below a mapped version's size (`Busy`).
        """#)

        DocText("Swap file").docHeading(1).tocID("swap-file")

        DocMarkdown(#"""
        A regular file may reserve one extent (`reserveExtent`, `openExtent`): sectors taken from the unused end of the volume without being written, in no snapshot's contents, read and written in place by the writable mount that looked them up (`readExtent`, `writeExtent`). `TrfsSwapStore` lays fixed-length slots over such an extent, and `trfsSwapOut`/`trfsSwapIn` join it to the memory manager's `SwapLedger`: the ledger picks the slot and encrypts the frame under the boot's swap key, the store computes the slot's sectors and transfers them through the volume's media. Nothing is hashed, flushed or published per frame, and a boot uses the previous boot's extent again. `SwapFileScaleBenchmarkTests` counts sector transfers as the extent and the volume's history grow. Kernel composition has to open the file at boot and call these from reclaim.
        """#)

        DocText("Software-encrypted block transfers").docHeading(2).tocID("software-encrypted-block-transfers")

        DocMarkdown(#"""
        `TrfsEncryptedMedia` binds v1 volume I/O to the XTS sector path with a retained key object, a private page and a disjoint ciphertext pin. Construction requires a trusted `TrfsVolumeCryptoBinding`: the partition identity, key epoch, nonexportable key object and exact sector count must match the trusted block binding before any key use. The sleepable transport must return only after terminal DMA retirement. Provisioned blank encrypted anchors are *encrypted* zeros; two uninitialized ciphertext sectors must never trigger formatting. The QEMU check is `BlockQTest /path/to/qemu-system-x86_64 --trfs-nvme-xts`.

        `TrfsInlineEncryptedMedia` is the hardware-inline boundary for controllers that prove the required isolation. A trusted mount-time callback receives only the same opaque binding and programs an already hardware-wrapped key; TRFS never holds wrapped or raw key bytes and the driver protocol carries no key or keyslot authority. One kernel-owned plaintext pin is copied in/out around each terminally retired transfer and scrubbed afterward. If the controller contract cannot prove this isolation, inline encryption is not used and software XTS above remains the path.

        `XtsSector` applies AES-256-XTS to a whole data unit of 16-byte blocks (at most 16 MiB). The volume supplies the block address, data-unit number and pinned key-object identity. `TrfsAes256XtsCipher` is the kernel's fixed-storage portable AES-256 implementation: it expands distinct tweak/data keys once in pinned cipher state and never exposes key bytes, schedules or plaintext to the driver. `TrfsCpuAesXtsCipher` (module `TRFSCpuAes`) is the same boundary with the CPU's AES instructions, which section 20.3 item 2 names: AES-NI on x64, FEAT_AES on aarch64, Zkne and Zknd on rv64, in `Sources/TRFSAesAsm`. It transforms a whole data unit in one call through the `unit` requirement of `XtsCipher`, uses no tables, and enters the composition's `TrfsVectorBracket` (the section 12.10 bracket) around every routine on x64 and aarch64; the rv64 routines use integer registers only. Its initializer returns nil on a processor without the instructions, and the composition then uses the portable cipher. Data-unit numbering, on-disk allocation and key lifecycle are not defined by this adapter. XTS provides confidentiality, not integrity or crash recovery.

        Only the disjoint ciphertext staging range reaches the driver. The caller owns both physical pins and excludes other cache clients until the transfer completes. A short/error completion cannot be upgraded by a retry; while DMA revocation fails, neither span is touched. Once revocation succeeds the staging span is scrubbed; failed reads also scrub the whole cache span. Use a non-elidable erase primitive and proper DMA cache maintenance at native composition.

        The cipher and sector path compile with `-no-allocations` for all three targets (`sh tests/XtsProfile/check.sh`). `sh tests/CpuAesGuest/check.sh` compiles the instruction cipher the same way, then boots x64, aarch64 and rv64 images in QEMU and compares it with the portable cipher on the processor. The same images then run a writable encrypted volume on a memory disk without a heap (`tests/CpuAesGuest/Volume.swift`): the instruction cipher formats it, creates a directory, a file and a symlink by borrowed names, writes a multi-page range, renames and unlinks; the disk is searched for plaintext; the portable cipher with the same keys mounts and reads what was written and writes a page that the instruction cipher then reads (rv64 needs QEMU 7.0 or later for Zkne and Zknd; `QEMU_SYSTEM_X86_64`, `QEMU_SYSTEM_AARCH64` and `QEMU_SYSTEM_RISCV64` name other emulator commands). `tests/TRFSTests/CpuAes.swift` also holds the FIPS 197 and IEEE P1619 known answers and the per-sector benchmark. The external-reference suite checks the portable cipher against all 600 whole-block NIST XTS-AES-256 vectors. The q35 `--vtd-xts` check in the virtio package uses host CommonCrypto for the single-block AES primitive, requires the IEEE P1619 known-answer ciphertext on disk and recovers the full plaintext after revocation. It is not a boot, authenticated filesystem or physical disk test.

        `TRFSKeys` is where a mounted volume gets its key (Tarwin sections 20.3 and 25.7, decision ST-057). The mount states the identity it is about to mount and presents the volume key object the security service derived for it; `TrfsVolumeKey.binding` builds the media binding and `keyPortable` or `keyCpu` expands the cipher's schedules while the kernel keyring lends the two halves, straight into cipher storage the mount pinned. `portableMedia` and `cpuMedia` are the mount-composition boundary: they key the cipher and construct the media binding in one operation, so the two cannot be paired for different identities, and a failed construction leaves no initialized key schedule behind. Nothing returns key bytes. A key of another partition, geometry or epoch, a retired or destroyed key and a key of another class key nothing. `tests/TRFSKeysTests` formats and fills a volume in one boot and mounts it in the next from the same root, shows that another epoch, partition or root cannot mount it and that the disk holds no plaintext, and measures that keying costs the same with 4,096 live keys as with one. `sh tests/KeysProfile/check.sh` compiles the path with `-no-allocations` for all three kernel targets, and `tests/BlockGuest/check.sh` boots it: each guest boot installs its simulated hardware root in the kernel keyring, derives the volume key for the trusted partition geometry and epoch, expands the cipher through `TrfsVolumeKey` and only then mounts. The driver never receives key bytes or a key reference.
        """#)

        DocText("Kernel volume on the block layer").docHeading(2).tocID("kernel-volume-on-the-block-layer")

        DocMarkdown(#"""
        `TRFSBlock` is how a kernel-mounted TRFS volume reaches a block device (decision ST-043). `TrfsBlockChannel` owns the device's `BlockQueue` scheduler and the kernel halves of its A.4 ring pair. It keeps the commands of several threads outstanding together (decision ST-058): `begin` grants the DMA spans and enqueues, `pump` validates posted completions and publishes the 64-byte requests the scheduler issues next, `end` retires the spans, and `run` is those around the link's `wait`, during which other threads use the channel. A restart replays every unfinished command; a removal ends them all. `TrfsBlockIO` is one partition of that device as `TrfsRetiredBlockIO`: 4,096-byte sectors numbered from the partition start, converted to whole device blocks, confined to the partition, each command issued at the class of the thread it is made on, which the link's `issuer()` reports from the thread's QoS and its job's I/O ceiling (Tarwin section 20.2); `TrfsBlockQosLink` is the production composition of that report, joining any device-owner link to a mutable `BlockQosThreading` snapshot through `TarwinBlockQos` rather than reimplementing ceiling arithmetic. The class given at construction is used where no thread exists. `TrfsEncryptedMedia` or `TrfsInlineEncryptedMedia` sits on top; `TrfsPlainBlockMedia` is the adapter for a volume stored in the clear, such as the measured system volume.

        The device owner implements `TrfsBlockLink`: `grant` and `retire` for the one data span and the 16-byte vector list, `notify`, an untimed `wait`, and `fault`. The driver's whole view of a transfer is the ring record and those two spans, so with an encrypted volume it holds ciphertext and nothing else: no key, no key reference, no pointer into file-system memory.

        - A driver restart retires the old grants, advances the scheduler epoch and replays the same command on the fresh rings.
        - A malformed, stale or unknown completion completes nothing and is reported as a fault; the command waits for the restart or removal that follows.
        - Removal ends the outstanding command and refuses every later one.
        - An anchor is one forced-unit-access write on a device that states the command, and a write followed by a flush on one that does not (decision ST-068). The sectors it names are flushed first either way.
        - Formatting discards every sector after the anchors, and `TrfsSwapStore.discardAll` discards the swap extent once per boot. A discard grants the driver nothing, is never sent to a device that does not state the command, and its failure changes nothing.
        - `flush` is the device flush barrier. A device without a flush command reports success only if its registration states that it has no volatile write cache.
        - Device geometry is admitted before a partition view exists: the logical block must divide the 4 KiB TRFS sector exactly, and a zoned device is refused because TRFS rewrites its two anchors in place and reuses reserved extents rather than performing sequential zone writes.

        TRFSBlock, TRFSKeys and TRFSCpuAes compile with strict memory safety checking, as Tarwin section 8.1 rule 1 requires of kernel-profile code: every unsafe operation is marked `unsafe` and carries the invariant it relies on, and caller-pinned storage enters each owner exactly once through a small `@safe` slab or cell (`SubmissionTable` for the channel's command storage, the view's channel cell), so the indexing built on it contains no unsafe code of its own. The TRFS namespace and volume core now also compiles with strict memory safety checking: raw media, pager, walk-scratch, server-stage and client-buffer operations are explicitly marked `unsafe`, while the fixed slabs and cells that encapsulate caller-pinned storage are annotated `@safe`. `tests/check-kernel-profile.sh` wires the kernel-profile invariant audit over this core: strict-memory-safety SIL for the three Embedded targets passes `tarwin-kernel-check` for context discipline, unsafe invariants, floating point and recursion, and the objects are checked for unwind tables and aarch64 floating-point or vector registers.

        `tests/TRFSBlockTests` drives the whole stack (volume, XTS, channel, scheduler, ring) against a driver model with a volatile write cache. It cuts power at every device write of a scripted history and remounts what reached stable media, and it checks that every buffer the driver was given is ciphertext. The benchmark `BlockVolumeScaleBenchmarkTests` shows a sector transfer costs the same after 120,000 commands and 120 driver restarts as at the start. It also shows a discard costs the same for one sector as for the whole volume and grants nothing, and that a transaction is one device command shorter with forced unit access, the same at every point of a history. `sh tests/BlockVolumeProfile/check.sh` compiles the whole path, instantiated with a concrete link, with `-no-allocations` for all three kernel targets; generic bodies alone are not checked until they are specialized, and this check found and removed two heap closures in `TrfsEncryptedMedia`. `sh tests/BlockGuest/check.sh` runs the same path in a guest on x64, aarch64 and rv64 under QEMU, over a virtio-blk disk backed by a file, with the encrypted volume keyed through the kernel keyring and TRFSKeys rather than freestanding test key bytes: one boot formats an encrypted volume, fills it, reserves the swap extent, discards it for the boot and swaps a frame out and in; a second boot mounts it, finds and discards the extent again and writes more; a third checks the result. The virtio driver in the guest sits behind the ring pair and is given request records and DMA grants only; it negotiates the discard feature, supplies range records from its own memory and must complete the exact whole-volume and extent discards. The script searches the disk file for file names, file contents and the swapped frame after each boot, and a control boot on a volume stored in the clear proves the search finds them. A fifth pair of boots is the power-loss check: on a fresh disk the writer formats an encrypted volume and writes one numbered page per transaction, acknowledging each on the serial line only once the write's anchor is durable; the script kills the virtual machine with SIGKILL at a random point mid-stream and boots the verifier on the same disk, which must mount what the killed machine left and recover the stream as a whole, intact prefix of the numbered writes. The script then requires every write acknowledged before the kill to be inside the recovered prefix: writes the emulator never issued are lost exactly as a device's unflushed writes are, so a lost acknowledged write is a defect in the volume's flush ordering, not in the model.
        """#)

        DocText("User-space file-system servers").docHeading(1).tocID("user-space-file-system-servers")

        DocMarkdown(#"""
        A server imports TarwinFsWire, not the kernel pager or VM. Each mounted volume owns a fresh 64-byte A.4 ring pair and a nonzero server epoch. Requests contain the A.5 operation, monotonically assigned ID, volume-local primary and optional secondary node, offset, and exact request-exclusive input/output share IDs and lengths. A write offset of `UInt64.max` is the server-atomic append position. Peers exchange little-endian words. No process capability or raw address is in the record. The mount validates operation rights before submission and vouches for each share's volume, length and access direction. Server-local node numbers returned in an output share must be validated by the mount before use.

        Terminal replies contain only ID, epoch, a private status and produced length. That length is output bytes for output-producing operations and consumed input bytes for `write`; writes therefore have exact short-write accounting even though they have no output share. On a bad reply the session stops issuing requests and requires disconnect. On a good reply it signals ring space immediately, holds a private copy while share revocation is retried, then and only then permits cache/client delivery. An error reply cannot expose partial output or claim partial input. Ring-full never commits a request or takes ownership. Disconnect retries unreclaimed shares; replacement servers get new mappings. Pending operations live in a caller-pinned fixed slot slab rather than a growable collection, so the kernel mount cannot allocate while publishing or retiring a request. This protocol does not define TRFS's on-disk format.

        The VM resolver also returns the canonical backing object and backing-relative byte interval for each share. The mount rejects overlaps between distinct IDs (including input versus output in a single request), wrong volume or direction, and wrapped ranges. A failed revoke keeps the interval reserved. The backing metadata is kernel-private and does not change the A.5 record.
        """#)

        DocText("Name resolution on a server's volume (20.4, 20.5, ST-065)").docHeading(2).tocID("name-resolution-on-a-server-s-volume-20-4-20-5-st-065")

        DocMarkdown(#"""
        `ScopedWalk` (`Sources/TRFS/ScopedLookup.swift`) is the confined walk of
        section 20.4, one lookup at a time; `scopedLookupBytes`, which TRFS volumes
        use, is that walk run to its end. `MountedLookup`
        (`Sources/TRFS/MountedLookup.swift`) runs the same walk over a file-system
        server: the kernel keeps the path and asks the server for one name in one
        directory (`lookup`), what the node is (`getAttributes`) and, for a link it
        follows, the target (`readLink`), through two private stages granted for one
        request at a time. The server never sees the path, and an answer that is not
        one nonzero node number, a well-formed entry of the node asked, or a
        non-empty target ends the walk as damaged. `tests/FATTests/MountedLookup.swift`
        compares the walk through a server with the rule run directly on random
        trees, walks an archive volume through its links, and answers a walk by hand
        with what a faulty server could say.
        """#)

        DocText("A server's volume as Node, File and Watch objects (20.5, ST-066)").docHeading(2).tocID("a-server-s-volume-as-node-file-and-watch-objects-20-5-st-066")

        DocMarkdown(#"""
        `ServerVolume` (`Sources/TRFS/ServerVolume.swift`) is the kernel's side of
        one mounted server volume: it owns the ring session and two private stages
        and carries one request at a time (grant the stages, submit, wake the
        server, wait, retire, revoke). A server that goes away, or answers what the
        protocol does not allow, ends the volume: every later operation says the
        mount is gone. Names are checked before anything is sent, and the server is
        only ever given a node number and one name.

        `ServerNamespace.swift` gives the volume the Node and File operations with
        the rights rules of `TrfsNamespace` itself, checked before the server is
        asked, so a handle allows on a server volume exactly what it allows on a
        TRFS volume. `KernelServerMount` carries the composing system's maximum file
        size exactly as `KernelMount` does; positional scatter writes preflight the
        concatenated range, appends preflight the serialized end of the file, and
        resize, allocation and clone are refused across that ceiling before a wire
        request can publish a prefix. A recursive delete walks the subtree bottom up
        through the wire's one-name removals; it is truthful rather than atomic when the server
        or an outside writer changes the tree during the walk. The kernel client
        speaks the A.5 extended-attribute, allocation and clone operations as well
        as the namespace and data operations; a backing file system that cannot
        perform one truthfully answers unsupported rather than emulating it. FAT
        and exFAT therefore answer unsupported for links, extended attributes,
        backing beyond EOF, hole punching, cloning and exchange. Preallocation wholly
        inside EOF is already satisfied because both formats back the whole logical
        length; their zero-range allocation is exact as ordinary zero writes inside
        the file, never moving EOF.
        Atomic append keeps the sentinel through the kernel mount: scatter buffers
        and memory-object bytes are first gathered into the mount's contiguous
        bounce, then sent as one write whose offset remains `UInt64.max`. An append
        the bounce and wire stage cannot carry as one request fails out of range
        before the server is asked, so no prefix is published and no other append
        can interleave between pieces.

        A `File` carries the Map right: the kernel caches a server file's data in
        memory objects as it caches a TRFS file's (ST-067). `acquireFileMemory`
        gives a mapping a version whose size is what the server reports then;
        `KernelFilePageStore` fills a faulted page with one read of the server and
        writes a changed page back where the server's file still has bytes, never
        making the file longer. A server keeps no snapshots, so a page a mapping
        has not yet touched shows the file as it is when the fault comes; bytes the
        file no longer has read as zeros, and a request the server fails fails the
        fault and leaves nothing in the frame. File calls flush written mappings
        first, a File call that changes the file ends the version for new
        mappings, and a resize or truncating open below a mapped version's size
        answers `Busy`.

        `TRFSKernel` routes a Node, File or Watch call to the server volume when
        the handle's volume is one (`kernel/Sources/TRFSKernel/KernelServerCalls.swift`;
        the machine supplies it through `FileCallMachine.withServer`). Watches see
        changes made through the kernel; a recursive watch is told to rescan,
        because the wire names no parent. `ServerVolume` also implements the
        server-originated half of watching (ST-078): minting a Watch lazily arms
        one volume-wide long-poll `watch` request over a dedicated stage when the
        composition supplies one, event batches are validated and reported to the
        mount's link, overflow is a rescan, an unsupported or empty answer ends
        the optional service, and malformed event bytes end the volume. The mount's
        link delivers those facts through `KernelFileContext.serverEvent` and
        `serverOverflow`: direct watches receive the event, recursive watches
        rescan, and a server overflow rescans every Watch of the mount.

        Tests: `hosted/trfs-hosted/tests/TRFSHostedTests/ServerVolumeTests.swift`
        drives a real folder through the host-folder server, whose regular files,
        directories and granted root carry A.5 extended attributes (ST-081) and
        whose regular files can be hard-linked into a directory of the grant
        (ST-082);
        `kernel/Tests/TRFSKernelTests/ServerVolumeCallTests.swift` drives the system
        calls against an in-memory server, including server-originated events and
        overflows at the `Watch.read` surface, and
        `kernel/Tests/TRFSKernelTests/ServerFileMemoryTests.swift` maps its files
        (a fault and its write-back cost three requests a page whatever the file's
        size or the volume's population), and `tests/TRFSTests/ServerWatch.swift`
        drives the long-poll event subscription over a real ring pair. The first
        two end with a benchmark showing a call's cost and request count do not
        grow with the volume or its history.
        """#)

        DocText("Read-only removable FAT16 and FAT32 server").docHeading(2).tocID("read-only-removable-fat16-and-fat32-server")

        DocMarkdown(#"""
        For a positional File.read on an A.5 mount, `MountedRead.begin` resolves the caller's File with Read and Port with Write, then reserves an Io completion tagged with the caller's process KOID and the exact File handle. Serialize registration with handle invalidation. The close path cancels by this pair, not by object, port key or slot number: closing a duplicate must not cancel the original read. File and port references and buffer pins remain live until the backend retires its share, even after cancellation. Only the trusted File payload supplies the volume, mount generation and local node. The request refers to a private staging share, not the client's writable destination.

        The mount issues an `FsReceipt` only after revoking the server's access. The worker matches the exact volume, generation and request, then commits just the reported prefix to the destination. The commit must be bounded, nonfaulting and all-or-nothing under the port lock. On cancellation, closed port, lost mount or server error, staging is discarded; the client never receives the private bytes. An unpublished request can be abandoned after draining its grant. Tests use real handle tables, completion ports, A.5 rings and independently formatted FAT16 and FAT32 media. User-iovec pinning, the syscall trap/provider and a canonical TRFS disk implementation are not supplied by this adapter.

        For a positional File.write, `MountedWrite.begin` applies the same exact-handle completion registration, but requires File Write and an exact read-only staging share whose bytes the caller has already copied privately. The request carries that share as input and no output. Offset `UInt64.max` is forwarded unchanged as the server-atomic append position. Completion consumes no staging bytes into client memory; after revocation the port result is exactly the server's consumed count, including a short write. Cancellation, loss, error and unpublished abandonment release the pin before dropping the File reference. User-iovec copying/pinning and the syscall provider remain composition responsibilities outside this adapter.

        TarwinFAT is regular Swift in user space. It accepts only a pinned, immutable partition view (reads must fail on media replacement), initializes volume-local nodes from the partition geometry, directories and validated cluster chains, and refuses cross-linked, cyclic, truncated, inconsistent mirrored or out-of-range allocation metadata. FAT32 supports chained roots, 28-bit cluster links and a selected active FAT when mirroring is disabled. Only the low 28 bits of mirrored entries must agree; free-space hints are never authoritative. Unclean or unsupported allocation metadata is rejected rather than repaired. The mount admits at most 1,048,576 clusters, indexes at most 65,536 nodes and scans at most 1,048,576 directory records. Reads are bounded to 1 MiB and stop at the file's exact byte length.

        One FatServer per fresh mount consumes A.5 requests and publishes replies on the opposite half of its ring. Lookup accepts one FAT name, long form or short alias, and returns an eight-byte little-endian volume node ID. Attributes and directory iteration return one private FsEntry, not a public NodeInfo; the directory offset is a zero-based index and zero bytes means end. `statFileSystem` returns the fixed 64-byte private FsVolumeStatistics payload: data-allocation-unit geometry, validated free units, indexed node count, zero available units and the read-only flag. The server also supports read, sync and flush. Mutations return read-only. A full reply ring retains one private reply and never repeats the share write. Names cannot walk to parents. The read-only `FatVolume` reads VFAT long names and packed FAT12 allocation chains as well as FAT16 and FAT32; writes are supplied by the writable server below. A native process launcher is not implemented here.

        With mtools and dosfstools on PATH, the package tests format FAT12, FAT16 and FAT32 images, populate files on each and read their exact contents; the FAT16 and FAT32 cases also go through the A.5 server and mount endpoints. Without the tools these integration cases are skipped (not passes); the in-memory fragmented media, packed FAT12-chain and malformed-chain cases still run. This is not an on-disk TRFS format or a guest boot.
        """#)

        DocText("Writable removable FAT12, FAT16 and FAT32 server").docHeading(2).tocID("writable-removable-fat12-fat16-and-fat32-server")

        DocMarkdown(#"""
        `FatFileSystem` (TarwinFAT, regular Swift in user space) is the FAT volume a removable medium is mounted with (decision ST-069); `FatFileServer` puts it behind the A.5 ring with the request shapes of the host-folder server: create (file or directory), remove, rename (replacing a file or an empty directory), write (offset `UInt64.max` appends), `setAttributes` (size), zero-range allocation inside the file, flush and sync, beside lookup, attributes, directory listing, read and `statFileSystem`. It reads and writes VFAT long names and compares names without regard to case, long name and short alias alike. Links, extended attributes and watches are unsupported: the format has none.

        A mount reads the boot sector, the information sector and one block of the allocation table, whatever the volume's size. A directory is read when it is first named and kept, indexed by name, while the cache has room (262,144 slots over all directories); a file's cluster chain is read when the file is first used; the allocation table is read through at most 256 cached 4 KiB blocks. A directory holds at most 65,536 slots, a file at most 4 GiB − 1, a request at most 1 MiB.

        The format has no journal. Changes are written in an order that leaves every entry naming its own clusters if the medium is pulled at any write: what a cut can leave is reserved clusters without an owner, which a checker reclaims, and, inside a rename to a new name, both names. The volume carries the format's in-use mark from its first change until `sync`; a volume found in use or marked with an error is mounted read-only and never repaired. After a failed write the server answers `io` to every request. Node numbers last for one mount, and every node the kernel has named stays in memory until unmount.

        The medium is a `MutableVolumeMedia`: byte-range reads and writes and a flush. `VolumeMediaWindow` is the canonical confined byte-range view of a partition inside a larger medium, including mutation when the underlying medium is mutable. `SectorVolumeMedia` adapts a synchronous fixed-size-sector device or partition to that byte-range contract: full sectors are written directly, partial edges are read, merged and written back exactly once, out-of-range and short backend reads expose no prefix, a failed sector write stops the range immediately for the caller's failure latch, and flush reaches stable media through the backend. `RemovableVolumeMap` scans the medium as a whole volume, an MBR disk or a CRC-authenticated GPT in bounded work (at most 1,024 entries of at most 1,024 bytes each), validating the protective entry's exact extent, header bounds and zero reserves, power-of-two entry shape, minimum 16 KiB entry-array reservation, final backup header and both entry arrays' confinement outside usable space. A valid primary GPT is authoritative; when it cannot be authenticated, the exactly placed backup header and entry array are authenticated and used instead. The scan returns non-overlapping ranges in disk order; a malformed table never falls through to whole-media bytes. The hosted server's `volume:` mount form re-authenticates one probed range and format exactly, letting composition start one server per partition without first-valid-only selection or silent substitution after a table change. Its `mountEach` form is the batch launch boundary: one scan, authoritative validation before ring allocation, one fully constructed server per probed partition in disk order and exact per-volume failure reporting. `HostedRemovableHotplug` supervises medium incarnations above it: every server launch uses a never-repeated nonzero epoch, a medium change stops every accepted server in reverse order before rescanning even unchanged bytes, repeated removal cannot stop one twice, and a malformed scan still owns the medium until change or removal rather than allowing a double mount. `HostedRemovableServerWorker` runs one such server on its own hosted worker thread and makes stop synchronous: once withdrawal returns, that incarnation's server has been destroyed and cannot touch the medium again. `HostedRemovableInProcess` is the reusable in-process composition above those pieces: each accepted volume receives fresh stable ring memory and client endpoints, its server moves onto a dedicated worker, client endpoint access is serialized against hotplug teardown, and a change or removal stops every old worker before ring memory can be released or new bytes are scanned. A server whose protocol ends is terminal rather than a silent ring: later client access is refused, explicit or first-access withdrawal releases its ring allocation exactly once and removes the exact launch from hotplug ownership, so a later medium event can neither stop nor report that incarnation again. Administrative eject is distinct from surprise removal: with every pushed request's reply consumed, admission closes under the composition lock, the worker drains anything already committed in FIFO order, synchronizes the volume before destruction and reports a failed sync as a terminal result rather than a clean eject. It is a hosted composition primitive, not a multi-process kernel mount: product composition still owns endpoint handoff, Memory shares and ring notification policy.

        With dosfstools and mtools installed, `WritableFatTests` formats all three kinds with `mkfs.fat`, changes them through the kernel's `ServerVolume`, and requires `fsck.fat` to find them clean, `mcopy` to read the same bytes, and this server to read what mtools wrote; it cuts power at every device write of a run of changes and requires `fsck.fat` to repair the volume with every file outside the interrupted change whole. `WritableFatScaleTests` measures a 16 GiB volume: 20,000 names in one directory and a 512 MiB file cost the same number of media requests per operation at the end as at the start (about 2.4 per create, 2.3 per remove, 8 per appended mebibyte, 1 per overwrite or read inside a file, none per lookup or listing step once the directory is read). `WritableFatDamageTests` changes meaningful metadata bytes of populated volumes at random and requires every request to be answered or refused. Without the tools these tests are skipped, not passed.
        """#)

        DocText("Writable removable exFAT server").docHeading(2).tocID("writable-removable-exfat-server")

        DocMarkdown(#"""
        `ExFatFileSystem` (TarwinExFAT, regular Swift in user space) is the exFAT volume a removable medium is mounted with (decision ST-070); `ExFatFileServer` puts it behind the A.5 ring. The request handling is `WritableRequestHandler` (TarwinReadOnlyFS), the one the FAT server uses, so the two answer the same requests in the same shapes. Names are compared through the volume's own up-case table.

        A mount checks both boot regions and reads the up-case table and the start of the root directory, whatever the volume's size. The allocation bitmap and the allocation table are each read through at most 256 cached blocks; a directory is read when first named and kept, indexed by name, while the cache has room; a file's clusters are kept as runs, so a file the format stores without a table chain costs one run. New clusters are taken behind the file's last where they are free, which keeps a file written alone without a chain. A file made longer is not zeroed: the format records how much of it was written.

        The format has no journal. Clusters are marked in the bitmap before anything names them and cleared after nothing does; an entry set's first cluster, lengths, flags and checksum change in one write inside one sector; a stream gets its table chain before its entry says it has one. A cut leaves at worst marked clusters without an owner, a chain one link longer than the length that covers it, or, inside a rename, both names. The volume carries the format's dirty flag from its first change until `sync`; a volume found with it is mounted read-only and never repaired. Volumes with two allocation tables (TexFAT) are refused.

        With exfatprogs installed, `WritableExFatTests` formats volumes at three cluster sizes with `mkfs.exfat`, changes them through the kernel's `ServerVolume`, and requires `fsck.exfat` to find them consistent and the separately written eager reader `ExFatVolume` to read the same tree and bytes; a run of random changes is checked against a model the same way and must leave no cluster marked once every name is removed. `WritableExFatDamageTests` cuts power at every device write of a run of changes and requires every file outside the interrupted change to be whole, and changes metadata bytes at random. `WritableExFatScaleTests` measures a 64 GiB volume: about 1 media request per create, 2 per remove, 4 per appended mebibyte of a file in one run, 7 per 100 kB appended to files growing in turns, 1 per overwrite or read inside a file, none per lookup or listing step once the directory is read, the same at the end as at the start. `WritableExFatInteropTests` also mounts images through exfat-fuse, an independent implementation that shares no code with this package or exfatprogs: what exfat-fuse writes the eager reader and server read, and what the server writes exfat-fuse reads. Without exfatprogs or a machine able to run the exfat-fuse loop mount these integration cases are skipped, not passed.
        """#)

        DocText("Read-only archive views").docHeading(2).tocID("read-only-archive-views")

        DocMarkdown(#"""
        TarwinArchive serves uncompressed POSIX ustar regular files, directories, hard links and symbolic links from an immutable image. It validates header checksums, sizes, padded extents and the two-block trailer before publishing the root. The size field is octal or, when its first byte's high bit is set, positive base-256 binary big-endian, the encoding writers use for files the eleven octal digits cannot carry. Because writers' default formats reach for extensions wherever the fixed fields fall short, the mount implements the PAX extended-header and GNU long-string entries rather than refusing the archives they produce: a per-file `x` entry's records are validated exactly, and its `path`, `linkpath` and `size` override the header's name, link target and length for the one entry that follows; keywords the volume does not model are ignored as the standard requires, except GNU.sparse, whose presence rejects the mount because it changes how the file's bytes are laid out. A global `g` entry is consumed and ignored, and GNU `L`/`K` entries supply a long name or link target the same way. Paths (including ustar prefixes) build a byte-exact, case-sensitive UTF-8 index, not host filesystem paths. Missing parent directories are implicit; duplicate declarations, parent traversal, absolute paths, ambiguous components and file/directory collisions reject the mount. A hard link names another regular-file member inside the archive, forward or backward, and its aliases read the same immutable media bytes; chains are resolved once in linear time and cycles are damage. Symbolic-link target bytes are preserved exactly for `readLink` and are never followed or extracted by the server. Special files, sparse layouts and compressed streams are unsupported.

        The mount admits at most 65,536 headers and nodes (including the root), 64 path components, 1 MiB of trailing zero records after the first end block, and 1 MiB per read. The read-only A.5 server, share retirement and typed mounted File.read path are shared with FAT. On macOS the tests build a nested archive independently with bsdtar and read binary contents through that path. This is a user-space archive view, not canonical TRFS.

        `ZipVolume` serves immutable single-disk ZIP and ZIP64 archives through the same read-only volume and A.5 server boundary. Mount validates the end and central records, ZIP64 locator and replacement fields, entry count and size bounds, exact local-header agreement, non-overlapping structural/member extents, names and creator-system-dependent Unix attributes before publishing the root. Stored members and raw DEFLATE members are implemented; encrypted, multi-disk, data-descriptor, patched, strong-encrypted, reserved-flag and unknown-method entries reject the mount rather than being read approximately. UTF-8 names must validate, unmarked names decode as CP437, paths remain archive bytes rather than host paths, and symlink targets are exact authenticated bytes never followed by the server. Every file or link payload is CRC-authenticated whole before first use; stored ranges then read media directly and deflate members use one bounded authenticated inflation cache so repeated page reads do not re-inflate. Lookup and enumeration are mount-time indexed and read no media. The canonical stored ZIP64 spelling used by Tarwin's macOS release transport is covered through the production A.5 server, but ZIP CRCs are transport integrity only and never release installation authentication. Limits are 65,536 central entries (65,537 served nodes including the synthetic root), 64 path components, 255 UTF-8 bytes per served component, 4,096 bytes per symlink target, 1 MiB per read and the composition's compressed-member inflation bound.
        """#)

        DocText("Read-only exFAT removable media").docHeading(2).tocID("read-only-exfat-removable-media")

        DocMarkdown(#"""
        TarwinExFAT serves a pinned, immutable exFAT 1.00 partition using the same A.5 server and mounted File.read path. The [Microsoft format specification](https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification) defines both checksummed boot regions, the allocation bitmap, the volume-specific up-case table and stream entry sets. The mount checks both boot regions, FAT and heap geometry, stream checksums, name hashes and case-folded directory uniqueness before publishing the root. Volume-local reads follow either an exact FAT chain or a contiguous allocation. Bytes between ValidDataLength and DataLength are synthesized as zeros, never copied from media.

        This profile accepts clean single-FAT volumes only. It rejects unknown live metadata, cyclic or cross-linked allocations, invalid UTF-16, and names that exceed the A.5 limit of 255 UTF-8 bytes. Limits are 1,048,576 clusters, 1 MiB per cluster or read, 16 MiB of directory data and 65,536 nodes. It does not implement writes, TexFAT, repair or canonical TRFS. Mac tests generate a populated partition with hdiutil and read a nested Unicode-named file through File.read; a modified fixture exercises a fragmented stream and an uninitialized tail.
        """#)

        DocText("Writable 9P network volumes").docHeading(2).tocID("writable-9p-network-volumes")

        DocMarkdown(#"""
        TarwinNetFS serves a remote 9P tree as a writable A.5 volume (§20.5): the network peer is a user-space file-system server like any other, never a kernel filesystem, and it never sees a Tarwin path, process capability or namespace authority. `NinePVolume` attaches one authenticated byte stream chosen by its hosting process (the volume has no socket, DNS or credential policy), offers 9P2000.L and accepts the server's selected dialect. Qid paths are stable server object identities but are never reused as A.5 node numbers: the volume allocates its own ids, so zero and high-bit qid paths cannot collide with local numbering, while a hard-linked name still resolves to the same volume-local node through the qid-keyed identity map. Enumeration acquires an unopened child fid before publishing a node id, so an enumerated id is usable rather than a dangling stat-record number. Under 9P2000.L the volume uses native `Tgetattr`, `Treaddir`, `Tsetattr`, `Tmkdir`/`Tlcreate`, `Trenameat`, `Tstatfs`, `Tfsync`, `Tlink`, `Tsymlink`/`Treadlink` and xattr operations, with symlink targets confined to `readLink` rather than positional I/O and Linux errno replies mapped to exact A.5 statuses. Link mutations name the exact directory entry: `Tunlinkat` removes the requested hard-link name rather than whichever alias first established the object fid, and `Trenameat` does the same for rename in one or two directories. Removing a name does not invalidate an already published node; the surviving unopened fid is the volume's open-object evidence. An attribute is published only when exactly its declared byte count arrived before the clunk, and removal stays unsupported because the dialect has no such transaction. Base 9P2000 keeps the truthful smaller surface: reads, positional writes, create, remove through the exact path fid, stat-record enumeration and same-directory no-replace wstat rename, with cross-directory or replacing rename, statfs, fsync, links and xattrs unsupported rather than emulated through a copy/delete window. Rgetattr's fixed 160 wire bytes floor the negotiated Linux-dialect message size. Transport or framing loss is terminal for the mount: the in-flight transaction's outcome cannot be known and the volume never guesses that it failed. `NinePFileDescriptorTransport` is the hosted POSIX byte-stream boundary: the composition still owns connection, authentication and cancellation policy, while the transport completes short stream reads and writes or fails without exposing a prefix. `NinePAuthenticatedTransport` is the record-protection adapter beneath the same exact-byte interface for a connected Tarwin network stream after the user-space network service has completed authenticated key establishment: it consumes fresh directional session keys and a 32-byte channel binding, protects stream bytes as sequence-authenticated ChaCha20/Poly1305 records, never exposes an unauthenticated plaintext prefix and fails permanently after edit, replay, reorder or transport damage. It is not itself TLS, QUIC, peer identity or key establishment. `tests/NetFSTests` drives the volume, transports and generic writable A.5 handler against wire-level peers, including RFC 8439 cryptographic parity, tamper/reorder/binding failure and a full 9P volume crossing authenticated records; `external-reference` `NinePInteropTests` mounts it over the byte stream of `tools/ninep_ref.py`, a dependency-free second implementation of the server side.
        """#)

        DocText("Virtio 9P device transport").docHeading(2).tocID("virtio-9p-device-transport")

        DocMarkdown(#"""
        `TarwinVirtioNineP` is the device-composition adapter for QEMU-compatible virtio 9P devices (virtio device ID 9). It covers both modern virtio transports QEMU uses: PCI vendor-capability discovery, common-configuration negotiation and queue/doorbell programming, and split-ring MMIO negotiation and queue installation. In either transport it acknowledges only the mandatory ring/layout evidence plus the mount-tag feature, reads a generation-consistent nonzero NUL-free tag under an explicit composition bound and installs the sole request virtqueue. A virtio 9P transaction is framed even though `NinePClient` exposes a byte-stream transport: one chain carries the complete request frame in device-read-only memory followed by the reply capacity in device-writable memory. `VirtioNinePTransactions` publishes exactly that order for one serialized request, rejects reused or malformed completion ownership, refuses a completion beyond the writable grant and treats a completion shorter than the fixed frame header as device damage.

        `VirtioNinePSynchronousTransport` adapts that queue to `NinePByteTransport` for the synchronous transaction pattern of `NinePClient` and `NinePVolume`. Composition supplies long-lived disjoint request and reply pins, their device IOVAs, split-ring memory access, notification and its own wait/timeout policy, plus the four cache-maintenance operations that bracket device ownership. Only IOVAs are published; a host address never appears in a descriptor. A complete write copies exactly the frame into the request pin, publishes its declared length, waits for terminal DMA retirement, validates that the virtio used length and the frame's own length agree, copies exactly that reply out and only then reports success. A partial frame, a second frame while reply bytes are unread, a length mismatch, timeout, removal, cache-maintenance failure, short completion or writable overrun terminates the transport rather than exposing a prefix or guessing whether the request ran. Host tests use a descriptor-memory device model with independent 9P server implementations behind it and cover full volume operations, DMA ordering, malformed devices, terminal failure and fixed per-transaction cost as session history grows. They are protocol and DMA-ownership evidence, not yet a boot of QEMU's virtio-9p device under a Tarwin guest.
        """#)

        DocText("Request and completion events").docHeading(2).tocID("request-and-completion-events")

        DocMarkdown(#"""
        Section 27.3 lets probes attach to file requests and completions.
        `FsRingSession.submit` and `poll` take an `events` closure and call it with
        an `FsEvent`: `request` once the record is in the file-system server's ring,
        `completion` once the server's reply has been accepted and the request's
        grants are revoked. A kernel volume's block events reach the device owner
        through `TrfsBlockLink.observe`. Without an observer both are empty calls
        (ST-046).
        """#)
    }
}
