import DocKit

/// DocKit conversion of `SE-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-037 — The user-copy gate masks interrupts inside the gate, around the busy transition, the…", path: "tarwin/decisions/se/se-037-the-user-copy-gate-masks-interrupts-inside-the-a3c0d251")
enum DecisionSE037TheUserCopyGateMasksInterruptsA3C0D251 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The user-copy gate masks interrupts inside the gate, around the busy transition, the window open, the bounded copy chunk and the close, restoring exactly the prior interrupt state on every outcome path. Large copies are chunked by the caller, which re-enters the gate per chunk, so the masked interval stays within section 12.9's hard latency bound.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2 requires user access prevention outside copy routines but does not state how the copy window interacts with preemption. The gate's busy byte is per-CPU storage, which is sound only if no interrupt or preemption can intervene between its check and its clearing: otherwise a preempted thread would fail unrelated copies on the same CPU, an interrupt handler could copy with the window already open, and a migrated thread would close its window on a different CPU than opened it. Per-thread busy storage cannot fix this because interrupt handlers run in the interrupted thread's context; masking inside the gate is the root fix and mirrors the gated writer's proven discipline.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1588, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
