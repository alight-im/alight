import DocKit

/// DocKit conversion of `EN-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EN-101 — Energy placement-class identity compares normalized performance-state tables by exact…", path: "tarwin/decisions/en/en-101-energy-placement-class-identity-compares-normalized-97defbf3")
enum DecisionEN101EnergyPlacementClassIdentityComparesNormalized97DEFBF3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Energy placement-class identity compares normalized performance-state tables by exact content, not by their flattened storage offsets. A content-aware boot build compares each CPU only with one representative per existing class; empty state ranges are interchangeable because both carry no per-state energy evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.6 requires CPUs with the same capacity, energy and feature behavior to be interchangeable but does not define a representation for firmware tables copied per CPU. Storage position is an accident of flattening ACPI or device-tree input; exact record-by-record equality neither splits identical CPUs nor merges CPUs whose energy evidence differs. Representative comparison keeps boot classification linear in the number of real processor classes instead of comparing every CPU with every earlier CPU. Tests: `EnergyPlacementClassTests`; benchmark: `EnergyScaleBenchmarkTests.testContentAwareClassBuildStaysLinearInTheMachine`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3086, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
