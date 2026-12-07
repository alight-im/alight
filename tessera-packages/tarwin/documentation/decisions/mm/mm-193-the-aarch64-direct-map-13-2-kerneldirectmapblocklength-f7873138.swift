import DocKit

/// DocKit conversion of `MM-193` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-193 — The aarch64 direct map (§13.2): kernelDirectMapBlockLength(.aarch64) is 32 MiB, and 64…", path: "tarwin/decisions/mm/mm-193-the-aarch64-direct-map-13-2-kerneldirectmapblocklength-f7873138")
enum DecisionMM193TheAarch64DirectMap132F7873138 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 direct map (§13.2): `kernelDirectMapBlockLength(.aarch64)` is 32 MiB, and 64 GiB only with `aarch64LPA2: true`; `validKernelDirectMapBlocks` takes the same flag and, with it, accepts 64 GiB blocks and 32 MiB blocks side by side, each aligned to its own length. Claiming the feature for x64 or rv64 validates nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The 16 KiB granule has no 64 GiB block without FEAT_LPA2, which is what the spec says and what the architecture package maps (AA-043); the package required 64 GiB blocks unconditionally. With the feature, memory that fills no 64 GiB block still needs the smaller block, since the direct map never falls back to base pages.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1702, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
