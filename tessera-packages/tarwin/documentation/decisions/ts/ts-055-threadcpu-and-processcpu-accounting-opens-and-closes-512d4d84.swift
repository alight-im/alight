import DocKit

/// DocKit conversion of `TS-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-055 — ThreadCpu and ProcessCpu accounting opens and closes inside the machine-context switch…", path: "tarwin/decisions/ts/ts-055-threadcpu-and-processcpu-accounting-opens-and-closes-512d4d84")
enum DecisionTS055ThreadcpuAndProcesscpuAccountingOpensAnd512D4D84 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ThreadCpu and ProcessCpu accounting opens and closes inside the machine-context switch: end immediately before the outgoing frame save and begin immediately after the incoming frame restore. Hooks carry both the executing architectural thread and the scheduling-context charging thread; during synchronous-IPC donation the server is executing while the caller is charged. Idle has no run, and the save/restore pivot itself is kernel switch overhead rather than either thread's consumed CPU time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §17.1 requires exact thread/process CPU clocks and §12.5 requires donated service to be charged to the caller, but does not place the accounting boundary inside a context switch. An observer after restore cannot reconstruct the donor or avoid a gap/double charge; making the boundary part of the machine switch preserves the exact executing/charging pair. The brief frame pivot belongs to the kernel rather than to a user process because neither thread's machine context is live then.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1183, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
