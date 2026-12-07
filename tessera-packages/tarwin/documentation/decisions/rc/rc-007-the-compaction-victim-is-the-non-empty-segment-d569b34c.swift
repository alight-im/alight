import DocKit

/// DocKit conversion of `RC-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-007 — The compaction victim is the non-empty segment with the lowest utilization, ties toward…", path: "tarwin/decisions/rc/rc-007-the-compaction-victim-is-the-non-empty-segment-d569b34c")
enum DecisionRC007TheCompactionVictimIsTheNonD569B34C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The compaction victim is the non-empty segment with the lowest utilization, ties toward the least recently victimized, then lowest index; segments being compacted or already swapped are never victims. Emptying the emptiest segment costs the fewest block moves per storage byte won, and the tie-break walks the pool instead of rewriting one segment forever.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.6 requires a background compactor without saying what it compacts. Utilization is the exact measure of what buying back a segment earns, since blocks of an emptying segment move into the fullest others.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2945, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
