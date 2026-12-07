import DocKit

/// Conceptual documentation for the composition that joins per-process thread
/// execution state, job thread-width policy and exact-once process death.
@DocPage(title: "Process execution lifecycle", path: "tarwin/task/process-execution-lifecycle")
enum ProcessExecutionLifecycleGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `ProcessExecutionLifecycle` is the fixed-storage owner that makes Tarwin's thread and process termination rules one state machine rather than adjacent counters. The object system still owns handles and rights, the memory manager still owns address-space teardown, and the scheduler still owns dispatch. This composition owns the narrower fact those systems must agree on: which generationed execution slots are live members of the process, which claimant first ended the process, and when the process is quiescent enough for termination effects to begin.
        """#)

        DocText("Immutable process launch state").docHeading(1).tocID("immutable-process-launch-state")

        DocText(#"""
        The lifecycle is created for one already validated `ProcessLaunchContract` and keeps that contract for its whole lifetime. Thread start and restore therefore do not accept a fresh process value at every call: they compose machine state from the same ISA, identity — including the immutable main-process bit — keys, memory-tagging mode, `vscale`, shadow-stack configuration and system-call range admitted at process creation. A mismatched main thread fails construction before publication, and an additional thread whose contract or runtime names another ISA is refused before job width or process membership is consumed. Construction also proves the exact live job before the main thread can escape: launch denial, inherited entitlement ceilings, inherited QoS ceilings over the launch contract's immutable initial main-thread class (the exact default or INHERIT_QOS result) and terminal job standing all fail prepublication construction rather than waiting for a repair hook after the first execution member exists. This closes the otherwise subtle edge where a lifecycle numbered as one process could install control-flow state validated for another or could begin with a thread its job never had authority to admit.
        """#)

        DocText("Process information as fixed truth").docHeading(1).tocID("process-information-as-fixed-truth")

        DocText(#"""
        `information` is the complete semantic record behind version-one LibTessera `ProcessInfo`. Process, job and application identity, the main-process bit, start time, visible state, first-claimant exit code and termination reason, cumulative CPU time and live execution population are derived from fixed lifecycle state rather than copied into a parallel object-information record. Live-thread count includes created, running, blocked and stopping members because those threads still own machine state; an ended slot awaiting kernel-stack or shadow-stack teardown is terminated execution and no longer counts.
        """#)

        DocText(#"""
        Handle and memory facts remain owned by the object and memory systems. The lifecycle starts with the specification's exact initial state — one bootstrap-channel handle and the loaded-image memory publication supplied at construction — then accepts current-count and current-byte publications as level state. The close-handles termination effect is the final handle cut-off and the release-memory effect is the final memory cut-off: once either commits, stale publications are refused and the information record reads zero for that resource even if the owning system has no later publication edge. This preserves exact information through the ordered teardown sequence without scanning handle tables, memory maps or retired thread backing.
        """#)

        DocText("Canonical process and job information bytes").docHeading(1).tocID("canonical-process-and-job-information-bytes")

        DocText(#"""
        `ProcessInformationWire` and `JobInformationWire` turn those already consistent semantic snapshots into the exact version-one object-information records. They own only layout, little-endian byte order and validation: process records are 96 bytes, job records 48 bytes, reserved fields write zero and malformed input with a short length, unknown state, unknown termination reason or nonzero reserved space is refused without inventing a partial snapshot. The encoders are write-nothing operations on undersized caller-pinned output, because object information is consumed as one complete versioned record and even a correctly ordered prefix is not evidence of the absent tail.
        """#)

        DocText(#"""
        The codec deliberately does not resample lifecycle, object, memory or job state. Resampling at serialization time would create a second truth that can diverge from the snapshot authority; instead the object owner obtains the semantic value first and the wire codec preserves exactly that value. The one ambiguous wire case is process termination reason zero: version one uses the same encoding for `.exited` and for a live process whose reason field is meaningless, so decoding resolves it through `state`. A terminated process decodes zero as exited, while a live process decodes it as no reason. Encoding refuses a terminated snapshot with no reason before writing anything because such a snapshot has no exact version-one representation, preserving the semantic boundary the specification assigns to readers.
        """#)

        DocText("Atomic thread admission").docHeading(1).tocID("atomic-thread-admission")

        DocText(#"""
        Creating an additional thread touches three kinds of authority at once. The job tree decides whether the process may hold another simultaneous thread beneath every ancestor ceiling. The process termination contract decides whether the process is still live and its fixed thread count can grow. The execution registry decides whether the identifier, machine contracts and caller-pinned backing can represent the thread.
        """#)

        DocText(#"""
        The composition validates the job width first, increments process membership, and then admits the execution slot. If execution admission refuses the identifier or machine state, the membership increment is rolled back inside the same serialized operation. A failed creation therefore consumes neither a visible process thread nor later admission width. This is rollback of unpublished creation state, not a death claim and not an observer-visible thread lifetime.
        """#)

        DocText("Immediate spawn and wire options").docHeading(1).tocID("immediate-spawn-and-wire-options")

        DocText(#"""
        LibTessera `Thread.spawn` is represented by `spawnThread`, not by exposing bare admission and then asking a caller to start the member later. The lifecycle admits one exact generation, invokes the object owner's atomic handle/property publication hook, proves target-CPU ISA-feature evidence and composes first machine restore in the same logical operation. A publication or machine refusal first invokes the object owner's exact withdrawal edge and only then rolls execution admission back, so no thread can run or become visible with missing object authority. The overload taking normalized wire options additionally composes the memory owner's contiguous guard/stack/control reservation into the creation contract before admission; its detached bit and copied diagnostic name stay in the options value for the object/property owner because execution membership neither publishes handles nor owns object metadata. If that first start is refused before user execution, the never-started generation is rolled back immediately: process membership, job width and identifier ownership return to their prior state and no half-created suspended thread escapes the synchronous failure. A process suspension bit is deliberately different from start refusal. It is independent dispatch veto, so spawn under suspension still creates and starts the member while withholding restore evidence until the Manage-authorized resume.
        """#)

        DocText(#"""
        `ThreadSpawnOptionsContract` is the boundary that turns LibTessera wire options into exact execution input before either spawn or later creation can consume backing. Zero stack size is replaced by the caller's supplied default, zero guard size by one architectural page, unknown flags and invalid QoS classes are refused, and the diagnostic name is copied into fixed storage as at most 64 bytes of well-formed UTF-8. The copy is byte-counted rather than NUL terminated, so embedded NUL bytes remain data while truncated sequences, overlong forms, surrogates and out-of-range scalars are malformed input. Only after that normalization does `ThreadSpawnLayout` apply page rounding and guard floor geometry.
        """#)


        DocText("Deadline reservations belong to execution generations").docHeading(1).tocID("deadline-reservations-belong-to-execution-generations")

        DocText(#"""
        `setThreadRealtime` validates the public budget/period/deadline shape kernel-side, requires realtime entitlement evidence, proves the exact generationed token is still schedulable, and charges the rounded-up reservation fraction through the job ancestry before installing it in the execution slot. Replacement uses one job-accounting exchange so lowering or raising a reservation cannot temporarily leak or double-charge bandwidth; a refusal leaves both the old registry reservation and the job totals untouched. Successful installation requests deadline scheduling class exactly because realtime ownership and ordinary QoS ownership are different scheduling domains.
        """#)

        DocText(#"""
        The release edge is equally causal. Voluntary exit, exception termination, kill completion, whole-process condemnation and unpublished creation rollback first make the execution generation unable to consume the reserved bandwidth, then debit exactly that reservation from the process's job ancestry. The registry retains no live realtime contract on an ended slot, so generation reuse cannot inherit another thread's entitlement, while the lifecycle drains the aggregate pending release through `JobTable` in the same end operation. Terminal job standing remains failure evidence rather than a route that silently leaks accounting.
        """#)

        DocText(#"""
        Execution end is not the only release path. LibTessera permits the system to revoke realtime admission under thermal pressure, dropping the thread to `UserInteractive` with the drop visible through `Thread.info`. `revokeThreadRealtime` is that inverse edge: the power or thermal owner selects the threads, and this composition serializes removal of the generationed contract, the QoS drop and the exact once-only job ancestry debit so no interleaving can observe reserved bandwidth whose execution state already reads as ordinary QoS, or the reverse. The thread survives with its generation and machine state, so revocation is distinguished from execution end in both directions: stopping or ended generations are refused because kill/end authority already owns their release, a thread without a reservation reports that fact rather than a repeatable success, and a revoked thread may later reinstall through the ordinary entitled admission path because thermal withdrawal is not a permanent denial.
        """#)

        DocText("Process suspension as one level").docHeading(1).tocID("process-suspension-as-one-level")

        DocText(#"""
        `Process.suspend` and `Process.resume` are process-wide control-flow state, not a batch edit of every thread. The lifecycle therefore keeps one exact Manage-authorized suspension bit. Setting it never scans the member list, rewrites per-thread execution state or rewinds a kernel operation already in flight; it vetoes machine-restore proof for user dispatch while the bit is set. Threads that reach a return-to-user boundary remain inside the kernel until resume, while voluntary exit, kill, crash, job termination and other kernel-owned death edges continue normally.
        """#)

        DocText(#"""
        Starting a thread is a lifetime transition separate from dispatch authority. If the process is already suspended, `startThread` still performs the valid created-to-runnable transition but answers `startedButSuspended` rather than handing out restore evidence. Resume clears only the process-local veto and never erases independent scheduler blocking, job freeze, terminal job standing or kill state. When process suspension and job freeze meet at the same boundary, terminal job standing wins first because it is irreversible; otherwise the suspension hold happens before freeze registration, so thaw cannot release a stop that freeze never owned. If freeze stopped the thread first, thaw can release exactly that freeze stop while process suspension continues to hold dispatch independently.
        """#)

        DocText(#"""
        The same owner exposes the process-information state. A never-started unsuspended process is created, a live unsuspended process that has started a member is running, and a live suspended process is suspended whether or not a member has started. Once any death claimant wins, transitional stopping and cleanup report running rather than suspended; the public terminated edge is the completion of the ordered close, memory-release, observer-notification and job-accounting commit, not merely the first death claim. This keeps the information value derived from execution and termination truth rather than a parallel copy that could diverge during races.
        """#)


        DocText("Process CPU accounting").docHeading(1).tocID("process-cpu-accounting")

        DocText(#"""
        Process CPU time is cumulative execution truth, not a scan of currently resident thread slots. Normal dispatch is admitted before execution through `admitThreadCPU`: the lifecycle proves process-counter headroom and exact generation chargeability, then `JobTable` reserves budget in every job ancestor before the thread may run. The reservation itself is not process CPU time. At the measured execution boundary `settleThreadCPU` releases the reservation, applies only consumed nanoseconds to the job ancestry and advances the exact thread generation and process total in the same serialized composition. A cancelled admission represents execution that never began and changes no CPU counter. The direct `chargeThreadCPU` edge is only the same-edge convenience composition of admission plus settlement, not a bypass around inherited job ceilings.

        Time consumed by a condemned member while it reaches its safe point remains real process CPU time; the exact thread-end edge is the cut-off. Ended slots can later retire and be reused without subtracting or losing the process total, because the total is fixed process state rather than a sum reconstructed from mutable per-generation backing. The scheduler must settle or cancel every admission before publishing a block or end edge for the same interval; violating that order is integrity evidence, not a recoverable user refusal.
        """#)

        DocText("Thread death and the last member").docHeading(1).tocID("thread-death-and-the-last-member")

        DocText(#"""
        Before an external process-death claim, every execution end uses one membership-accounting edge. Voluntary `Thread.exit`, direct kill before start and kill completed at a safe point each remove exactly one live member. When that removal makes the count zero and no external claimant exists, the process death cause is `.lastThreadExited`. An external claim instead withdraws all remaining live membership atomically as part of the claim; later safe points are quiescence evidence for that death, not additional membership debits. Ended slots can remain in fixed backing while kernel stacks, shadow stacks and machine resources drain, but they are no longer live membership.
        """#)

        DocText(#"""
        A thread that is already stopping cannot turn a later voluntary exit into a second claimant. The architecture or scheduler owes exactly one safe-point completion; before a process claim that completion is the edge that debits membership, and after the claim it is the edge that proves quiescence. This ordering is what prevents a kill racing an exit from either losing attribution or releasing process resources while the thread still executes.
        """#)

        DocText("First-cause process termination").docHeading(1).tocID("first-cause-process-termination")

        DocText(#"""
        `terminate` is the external first-cause edge for process exit, manage-authorized kill, crash, job kill and jetsam. `.lastThreadExited` is deliberately not accepted as an external cause because it is derived from thread accounting. A manage-less kill is refused before any member is condemned. The resource summary attached to every thread-end or process-claim edge must name the lifecycle's exact job; a cross-job summary is an inconsistent membership proof and mutates nothing. `.jobKilled` additionally requires the job table's terminal standing for that exact job, so a caller cannot invent death attribution by naming a cause. Once a cause is accepted, every active member is swept in the same serialized mutation: suspended members end immediately, running members enter stopping, and members already stopping keep their first claimant.
        """#)

        DocText(#"""
        Later exit, kill, crash, job-kill and jetsam attempts are only refused death claimants; they do not rewrite the cause or repeat the sweep. Thread safe points after the first claim are quiescence evidence for the existing termination, not new process deaths.
        """#)

        DocText("Exact termination codes").docHeading(1).tocID("exact-termination-codes")

        DocText(#"""
        The death claimant carries the code that Object.info later exposes. Voluntary `Thread.exit` stores its exact `Int64` in the thread's generationed execution slot before membership accounting runs. If that thread is the last live member and no external claimant exists, the same code becomes the process's `.lastThreadExited` termination code; if kill authority already won the thread race, the late exit call neither changes the end cause nor overwrites the thread's terminal zero. Kill-before-start, safe-point kill, exception-directed thread termination and creation rollback likewise record zero because no user exit path ran.
        """#)

        DocText(#"""
        `Process.exit` is an external process claim and therefore carries its caller's exact code at the claim edge rather than waiting for a particular member to stop. A crash claim carries the TIR runtime code when the exception has one and zero for a machine fault with no runtime code. Manage-authorized process kill, job kill and jetsam publish zero because no user exit ran. Once the first claimant wins, both reason and code are immutable: a racing exit cannot rewrite a crash, and a late kill cannot rewrite an exit.
        """#)

        DocText("Quiescence before termination effects").docHeading(1).tocID("quiescence-before-termination-effects")

        DocText(#"""
        The section 11.5 effects withdraw resources that running threads can still use. `commitTermination` therefore returns `awaitingThreadStop` while any member remains active and invokes no close, memory-release, observer or accounting closure in that state. Only when active membership reaches zero does the underlying termination contract perform the ordered effects: close handles, release memory, notify observers with TERMINATED, then update job accounting. A refusal still stops the sequence at its exact step and a retry resumes there rather than repeating earlier effects.
        """#)

        DocText("Scale boundary").docHeading(1).tocID("scale-boundary")

        DocText(#"""
        The composition adds no allocation and no scan beyond the execution registry it owns. Admission is expected-logarithmic in the process's own resident thread identifiers through the registry treap. Process information copies only fixed per-process fields and is included in the 1,024-member scale gate; canonical process/job information encoding and parsing are fixed-size loops over 96 or 48 bytes with their own repeated-operation scale gate. Job QoS ceilings are evaluated through ancestry state at the admission or mutation edge, before width, membership or realtime bandwidth can mutate; a deadline reservation is also class-five admission and cannot bypass a lower inherited ceiling merely because its bandwidth cap admits it. Runtime thread-pointer replacement is one exact generation lookup plus fixed geometry and memory-owner proofs, with a 1,024-member scale gate covering replacement, snapshots and restores. Realtime install and release use fixed per-slot ownership plus aggregate per-process pending totals, so a whole-process reservation release never scans retired backing beyond the member condemnation the process already owes. Process condemnation is proportional to the member threads it must condemn because the specification genuinely requires one stop edge per member; it never scans empty backing slots or unrelated processes. Teardown remains a bounded FIFO drain with generationed retirement, and the scale tests exercise a 4,096-thread process through admission, whole-process condemnation and exact retirement plus 1,024 realtime reservations through install, condemnation and exact release.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests prove the state machine's behavioral edges: immutable launch/ISA pairing, complete process-information identity and resource cut-offs, first-claimant termination-reason publication, admission rollback, job-width refusal, exact realtime admission/replacement/refusal and release at exit or process death, Manage-authorized process suspension and its interaction with freeze and terminal standing, process CPU preservation across retirement and overflow refusal, safe-point ownership, first-cause termination, no effects before quiescence, ordered effect commit and large-member sweeps. They do not by themselves wire the owner into tarwin-object handle lifetime, the native syscall providers, the scheduler or architecture trap entry. Those compositions consume this package boundary; the contract here is the exact execution ordering and information truth they must preserve.
        """#)
    }
}
