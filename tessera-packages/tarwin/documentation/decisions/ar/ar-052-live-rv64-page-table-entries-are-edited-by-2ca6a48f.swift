import DocKit

/// DocKit conversion of `AR-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-052 — Live rv64 page-table entries are edited by the rules in LiveTableEdit.swift.…", path: "tarwin/decisions/ar/ar-052-live-rv64-page-table-entries-are-edited-by-2ca6a48f")
enum DecisionAR052LiveRv64PageTableEntriesAre2CA6A48F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Live rv64 page-table entries are edited by the rules in `LiveTableEdit.swift`. `rvEntryKind` classifies an entry as invalid, table or leaf and refuses reserved encodings (a table pointer at level 0 or with U, A, D, PBMT or N set, write and execute without read, the write-only shadow-stack encoding above level 0, a superpage frame not aligned to its size, NAPOT other than 64 KiB at level 0, bits 60:54). `rvLiveEdit` gives the order: a store over an invalid entry is the whole edit only with Svvptc and is followed by a fence without it; a leaf whose rights, accessed, dirty or software bits change is stored then fenced; a table, or a leaf whose frame, global bit, PBMT or NAPOT bit changes, is break-before-make, with a fourth step fencing the break away after the make on a hart without Svvptc. `rvLiveEditInvalidation` fences one address for a leaf or a level-0 entry and every address for a table or an invalid entry above level 0, with rs2 = x0 for the kernel half. `RvLiveEditSequence` yields the steps in order. A NAPOT translation's sixteen entries are each one sequence, all broken before any is made.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires that no hart can use a stale translation after an edit completes. The privileged architecture lets a hart cache any translation valid since the last covering fence and, without Svvptc, also the fact that an entry was invalid; it directs rs1 = x0 after a non-leaf entry changes, and rs2 = x0 for global mappings. Two cached translations of one address to different frames can only be excluded by passing through invalid with a fence. The same shape as AA-042 and AX-048 so the memory layer drives all three ports alike.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2396, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
