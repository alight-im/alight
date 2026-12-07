import DocKit

/// DocKit conversion of `IM-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-018 — After the memory stage the first thread and the boot processor's exception path run on…", path: "tarwin/decisions/im/im-018-after-the-memory-stage-the-first-thread-and-7e229327")
enum DecisionIM018AfterTheMemoryStageTheFirst7E229327 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        After the memory stage the first thread and the boot processor's exception path run on kernel stacks in the randomized kernel-stacks range (one `KernelStackExtent` each, consecutive from the range's drawn base, the guard page and the shadow-stack storage unmapped) and the boot processor's control block is at the drawn base of the per-CPU range, where each processor owns 1/4096 of the range. Their frames come from the page allocator. The stacks, control block and table pool that `kernel.ld` reserves in the image serve only the stages before it. Supervisor shadow stacks are mapped over the reserved storage when the composition enables them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.6 randomizes kernel stacks and per-CPU areas separately from the image, so storage inside the image cannot be where the kernel keeps running; §8.3 fixes the stack size and the guard. The ranges are drawn once per boot, so the positions inside them need no second draw: the range base is the secret.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2261, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
