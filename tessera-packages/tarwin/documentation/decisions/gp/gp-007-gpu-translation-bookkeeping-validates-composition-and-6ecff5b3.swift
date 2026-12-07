import DocKit

/// DocKit conversion of `GP-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-007 — GPU translation bookkeeping validates composition and memory lifetime while device…", path: "tarwin/decisions/gp/gp-007-gpu-translation-bookkeeping-validates-composition-and-6ecff5b3")
enum DecisionGP007GpuTranslationBookkeepingValidatesCompositionAnd6ECFF5B3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        GPU translation bookkeeping validates composition and memory lifetime while device translation remains driver-owned. Each fixed GpuAddressSpace table is bound to process, context, device and slot epoch; mappings require trusted geometry, a charged process allocation, exact system DMA backing or registered device-local object, page-aligned non-overlapping GPU ranges and non-writable-executable access. Hardware invalidation must complete before exact unmap or drain removes bookkeeping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 22.1 makes process GPU address spaces driver-owned, but the kernel still must prevent backing reuse before device access ends and enforce the memory-security invariants of sections 7 and 25. The spec does not define the boundary between driver page-table ownership and kernel lifetime validation. Fixed intrusive AVL storage keeps lookup, insertion, exact removal and overlap checks logarithmic in live translations of that one space without allocation or scans; callbacks keep hardware invalidation outside the portable profile.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1280, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
