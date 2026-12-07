import DocKit

/// DocKit conversion of `UP-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-057 — A publication written over another first withdraws every train manifest and every…", path: "tarwin/decisions/up/up-057-a-publication-written-over-another-first-withdraws-every-0058741c")
enum DecisionUP057APublicationWrittenOverAnotherFirst0058741C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A publication written over another first withdraws every train manifest and every `FROM-<root>` edition already in its sink, through `TrainPublishSink.withdrawTrain`, before it replaces the first boot set. `TrainDirectory` removes only the two top-level manifest names and directories whose names are exactly one edition directory; other entries are not the publisher's. The write order of UP-052 then begins from a sink in which no device can start a train, rather than one in which a signed manifest of the earlier publication names boot sets or an edition of the new one. A device that asks during the publication finds the edition or train absent and tries again; a device already transferring keeps its resumable download, refuses bytes that no longer match the signed manifest if objects change under it, and asks again. Correctness is put before continuous availability of the output directory: a release that must keep the previous train served throughout publication publishes into a staging directory and swaps directories outside this object format. The deletion cost is proportional to the edition directories withdrawn, measured as an upper bound including their creation in `tarwin-update-bench` (`train publication withdraw`). Tests: `TrainPublishTests.aPublicationWithoutADeltaWithdrawsTheStaleEditionBeforeReplacingTheTrain`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-052 wrote each object atomically and manifests last, which is sufficient only for an empty output directory. When a later publication omitted a delta the earlier one had carried, the earlier signed manifest remained beside boot sets it did not name; a device holding that base authenticated the manifest and then refused the boot set on every retry, never reaching §29.1's whole image. The fixed layout shares object names across trains, so safe replacement has to begin by withdrawing everything that can start the old train.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2142, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
