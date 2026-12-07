import DocKit

/// DocKit conversion of `IM-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-026 — The composition's scheduler stage runs after the memory stage and publishes stage word…", path: "tarwin/decisions/im/im-026-the-composition-s-scheduler-stage-runs-after-the-61272e5b")
enum DecisionIM026TheCompositionSSchedulerStageRuns61272E5B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The composition's scheduler stage runs after the memory stage and publishes stage word 5 (`scheduled`): the boot processor gets the bootstrap run queue (`BootCPU`), the system clocks and its local timer; the thread that ran the earlier stages becomes the processor's idle thread (thread 0) and the rest of the bootstrap continues on a created kernel thread. The stage has storage for eight kernel threads, each with a guarded stack in the randomized kernel-stacks range and a machine context on allocator frames, and every thread is created with one entry whose argument names the thread. A machine whose counter rate, timer or interrupt controller cannot be established is refused: the stage word stays at `memory` and the processor stops.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.7 orders "scheduler" after memory and before secondary processors but leaves the bootstrap's own threads open. Reusing the first thread as idle needs no second stack before the stack allocator is proven by use; one entry keeps the §8.3 stack-depth proof the same for every build variant.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        A separate idle thread and retiring the first thread (rejected: frees nothing the bootstrap can reuse yet); continuing without a timer (rejected: a kernel that cannot preempt is not §12.9's).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2269, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
