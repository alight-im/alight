import DocKit

/// DocKit conversion of `ST-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-028 — A writable or read-only host-folder server answers statFileSystem from one fstatvfs…", path: "tarwin/decisions/st/st-028-a-writable-or-read-only-host-folder-server-06829ea8")
enum DecisionST028AWritableOrReadOnlyHost06829EA8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A writable or read-only host-folder server answers `statFileSystem` from one `fstatvfs` call in the host filesystem's fragment allocation units: `f_blocks`, `f_bfree` and `f_bavail` become total/free/available blocks, while `f_files` and `f_ffree` are the node counts. The read-only flag describes the server grant, not the host mount. If the fragment unit is zero or not a power of two the request fails with `.io` rather than rescaling counts into units the host did not report.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ST-021 fixes the A.5 payload shape but describes read-only format servers whose geometry can be validated once at mount. A host folder is a pass-through writable volume: allocation and inode creation are performed by the host filesystem, so its current `statvfs` counters are the only truthful capacity values. They are already O(1) and independent of request or namespace history. Refusing a non-power-of-two host unit preserves the wire invariant instead of silently publishing arithmetic in units that do not match the counts.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1386, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
