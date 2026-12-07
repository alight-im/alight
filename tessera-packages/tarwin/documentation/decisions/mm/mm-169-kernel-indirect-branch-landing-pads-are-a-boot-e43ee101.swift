import DocKit

/// DocKit conversion of `MM-169` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-169 — Kernel indirect-branch landing pads are a boot-validated sorted unique index.", path: "tarwin/decisions/mm/mm-169-kernel-indirect-branch-landing-pads-are-a-boot-e43ee101")
enum DecisionMM169KernelIndirectBranchLandingPadsAreE43EE101 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel indirect-branch landing pads are a boot-validated sorted unique index. Validation is the one linear input pass; every later target membership query is binary search with probe evidence, and writable memory remains unconditionally invalid regardless of table contents.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.14 requires BTI/IBT landing pads for kernel code while Tarwin’s performance rule forbids target validation cost proportional to unrelated kernel code. Sortedness is build metadata the boot composition can prove once, making a binary-search table exact without implicit allocation or per-query scanning.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1258, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
