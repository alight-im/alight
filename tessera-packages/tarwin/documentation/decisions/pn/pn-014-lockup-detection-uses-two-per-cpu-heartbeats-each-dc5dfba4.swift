import DocKit

/// DocKit conversion of `PN-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-014 — Lockup detection uses two per-CPU heartbeats, each on the CPU's own cache line: the…", path: "tarwin/decisions/pn/pn-014-lockup-detection-uses-two-per-cpu-heartbeats-each-dc5dfba4")
enum DecisionPN014LockupDetectionUsesTwoPerCpuDC5DFBA4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lockup detection uses two per-CPU heartbeats, each on the CPU's own cache line: the scheduler stamps one at every scheduling decision, the timer interrupt stamps the other. The soft check runs from the CPU's own timer interrupt. The hard check runs from NMI or pseudo-NMI context on the CPU itself and, from each CPU's timer interrupt, against the next monitored CPU (found by a bitmap search).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2 item 2. A CPU that takes no interrupts cannot check itself from an interrupt; on hardware without a self-NMI source the neighbour is the only observer, and its panic delivers the NMI that captures the stalled CPU. Heartbeats are one relaxed store, and no check scans CPUs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2778, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
