import DocKit

/// DocKit conversion of `UP-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-068 — tarwin-train-publish --fat-volume treats --output as an existing raw FAT volume image…", path: "tarwin/decisions/up/up-068-tarwin-train-publish-fat-volume-treats-output-as-4e283c12")
enum DecisionUP068TarwinTrainPublishFatVolumeTreats4E283C12 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-train-publish --fat-volume` treats `--output` as an existing raw FAT volume image or device and publishes through `makeFatTrainPublishSink` rather than staging a directory and copying it later. The hosted medium is `MutableVolumeImageFile`: the file must already exist, it is never truncated, formatted or partitioned by the publisher, reads and writes are exact positional byte ranges behind one file-position lock, and `flush` is the file handle's durability synchronization. Empty exact ranges are valid; ranges beyond the current end fail rather than extending the medium. `makeFatTrainPublishSink` mounts the volume writable, refuses one the FAT implementation marks read-only, and prepares only `\EFI\TARWIN\TRAIN`; a read failure, a non-FAT file, a dirty volume and an unwritable device all stop before publication. Measured: `mutable volume image write and read` at 64-byte and 16-KiB operations in `tarwin-update-bench`. Tests: `FatTrainPublishTests.aFileBackedFatVolumePublishesThroughTheReleaseMedium` and `FatTrainPublishTests.mutableVolumeImageFileReadsAndWritesExactRanges`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-067 supplied the FAT publication sink but left the release command able to write only a hosted directory. Copying that directory onto recovery media afterwards would lose the sink's ordering and withdrawal guarantees at the exact step installation media are made. Treating the output explicitly as a raw volume keeps formatting and partition selection outside the publisher: those operations need device and deployment policy, while train publication needs only exact byte-range media. Refusing extension beyond the existing end prevents an unformatted or wrongly sized file from silently becoming a volume image.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 240, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
