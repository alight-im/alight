import DocKit

/// DocKit conversion of `AX-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-009 — x64 root activation encodes CR3 directly from the finished root, a 12-bit PCID and an…", path: "tarwin/decisions/ax/ax-009-x64-root-activation-encodes-cr3-directly-from-the-ef9807b0")
enum DecisionAX009X64RootActivationEncodesCr3DirectlyEF9807B0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 root activation encodes CR3 directly from the finished root, a 12-bit PCID and an explicit no-flush choice when PCIDE is enabled. Without PCIDE the PCID must be zero and no-flush false because CR3 low bits are legacy control/reserved fields and bit 63 reads as zero; Tarwin never uses legacy PWT/PCD table-cache modes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires PCIDs to avoid flushes on switches but does not choose the CR3 boundary. Making PCID enablement and no-flush explicit prevents a port fallback that silently flushes every switch or, worse, writes architecturally reserved bits on machines without PCIDE, while PCID allocation and shootdown policy remain in the memory composition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1325, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
