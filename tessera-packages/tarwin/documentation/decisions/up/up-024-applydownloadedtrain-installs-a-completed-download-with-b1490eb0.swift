import DocKit

/// DocKit conversion of `UP-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-024 — applyDownloadedTrain installs a completed download with installTrain (which verifies…", path: "tarwin/decisions/up/up-024-applydownloadedtrain-installs-a-completed-download-with-b1490eb0")
enum DecisionUP024ApplydownloadedtrainInstallsACompletedDownloadWithB1490EB0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `applyDownloadedTrain` installs a completed download with `installTrain` (which verifies the staged bytes again as a whole) and, when the path is live activation, activates the snapshot at once. A live activation refused with nothing changed leaves the train installed for the next boot; one that leaves a measurement without a mount reports that a reboot is required. Soft and full reboots are returned to the caller, because the termination deadline belongs to the lifecycle service (UP-010).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.2 makes activation part of the update service's work when the kernel is unchanged; §29.3 step 1 involves applications and so is not started from inside an install call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2110, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
