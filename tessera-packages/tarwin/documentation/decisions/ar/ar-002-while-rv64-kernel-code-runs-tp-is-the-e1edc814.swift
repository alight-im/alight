import DocKit

/// DocKit conversion of `AR-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-002 — While rv64 kernel code runs, tp is the per-CPU base and sscratch is zero.", path: "tarwin/decisions/ar/ar-002-while-rv64-kernel-code-runs-tp-is-the-e1edc814")
enum DecisionAR002WhileRv64KernelCodeRunsTpE1EDC814 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        While rv64 kernel code runs, `tp` is the per-CPU base and `sscratch` is zero. Before user execution `sscratch` is the same per-CPU base; trap entry swaps it into `tp`, records user `tp` in the frame, clears `sscratch`, and user return reloads user `tp` directly from the frame.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8 fixes the per-CPU discipline but not the nested-kernel invariant. Clearing `sscratch` in the kernel distinguishes user entries from nested supervisor traps without relying on a user-controlled zero value.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1314, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
