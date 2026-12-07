import DocKit

/// Validation surfaces and scale evidence for TRFS.
@DocPage(title: "TRFS validation and scale evidence", path: "tarwin/trfs/validation")
enum TrfsValidationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        TRFS validation is intentionally layered. No single test proves the whole storage requirement, and no successful test may be read as more than the machine and model it exercised. Host behaviour tests prove format and state-machine logic. Embedded compile checks prove allocation-free kernel-profile compilation, not a boot. QEMU guests prove execution on an emulated machine and device model, not physical media. Independent implementations prove format agreement only for the corpus they cover.
        """#)

        DocText("Behaviour and parity tests").docHeading(1).tocID("behaviour-parity")

        DocText(#"""
        The core package tests malformed geometry and references, sparse EOF, corruption, isolation of retained roots, rename modes, clone, truncation, chain-only volumes, damaged index nodes and power loss around publication. Index parity tests compare indexed answers with chain answers under random operations, collisions, deep splits and removals. Benchmarks count sector reads rather than wall time so the assertion is algorithmic growth, not a fragile timing constant.
        """#)

        DocText(#"""
        `external-reference` contains a dependency-free second reader and writer written from the format document. The reader authenticates anchors, records, data references and index nodes; validates collision-gap state, truncate barriers, reserved extents, cross-role sector reuse and directory parent cycles; and requires index answers to equal chain answers. The writer emits deterministic independent corpus images mounted by the Swift implementation. This is implementation diversity inside the repository, not a third-party authority.
        """#)

        DocText(#"""
        XTS evidence has external authorities: NIST XTS-AES-256 vectors and an independently pinned cryptography implementation. The suite covers whole-block vectors in both directions, wrong tweaks and keys, ciphertext corruption and plaintext image exchange. Partial-block ciphertext-stealing vectors are outside the fixed 4 KiB TRFS data unit and are not silently treated as applicable.
        """#)

        DocText("Power-cut evidence").docHeading(1).tocID("power-cut-evidence")

        DocText(#"""
        Host power-cut media records every prefix around writes, flushes and durable anchor publication. Tests remount each reachable state and require either the old or new whole transaction. The block-device suite cuts power at every device write of a scripted history and checks that what reached stable media is exactly recoverable. The QEMU block guest performs a live SIGKILL power loss after acknowledgements and requires the recovered stream to contain every acknowledged write as a whole prefix.
        """#)

        DocText(#"""
        These tests prove ordering against the modeled device contract. They do not prove a physical SSD honors flush, discard or forced unit access. Claims about real media require separate hardware evidence and must not be inferred from QEMU or memory-backed tests.
        """#)

        DocText("Kernel-profile and guest evidence").docHeading(1).tocID("kernel-profile-guest")

        DocText(#"""
        Embedded object checks compile TRFS, the journal, keys, encryption and block paths without allocation for aarch64, x64 and rv64. Strict-memory-safety checking marks explicit unsafe storage boundaries. Object audits reject unexpected runtime dependencies, unwind tables and disallowed register use. Passing these checks is necessary kernel-profile evidence but not proof of a linked or running kernel.
        """#)

        DocText(#"""
        CPU-AES guests compare instruction and portable ciphers on the processor, then format and mount encrypted volumes without a heap. Block guests run the encrypted volume through the real ring, scheduler and virtio-blk driver path on x64, aarch64 and rv64 emulated machines. They search the host disk for plaintext and use a plaintext control image to prove the search itself works. These remain device-model results.
        """#)

        DocText("Server filesystem evidence").docHeading(1).tocID("server-filesystem-evidence")

        DocText(#"""
        Writable FAT is checked against dosfstools and mtools: independent formatting, independent reading, fsck consistency and power cuts. Writable exFAT is checked against exfatprogs, a separate eager reader, random-model comparison, damage injection, power cuts and, where the machine supports it, an exfat-fuse interop mount. Missing tools produce skipped integration evidence, not passes; in-memory malformed-media tests still run.
        """#)

        DocText(#"""
        Host-folder tests exercise a real granted directory, atomic host rename modes, hard links, xattrs, allocation, clone-or-unsupported behaviour and server-originated watch batches. ServerVolume kernel tests use in-memory servers and real ring pairs to prove protocol validation, completion accounting, atomic append and watch delivery. Server file-memory tests prove version sharing, per-object exact outside invalidation, namespace-event retention, overflow coherence generations, old-mapping snapshot-like retention and generation-aware lookup cost that does not scan accumulated mapped versions. Neither test implies that the production process launcher has started a server.

        ZIP archive tests combine independently generated Python ZIP/zlib fixtures with hand-shaped damage. They cover stored members, dynamic/fixed/stored DEFLATE blocks, ZIP64 entry-count and release-transport spellings, CP437 and UTF-8 names, symlink target confinement, CRC failure, unsupported transforms, missing ZIP64 replacements, local/central disagreement, duplicate or colliding paths, media-independent indexed lookup and repeated-read cache behavior. One canonical stored ZIP64 release-shaped archive is also served through the real A.5 read-only server. ZIP CRC evidence is transport integrity only; it does not authenticate a release layout.

        9P network-volume tests use a wire-level in-memory protocol peer at the byte-frame boundary, not a mock of the volume API. They cover the doubled Twstat/Rstat size encoding, fid clone/open/clunk discipline, create and positional I/O under a small negotiated message size, directory scale, truthful base-dialect atomic-append refusal, terminal transport loss and the generic writable A.5 handler with exact shares. Dialect tests additionally negotiate 9P2000.L and prove `Tgetattr`, `Treaddir`, `Tlcreate`, `Tmkdir`, `Tlopen`, `Tsetattr`, `Trenameat`, `Tstatfs`, `Tfsync`, `Tlink`, `Tsymlink`, `Treadlink`, `Txattrwalk` and `Txattrcreate` at the frame boundary: server-positioned atomic append through the Linux append-open flag with oversized single-request input refused before a prefix, hard-link qid identity sharing without reusing opaque qid paths as local node numbers, exact-link unlink and rename rather than mutation through whichever alias first established the object fid, already published nodes surviving removal of their last name, usable ids acquired during enumeration, opaque symlink targets surviving rename with positional I/O and resize refusing the link object, exact xattr replacement under a multi-fragment staged write, the empty-attribute-list shape and truthful unsupported answers in the base dialect and for xattr removal, which the dialect cannot express. The hosted POSIX transport test uses a real socket pair and checks exact-byte reads and writes, zero-count input and end-of-stream failure; the interop mount then uses that same production descriptor transport over the independent server process pipes. `NinePInteropTests` then mounts the volume over the exact byte stream of `tools/ninep_ref.py`, a dependency-free second implementation of the 9P server side sharing no code with the Swift implementation, and exercises both dialects end to end through it: implementation diversity for wire interoperability inside the repository, in the same evidence class as the independent TRFS writer. Authenticated-record tests additionally run the volume over `NinePAuthenticatedTransport`, proving volume operation over the secure channel plus RFC 8439 record behavior, tamper/reorder/reflection/length/channel-binding failure and bounded scale. Reverse-direction server evidence runs `tools/ninep_client_ref.py`, a dependency-free second implementation of the 9P client side, over a real socket pair against the production `NinePServer` in both dialects: creation, positional I/O, resize, enumeration, hard links, symlinks, staged xattrs, exact-entry rename and removal, dot/dot-dot lineage, stale-fid replacement refusal, statfs and fsync share no client protocol code with Swift. They do not yet prove production TarwinNet endpoint composition. Virtio evidence now exercises the QEMU-shaped device boundary explicitly: mount-tag byte snapshots and generation instability, modern PCI capability discovery, feature negotiation, queue memory, MSI-X-before-enable ordering, doorbell calculation and MMIO queue installation are driven through the production helpers. A split-ring descriptor-memory device model then crosses the production client and volume through real IOVA-only descriptor chains for creation, large positional I/O, rename, xattrs and sync, with exact DMA-maintenance ordering, malformed request refusal, unread-frame serialization, missing/short completion termination, reply-length mismatch, writable overrun refusal and fixed per-transaction cost across session history. This is strong protocol and DMA-ownership evidence, but it remains short of booting a third-party virtio-9p server such as QEMU beneath a Tarwin guest.
        """#)

        DocText(#"""
        Virtio-fs evidence uses independent FUSE endpoints at the frame boundary rather than mocks of `WritableVolume`. A dedicated frame test proves the client places INIT's protocol payload only after the full 40-byte FUSE input header rather than overlapping the header's trailing padding word. XATTR input uses the interoperable eight-byte pre-extension fixed record because the client neither needs nor negotiates the optional 7.33 extension words. The endpoint enforces exact Linux FUSE 7.34 input and output shapes while implementing hard links, exact byte xattrs, rename modes, append handles, DAX mapping operations and reference accounting. Volume tests prove negotiated FUSE_MAX_PAGES splits positional writes at the page cap, refuses an atomic append that cannot fit one server operation, and is ignored when its flag was not negotiated. Volume tests prove server-originated invalidations invalidate size-bearing directory caches, latch one overflow batch for the A.5 watch service even when an ordinary operation consumed the notification, and stay unsupported without the notification queue. The generic writable-server ring tests prove a parked watch does not block ordinary operations, malformed or undersized watch shapes are distinct errors, overflow completes exactly once, and repeated generations retain fixed per-generation cost rather than scanning watch history. The production `FuseFileServer` composition test crosses the same real ring pair: a parked A.5 watch remains pending without outside evidence and completes with the exact overflow record when a virtio-fs entry invalidation arrives. Volume tests prove server-atomic append across an outside host write, refusal to compose a short append into a second interleavable write, successful no-op rename of visible or previously unseen hard links to one object, atomic exchange, A.5 directory type refusals before POSIX mutation, exact non-UTF-8 byte names, refusal of positional-write range overflow before opening a handle, special-host-object exclusion without reference leakage, unseen exact-name removal and rename with transient references, transient rename-preflight reference dropping, backing-level atomic rename-mode refusal mapping, regular-file-only hard-link validation, exact non-UTF-8 xattr names with bytewise-sorted list answers, duplicate-lookup FORGET behavior at scale, cache-ownership unwind when an unpublished request cannot be prepared, terminal fencing after failure and DESTROY session cleanup. DAX tests prove that volume-mediated mappings open a handle whose access matches the authorized memory access, publish exact file/window ranges while retaining the authorizing handle for the mapping lifetime, remove exact ranges and release that handle only after REMOVEMAPPING without path resolution, reject MAP_ALIGNMENT composition without window ownership, fall back when the server declines the feature, revoke CPU translations before DESTROY and send no invented DESTROY after device reset. Descriptor-level tests additionally prove ordinary/hiprio lane routing, queue-zero one-way DMA ownership, exact ordinary-chain completion, DAX CPU-window ordering and allocator probe cost that grows with tree height rather than fragment count. `FuseInteropTests` additionally mounts the production volume over the exact byte stream of `tools/fuse_ref.py`, a dependency-free second implementation of the FUSE server side sharing no code with Swift, and crosses namespace identity, positional I/O, append handles, exact xattr bytes, hard links, rename modes, fallocate hole/zero-range byte behavior without EOF movement, negotiated-alignment DAX setup/removal with window reuse, duplicate-reference FORGET traffic, statfs and sync end to end. These tests share no server implementation with the production volume, but they remain host memory and process-stream evidence: they do not prove virtiofsd behavior, machine BAR/CPU translation composition or a QEMU guest boot.
        """#)

        DocText("Scale discipline").docHeading(1).tocID("scale-discipline")

        DocText(#"""
        Scale benchmarks count operations against the resource that must not grow: sector reads for lookup as history grows, object operations beside large handle populations, cache fault and eviction cost beside large cached-page populations, server request counts beside large directories, media requests on multi-gibibyte removable volumes and transfer cost after many block commands and driver restarts. The contract is proportional work bounded by the operation or index path, never a scan of volume history.
        """#)

        DocText(#"""
        A benchmark that measures only wall time is not sufficient here. Counting reads, writes, requests, ring records, table visits or grants makes the complexity claim behavioral and portable. Benchmark thresholds are evidence guards rather than user-visible constants; they must not be rewritten as tests of exact tuning values.
        """#)

        DocText("Known boundary").docHeading(1).tocID("known-boundary")

        DocText(#"""
        The largest remaining gaps are composition gaps rather than excuses to weaken package semantics: physical storage controllers, real media flush behaviour, production key provisioning, native kernel composition, device-owner server launching and whole-system conformance. Documentation and tests must keep those gaps explicit. A host pass is never native hardware acceptance, and a guest device model is never proof of controller keyslots or physical power loss.
        """#)
    }
}
