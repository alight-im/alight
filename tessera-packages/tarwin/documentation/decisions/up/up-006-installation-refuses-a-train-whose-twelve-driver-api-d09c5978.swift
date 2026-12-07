import DocKit

/// DocKit conversion of `UP-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-006 — Installation refuses a train whose twelve Driver API versions exclude the version of…", path: "tarwin/decisions/up/up-006-installation-refuses-a-train-whose-twelve-driver-api-d09c5978")
enum DecisionUP006InstallationRefusesATrainWhoseTwelveD09C5978 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Installation refuses a train whose twelve Driver API versions exclude the version of any driver a built-in device requires and reports the first such driver. The window is the twelve `YY.M` versions ending with the train's month and never extends before 26.11.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §19.2 states the refusal; Tarwin §33.3 states the window.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2092, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
