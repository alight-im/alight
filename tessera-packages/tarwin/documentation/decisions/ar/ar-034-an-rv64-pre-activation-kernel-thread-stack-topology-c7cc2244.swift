import DocKit

/// DocKit conversion of `AR-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-034 — An rv64 pre-activation kernel thread stack topology proof requires exactly six…", path: "tarwin/decisions/ar/ar-034-an-rv64-pre-activation-kernel-thread-stack-topology-c7cc2244")
enum DecisionAR034AnRv64PreActivationKernelThreadC7CC2244 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An rv64 pre-activation kernel thread stack topology proof requires exactly six contiguously backed writable non-executable PBMT=PMA 4 KiB data pages, one unmapped guard page immediately below them, and a separate nonempty page-aligned Zicfiss supervisor shadow-stack run of at most 1 MiB whose contiguous backing is disjoint in both address spaces and whose every leaf uses the dedicated write-only shadow encoding. The first supervisor SSP is the final qword of the shadow run, matching the one-entry initial continuation encoding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 fixes the rv64 kernel stack size and requires guard and shadow storage but does not define how composition proves their page-table shape before activation. Exact leaf comparison prevents ordinary writable memory or a user shadow leaf from being mistaken for supervisor control-flow state. The 1 MiB implementation bound mirrors the existing shadow-stack resource bound and gives the memory owner a fixed envelope without weakening the architectural minimum.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1549, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
