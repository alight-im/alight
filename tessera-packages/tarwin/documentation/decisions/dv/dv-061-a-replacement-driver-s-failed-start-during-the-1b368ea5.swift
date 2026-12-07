import DocKit

/// DocKit conversion of `DV-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-061 — A replacement driver's failed start during the restart path is another failure of the same candidate.", path: "tarwin/decisions/dv/dv-061-a-replacement-driver-s-failed-start-during-the-1b368ea5")
enum DecisionDV061AReplacementDriverSFailedStart1B368EA5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A replacement driver's failed `start` during the restart path is another failure of the same candidate. It consumes the same five-failures-in-ten-minutes budget, advances the same backoff ladder and `RestartInfo.count`, stops that failed instance, and remains in `Restarting`; it neither starts a new matching round nor resets the outage timestamp used for the eventual restart duration log. Exhaustion in this path is logged with cause `startFailure` while a later successful restart keeps the original crash/hang cause and measures from the original failure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.5 requires a replacement to be started after crash or hang and limits repeated failures, but does not say what happens when that replacement itself fails before reaching Running. Treating the failed replacement as success would violate restart transparency and treating it as a new candidate would bypass the budget; counting it as the same candidate's next failure is the only reading that preserves both the backoff ladder and the five-failure bound. The service outage still began at the original failure, so measuring from a later launch attempt would underreport the section 8.5/§21 duration.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1169, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
