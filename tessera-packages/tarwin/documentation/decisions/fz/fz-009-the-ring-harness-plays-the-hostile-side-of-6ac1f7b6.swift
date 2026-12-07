import DocKit

/// DocKit conversion of `FZ-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-009 — The ring harness plays the hostile side of an Appendix A.4 ring: between kernel steps…", path: "tarwin/decisions/fz/fz-009-the-ring-harness-plays-the-hostile-side-of-6ac1f7b6")
enum DecisionFZ009TheRingHarnessPlaysTheHostile6AC1F7B6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The ring harness plays the hostile side of an Appendix A.4 ring: between kernel steps it rewrites the header, both cursors, the idle words and the records. It keeps its own account of the kernel's position and the last peer cursor accepted, and requires that a peer cursor that runs backwards, passes what was produced, or runs more than one ring ahead is refused from then on. The mapping is snapshotted around every kernel step, between guard words, so any write outside the kernel's cursor, idle word and record slot is a failure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.3 requires the kernel to treat ring memory as untrusted on every read; the existing ring fuzzer covers attach and single cursor mutations, and this adds sequences of interleaved hostile writes and the write-set check.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2355, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
