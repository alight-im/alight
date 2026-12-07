import DocKit

/// DocKit conversion of `IP-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-073 — TarwinIPCKernel owns the native kernel's timer objects: KernelTimerSpace pools timer…", path: "tarwin/decisions/ip/ip-073-tarwinipckernel-owns-the-native-kernel-s-timer-objects-bbd19977")
enum DecisionIP073TarwinipckernelOwnsTheNativeKernelSBBD19977 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinIPCKernel` owns the native kernel's timer objects: `KernelTimerSpace` pools timer objects in boot storage and keeps their deadlines in shards, one `TimerTable` behind one spin lock each, which a kernel sizes at one per CPU; `KernelTimerContext` conforms to `TimerCaller` so `TimerCalls` composes over the native call context. A timer joins the shard of the CPU that created it, or the next shard with room, and never moves. Each shard publishes its earliest deadline in an atomic word, and the machine's `timerDeadlineChanged(shard:deadline:)` is called, with no lock held, only when a call made it sooner. `TimerCaller.withTimers` now receives the source handle name so an owner with several tables can lock the one that holds the timer. `TimerCallMachine.wakeEntitled` answers `tessera.power.wake` for the calling process at each call. Destruction and `Port.cancel` of an arming only queue the timer under the space's leaf lock; `settle` carries them out and `reclaim` returns slots after the object space's read epoch, as for ports. `TimerTable.cancelled` completes an arming `Port.cancel` reached as Cancelled when its owner is told rather than at its deadline; a periodic arming cancelled on its port without its owner being told ends with Cancelled at its next turn, and a periodic arming whose port is gone is withdrawn at its next turn. Lock order: handle table, shard, port, wait bucket, then the space's gate. Timers armed through a port's submission ring, which arrive under the port lock, before the shard lock, are IP-074.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §17.2 rule 3 programs deadline timers on the per-CPU architectural timer, so a table per CPU lets CPUs arm and fire unrelated timers without sharing a lock, and a timer that stays in its creator's shard fires on the CPU most likely to hold its owner's state. A CPU reprograms its comparator only for an earlier deadline; a later one costs one spurious interrupt at most, which is cheaper than an interprocessor request on every cancel. The call context exposes no entitlement query, so the machine, which owns process state, answers it. §16.5 requires a cancelled operation to complete promptly with Cancelled; before this the completion of a timer cancelled through its port appeared only when the deadline came, which for a far deadline is never. A periodic timer on a destroyed port could never deliver again (koids are not reused) yet was programmed for ever.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2534, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
