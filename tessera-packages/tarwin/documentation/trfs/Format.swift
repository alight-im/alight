import DocKit

/// Conceptual guide to the TRFS v1 on-disk format and recovery rules.
@DocPage(title: "TRFS on-disk format and recovery", path: "tarwin/trfs/format")
enum TrfsFormatGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        TRFS v1 is an authenticated append-only object graph. Every sector reference is a partition-relative sector number plus the SHA-256 of the exact plaintext sector. Nonempty references point backward in committed history. Readers authenticate before interpretation, so a corrupt reference cannot supply a prefix of a user page or be reinterpreted as a hole.
        """#)

        DocText("Anchors").docHeading(1).tocID("anchors")

        DocText(#"""
        Sectors zero and one alternate by generation parity. An anchor names the generation, first unused sector, volume size and head record reference, with a checksum over the fixed prefix. Blank anchors are ignored and checksum-invalid anchors are torn writes, but a checksum-valid anchor with the wrong magic, geometry, parity, high-water mark or reference shape is damage. Recovery never autoformats a volume with no valid anchor.
        """#)

        DocText(#"""
        The first-unused sector is append-only evidence. If the newer generation moves it backward, later allocation could overwrite data committed in the earlier snapshot, so the volume is malformed rather than being a choice between two valid heads. The mount owner serializes reads, writes and the one scratch page; concurrency is composition above this rule, not a relaxation inside it.
        """#)

        DocText("Publication").docHeading(1).tocID("publication")

        DocCode(#"""
        append data and metadata sectors
        flush those sectors to stable storage
        write the complete other anchor durably
        acknowledge the operation only after that durable anchor
        """#, language: "text")

        DocText(#"""
        A forced-unit-access anchor write is both write and flush where the device honestly states that operation. Otherwise the anchor is written and then flushed. Failure or uncertainty fences the writer until remount. A pre-publication crash can leak unreachable sectors; a post-publication crash cannot expose half of the transaction when the device honors flush. TRFS does not rely on 4 KiB sector atomicity.
        """#)

        DocText(#"""
        This ordering also defines `File.sync` on TRFS. Once a mutation call has returned, its data and metadata are already beneath a durable anchor; the volume has no transaction-scoped writeback left to commit. Sync therefore performs no second media flush. Kernel memory-object writeback is settled into ordinary transactions before sync is acknowledged, while reserved extents remain outside file durability because they are boot-scoped mutable media rather than file contents.
        """#)

        DocText("Records").docHeading(1).tocID("records")

        DocText(#"""
        Records are one sector and form the backward chain. Tag 1 is a directory entry or whiteout, tag 2 an inode, tag 3 a file page, tag 4 a truncate barrier and tag 5 a reserved extent. Object zero is invalid. A file or directory ID is the allocation index of its creation inode; clients never supply arbitrary IDs as authority.
        """#)

        DocText(#"""
        The newest matching record wins. A whiteout removes a name without removing the inode or data that open files still use. A truncate barrier suppresses older page mappings at and above its key while walking backward. Readers that do not understand tags 4 or 5 must reject them, because skipping either would invent data or allocation state.
        """#)

        DocText(#"""
        Names are exact byte strings of one to 255 bytes. Slash, control bytes below 32, `.` and `..` are invalid. Creation publishes inode and directory entry together. Moving a file or link publishes source whiteout and destination entry together. No-replace requires absence, replace can displace a file or link, and exchange swaps two file or link identities under one anchor. Directories have stricter move rules because replacing or exchanging a live directory is outside v1.
        """#)

        DocText("Symbolic links").docHeading(1).tocID("symbolic-links")

        DocText(#"""
        A symbolic link is one authenticated target sector holding one to 4,096 bytes of relative path plus zero padding. Components may be dot or dot-dot but may not be empty, absolute or control-bearing. Lookup reads links from one immutable snapshot, starts expansion in the containing directory, never ascends above the original Node, bounds the expanded path and follows at most forty links. Corruption is damage, never a missing target.
        """#)

        DocText("Index").docHeading(1).tocID("index")

        DocText(#"""
        Walking the whole chain for every lookup would make reads proportional to history. The writer therefore maintains a copy-on-write search tree of live state. The final record of a transaction names the tree root; earlier records of that transaction carry an empty index reference. A chain volume whose head has no index stays a chain volume even when written further, while an empty head starts an indexed history.
        """#)

        DocText(#"""
        Index entries order by object, tag and key. Directory names use the first eight bytes of the name hash as their key and probe forward through collisions, with gap markers preserving probe truth after removals. Directory inode entries carry parent and name key, so subtree moves and recursive removal are tree operations rather than chain scans. Enumeration is key order and carries no user-visible meaning.
        """#)

        DocText(#"""
        Nodes in a committed snapshot are immutable. Nodes allocated by the current transaction may be rewritten before commit because no committed anchor can reach them; failed transaction tail sectors are then reusable by the next transaction. Index references between nodes can therefore point forward in raw sector number, but bounded levels and authenticated shape prevent cycles. A checker validates the tree by replaying the chain and requiring exact equality.
        """#)

        DocText("Reserved extents").docHeading(1).tocID("reserved-extents")

        DocText(#"""
        Swap needs storage whose bytes change constantly but mean nothing after a boot. A regular file may reserve one contiguous extent taken from the unused end of the volume in the transaction that publishes tag 5. The sectors are not written, hashed, flushed per frame or included in file contents. The reservation is in every later snapshot as place and length only.
        """#)

        DocText(#"""
        Only the writable mount that opened the extent may perform extent I/O, and only inside its bounds. A read-only or measured mount refuses access. Later transactions allocate beyond the extent even after branching from an older root because the high-water mark is retained. A boot may discard the entire extent before first use; no snapshot ever depends on those bytes.
        """#)

        DocText("Snapshots, clone and capacity").docHeading(1).tocID("snapshots-clone-capacity")

        DocText(#"""
        Clone shares immutable file pages beneath two inode identities. A leading truncate barrier removes destination mappings logically, then live source mappings are copied into the transaction. The operation is one publication: the destination never exposes a mixed prefix. Writes after clone copy on write because committed pages are immutable.
        """#)

        DocText(#"""
        Version 1 does not recycle committed sectors. Capacity exhaustion is an error before publication and never destructive overwriting. Reclamation and compaction are future compatible only when every retained root remains readable; no present API may treat an unreachable sector as free while any snapshot can still name it.
        """#)
    }
}
