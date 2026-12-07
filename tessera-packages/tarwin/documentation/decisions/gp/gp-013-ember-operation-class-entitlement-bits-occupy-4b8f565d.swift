import DocKit

/// DocKit conversion of `GP-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-013 — Ember operation-class entitlement bits occupy TarwinEntitlement.ember indices in the…", path: "tarwin/decisions/gp/gp-013-ember-operation-class-entitlement-bits-occupy-4b8f565d")
enum DecisionGP013EmberOperationClassEntitlementBitsOccupy4B8F565D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ember operation-class entitlement bits occupy TarwinEntitlement.ember indices in the order of Ember.md section 32: render 0, compute 1, video decode 2, video encode 3, protected 4, low-latency present 5 and performance 6. GpuContextRegistry fixed slots use direct-index plus upper-nibble-tagged 48-bit generation tickets (at most 4,096 slots) and an intrusive free list. Creation requires the executable/job entitlement intersection for every requested class, a non-terminating process, a non-replacing adapter, supported operations and required feature bits. Queue pair publication must compose a freshly resolved proof and re-check its operation mask; device reset invalidates by current epoch comparison rather than scanning and rewriting all contexts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 32 names the entitlement strings and requires use-time denial, while TarwinObject deliberately leaves Ember bit indexes driver-defined. Table order is the only stable normative order available and keeps all seven classes inside the kernel-reserved upper entitlement word. Direct-index generation tickets make lookup constant-time and prevent ABA reuse without scanning unrelated contexts; epoch comparison matches the spec's replacement-context rule while avoiding a reset-time operation proportional to other adapters' contexts.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1286, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
