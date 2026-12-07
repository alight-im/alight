import DocKit

/// DocKit conversion of `OB-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-036 — TARWIN-D0002 carries its cause in the detail word as a DriverRestartCause: driver…", path: "tarwin/decisions/ob/ob-036-tarwin-d0002-carries-its-cause-in-the-detail-cd101e46")
enum DecisionOB036TarwinD0002CarriesItsCauseInCD101E46 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TARWIN-D0002` carries its cause in the detail word as a `DriverRestartCause`: driver process terminated, DeviceKit watchdog declared it hung, or DMA fault. A driver-restart report without one of these cannot be constructed or parsed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 35 says driver restart is reported with cause. Section 19.6 names the first two triggers and `TARWIN-D0003` the third, so the cause set is closed and a causeless restart is refused at the reporting boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 426, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
