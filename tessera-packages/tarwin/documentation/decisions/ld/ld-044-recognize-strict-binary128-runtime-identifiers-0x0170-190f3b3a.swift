import DocKit

/// DocKit conversion of `LD-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-044 — Recognize strict binary128 runtime identifiers 0x0170 through 0x0182 as assigned TVISA…", path: "tarwin/decisions/ld/ld-044-recognize-strict-binary128-runtime-identifiers-0x0170-190f3b3a")
enum DecisionLD044RecognizeStrictBinary128RuntimeIdentifiers0x0170190F3B3A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Recognize strict binary128 runtime identifiers `0x0170` through `0x0182` as assigned TVISA runtime entries, while rejecting the adjacent reserved identifiers. Runtime resolution, development-entry policy and target ABI/tag validation remain caller-owned evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §12.2 assigns the strict forms of the `0x0070`–`0x0082` binary128 entries at identifier + `0x0100`; treating them as reserved would make a conforming strict-f128 image impossible to bind, while widening the range further would admit reserved identifiers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1024, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
