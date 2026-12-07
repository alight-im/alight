import DocKit

/// DocKit conversion of `UP-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-032 — Recovery's reinstallation of a slot (§6.5 rule 4, §30.3) is reinstallSlot: the train's…", path: "tarwin/decisions/up/up-032-recovery-s-reinstallation-of-a-slot-6-5-833d0f6a")
enum DecisionUP032RecoverySReinstallationOfASlot833D0F6A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Recovery's reinstallation of a slot (§6.5 rule 4, §30.3) is `reinstallSlot`: the train's manifest for that slot, its boot set and its system image as a `TDLT` delta whose base is a formatted, empty volume (zero base root, base tail 2). A release publishes that whole image beside the update delta, one manifest per slot (TW-035). The checks are an update's (`verifyTrain`) except the two that describe a running system: the train need not be newer than a running one, since recovery runs none of the slots' trains and must be able to put back the train a device had; the anti-rollback floor still applies. It runs only when the boot information block's slot field is 2 (recovery). The slot is first written out of the boot order (no tries, unconfirmed, other slot active), then its volume is formatted (`SystemVolumeFormatter`: anchor 0 blanked, then the empty-volume anchor TRFS itself writes), every sector of the image written (also when the anchor already names this image, since its sectors are what is being put right) and the snapshot published, the boot set written and read back, and the slot armed with three tries.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec gives recovery the power and no procedure. Formatting is needed because a delta can only extend the snapshot it names and a damaged slot holds none. Taking the slot out of the boot order first means a cut leaves a slot `tarboot` skips, never a half-written one with tries; every step is idempotent, so repeating completes it. Reusing the delta format and the update's checks keeps one verifier for everything that reaches a slot.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2118, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
