import DocKit

/// DocKit conversion of `LD-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-013 — Classify image-sharing pages from PT_LOAD write authority: writable/loader-mutable…", path: "tarwin/decisions/ld/ld-013-classify-image-sharing-pages-from-pt-load-write-a1cdb5d4")
enum DecisionLD013ClassifyImageSharingPagesFromPtA1CDB5D4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Classify image-sharing pages from PT_LOAD write authority: writable/loader-mutable pages are copy-on-write, other loaded pages are shared read-only, and holes remain unmapped. Because LD-004 confines every loader write to writable file-backed PT_LOAD data, no separate write enumeration changes that page boundary. Cache identity is the verified image digest plus the independently established train of the running system; image notes are already inside the digest and are never a second cache-scope input.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.2 requires shared code/read-only pages and copy-on-write per-process data but does not define a page-plan structure. The write bit is the broadest and exact authority boundary after relocation validation; carrying the running train separately makes the required per-train cache scope explicit without letting the untrusted image choose that scope.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 536, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
