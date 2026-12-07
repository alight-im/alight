import DocKit

/// DocKit conversion of `BO-097` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-097 — Staged kernel placement draws from sorted, valid, non-overlapping usable memory banks…", path: "tarwin/decisions/bo/bo-097-staged-kernel-placement-draws-from-sorted-valid-non-6973057f")
enum DecisionBO097StagedKernelPlacementDrawsFromSorted6973057F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Staged kernel placement draws from sorted, valid, non-overlapping usable memory banks and one sorted merged exclusion inventory, coalescing adjacent banks so their shared edge is not a false barrier. Every aligned start whose whole measured extent fits free memory has equal weight, independent of bank or descriptor count. One fresh conditioned entropy word selects the virtual position through its low 18 bits (the position count is a power of two); separate fresh words drive unbiased physical rejection sampling, a rejected word is never reused, and at most eight physical words are drawn before failing closed. The caller must reserve exactly the returned extent in the memory map before installing image bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.6 requires uniform virtual and independent random physical placement but does not define how memory evidence becomes a uniform distribution. Position-count weighting avoids per-bank bias, rejection sampling avoids low-position bias, and pre-publication reservation is the ownership proof already required by BO-024 and BO-027. The bounded retry only chooses a fail-closed outcome and does not alter successful draws.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3001, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
