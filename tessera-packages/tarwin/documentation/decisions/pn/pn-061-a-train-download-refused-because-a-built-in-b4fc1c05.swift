import DocKit

/// DocKit conversion of `PN-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-061 — A train download refused because a built-in device's required driver falls outside the…", path: "tarwin/decisions/pn/pn-061-a-train-download-refused-because-a-built-in-b4fc1c05")
enum DecisionPN061ATrainDownloadRefusedBecauseAB4FC1C05 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A train download refused because a built-in device's required driver falls outside the train's Driver API window (`TrainDownloadRefusal.driverBlocks`, tarwin-update UP-053) is reported on the recovery link as download reason 11 and names no artifact. The fixed-width `RecoveryReason` does not carry the driver; the install-time refusal remains class 4 code 5 as before.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-053 added a download-time refusal recovery's total reason mapping had no value for. A distinct reason keeps a driver-blocked train from being misreported as staging damage or transport damage; the recovery wire already had no driver identity, so the device-local associated value is not compressed into the artifact field.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2825, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
