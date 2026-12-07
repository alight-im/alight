import DocKit

/// DocKit conversion of `AX-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-032 — An x64 pre-activation kernel thread stack topology proof requires exactly six…", path: "tarwin/decisions/ax/ax-032-an-x64-pre-activation-kernel-thread-stack-topology-55271c76")
enum DecisionAX032AnX64PreActivationKernelThread55271C76 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An x64 pre-activation kernel thread stack topology proof requires exactly six contiguously backed writable non-executable write-back 4 KiB data pages, one unmapped guard page immediately below them, and a separate nonempty page-aligned supervisor shadow-stack run of at most 1 MiB whose contiguous backing is disjoint in both address spaces and whose every leaf uses the dedicated CET shadow encoding. The first-token address is the penultimate qword of the shadow run, leaving the final qword for the thread-entry return continuation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 fixes the x64 kernel stack size and requires guard and shadow storage but does not define how composition proves their page-table shape before activation. Exact leaf comparison is stronger than checking present/writable bits because a shadow page represented as ordinary read-only data, or a stack page represented as executable or device memory, is not interchangeable even though some access bits match. The 1 MiB implementation bound mirrors the existing x64 kernel-stack allocation validator and gives the memory owner a fixed resource envelope without weakening the architectural minimum.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1548, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
