import DocKit

/// DocKit conversion of `TJ-001` from the Tessera implementation decision log.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TJ-001 — trfs/journal rejects a volume geometry smaller than four 4096-byte sectors", path: "tarwin/decisions/tj/tj-001-trfs-journal-rejects-a-volume-geometry-smaller-than-18dceb6d")
enum DecisionTJ001TrfsJournalRejectsAVolumeGeometry18DCEB6D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `trfs/journal` rejects a volume geometry smaller than four 4096-byte sectors
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS.md fixes the two anchor sectors and the first allocatable sector at 2 but states no minimum volume size. Four sectors is the smallest geometry the journal accepts as a usable crash-consistency volume: both anchors exist and two sectors remain for the smallest multi-record namespace publication (such as inode and directory entry together). Smaller devices are refused rather than creating volumes that are effectively unwritable or too small for the publication pattern the format protects
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `docs/decisions.md`, line 8, in the Tessera implementation decision log.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
