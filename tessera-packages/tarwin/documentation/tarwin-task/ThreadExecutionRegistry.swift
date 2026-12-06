import DocKit

/// Conceptual documentation for the fixed-capacity thread execution registry
/// in `TarwinTaskCore`, including the exact ownership boundary between the
/// registry, object handles, machine-context restore and process teardown.
@DocPage(title: "Thread execution registry", path: "tarwin/task/thread-execution-registry")
enum ThreadExecutionRegistryGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `ProcessThreadRegistry` is the architecture-neutral execution state machine for the simultaneous threads of one Tarwin process. It is deliberately narrower than the object system: object type, rights, handle publication and handle lifetime remain in tarwin-object, while this registry owns only the kernel execution slot whose machine context, kernel stack, shadow stack, lazy vector state and scheduler membership must be exact. That separation matters because a user-visible thread handle can survive thread death, but an execution slot cannot: once execution ends, the slot is pending machine-resource teardown and must never be restored again.
        """#)

        DocText("Ownership edges").docHeading(1).tocID("ownership-edges")

        DocText(#"""
        Admission stores the already validated `ThreadCreateContract` and `ThreadRuntimeState` in fixed caller-pinned backing. Admission itself proves the two contracts describe the same instruction-set architecture and thread-control-block address. A mismatch is refused before the thread identifier enters the registry, so there is no later dispatch path on which lazy vector state and creation geometry can belong to different machine contexts.
        """#)

        DocText(#"""
        Starting a thread is not a bit flip. `start` first composes the process launch contract, creation geometry and runtime state into `MachineContextRestoreContract`. An ISA mismatch, wrong process state or inconsistent thread pointer leaves the thread suspended. Only after the complete restore evidence exists does the registry change the thread from suspended to running and return that evidence to the scheduler or first-entry composer.
        """#)

        DocText(#"""
        Ending execution and retiring the slot are separate edges. Exit, kill completion, kill before first execution, process termination and launch rollback all mark the slot ended exactly once and move it onto the intrusive ended queue. The machine owner then tears down the kernel stack, user shadow stack, machine context and scheduler registration. `retire` is accepted only after that ended state, removes the identifier index and increments the slot generation before reuse. Deferred work carrying an older token cannot mutate the next occupant.
        """#)

        DocText("Kill and process termination").docHeading(1).tocID("kill-and-process-termination")

        DocText(#"""
        `Thread.kill` is a first-claimant safe-point protocol, not an instantaneous rewrite of another thread's registers. A running thread enters `stopping`; the architecture or scheduler owes exactly one `completeStop` at a safe point. A concurrent voluntary `Thread.exit` after that point reports the kill already in progress rather than replacing the claimant. A still-suspended thread can end immediately because no user instruction or kernel boundary is in flight, and launch rollback uses the distinct discarded-before-start cause rather than pretending kill authority was exercised.
        """#)

        DocText(#"""
        `requestStopAll` is the process-wide condemnation sweep. It walks the intrusive active chain once, so its cost is proportional to the member threads it must condemn rather than registry capacity or unrelated processes. Suspended members end immediately, running members enter stopping and members already stopping retain their first claimant. The sweep cannot be constant-time because process termination genuinely owes one stop edge per live member; what must remain impossible is scanning empty slots or unrelated process populations.
        """#)

        DocText("Scale and fixed storage").docHeading(1).tocID("scale-and-fixed-storage")

        DocText(#"""
        The registry allocates nothing. Its storage is the exact per-process backing already accounted with the process image. Identifiers are indexed by a mixed-identifier treap so lookup is expected-logarithmic rather than a scan of the creator-selected width. Active membership is a doubly linked intrusive chain, ended teardown is a doubly linked FIFO, and free slots are an intrusive chain. These chains keep admission, process termination, teardown ordering and retirement proportional to the objects they touch.
        """#)

        DocText(#"""
        `drainEnded` presents at most a bounded number of distinct ended slots to the caller-owned teardown closure. A refusal is rotated behind the rest of the FIFO, so a temporarily unready resource cannot starve independent teardown; within one serialized pass no slot is retried a second time. The rotation is fairness for level-state teardown, not reordering of any user-visible event stream.
        """#)

        DocText(#"""
        Slot generation exhaustion is fail-closed. If a slot reaches the largest generation, retirement does not reinsert it into the free chain. The capacity cost is exact and local to that slot, while wrapping the generation can never make stale kill, restore or teardown authority valid for a later thread. This is the same fixed-storage identity rule lifecycle uses for process generations.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        The package tests are host behavioral and scale evidence over the state machine: exact admission and duplicate refusal, ISA-mismatch refusal before start, machine-restore publication, kill/exit race ownership, process-wide condemnation, bounded teardown rotation, generationed reuse and the full 65,536-thread creator-selected population. They do not by themselves prove dispatch on a booted kernel, architectural trap delivery or integration with tarwin-object handles. Those integration edges remain owned by the syscall, scheduler and architecture compositions that consume this contract.
        """#)
    }
}
