import DocKit

/// DocKit conversion of `UP-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-043 — A train is asked for by the root of the snapshot the inactive slot holds (§29.1).", path: "tarwin/decisions/up/up-043-a-train-is-asked-for-by-the-root-d2b93dc2")
enum DecisionUP043ATrainIsAskedForByD2B93DC2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A train is asked for by the root of the snapshot the inactive slot holds (§29.1). A train has two editions, `TrainEdition`: `.delta(from: root)`, the delta that extends the snapshot with that root, and `.wholeImage`, the delta from a formatted, empty volume (zero base root). Both carry the same target root, so they share one boot set; each has its own signed manifest, since the manifest names the base. `TrainTransport.ask(for:)` tells the transport which edition the following reads are of, and an edition that is not published is one whose manifest ends at offset zero. `TrainDownload.advance(…holding:)` takes what `SystemSnapshotStore.publishedRoot(of:)` reports for the inactive slot (nil or the zero root: nothing to extend): it asks for the delta from that root, takes the whole image when that manifest is absent or the slot holds no snapshot, and refuses `.baseNotHeld`, on the authenticated manifest and before a byte of boot set or delta is fetched, a manifest whose base is not the root asked for. The edition a download settled on survives an interruption; a different held root on a later call starts the download again. A whole image applied to a slot that holds another snapshot replaces it: `installTrain` first takes the slot out of the boot order (as when superseding, UP-035), then formats its volume, then installs, so a power cut at any point leaves the running slot the one booted and a retry completes; the slot is left withdrawn when the install fails after the format, because nothing bootable is on it. A volume the running image was activated from without a reboot (§29.2: `RunningSystem.imageSlot`, set by `activated(_:)`) is never formatted: the download refuses `.systemImageInUse` before fetching and `installTrain` refuses the same, and the next train installs after a reboot. A slot that already publishes the train's snapshot is neither formatted nor rewritten. Over HTTP (amending UP-040, which left the base to the publisher's layout) the delta edition's manifest, manifest signature and delta are under `FROM-<64 lowercase hexadecimal digits of the root>/` below the train's prefix, and the whole image's and the boot set's objects are at the prefix; the least scratch an `HttpTrainSource` accepts grew by that path. Media that carry a train (`EspTrainSource`) carry the whole image only, so they install on any device. Recovery's `advance(…restoring:)` asks for the whole image, which is what a reinstallation applies.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.1: "The update service therefore asks for a train by the root of the snapshot the inactive slot holds, takes the train's whole system image when no delta from that snapshot is published, and refuses a delta whose base the inactive slot does not hold before it downloads the delta." The spec gives neither the form of the question nor how a whole image goes onto a volume that holds something else; TRFS volumes are append-only, so replacing means formatting, and a format must never touch what is running or what the next boot selects.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2129, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
