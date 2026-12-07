import DocKit

/// DocKit conversion of `MM-190` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-190 — The memory-pressure thread (§13.10, §14.5) is MemoryPressureService in tarwin-mm…", path: "tarwin/decisions/mm/mm-190-the-memory-pressure-thread-13-10-14-5-a851216e")
enum DecisionMM190TheMemoryPressureThread1310A851216E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The memory-pressure thread (§13.10, §14.5) is `MemoryPressureService` in `tarwin-mm` (`PressureThread.swift`): `run` is the thread's body and never returns, `step` is one bounded iteration, and the rest of the kernel is the protocol `MemoryPressureMachine` (free memory, one reclamation step, delivery of the System channel event `memoryPressure` to one process, termination, the wait queue, parking, the rule 5 panic). A step reads free memory, derives the level from `MemoryPressureThresholds` (warning, critical, and a relief margin: a level is entered at or below its boundary and left only above boundary plus relief), and when the level changed signals every process outside the system-critical band, lowest band first, with the new level; `normal` is signalled the same way when pressure ends, with the wire values of LibTessera's `MemoryPressureLevel`. A pass that a process cannot take stops there and is repeated from the lowest band on the next step. Then the step does at most one thing: one reclamation step when the level is not normal or an allocation is waiting, or, when reclamation is exhausted and free memory is at or below the critical threshold, one jetsam termination through `criticalPressureAction`. `terminate` returns only when the victim's memory is released. Sleepable allocations wait through `allocate(in:machine:attempt:)`: `anyContext` is one attempt; `sleepable` repeats the attempt while `ReclamationTickets` reports memory freed since the attempt began, and fails when the pressure thread ran for the request and had nothing to free without jetsam being due, or the thread is interrupted. Requests are numbered and a step answers only requests made before it began. `JetsamEventLedger` gains `acknowledge(through:)`: its slots are a ring over the serials, and an acknowledged event's slot is reused. This supersedes MM-149 where it says events are never rewritten; lookup is still direct by serial.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec requires the thread, the signalling order and the wait, and fixes none of the mechanism. One bounded action per step keeps the lock the composition holds around a step short and lets a level change or a new request be seen between actions. Signalling on a change of level, with a relief margin, bounds how often every process is visited; a step that does not signal costs the same for any number of processes (`pressureThreadStepCostDoesNotFollowProcessCount`). Stopping a pass at the first failure keeps a higher band from learning of a level before a lower one. LibTessera's level type has `Normal`, so a process told `Critical` has to be told when it ends. Jetsam is tied to the reading of free memory, never to a waiting allocation alone: a request that cannot be met while memory is plentiful must fail, not kill processes. Waiting for a victim's memory before the next reading prevents terminating a second process for memory the first is about to return. Numbering requests closes the race in which a step that found nothing answers an allocation that failed after the step looked. The ledger could previously never be emptied, so after its capacity in events no process could be jetsammed again; unacknowledged events are still never overwritten.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1699, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
