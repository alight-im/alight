import DocKit

/// DocKit conversion of `QE-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-010 — The composed kernel's stages before processors are evidence of progress, not…", path: "tarwin/decisions/qe/qe-010-the-composed-kernel-s-stages-before-processors-are-93daf268")
enum DecisionQE010TheComposedKernelSStagesBefore93DAF268 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The composed kernel's stages before `processors` are evidence of progress, not completion: `physical` and `virtual` leave `kernel-entry` reached with boundary `kernel-bootstrap`; `established` through `heap` leave `kernel-bootstrap` reached with boundary `kernel-core` and a stage-specific reason. The composition's `processors` stage still has boundary `kernel-core`, reason `chain-ends`, because no boot-critical driver or early process starts after it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `kernel-core` is section 6.1's boot-critical drivers, memory and scheduler together; memory, scheduling or the heap alone does not reach it. The last stage the composition implements is the one whose boundary is `chain-ends`, so a kernel that stops short of it is told apart.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2316, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
