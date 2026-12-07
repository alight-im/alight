import DocKit

/// DocKit conversion of `KC-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-009 — Per-CPU variable layout is a fixed replicated-section model: variables are appended in…", path: "tarwin/decisions/kc/kc-009-per-cpu-variable-layout-is-a-fixed-replicated-ab7091c8")
enum DecisionKC009PerCpuVariableLayoutIsAAB7091C8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Per-CPU variable layout is a fixed replicated-section model: variables are appended in linker order with their natural alignment, every CPU block uses the same maximum-aligned stride, and access is `perCPUBase+offset` only after bounds, alignment and overflow validation. CPU-indexed arrays remain available for data that is logically indexed rather than a profile `percpu` global.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.4 defines per-CPU globals and the architecture base registers but not their layout or validation. Fixed offsets are the linking contract a `percpu` attribute must produce; validating the replicated block prevents an early boot composition error from becoming type-confused kernel memory, while keeping the existing indexed container avoids conflating two different per-CPU data shapes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1476, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
