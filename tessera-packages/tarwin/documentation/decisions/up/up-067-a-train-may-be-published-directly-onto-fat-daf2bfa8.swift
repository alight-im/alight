import DocKit

/// DocKit conversion of `UP-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-067 — A train may be published directly onto FAT media with FatTrainPublishSink…", path: "tarwin/decisions/up/up-067-a-train-may-be-published-directly-onto-fat-daf2bfa8")
enum DecisionUP067ATrainMayBePublishedDirectlyDAF2BFA8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A train may be published directly onto FAT media with `FatTrainPublishSink` (`Sources/TarwinTrainPublish/FatTrainPublishSink.swift`). The sink is rooted at the volume's `\EFI\TARWIN\TRAIN` directory and `prepareTrainDirectory` finds or makes exactly those directory components. Each object is written as `<final name>.partial` beside its destination, synchronized, renamed over its final name and synchronized again; a partial object is removed under its temporary name and never takes the final one. Because FAT has no hard links, `alias` copies the already ended object through the same temporary-then-rename path. Paths are confined to one object name or one exact edition directory plus an object name. Withdrawal removes both train manifests and only exact `FROM-<64 lowercase hex digits>` directories, recursively, before the first replacement, then synchronizes; other files on recovery media are not the publisher's. Test: `FatTrainPublishTests.aTrainPublishedToFatIsWhatEspTrainSourceReadsAndReplacesCleanly`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.1 and recovery media require the carried train layout under `\EFI\TARWIN\TRAIN`, but UP-052 supplied only a hosted directory sink. A release tool that first writes a directory and then copies it file by file cannot use the publication protocol's visibility and withdrawal ordering on the final medium. FAT rename replacement is the object-publication boundary available there, and copying for an alias is required because FAT directory entries cannot share one file. Restricting paths and exact edition names keeps the operation on objects the publication owns rather than treating the whole recovery partition as release output.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 254, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
