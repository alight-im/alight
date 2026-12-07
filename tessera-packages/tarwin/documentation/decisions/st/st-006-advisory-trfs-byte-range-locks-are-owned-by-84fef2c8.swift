import DocKit

/// DocKit conversion of `ST-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-006 — Advisory TRFS byte-range locks are owned by the individual File handle identity…", path: "tarwin/decisions/st/st-006-advisory-trfs-byte-range-locks-are-owned-by-84fef2c8")
enum DecisionST006AdvisoryTrfsByteRangeLocksAre84FEF2C8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Advisory TRFS byte-range locks are owned by the individual File handle identity supplied to the serialized lock table, not by a process or the underlying inode. A lock overlays the owner's existing coverage (splitting and replacing modes); unlock overlays absence; close releases that owner's locks and discards its still-pending tickets. Waiting promotion is ticket ordered but may skip a conflicting earlier range for a later nonconflicting one. Fixed-slab exhaustion fails atomically.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera requires locks owned by the File handle, length zero through EOF, completion on acquisition and cancellation as the deadline, but does not specify the canonical partial-overlay behavior needed to implement overlapping ranges without process identity. This is the standard byte-range overlay semantics narrowed to the handle-owner rule. Atomic failure is required because fixed kernel storage cannot partially apply an unlock; ordered promotion avoids starvation of the oldest waiter without forcing unrelated nonconflicting ranges behind it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1364, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
