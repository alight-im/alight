import DocKit

/// DocKit conversion of `AR-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-028 — An rv64 supervisor shadow-stack page is published only through a dedicated…", path: "tarwin/decisions/ar/ar-028-an-rv64-supervisor-shadow-stack-page-is-published-c1d14574")
enum DecisionAR028AnRv64SupervisorShadowStackPageC1D14574 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An rv64 supervisor shadow-stack page is published only through a dedicated kernel-template insertion whose leaf is Valid with R=0, W=1, X=0 and U=0. Initial kernel-thread shadow state is one prepared final qword: the SSP passed to machine-context initialization is the last eight bytes of the shadow allocation and that word holds the thread-entry continuation consumed by the first context switch. Publication is done by machine-context initialization (AR-058) and uses `ssamoswap.d`, never an ordinary store, because Zicfiss write-only memory rejects ordinary stores even for the supervisor. Kernel thread and exception stack allocations are exactly one 4 KiB guard, 24 KiB of ordinary stack and a whole-page shadow allocation beside them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 requires a Zicfiss shadow stack beside every rv64 kernel and interrupt stack but does not define its page-table encoding or first-thread state. Ordinary kernel insertion cannot expose the write-only encoding without creating an ambiguous writable-data shape, and an ordinary store cannot initialize the memory. Using the architectural atomic shadow-store primitive keeps the dedicated encoding complete while avoiding transient control-flow writes through data permissions. A single primed return continuation is the exact state the context-switch primitive consumes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1514, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
