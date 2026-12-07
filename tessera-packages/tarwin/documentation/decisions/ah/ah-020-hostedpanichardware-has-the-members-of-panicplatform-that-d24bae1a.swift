import DocKit

/// DocKit conversion of `AH-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-020 — HostedPanicHardware has the members of PanicPlatform that need only the machine…", path: "tarwin/decisions/ah/ah-020-hostedpanichardware-has-the-members-of-panicplatform-that-d24bae1a")
enum DecisionAH020HostedpanichardwareHasTheMembersOfPanicplatformD24BAE1A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedPanicHardware` has the members of `PanicPlatform` that need only the machine (`maskInterrupts`, `monotonicNow`, `relax`, `isOnline`, `extendWatchdog`, `requestStop(excluding:)`, `forceStop`, `reset`), with the same shapes and no import of tarwin-panic; the composition adds capture, log and record writer. `isOnline` is true for a CPU that has a host thread even after it is halted, and `reset` is a warm reset.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `PanicPlatform` documents `isOnline` as "online when the panic began", which a halted CPU was, and requires the reset to preserve the panic record region; the remaining members take tarwin-panic's own types, which a layer-zero port cannot name.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2028, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
