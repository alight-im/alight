import DocKit

/// DocKit conversion of `MM-224` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "MM-224 — Sections 13.10 and 14.5 require a pressure thread (levels signalled lowest band first…", path: "tarwin/decisions/mm/mm-224-sections-13-10-and-14-5-require-a-f2bdc2f2")
enum DecisionMM224Sections1310And145F2BDC2F2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sections 13.10 and 14.5 require a pressure thread (levels signalled lowest band first, reclamation, jetsam "in its own kernel thread", the footprint limit of rule 4, Sleepable allocations that wait for reclamation) but do not say how the thread learns of processes, where the limit is checked, or what the thread and the waiting allocations sleep on. `KernelMemoryPressure` (`tarwin-mm/memory-kernel`) is the thread over `KernelMemorySpace`. (a) Processes: the task layer admits each process (`admit(koid:band:bytes:)`) and states band and footprint changes and its end (`setBand`, `setFootprint`, `retire`) from any context; each is a store under a spin lock and a link into a chain of changed records. The pressure thread applies the chain to `PressureVictimIndex` at the start of each step, so the index has one writer, a statement never waits for a termination in progress, and a step's work is the records that changed, not the processes that exist. Band 6 is kept out of the index. A record that ended is freed by the thread, so `admit` can fail until the thread has run; it wakes the thread then. (b) The footprint limit is checked by the pressure thread, not by the thread whose allocation crossed it: termination sleeps and the crossing can happen with the memory lock held. A statement over the limit wakes the thread; the step terminates the process through `enforceFootprintLimit` (reason `FootprintLimit`). When the event ledger is full the termination waits in a list until the reader acknowledges events, because rule 4 requires the event; it is not retried before. A process jetsam terminated is never a candidate again, whatever is stated of it before `retire`. `setFootprintLimit` changes the limit; a lowered limit is applied to each process as its footprint next changes, not by a scan. (c) One sleeping mutex, the thread's turn, is held for a whole step and by the readers of jetsam events (`jetsamEvent`, `oldestJetsamSerial`, `acknowledgeJetsam`), so the ledger needs no lock a termination would hold; `MemoryPressureHost.terminateForMemory` therefore must not read events. (d) Sleeping uses the scheduler boundary the memory lock already uses (`KernelSleepLockBackend.wait64`/`wake`) on two counters: the thread sleeps on a wake count read before its step, which `kick` advances (a statement over the limit, a reclamation request, an acknowledgement, `retire`, and the composition's own threshold and period notices), so a wake during a step is not lost; waiting allocations sleep on an answer count read before they look at their ticket. The boundary has no timed wait, so the "period for a new reading" of MM-190 is a `kick` from the composition's timer. `MemoryPressureService.run` is not used: `KernelMemoryPressure.run` is the body, because it must also rest on unapplied records. (e) Free memory is the composition's ordinary free frames times the page size, read under the memory lock; after each reclamation step the thread carries the changed footprints to `MemoryCallMachine.memoryFootprintChanged`. (f) What is not tarwin-mm's is `MemoryPressureHost`: event delivery, termination that returns once the memory is released, whether a waiting thread is being terminated, and the rule 5 panic. Measured in a debug build on the host: stating and applying a footprint change costs 15 µs among 1,024 processes and 39 µs among 131,072 (the victim tree is seven levels deeper and colder); a step with nothing to apply costs 7.6 µs with either.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.5 puts jetsam in its own kernel thread and section 13.10 makes the footprint limit and the band order normative, but `MemoryPressureService` (MM-190) had no machine in any kernel, so none of it could run. AGENTS.md forbids a cost that grows with the number of processes: a chain of changed records makes a band or footprint change constant for its caller and a step proportional to what changed, where rebuilding or scanning the index would not be. The index must have one writer because `criticalPressureAction` holds it across a termination that sleeps; a spin-locked statement cannot wait for that. Checking the limit in the pressure thread keeps termination out of the fault and call paths (which hold the memory lock) and puts every jetsam termination and its event in one place. Sleeping on counters read before the work is the lost-wake-up rule `KernelSleepLockBackend` documents. Tests: `tarwin-mm/memory-kernel/Tests/TarwinMemoryKernelTests/PressureTests.swift` (limit, ledger room, band order, a repeated pass, jetsam after reclamation with the kept process's data intact, rule 5, waiting allocations, the thread's sleep and wake, and the two scale measurements).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2668, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
