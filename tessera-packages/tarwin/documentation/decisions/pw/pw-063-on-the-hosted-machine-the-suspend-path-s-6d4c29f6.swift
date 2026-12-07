import DocKit

/// DocKit conversion of `PW-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-063 — On the hosted machine the suspend path's platform is HostedSuspendPlatform (product…", path: "tarwin/decisions/pw/pw-063-on-the-hosted-machine-the-suspend-path-s-6d4c29f6")
enum DecisionPW063OnTheHostedMachineTheSuspend6D4C29F6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On the hosted machine the suspend path's platform is `HostedSuspendPlatform` (product `TarwinPowerHosted`): tarwin-arch-hosted's `HostedSuspendHardware` for the CPUs, memory and the suspended idle, a `HostedWakeSources` for the wake sources, and the composition's `HostedDevicePower` for the plane. The wake sources are the machine's wake alarm and the lines the board names; a line is marked wake-capable when a suspend arms and unmarked when it disarms, and the machine's interrupt handler passes every interrupt to `HostedWakeSources.interrupt`, which signals the gate for the armed suspend only. A wake that is not an interrupt goes through `signal`, whose kick is the machine's `kickWake` on the suspending CPU. A wake plan of `.unavailable` does not idle.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.2 lists the wake sources and §26.1 the order; which value holds the armed token between the suspend path and an interrupt handler is not said. Marking lines only while armed keeps a wake line an ordinary device interrupt whenever the machine runs. Signalling from the interrupt handler, after the idle ended, is what the machine's hardware half expects (AH-022); the kick covers producers that are not interrupts on that CPU, so no wake can fall between the last gate check and the idle.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1847, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
