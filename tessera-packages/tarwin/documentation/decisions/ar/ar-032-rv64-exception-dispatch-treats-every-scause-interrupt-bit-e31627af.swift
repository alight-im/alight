import DocKit

/// DocKit conversion of `AR-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-032 — rv64 exception dispatch treats every scause interrupt-bit cause as an interrupt and…", path: "tarwin/decisions/ar/ar-032-rv64-exception-dispatch-treats-every-scause-interrupt-bit-e31627af")
enum DecisionAR032Rv64ExceptionDispatchTreatsEveryScauseE31627AF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 exception dispatch treats every scause interrupt-bit cause as an interrupt and hardware-error cause 19 as machine-check evidence independent of origin. Environment call from U is a system call only with a user-origin frame; impossible environment-call causes from other privilege modes fail closed. User instruction/load/store page faults become instruction or data aborts, access faults become the distinct memory-access kind, software-check stval type 2 is forward-edge control flow and type 3 backward-edge shadow stack. A kernel-origin load or store page fault is recoverable only when sepc exactly matches a published user-copy access label; access faults, instruction page faults and all other kernel synchronous causes panic.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.4 requires exact user/kernel fault separation but does not assign rv64 cause-level dispositions. RISC-V separates translation page faults from physical access faults architecturally, so collapsing both into a demand-page/user-memory fault would hide device or physical-memory failure evidence. The exact access-label sepc match is necessary and sufficient for copy recovery; extending it to access faults would convert machine or page-table corruption into a false user-copy failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1537, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
