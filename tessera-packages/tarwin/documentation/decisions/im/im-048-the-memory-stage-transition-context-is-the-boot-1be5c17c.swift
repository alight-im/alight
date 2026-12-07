import DocKit

/// DocKit conversion of `IM-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-048 — The memory-stage transition context is the boot processor's first-thread context and is…", path: "tarwin/decisions/im/im-048-the-memory-stage-transition-context-is-the-boot-1be5c17c")
enum DecisionIM048TheMemoryStageTransitionContextIs1BE5C17C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The memory-stage transition context is the boot processor's first-thread context and is adopted by the scheduler as the idle thread's context, rather than initializing a second context for a thread already running. The final `archPrepareThread` transition receives the first thread's shadow-storage end: rv64 initializes the transition with that dynamic shadow storage, so the first thread leaves the bootstrap image lanes and runs on the shadow stack §8.3 assigns to it; aarch64 records the same shadow pointer while GCS remains inactive, and x64 keeps the token clear until the activation of IM-047 because its CET leaf admits no ordinary initialization store. Adopting the transition context supersedes IM-047's separate running-context initializer: the first switch away overwrites every resumable field before the context can be restored, so no fictitious initial frame is written into live shadow memory. The two image-resident context stores remain pinned for the kernel's lifetime; the save store belongs to the never-resumed previous stage and the restore store becomes the idle context.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.3 gives every kernel thread its own shadow stack, while §12.7 makes the boot thread become idle. Reinitializing that running thread as if it were inactive either writes into live shadow state or invents a state it does not have. The transition context is already the architecture-valid representation of the first thread's entry onto its own ordinary stack; carrying it across the scheduler boundary makes ownership exact and lets rv64 move the final transition onto the thread's own Zicfiss memory before that memory is active.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2291, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
