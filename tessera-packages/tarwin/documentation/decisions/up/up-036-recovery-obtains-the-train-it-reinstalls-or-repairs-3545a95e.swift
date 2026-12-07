import DocKit

/// DocKit conversion of `UP-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-036 — Recovery obtains the train it reinstalls or repairs a slot with from a FAT volume it…", path: "tarwin/decisions/up/up-036-recovery-obtains-the-train-it-reinstalls-or-repairs-3545a95e")
enum DecisionUP036RecoveryObtainsTheTrainItReinstalls3545A95E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Recovery obtains the train it reinstalls or repairs a slot with from a FAT volume it carries, and repairs a slot without rewriting what is intact. The train's five objects for a slot are files of `\EFI\TARWIN\TRAIN` under 8.3 names: `TRAIN-A.MAN`, `TRAIN-A.SIG`, `BOOT-A.TIR`, `BOOT-A.SIG` and the whole system image `IMAGE-A.TDL` (`-B` for the other slot). `EspTrainSource` is that volume as a `TrainTransport`: an absent file is an artifact that ends at offset zero, which the download refuses as truncated; a media error is an interruption the download resumes from; a read onward from the last one follows one FAT link per cluster crossed. The source only reads: any FAT tool lays the files out when the medium is prepared, and the directory must exist. A FAT file is below 4 GiB, so a larger image is not carried this way. `TrainDownload.advance(…restoring:)` is the download for recovery: the manifest must be for the slot being restored and is not compared with a running train, as in UP-032. `repairSlot` takes the same verified train as `reinstallSlot` and first takes the slot out of the boot order; it keeps the slot's system volume only when its anchor publishes the image's snapshot and every sector of the image compares equal to the volume's (`SystemVolumeInspector.holds`), and keeps the boot set only when the stored archive and signature read back with the manifest's sizes and digests; whatever fails its check is written as a reinstallation writes it (format, whole image, seal, publish; boot set written and read back); then the slot is armed. `SlotRepairWork` reports which of the two was rewritten. `restoreSlot(from:repair:)` is either operation from a completed download and refuses an incomplete one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.5 rule 4 has recovery 'repair or reinstall both slots' and §30.3 has it fetch what it restores; before this nothing implemented `TrainTransport`, so a recovery kernel had the reinstallation but no source for it. A volume the recovery image or removable media carries needs no network or driver beyond the block device recovery already reads its own boot set from, and reuses the FAT reader the boot-set store has. Comparing every sector rather than trusting the anchor is what makes a repair a repair: an anchor can name the right root over sectors that were damaged afterwards, and a kept volume that differed from the signed image would boot something no manifest names. Taking the slot out of the boot order before looking means a repair interrupted at any point leaves a slot that is not booted rather than a half-checked one that is. The 8.3 names avoid long-name entries, which the reader does not parse.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2122, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
