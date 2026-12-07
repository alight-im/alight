import DocKit

/// DocKit conversion of `AX-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-027 — An x64 per-CPU control block is initialized as one complete six-word architectural…", path: "tarwin/decisions/ax/ax-027-an-x64-per-cpu-control-block-is-initialized-c2e54691")
enum DecisionAX027AnX64PerCpuControlBlockC2E54691 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An x64 per-CPU control block is initialized as one complete six-word architectural publication before GS base, the IDT or SYSCALL is enabled: exception stack top, zero exception nesting, syscall stack top, zero user-stack scratch, and Tarwin's fixed user SS/CS selectors. The initializer validates the pinned block's 64-byte alignment and minimum extent, 16-byte-aligned canonical kernel-half stack tops, and rejects partial or lower-half facts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.4 makes GS base the x64 per-CPU boundary, while the entry assembly consumes six initial control words before any dispatcher can run. Initializing them as one validated write set prevents a vector or syscall from observing a mixture of stale scratch and a new stack. The helper deliberately validates only architectural facts; backing-stack topology and page-table ownership require separate memory-composition proof.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1519, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
