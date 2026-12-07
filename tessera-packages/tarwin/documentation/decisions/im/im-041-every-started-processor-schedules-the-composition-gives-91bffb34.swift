import DocKit

/// DocKit conversion of `IM-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-041 — Every started processor schedules: the composition gives each enumerated processor its…", path: "tarwin/decisions/im/im-041-every-started-processor-schedules-the-composition-gives-91bffb34")
enum DecisionIM041EveryStartedProcessorSchedulesTheComposition91BFFB34 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every started processor schedules: the composition gives each enumerated processor its own run queue (`TarwinBootstrap`'s `BootCPU`), local timer, idle thread and kernel threads, and a kernel thread stays on the processor whose queue holds it; the SMP coordinator's placement and migration (§12.5) are not composed, so nothing moves between queues. The boot processor's startup thread creates every thread of every processor (stacks, contexts and mappings come from memory authorities only it uses) before the owning processor is told of it. Any processor may wake another's thread: it makes true what the thread waits for, sets the thread's bit in the target's atomic pending-wake word and sends the reschedule interrupt of §18.3 (GIC SGI 0 on aarch64, IMSIC identity 3 on rv64); the target takes the bits at its next reschedule, a wake of a thread that is not asleep is dropped because the thread tests its condition with interrupts masked before it sleeps, and a wake ends a timed sleep. A started processor must run the first thread of its queue, which wakes the startup thread across processors, within ten seconds or the boot is refused. On rv64 the kernel requires the supervisor IMSIC interrupt files (the `riscv,imsics` node whose interrupts are cause 9, one region, no group index bits), maps them, and every hart enables its file's three kernel identities; a tree without them refuses the boot at the scheduler stage, and the panic path's stop request is IMSIC identity 1 to each online hart. Each processor's run queue is a byte copy of one never-started queue built in place in the image's data.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §12 defines the SMP scheduler and §18.3 the IPIs, but not how a composition without thread migration brings processors into scheduling, who may create a thread for another processor, or what a cross-processor wake does when the thread is not asleep. Pinning keeps every queue single-writer, so no lock order exists between queues; creation on one processor keeps the page allocator, stack table and kernel tables single-writer until their per-processor forms are composed. The queue is some 20 KiB against a 24 or 32 KiB kernel stack (§8.3), so it cannot be built in a frame, and with no allocation in the kernel profile a never-started queue holds no reference outside itself, which makes its bytes a valid new queue. AIA with IMSIC is the rv64 baseline (§5.1), so its absence is an unsupported machine rather than a single-hart fallback.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2284, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
