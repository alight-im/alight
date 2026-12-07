import DocKit

/// DocKit conversion of `MM-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-048 — A cache line whose count reaches zero is reusable by any type, including lines…", path: "tarwin/decisions/mm/mm-048-a-cache-line-whose-count-reaches-zero-is-62389d0d")
enum DecisionMM048ACacheLineWhoseCountReaches62389D0D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A cache line whose count reaches zero is reusable by any type, including lines tentatively keyed by a pop or flush miss. Misses may key a line but never consume capacity, because only nonzero counts pin a line.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.4 requires per-CPU caches fronting each zone with fixed storage. If a miss-keyed line could pin capacity while holding no objects, a scan of never-cached types would starve every real type from the bounded per-CPU lines.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 639, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
