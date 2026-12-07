import DocKit

/// DocKit conversion of `OB-126` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-126 — Counter evidence on rv64 is a bare-metal probe over the machine's own firmware, not a…", path: "tarwin/decisions/ob/ob-126-counter-evidence-on-rv64-is-a-bare-metal-cb0506c1")
enum DecisionOB126CounterEvidenceOnRv64IsACB0506C1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Counter evidence on rv64 is a bare-metal probe over the machine's own firmware, not a model: `tests/Rv64CounterProbe` boots one hart of QEMU's virt machine through firmware into supervisor mode, drives `RvPmuSupervisor` through the firmware performance-monitoring extension and checks cycle and instruction counts for system and thread sessions, no user-mode counting on a hart that never leaves supervisor mode, thread-session stopping, one sample a counter period and a stopped counter that does not count. A trap is reported with its cause, distinguishing missing machinery from a wrong count.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §28.3 requires the architectures' performance-monitoring units behind one protocol. rv64 splits ownership differently from aarch64: machine-mode firmware configures counters through SBI PMU while the supervisor reads counter CSRs. Only execution against the same firmware composition a device boots with proves delegation, CSR permission and overflow behaviour rather than a host model of them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 79, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
