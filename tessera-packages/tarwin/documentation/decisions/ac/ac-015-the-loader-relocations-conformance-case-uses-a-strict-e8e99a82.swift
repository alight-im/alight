import DocKit

/// DocKit conversion of `AC-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-015 — The loader.relocations conformance case uses a strict collection-bound…", path: "tarwin/decisions/ac/ac-015-the-loader-relocations-conformance-case-uses-a-strict-e8e99a82")
enum DecisionAC015TheLoaderRelocationsConformanceCaseUsesE8E99A82 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `loader.relocations` conformance case uses a strict collection-bound `tarwin-loader-relocation-coverage` v1 prefix with exactly one row for each section 7.3 relocation kind. Each row requires a nonempty table. Relative relocations must be reported as `nonempty-relr-decoded-image-base-added`; authenticated relative relocations as `nonempty-type-tag-validated-image-base-added-storage-signed` on aarch64 and `nonempty-type-tag-validated-image-base-added` on x64 and rv64. The architecture-exact population is sealed in the definitions archive; malformed or incomplete structure is not verified and a complete wrong outcome fails.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires every relocation kind but does not define lab accounting. Section 7.3 has exactly two relocation tables, and an empty table cannot demonstrate its kind. The outcome vocabulary is the narrow observable semantics of section 7.2/7.3: RELR decoding plus image-base addition everywhere, type-tag validation everywhere, and storage-form process-key signing only where aarch64 requires it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 494, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
