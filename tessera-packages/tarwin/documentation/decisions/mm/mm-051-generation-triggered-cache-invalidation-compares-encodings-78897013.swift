import DocKit

/// DocKit conversion of `MM-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-051 — Generation-triggered cache invalidation compares encodings, not decoded memory types…", path: "tarwin/decisions/mm/mm-051-generation-triggered-cache-invalidation-compares-encodings-78897013")
enum DecisionMM051GenerationTriggeredCacheInvalidationComparesEncodings78897013 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Generation-triggered cache invalidation compares encodings, not decoded memory types: each ISA exposes a leaf-attribute match predicate (`arm/x64/rvUserLeafMatchesCachePolicy`) and a published translation whose encoding mismatches the object's current policy is stale. x64 UC covers both uncached and device, rv64 NC both write-combining and uncached, so decoding back to a policy would be ambiguous where comparing encodings is exact.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MM-049 gives exact change evidence but not the staleness decision. Since several policies share one hardware encoding on x64 and rv64, a decode-then-compare composition would invalidate correct translations or retain stale ones; encoding comparison is the only exact form, and the actual TLB shootdown remains platform composition work.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 642, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
