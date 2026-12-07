import DocKit

/// DocKit conversion of `OB-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-087 — The kernel image's scheduler emits the wake-up trace event where the run queue accepts…", path: "tarwin/decisions/ob/ob-087-the-kernel-image-s-scheduler-emits-the-wake-250cfd72")
enum DecisionOB087TheKernelImageSSchedulerEmits250CFD72 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel image's scheduler emits the wake-up trace event where the run queue accepts a wake: the same-processor direct wake names the running thread as the waker; a wake another processor asked for and a timed sleep's expiry name none, because the first is not recorded across processors and the second has none. The observation-probe build turns the wake class on with the context-switch and interrupt classes, and the tails reader counts wake records into a word of its own at the record page's offset 4056, the tails word's four 16-bit fields being full; `boot-check.sh … observe` requires at least one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.2 names wake-ups among the kernel trace events but does not say what a wake event's waker is when the wake crosses processors or comes from a timer. The run queue's acceptance is the one point the thread becomes runnable on every path, so no path that refuses a wake emits one. The probe's timed waits and cross-processor wakes produce the events without a probe of their own.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 477, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
