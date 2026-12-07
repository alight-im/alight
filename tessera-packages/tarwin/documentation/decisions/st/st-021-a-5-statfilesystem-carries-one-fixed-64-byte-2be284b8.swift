import DocKit

/// DocKit conversion of `ST-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-021 — A.5 statFileSystem carries one fixed 64-byte little-endian FsVolumeStatistics payload…", path: "tarwin/decisions/st/st-021-a-5-statfilesystem-carries-one-fixed-64-byte-2be284b8")
enum DecisionST021A5StatfilesystemCarriesOneFixed2BE284B8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A.5 `statFileSystem` carries one fixed 64-byte little-endian `FsVolumeStatistics` payload: power-of-two data-allocation-unit bytes, total/free/available units, total/free indexed nodes, flags and the maximum name bytes. Only flag bit zero (read-only) is defined; all others must be zero. Read-only servers report the volume's validated free units but zero available units and zero free nodes from geometry collected once at mount, making the operation O(1).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.5 names `statFileSystem` but does not define its output shape. A fixed-size binary payload preserves the ring protocol's no-schema-evolution-in-reserved-bytes rule and avoids host statfs layout dependencies. Read-only volumes cannot allocate through this server, so zero available units are exact even when the underlying format has free units; free units still describe the validated media rather than the mount's write policy. Node counts are the mounted namespace index rather than a fixed inode-table capacity because FAT, exFAT and ustar have no such table. Collecting shape during the already mandatory mount-time validation keeps stat cost independent of directory and media history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1379, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
