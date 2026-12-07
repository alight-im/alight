import DocKit

/// DocKit conversion of `ST-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-020 — TRFS File.allocate treats PunchHole and ZeroRange as mutually exclusive modes despite their flag encoding.", path: "tarwin/decisions/st/st-020-trfs-file-allocate-treats-punchhole-and-zerorange-as-f5504904")
enum DecisionST020TrfsFileAllocateTreatsPunchholeAndF5504904 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS `File.allocate` treats `PunchHole` and `ZeroRange` as mutually exclusive modes despite their flag encoding. None of the modes changes EOF. Preallocation publishes canonical zero-page mappings only for holes, grouped in one anchor transaction per contiguous run; existing mappings are left untouched. In v1, punch-hole and zero-range have the same logical data effect: the in-file range is overwritten with canonical zeros through page-atomic copy-on-write, because the format has neither interior extent deletion nor space reclamation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera names the allocate operation and its three option values but does not define their interaction or exact effect on file length. Keeping EOF unchanged is the established allocate-family semantic and prevents allocation policy from becoming a hidden write. TRFS cannot physically reclaim interior sectors in v1, so publishing zeroed copy-on-write pages is the strongest format-faithful implementation of punch-hole readability while preserving crash atomicity; preallocated holes beyond EOF are ordinary authenticated zero mappings that a later resize can expose.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1378, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
