import DocKit

/// DocKit conversion of `FZ-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-041 — The dirty-bitmap target treats dirty-log geometry and the VM owner's callbacks as hostile input.", path: "tarwin/decisions/fz/fz-041-the-dirty-bitmap-target-treats-dirty-log-geometry-1ab4f3f1")
enum DecisionFZ041TheDirtyBitmapTargetTreatsDirty1AB4F3F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `dirty-bitmap` target treats dirty-log geometry and the VM owner's callbacks as hostile input. Bitmap ranges may overflow the address space, page intervals may be empty or cross many words, collection may face arbitrary indexes and re-arm or emission failure, and a write retry may face failure at detach, either invalidate or install. The oracle independently predicts acceptance, exact bitmap-word access order, exact emitted indexes and bits, and the extent phase left by a failed write-trap release. Input interval lengths are bounded at 512 pages because a larger valid interval is represented by a proportionally larger bitmap; overflow and boundary geometry remain unbounded inputs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 permits a bitmap dirty log and section 34.1 requires invalid-argument coverage, but does not fix callback order or the state left by a failed shootdown. Those details determine whether dirty data can be lost: clearing before a failed emission would lose pages, while resuming after a half-completed write-trap release would let stores escape logging. Bounding only the valid interval length keeps each execution independent of guest size without excusing overflow arithmetic. Tests `DirtyBitmapFuzzTests`; target `tarwin-fuzz --target dirty-bitmap`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2889, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
