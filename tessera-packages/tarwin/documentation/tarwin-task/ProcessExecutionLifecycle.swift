import DocKit

/// Conceptual documentation for the composition that joins per-process thread
/// execution state, job thread-width policy and exact-once process death.
@DocPage(title: "Process execution lifecycle", path: "tarwin/task/process-execution-lifecycle")
enum ProcessExecutionLifecycleGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `ProcessExecutionLifecycle` is the fixed-storage owner that makes Tarwin's thread and process termination rules one state machine rather than adjacent counters. The object system still owns handles and rights, the memory manager still owns address-space teardown, and the scheduler still owns dispatch. This composition owns the narrower fact those systems must agree on: which generationed execution slots are live members of the process, which claimant first ended the process, and when the process is quiescent enough for termination effects to begin.
        """#)

        DocText("Atomic thread admission").docHeading(1).tocID("atomic-thread-admission")

        DocText(#"""
        Creating an additional thread touches three kinds of authority at once. The job tree decides whether the process may hold another simultaneous thread beneath every ancestor ceiling. The process termination contract decides whether the process is still live and its fixed thread count can grow. The execution registry decides whether the identifier, machine contracts and caller-pinned backing can represent the thread.
        """#)

        DocText(#"""
        The composition validates the job width first, increments process membership, and then admits the execution slot. If execution admission refuses the identifier or machine state, the membership increment is rolled back inside the same serialized operation. A failed creation therefore consumes neither a visible process thread nor later admission width. This is rollback of unpublished creation state, not a death claim and not an observer-visible thread lifetime.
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
        `terminate` is the external first-cause edge for process exit, manage-authorized kill, crash, job kill and jetsam. `.lastThreadExited` is deliberately not accepted as an external cause because it is derived from thread accounting. A manage-less kill is refused before any member is condemned. Once a cause is accepted, every active member is swept in the same serialized mutation: suspended members end immediately, running members enter stopping, and members already stopping keep their first claimant.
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
        The composition adds no allocation and no scan beyond the execution registry it owns. Admission is expected-logarithmic in the process's own resident thread identifiers through the registry treap. Process condemnation is proportional to the member threads it must condemn because the specification genuinely requires one stop edge per member; it never scans empty backing slots or unrelated processes. Teardown remains a bounded FIFO drain with generationed retirement, and the scale test exercises a 4,096-thread process through admission, whole-process condemnation and exact retirement.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests prove the state machine's behavioral edges: admission rollback, job-width refusal, safe-point ownership, first-cause termination, no effects before quiescence, ordered effect commit and large-member sweeps. They do not by themselves wire the owner into tarwin-object handle lifetime, the native syscall providers, the scheduler or architecture trap entry. Those compositions consume this package boundary; the contract here is the exact execution ordering they must preserve.
        """#)
    }
}
