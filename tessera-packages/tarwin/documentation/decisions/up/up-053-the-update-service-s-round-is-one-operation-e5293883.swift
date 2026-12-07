import DocKit

/// DocKit conversion of `UP-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-053 — The update service's round is one operation, and a train a driver blocks is refused on…", path: "tarwin/decisions/up/up-053-the-update-service-s-round-is-one-operation-e5293883")
enum DecisionUP053TheUpdateServiceSRoundIsE5293883 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The update service's round is one operation, and a train a driver blocks is refused on its manifest (§29.1, §33.3; until now the loop of download, store, record, install and what follows a refusal existed only in tests, and a train a built-in device's driver excludes was downloaded whole before the installation refused it). `continueTrainUpdate` (`Sources/TarwinUpdate/UpdateRound.swift`) takes a `TrainDownload`, the transport, a `TrainDownloadStore` and the installation's collaborators, and runs until the train is installed (and activated when it changes no kernel), the transfer stops, or the train is not taken. It advances the download one interval of bytes at a time; after each interval it stores the staging memory written since the last store (`TrainDownload.unstored`, a range the download tracks, so a store costs the bytes of the interval and not of the download) and only then the 224-byte record (UP-051), so a record never speaks of bytes the file does not hold and a power cut costs at most one interval. A store that fails ends the round as `storeFailed` with the range still unstored, and the next round stores it again. An artifact refused as damaged is fetched again alone, at most `refetches` times in a round; a refusal before a manifest was authenticated (no train, not newer, wrong slot, base, driver) discards the record. A completed download is stored and recorded before it is installed. When the installation refuses for a reason of the device (slot state unreadable, an update pending, format, delta apply, publish, boot set write, slot arm) the record stays, so the next round installs from the staged bytes without the source; when it refuses the train itself the record is discarded; when it finds the staged bytes wrong (`stagedBytesRefused`) that artifact is fetched again. `storedTrainDownload` resumes from the store's record or starts anew; `abandonTrainDownload` drops both. `TrainDownload.advance` gains an overload with the `RequiredDriverInventory`: the manifest, once authenticated, is held to `driverBlocking` and refused as `TrainDownloadRefusal.driverBlocks` before the boot set or the image is requested, and a resumed download whose train a driver came to block starts again; the overloads without an inventory keep their behaviour (recovery restores with no driver check, as before). `advance` no longer starts a download again when the inactive slot's root changed to the root its own train builds: an installation that published the snapshot and then failed (boot set write, arm) left exactly that, and the retry takes the snapshot as `SystemSnapshotStart.present` with the staged boot set instead of fetching the train a second time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec gives the service the download, its verification and the installation as one duty ("The update service downloads … verifies … applies … arms"); leaving the order of store and record to each caller is where a record ahead of its bytes would come from. The driver check is `verifyTrainObjects`' own, run earlier on the same signed manifest, so nothing is accepted that the installation would refuse and the bytes of a train that cannot be installed are not fetched. Keeping the record after a device failure follows §29.1's resumable download: bytes verified once are not paid for twice. Measured: `update round`, per MiB at 8 and 256 MiB, in `tarwin-update-bench`. Tests: `UpdateRoundTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2139, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
