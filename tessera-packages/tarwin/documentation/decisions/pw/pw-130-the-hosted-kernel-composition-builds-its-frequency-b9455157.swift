import DocKit

/// DocKit conversion of `PW-130` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-130 — The hosted kernel composition builds its frequency hardware as HostedFrequencyActuator…", path: "tarwin/decisions/pw/pw-130-the-hosted-kernel-composition-builds-its-frequency-b9455157")
enum DecisionPW130TheHostedKernelCompositionBuildsItsB9455157 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted kernel composition builds its frequency hardware as `HostedFrequencyActuator` once the hosted machine's clusters and performance request registers are installed. The object owns the pinned cluster, CPU-cluster, control-point and actuator-control memory; `HostedFrequencyRequestPort` adapts the machine's calling-CPU register write to `PerformanceRequestPort`, and `HostedFrequencyActuatorCPUs` answers the current CPU and prompts another with the machine's reschedule interrupt. A cluster the machine says has no request register keeps its cluster number but assigns no CPUs to the actuator, so driven clusters are never renumbered and an undriven cluster refuses every request.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.7 rule 1 and 26.4 rule 1 require the scheduler's chosen operating point to reach real frequency hardware. PW-097 to PW-100 built the target-independent actuator and architecture ports, and the hosted machine already models the per-CPU or shared request registers, but no owned composition joined them. The tables must be pinned because `ClusterFrequencyActuator` is non-allocating and reads them under the scheduler lock; boot constructs them once from the same firmware description the machine holds. Leaving registerless clusters out of the table would renumber later clusters and make the scheduler address the wrong hardware, while assigning their CPUs would report a request as pending against hardware that does not exist.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Having tarwin-arch-hosted conform its register object to tarwin-power's protocol (rejected: the architecture package is below power and cannot depend on it). Copying the machine's frequency model into tarwin-power (rejected: two owners would disagree about transition latency, coordination and register loss). Renumbering only driven clusters (rejected: firmware, scheduler and machine cluster identifiers would diverge).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3101, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
