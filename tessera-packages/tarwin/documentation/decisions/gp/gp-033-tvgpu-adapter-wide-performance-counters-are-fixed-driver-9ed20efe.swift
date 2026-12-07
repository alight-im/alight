import DocKit

/// DocKit conversion of `GP-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-033 — TvGpu adapter-wide performance counters are fixed driver-service state explicitly…", path: "tarwin/decisions/gp/gp-033-tvgpu-adapter-wide-performance-counters-are-fixed-driver-9ed20efe")
enum DecisionGP033TvgpuAdapterWidePerformanceCountersAre9ED20EFE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TvGpu adapter-wide performance counters are fixed driver-service state explicitly labeled by nonzero adapter identity, not a value inferred by scanning live lanes. A lane may attach adapter counter storage at construction only when its adapter identity matches and its bytes do not overlap the lane scratch, then folds lane-attributable submission, published-completion, fault and presentation-latency events into it exactly when they occur. Adapter resets, power transitions and adapter memory pressure are instead recorded once by the serialized device service: reset and power are adapter-scope events even when several lanes observe them, and memory pressure is a current gauge that can include shared pools not honestly attributable to one client. Adapter-wide reads return value copies only after the caller records a live broader performance-entitlement evaluation, while lane counters remain context isolated and die with the lane.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md sections 6, 17 and 29.6 require honest adapter-wide or context-attributed counters, broader entitlement for adapter-wide profiling, and no reuse of one client's counter state by another, but do not choose a representation. Event-time folding is constant-time and independent of lane count or history, unlike scans or stored per-event logs. Requiring the stored adapter identity to match the lane prevents a service wiring mistake from silently attributing one device to another. Explicit service records are necessary because one physical reset or power transition must not become more significant merely because more clients were attached, and adapter memory pressure need not equal any sum of context-attributed pressure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1306, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
