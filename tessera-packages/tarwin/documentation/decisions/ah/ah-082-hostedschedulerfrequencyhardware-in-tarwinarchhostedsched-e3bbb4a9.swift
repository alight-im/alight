import DocKit

/// DocKit conversion of `AH-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-082 — HostedSchedulerFrequencyHardware (in TarwinArchHostedSched) is tarwin-sched's…", path: "tarwin/decisions/ah/ah-082-hostedschedulerfrequencyhardware-in-tarwinarchhostedsched-e3bbb4a9")
enum DecisionAH082HostedschedulerfrequencyhardwareInTarwinarchhostedschedE3BBB4A9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedSchedulerFrequencyHardware` (in `TarwinArchHostedSched`) is tarwin-sched's `SchedulerFrequencyHardware` over the hosted cluster frequency model: `requestFrequency(cluster:hz:now:)` forwards to the machine and an accepted point yields the machine's exact effective time, while any refusal — a cluster the machine does not have, a rate no point offers — is the protocol's `nil`, because the hardware protocol has no richer refusal channel and the control loop treats a no-answer as try-no-further. `HostedInterruptMask` conforms to the preemption measurement's `PreemptionMaskSource` by declaration alone: the mask token already is the CPU's complete prior mask state, which is exactly what the measurement needs to nest and restore.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.9 specifies the frequency control loop and the preemption measurement against hardware protocols but does not say how a refusal surfaces or what a mask token holds; the hosted port takes the machine's model as the hardware truth, so the tests assert observable agreement — an accepted point delivered exactly at its latency, a held point never re-asked, a thermal ceiling capping or reporting unmet, and a lock hold measured as a window whose edges are the machine's real mask transitions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2008, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
