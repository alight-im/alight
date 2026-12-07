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

        Extended-vector capability is machine evidence, not an ISA synonym. `ThreadRuntimeState` is constructed with the exact `ExtendedVectorUnits` mask admitted by the processor or placement owner for the CPUs available to the process. The lifecycle fixes the main thread's mask as process placement evidence and refuses a later member carrying a different mask, because capability is not a per-thread preference. Unknown bits and cross-ISA evidence fail construction closed, while an architecturally optional but absent unit answers unsupported at first use and never enters the lazy save mask. Ordinary floating-point/vector state remains eager at every switch; SVE and SME on aarch64 or AMX on x64 become lazy per-thread state only after the supported first-use trap enables them.
        """#)

        DocText(#"""
        Starting a thread is not a bit flip. `start` first composes the process launch contract, creation geometry, runtime state and target-CPU ISA-feature evidence into `MachineContextRestoreContract`. An ISA mismatch, wrong process state, deficient CPU feature proof or inconsistent initial thread pointer leaves the thread suspended. Only after the complete restore evidence exists does the registry change the thread from suspended to running and return that evidence to the scheduler or first-entry composer. Migration restore uses the same target-CPU proof for every later dispatch.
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

        DocText("Thread information truth").docHeading(1).tocID("thread-information-truth")

        DocText(#"""
        LibTessera `ThreadInfo` has only four execution states: created, running, blocked and terminated. The registry derives that value from the same generationed state that controls dispatch rather than maintaining a parallel object-information copy. A suspended-not-started thread is created. A thread running user code or committed to a kernel boundary is running. Scheduler wait/wake evidence can mark it blocked and later runnable again. Internal kill stopping is deliberately not a fifth user state: until the safe point completes, information keeps reporting whether that still-live execution was runnable or blocked, and the end edge alone publishes terminated.
        """#)

        DocText(#"""
        `ThreadInformation` is the semantic projection of one exact generationed snapshot. The thread identifier, state, QoS, exit code and CPU time come from that snapshot; the process identifier comes from the immutable launch contract of the owning `ProcessExecutionLifecycle`, never from a second object-owner input that could disagree. `ThreadInformationWire` then serializes that already consistent semantic value as the canonical 48-byte little-endian version-one record, zeroing and validating the reserved word. Unknown state values, unknown QoS classes, short input and nonzero reserved bytes are malformed input, while an undersized output is left unchanged because even a correct prefix is not a complete object-information answer.
        """#)

        DocText(#"""
        QoS is exact execution-generation state. Admission carries the class selected at creation, including the main thread's class at process construction, and refuses a value outside LibTessera's zero-through-five classes. `setRequestedQoS` is only the mutation edge: job ceilings, realtime entitlement and thermal lowering remain the responsibility of the job, object and scheduler-policy owners that call it. A thread already stopping cannot receive a new execution policy because kill authority has already ended its future scheduling domain; an ended generation can never accept one.
        """#)

        DocText(#"""
        Deadline realtime is fixed generation state rather than scheduler metadata that can outlive execution. `ThreadRealtimeContract` converts computation divided by period into integer parts per billion with full-width arithmetic rounded upward, so the admitted charge never under-declares bandwidth. The registry accepts installation only for an exact live or suspended generation, replaces the old charge atomically in its fixed aggregate, and marks the generation for deadline scheduling. Ending execution removes the contract before the slot enters teardown and contributes its exact charge to the process-level pending release total; retiring or reusing backing can therefore never resurrect the reservation of an older generation. Job entitlement, ancestry ceilings and terminal standing are enforced by `ProcessExecutionLifecycle`, not duplicated inside the registry. Thermal-pressure revocation is the inverse execution-state edge on the same ownership boundary: `revokeRealtime` removes the contract from a still-live generation, drops its requested class to `UserInteractive` in the same mutation and returns the exact charge for the lifecycle's synchronized job debit. Stopping and ended generations are refused because the end edge already owns their release, so a thermal withdrawal can never double-debit the ancestry or steal a kill claimant's accounting.
        """#)

        DocText(#"""
        CPU time is cumulative evidence owned per generation. `chargeCPU` accepts nonzero scheduler-measured nanoseconds for unblocked running or stopping generations, applies the whole charge atomically and refuses overflow rather than publishing a wrapped value. A created or currently blocked thread cannot simultaneously be consuming execution CPU, while an ended or retired generation cannot accrue more. The scheduler must therefore charge a running boundary before publishing the block edge, and before it presents voluntary exit, exception termination or safe-point completion; this is the same causal ordering that keeps machine context and teardown exact.
        """#)

        DocText(#"""
        Blocking state is also causal evidence. A thread that the registry believes is blocked cannot simultaneously take a synchronous fault-first-use trap or make a voluntary `Thread.exit` call, so those edges are refused until wake evidence makes it runnable. Kill authority remains valid for a blocked thread: the architecture or scheduler still owes the ordinary safe-point completion, but user-visible information continues to report blocked while that completion is pending. A process-death claim does not close the execution-truth domain early: a condemned thread can still wake or consume CPU while reaching its safe point. The exact thread-end edge is the boundary after which blocked state, QoS, thread-pointer replacement and CPU mutation become impossible, even while machine resources await teardown.

        The runtime thread pointer follows the same exact-generation rule. `replaceThreadPointer` is the execution half of LibTessera `Thread.setTlsBase`: it accepts only a running unblocked generation, a nonzero aligned replacement outside that thread's own stack and guard, and the memory owner's proof of the whole replacement control-block extent. The mutation is atomic, so malformed geometry, missing ownership evidence or a race into stopping leaves the prior value intact. Snapshots and later restore contracts report the current runtime value, while a suspended generation that has never run remains tied to its initial creation proof.
        """#)

        DocText("Scale and fixed storage").docHeading(1).tocID("scale-and-fixed-storage")

        DocText(#"""
        The registry allocates nothing. Its storage is the exact per-process backing already accounted with the process image. Identifiers are indexed by a mixed-identifier treap so lookup is expected-logarithmic rather than a scan of the creator-selected width. Active membership is a doubly linked intrusive chain, ended teardown is a doubly linked FIFO, and free slots are an intrusive chain. These chains keep admission, process termination, teardown ordering and retirement proportional to the objects they touch.
        """#)

        DocText(#"""
        `drainEnded` presents at most a bounded number of distinct ended slots to the caller-owned teardown closure. A refusal is rotated behind the rest of the FIFO, so a temporarily unready resource cannot starve independent teardown; within one serialized pass no slot is retried a second time. The rotation is fairness for level-state teardown, not reordering of any user-visible event stream.

        `drainEndedResources` is the exact production teardown form when user-memory ownership matters. Kernel execution resources and user stack/TLS resources commit as separate atomic classes recorded in the slot, so retrying after a refusal cannot repeat the class that already committed. The exact end cause then decides whether the user edge is required: voluntary exit and never-published creation rollback are reclaimable per thread, while kill, kill-before-start, exception-directed termination and process condemnation retain user memory until process address-space teardown. The freeze-aware lifecycle composition removes freeze registration as part of the kernel-resource edge, never as a user-memory operation.
        """#)

        DocText(#"""
        Slot generation exhaustion is fail-closed. If a slot reaches the largest generation, retirement does not reinsert it into the free chain. The capacity cost is exact and local to that slot, while wrapping the generation can never make stale kill, restore or teardown authority valid for a later thread. This is the same fixed-storage identity rule lifecycle uses for process generations.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        The package tests are host behavioral and scale evidence over the state machine: exact admission and duplicate refusal, ISA-mismatch refusal before start, machine-restore publication, kill/exit race ownership, process-wide condemnation, bounded teardown rotation, generationed reuse, thread-information state/QoS/CPU transitions across 4,096 live threads and the full 65,536-thread creator-selected population. They do not by themselves prove dispatch on a booted kernel, architectural trap delivery or integration with tarwin-object handles. Those integration edges remain owned by the syscall, scheduler and architecture compositions that consume this contract.
        """#)
    }
}
