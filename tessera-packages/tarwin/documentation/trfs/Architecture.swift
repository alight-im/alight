import DocKit

/// Conceptual architecture of the TRFS package and its composition boundary.
@DocPage(title: "TRFS architecture", path: "tarwin/trfs/architecture")
enum TrfsArchitecture {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        TRFS is built as a stack of narrow ownership boundaries. Each layer receives exactly the authority it needs and exposes a stronger fact upward. The design is deliberately allocation-free in the kernel profile: caller-pinned slabs, pages and scratch storage are owned by one object at a time, while unsafe operations are concentrated at media, DMA and memory-copy edges with explicit invariants.
        """#)

        DocText("Media and publication").docHeading(1).tocID("media-publication")

        DocText(#"""
        `TrfsMedia` is the bottom of the format. It reads and writes whole 4 KiB sectors, flushes, writes one durable anchor sector and optionally discards free sectors. It does not know about files, keys or hashes beyond the anchor and reference digest rule. A correct implementation returns from a data transfer only after terminal DMA retirement; a short or uncertain completion is never upgraded by retry.
        """#)

        DocText(#"""
        Publication is the filesystem's only commit rule. New data and metadata are appended, flushed and then named by one complete alternate anchor written durably. An uncertain publication fences the writer. Mount reads both anchors, ignores blank or checksum-torn anchors, rejects checksum-valid malformed anchors and selects the newer valid generation only if the append-only high-water mark did not move backward. The record chain remains the history; the index is a copy-on-write accelerator whose answer must equal that history.
        """#)

        DocText(#"""
        `TRFSJournal` packages that publication substrate independently of namespace records. It exists so conformance and composition can exercise recovery, committed-sector admission, reserved-extent mutation and writer fencing without linking the entire namespace implementation. It is not a write-ahead log and does not add a second commit protocol.
        """#)

        DocText("Records, index and snapshots").docHeading(1).tocID("records-index-snapshots")

        DocText(#"""
        A metadata record is one authenticated sector. Directory entries, inode facts, page mappings, truncate barriers and reserved extents are records; the newest live record wins. Objects are never renumbered and committed sectors are never rewritten, so an open File can remain valid after unlink. A truncate barrier is explicit because sparse logical removal must not scan the whole address space and must not alter old snapshots.
        """#)

        DocText(#"""
        The index is a copy-on-write search tree rooted by the final record of a transaction. It carries live directory entries, inode facts, page mappings and reservations in key order. Nodes shared with a committed snapshot are never changed; nodes written inside the current uncommitted transaction may be revised in place because no anchor can yet name them. Readers validate hash, level, ordering and bounds before use. Damage fails the operation rather than becoming absence.
        """#)

        DocText(#"""
        A snapshot is an immutable head reference scoped to one volume. Branching republishes a retained root under a new anchor and keeps the high-water mark, so old readers keep their exact contents while allocation still moves forward. TRFS v1 does not reclaim committed sectors. That is a capacity rule, not permission to overwrite or recycle through a side channel.
        """#)

        DocText("Namespace enforcement").docHeading(1).tocID("namespace-enforcement")

        DocText(#"""
        `TrfsNamespace` is the payload enforcement boundary beneath kernel handle tables. A Node payload binds volume, mount incarnation, object ID and rights. Lookup starts only at an authorized Node, requested rights are capped by the starting handle, descent requires Traverse and symlink expansion remains inside the starting capability. A File is nameless and cannot be converted back into a Node.
        """#)

        DocText(#"""
        Namespace mutations are transactions. Creation publishes inode and name together, symbolic-link creation publishes target, inode and name together, file data writes publish their whole range under one anchor, and rename or unlink publishes all required namespace records before the same anchor. Rights are checked before media is touched, and I/O or integrity failure is never treated as a missing object that would authorize creation.
        """#)

        DocText("Memory, locks and watches").docHeading(1).tocID("memory-locks-watches")

        DocText(#"""
        `TrfsFilePager` joins immutable snapshot data to the memory manager. A mapped version is keyed by object, generation and mount binding rather than by digest alone, preventing an old writer from reviving after a branch or uncertain flush. Writable leases are exclusive, dirty frames are not evicted before successful writeback, and File calls flush affected mappings before changing the file.
        """#)

        DocText(#"""
        Byte-range locks belong to an individual File handle, not to a process or inode. Overlaps split canonically, waiters are promoted in ticket order and close or cancellation destroys exactly that owner's state. Watches are confined by the Node they were minted from; recursive watches require traversal rights and never report outside the subtree they are authorized to observe.
        """#)

        DocText("Keys and block devices").docHeading(1).tocID("keys-block-devices")

        DocText(#"""
        Encrypted volumes sit above a trusted transform. `TRFSKeys` derives the media binding from a nonexportable kernel key object for the exact partition, geometry and epoch, expanding schedules directly into pinned cipher state. Software XTS keeps plaintext out of driver DMA: only a disjoint ciphertext staging span is granted. Inline encryption is admissible only when the controller contract proves hardware-wrapped-key isolation; otherwise software XTS remains the path.
        """#)

        DocText(#"""
        `TRFSBlock` joins the volume to a block queue and ring pair. Several kernel threads may have commands outstanding, but the driver sees only ring records and DMA grants. Restart retires old grants and replays unfinished commands on a fresh epoch; removal completes everything as removed. QoS is stamped from the authenticated issuer at submission rather than being a driver hint.
        """#)

        DocText("Server filesystems").docHeading(1).tocID("server-filesystems")

        DocText(#"""
        Other filesystems are user-space servers behind the Appendix A.5 ring protocol. `ServerVolume` is the kernel client, `ServerNamespace` applies the same rights rules before a request is made, and `MountedLookup` keeps path confinement in the kernel by asking for one name at a time. FAT, exFAT, archive views and host folders are formats behind that boundary; they are not canonical TRFS and do not alter the native disk format.
        """#)
    }
}
