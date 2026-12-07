import DocKit

/// DocKit conversion of `AR-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-030 — An rv64 per-CPU control block is initialized as one complete nine-word architectural…", path: "tarwin/decisions/ar/ar-030-an-rv64-per-cpu-control-block-is-initialized-555a20c6")
enum DecisionAR030AnRv64PerCpuControlBlock555A20C6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An rv64 per-CPU control block is initialized as one complete nine-word architectural publication before stvec or user execution is enabled: exception stack top, zero nesting, zeroed entry scratch/user-save slots, and the exception stack's nonzero canonical kernel-half supervisor SSP. The initializer validates the pinned block's 16-byte alignment and minimum extent, a 16-byte-aligned canonical exception stack top and an eight-byte-aligned canonical kernel SSP.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.4 makes rv64 kernel entry use the per-CPU block whose address is carried in tp, while the trap assembly consumes nine initial control words before any dispatcher can run. Initializing them as one validated write set prevents the first trap from mixing stale entry scratch with a new exception stack or shadow stack. The helper deliberately validates only architectural facts; backing-stack topology, Zicfiss page encoding and initial shadow memory require separate memory-composition proof.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1520, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
