import DocKit

/// DocKit conversion of `PW-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-023 — Battery usage reporting samples every open energy account at one Boot-time instant…", path: "tarwin/decisions/pw/pw-023-battery-usage-reporting-samples-every-open-energy-account-e6ce8d00")
enum DecisionPW023BatteryUsageReportingSamplesEveryOpenE6CE8D00 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Battery usage reporting samples every open energy account at one Boot-time instant through an intrusive open-account list. Each row carries the process account slot supplied by the kernel composition plus its generationed account token; rows whose accounting cannot be settled are counted as unavailable rather than exported as zero energy. Closing after final export unlinks the account, so reporting cost follows live processes rather than fixed capacity or recycled history.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.5 requires the power service to expose per-process energy for battery usage reporting, but does not specify how the service enumerates kernel accounts. A scan of fixed capacity would violate the kernel's scaling rule and per-account-only sampling cannot produce a consistent system report; the live-account index gives bounded proportional work while the unavailable count prevents incomplete input from being misrepresented as low usage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1807, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
