import DocKit

/// DocKit conversion of `UP-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-035 — A train may be installed over one that sits in the inactive slot and has not booted.…", path: "tarwin/decisions/up/up-035-a-train-may-be-installed-over-one-that-aa50f5b9")
enum DecisionUP035ATrainMayBeInstalledOverAA50F5B9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A train may be installed over one that sits in the inactive slot and has not booted. `installTrain` takes a `PendingTrainPolicy`: `.keep` (the default) refuses with `updatePending` and changes nothing, as UP-004 states; `.supersede`, which `applyDownloadedTrain` passes, replaces the waiting train when the running slot is confirmed and the slot's volume publishes exactly the snapshot the new delta builds on. The slot is taken out of the boot order first (active set back to the running slot, the target's tries cleared, read back), then the delta, boot set and arming proceed as for any installation; when the delta fails before anything is published the earlier arming is written back. `RunningSystem` carries two trains: `train`, the system image new processes start from, which `applyDownloadedTrain` advances on a live activation, and `kernelTrain`, the train the kernel was built for, which is the producer of a soft-reboot boot block and what the new train's window must contain.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.2 activates a train without a reboot, and the train after it must be installable and activatable the same way; under UP-004 alone every installation after a live activation was refused until the device rebooted, so a device that never needed a reboot could never take a second update. Withdrawing the slot before rewriting it keeps UP-004's invariant: at no instant does the next boot select a slot whose volume and boot set are not one whole train. The manifest's "no change" compares with the previous train, which is the image that runs, while §33.4's 52-train rule is about the kernel that wrote the block, so the two are kept apart.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2121, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
