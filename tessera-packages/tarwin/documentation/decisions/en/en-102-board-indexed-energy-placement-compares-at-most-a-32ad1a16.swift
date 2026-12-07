import DocKit

/// DocKit conversion of `EN-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EN-102 — Board-indexed energy placement compares at most a caller-bounded sample of loaded…", path: "tarwin/decisions/en/en-102-board-indexed-energy-placement-compares-at-most-a-32ad1a16")
enum DecisionEN102BoardIndexedEnergyPlacementComparesAt32AD1A16 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Board-indexed energy placement compares at most a caller-bounded sample of loaded members after a caller-bounded number of indexed unloaded-member probes; the member slice is laid out in the grouped order produced at boot and its inverse slot map is proven to be a permutation before use. Demand remains a class-level test and is not reapplied as a per-member capacity rejection.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.8 requires scalable wake placement but does not state a sampling rule. Probing indexed unloaded CPUs preserves the exact best answer whenever an eligible unloaded CPU is seen; when all members are loaded, a rotating bounded sample keeps one wake's cost independent of machine size, while idle pull and periodic balancing already assigned by the scheduler repair what the sample cannot see. Reapplying demand inside a class would defeat section 12.6's greatest-available-capacity fallback because every member shares the class evaluation. Tests: `PlacementMemberTests`; benchmark: `EnergyScaleBenchmarkTests.testBoardMemberPickCostIsBoundedInClassSize`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3087, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
