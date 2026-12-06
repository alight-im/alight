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

        DocText("9P network volumes").docHeading(1).tocID("ninep-network-volumes")

        DocText(#"""
        Network filesystems are user-space filesystem servers too, not kernel exceptions. The 9P volume implementation in `TarwinNetFS` attaches one authenticated byte stream chosen by its host process, offers 9P2000.L and accepts the server's selected 9P2000.L or base-9P2000 dialect before exposing the remote tree as volume-local A.5 nodes. The kernel still performs one-component lookup and capability checks; the network peer never sees a Tarwin path, process capability or namespace authority.
        """#)

        DocText(#"""
        9P fids are protocol capabilities with strict state rules. Attached and walked fids are kept unopened so they can be walked again; data operations clone one with a zero-component walk, open the clone and clunk it after the operation. Create consumes a cloned directory fid because base 9P creates in place, after which the volume reacquires the normal unopened representation. Base `Tremove` likewise consumes its fid even when removal fails, so the implementation never sends a second clunk for it. Enumeration acquires an unopened child fid before publishing the child as an A.5 node, so a directory answer never contains a dangling qid number. This prevents a local optimization from turning one A.5 node operation into corrupted state for another.
        """#)

        DocText(#"""
        Qid paths are server object-identity keys, not safe local node numbers. Zero is a valid qid path and a server may use values that collide with any synthetic local scheme, so the volume allocates A.5 ids independently and deduplicates objects through a qid-keyed map. Hard links then share file contents and node identity without confusing distinct directory entries. Mutations that act on one link name that exact entry: 9P2000.L removal is `Tunlinkat` and rename is `Trenameat` even within one directory, never `Tremove`/`Trename` through whichever alias first established the object fid. Removing a name does not invalidate a node the volume already published; the surviving fid keeps the open object usable after unlink, matching the A.5 inode rule.
        """#)

        DocText(#"""
        The implementation distinguishes what the negotiated dialect can express from what it cannot. Under 9P2000.L, attributes use `Tgetattr`, enumeration uses `Treaddir`, resize uses `Tsetattr`, directories use `Tmkdir`, files use `Tlcreate`, exact-entry rename uses `Trenameat`, capacity uses `Tstatfs`, sync uses `Tfsync`, hard links use `Tlink`, symbolic links use `Tsymlink`/`Treadlink` and extended attributes use `Txattrwalk` reads and staged `Txattrcreate` write streams; Linux errno replies map to exact A.5 statuses. A hard-linked name resolves to the same A.5 node identity because qid paths are stable object identities, symbolic-link targets stay opaque bytes the volume never resolves or opens (positional I/O and resize reject the link object rather than following those bytes), and an attribute is published only when exactly its declared byte count arrived before the clunk, so a partial value can never become visible. Because 9P2000.L has no remove-xattr transaction, attribute removal stays unsupported rather than being emulated by rewriting sibling attributes. Under base 9P2000 the volume keeps the honest smaller surface: reads, positional writes, create, remove, stat-record enumeration and same-directory no-replace metadata rename are real protocol operations, while statfs, fsync, cross-directory rename, replacing rename, links, symlink creation and xattrs stay unsupported rather than emulated with a copy/delete window, invented capacity or a false durability claim.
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
        The server implements strict fid state rather than translating paths: attach creates the root fid, walks keep exact parent/name lineage for entry mutation, zero-component walks clone, create consumes the parent fid into the new open object, xattr write fids apply only an exactly complete byte stream at clunk, and base removal clunks even on failure. Qid paths are volume-local object ids and qid versions are mutation generations under the server's exclusive ownership of the volume. Directory byte streams are cached by namespace generation and bounded across directories, so positioned reads of a large directory do not rescan every entry for every fragment while every namespace mutation invalidates stale ordering.
        """#)

        DocText(#"""
        Dialect support is truthful rather than emulated. Base 9P2000 serves version, attach, walk, open/create, read/write, clunk/remove, stat, same-directory metadata rename, resize and no-touch sync; operations the dialect cannot express are unsupported. 9P2000.L serves Linux open/create/mkdir, statfs, getattr/setattr-size, readdir, fsync, replacement and cross-directory rename, unlinkat, hard links, symlinks and xattr streams. Backing volume errors map to Linux errno in that dialect and to exact string errors in base 9P. Timestamps and permission mutation are not invented because `WritableVolume` carries no such truthful metadata.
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
