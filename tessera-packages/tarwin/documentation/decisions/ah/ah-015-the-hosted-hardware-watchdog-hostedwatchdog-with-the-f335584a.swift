import DocKit

/// DocKit conversion of `AH-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-015 — The hosted hardware watchdog (HostedWatchdog, with the member shapes of…", path: "tarwin/decisions/ah/ah-015-the-hosted-hardware-watchdog-hostedwatchdog-with-the-f335584a")
enum DecisionAH015TheHostedHardwareWatchdogHostedwatchdogWithF335584A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted hardware watchdog (`HostedWatchdog`, with the member shapes of `PlatformWatchdog`) counts against the machine counter and needs no CPU to run. An expiry is a machine reset (AH-019): a warm reset with cause `watchdog` that halts every CPU, the one that observed it included, and is counted in `watchdogResetCount`. A machine that has reset arms nothing; its next boot does. `installWatchdog` describes the hardware (longest interval, whether it can be stopped, whether firmware owns it).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 30.2 item 1 requires that a kernel which stops scheduling is reset, and a counter-driven expiry is exact under the manual counter. The expiry is latched when the watchdog is next looked at, not checked at every delivery point, so an idle poll stays one atomic load.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2023, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
