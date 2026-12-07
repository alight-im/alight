import DocKit

/// DocKit conversion of `UP-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-078 — MutableVolumeImageFile holds one exclusive advisory lock of its whole volume image file…", path: "tarwin/decisions/up/up-078-mutablevolumeimagefile-holds-one-exclusive-advisory-lock-7adad89a")
enum DecisionUP078MutablevolumeimagefileHoldsOneExclusiveAdvisoryLock7ADAD89A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `MutableVolumeImageFile` holds one exclusive advisory lock of its whole volume image file or device for the medium's life. The open is followed by a nonblocking exclusive `flock` before the byte count is inspected; a volume another hosted writer holds, or one whose platform cannot take the lock, is never mounted writable by this release medium. The lock is released explicitly before the file handle closes. This exclusion is the file-backed form of UP-077 rather than a lock object or path-side convention: nothing appears beside the volume, and the raw medium may be a device rather than a directory entry. Tests: `FatTrainPublishTests.oneFileBackedVolumeAdmitsOnePublisherAtATime` and `FatTrainPublishTests.aFileBackedFatVolumePublishesThroughTheReleaseMedium`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-067 made direct publication to recovery or removable FAT media power-cut ordered inside one writer, but two release tools could open the same image or device and interleave cluster allocation, directory replacement and clean-mark writes. Each writer's cached `FatFileSystem` reasons about allocation state the other has already changed, so the interleaving can corrupt the volume rather than merely mix objects. Nonblocking refusal is the correct operator-visible answer because publication is release tooling, not a service that should queue behind an unknown writer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 43, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
