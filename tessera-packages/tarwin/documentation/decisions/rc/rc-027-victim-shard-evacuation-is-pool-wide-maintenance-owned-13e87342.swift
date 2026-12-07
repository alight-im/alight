import DocKit

/// DocKit conversion of `RC-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-027 — Victim-shard evacuation is pool-wide maintenance owned by the pressure pass.", path: "tarwin/decisions/rc/rc-027-victim-shard-evacuation-is-pool-wide-maintenance-owned-13e87342")
enum DecisionRC027VictimShardEvacuationIsPoolWide13E87342 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Victim-shard evacuation is pool-wide maintenance owned by the pressure pass. After owner-aware recompression has priority inside one at-most-32-operation quantum, remaining budget may run `executeVirtEvacuationMaintenance`: directory segments are probed only at fixed directory/geometry cost, each segment answers through its victim heap or bounded compatibility scan, the victim with the most free bytes is chosen, and movement preserves the compressed-page segment/slot/generation identity while only byte position moves. A clean full-budget movement quantum retains exactly one victim continuation; failure, capacity exhaustion or victim completion clears it. Aging, reclamation, recompression and evacuation share one serialized aging epoch and scratch lifetime.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Fragmented compressed storage cannot be reclaimed by recompression alone, while scanning compressed-block history would make background maintenance grow with unrelated memory. The directory already names independent segments and RC-019/RC-020 give each shard exact occupant evidence; joining them in the pressure pass keeps evacuation bounded, serialized and ordered behind storage-shrinking recompression. Tests: `VirtEvacuationMaintenanceTests` and `VirtPressurePassTests`, including continuation, missing-victim, exhaustion and suppression cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 10, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
