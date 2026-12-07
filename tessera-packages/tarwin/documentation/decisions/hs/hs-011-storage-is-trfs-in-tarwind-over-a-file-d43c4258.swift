import DocKit

/// DocKit conversion of `HS-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-011 — Storage is TRFS in tarwind over a file-backed block device: a sparse disk image in…", path: "tarwin/decisions/hs/hs-011-storage-is-trfs-in-tarwind-over-a-file-d43c4258")
enum DecisionHS011StorageIsTrfsInTarwindOverD43C4258 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Storage is TRFS in `tarwind` over a file-backed block device: a sparse disk image in `~/Library/Application Support/Tessera/Disks/`, flushed with `F_FULLFSYNC`. A shared folder of the Mac's is a file-system server (Tarwin.md section 20.4) granted only through the picker.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 559, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
