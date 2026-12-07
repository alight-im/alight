import DocKit

/// DocKit conversion of `BO-144` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-144 — The device-mapping planner's unmapped page beneath every mapping is unconditional, so…", path: "tarwin/decisions/bo/bo-144-the-device-mapping-planner-s-unmapped-page-beneath-d8e5e3fb")
enum DecisionBO144TheDeviceMappingPlannerSUnmappedD8E5E3FB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The device-mapping planner's unmapped page beneath every mapping is unconditional, so the lowest device mapping can never sit its base on the heap end. `BootDeviceMappingPlanner.place` reserves one page of the space above the heap end before any length comparison, and `allocatorRangeExhausted` reports the placeable remainder after that reservation rather than the raw space above the heap. Placement order, downward descent and the guard between two mappings are unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.4's heap layout has a guard before the heap extent and none after it because the space above belongs to descending device mappings and their guards. A mapping adjacent to the heap end therefore had no guard beneath it and left the heap with no upward separation: a heap overrun could write device registers and a device-mapping overrun could write heap memory. Exact failure evidence must name what can actually be placed, not a length whose placement would manufacture the adjacency being refused. Tests: `KernelHeapEstablishmentTests` adjacency and exhaustion cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 57, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
