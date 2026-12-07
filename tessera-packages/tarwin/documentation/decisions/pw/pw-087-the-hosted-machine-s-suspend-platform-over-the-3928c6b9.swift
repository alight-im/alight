import DocKit

/// DocKit conversion of `PW-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-087 — The hosted machine's suspend platform over the kernel's clocks is…", path: "tarwin/decisions/pw/pw-087-the-hosted-machine-s-suspend-platform-over-the-3928c6b9")
enum DecisionPW087TheHostedMachineSSuspendPlatform3928C6B9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted machine's suspend platform over the kernel's clocks is `HostedClockedSuspendPlatform` in the nested package `tarwin-power/hosted-clocks` (`TarwinPowerHostedClocks`): `HostedSuspendPlatform` for wake sources, devices and CPUs, tarwin-time's `HostedTimekeeper` for Boot time, the alarm and the sleep, and a `HostedSleepTimerTables` of the composition for the fold. It is made only over a timekeeper of the same machine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        tarwin-time's hosted package and tarwin-sched's are both folders named `hosted`, SwiftPM names a local package by its folder, and tarwin-sched's depends on `tarwin-power`, so the root package cannot depend on tarwin-time's. A timekeeper of another machine would convert the alarm with a counter the parked CPU does not run on.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1871, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
