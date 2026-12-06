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

        DocText("Atomic append and data movement").docHeading(1).tocID("atomic-append-data")

        DocText(#"""
        Offset `UInt64.max` is the server-atomic append position. Scatter buffers and memory-object input are first gathered into the mount's contiguous bounce storage and then sent as one write whose offset remains the sentinel. An append too large for that single atomic request fails before the server is asked, so no prefix publishes and no other append can interleave.
        """#)

        DocText(#"""
        Server file data is cached in memory objects. Because A.5 has no snapshot operation, an uncached fault shows the file as the server has it then. Writeback never extends the file beyond its current server-reported end, while File calls flush written mappings before mutation. This is the strongest truthful behaviour the wire supports and is documented rather than hidden as TRFS snapshot semantics.
        """#)

        DocText("Server-originated watches").docHeading(1).tocID("server-watches")

        DocText(#"""
        A server with outside knowledge of changes may offer one volume-wide long-poll `watch` request over a dedicated stage. Minting the first kernel Watch arms it lazily. Event records are validated before delivery; malformed bytes end the volume, an overflow record asks watches to rescan, and unsupported or empty completion merely ends the optional service.
        """#)

        DocText(#"""
        Because the wire does not provide a parent chain for arbitrary outside events, recursive watches rescan unless the implementation can prove exact ancestry. Correctness prefers rescan over invented precision. A server with nothing outside kernel mediation to report answers unsupported once, as FAT and exFAT normally do when they own the medium exclusively.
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
        """#)
    }
}
