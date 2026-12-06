import DocKit

/// Conceptual documentation for the composition of job freezing with exact
/// thread execution state and process termination.
@DocPage(title: "Job freeze execution", path: "tarwin/task/job-freeze-execution")
enum JobFreezeExecutionGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `Job.freeze` is not only a scheduler veto. It is an execution-lifecycle contract: every thread of the job must stop at its next return to user space, remain unable to consume CPU while frozen and interact correctly with kill, process termination, thaw and teardown. The freeze execution composition joins `JobFreezeController` with `ProcessExecutionLifecycle` so those edges cannot diverge.
        """#)

        DocText("Atomic registration").docHeading(1).tocID("atomic-registration")

        DocText(#"""
        Every execution thread needs exactly one freeze registration because thread identifiers are kernel-global. `registerMainThreadWithFreeze` runs while process creation is still unpublished, and `admitThreadWithFreeze` validates freeze capacity and duplicate ownership before installing execution membership. If execution admission then refuses the thread, the freeze registration is rolled back in the same serialized edge. Freeze-capacity refusal therefore never consumes process thread membership, and a malformed execution thread never leaves a freeze record behind.
        """#)

        DocText("Precedence at user return").docHeading(1).tocID("precedence-at-user-return")

        DocText(#"""
        The return-to-user boundary is shared by execution death, terminal job standing and freeze policy. A thread already in the execution registry's `stopping` phase owes its kill or process-termination safe point there, so `returnToUserWithFreeze` completes that stop instead of putting the thread into the freeze controller's stopped set. Only a thread that remains runnable is evaluated against job standing: terminal standing commits it to permanent `stoppedAtTerminalUserReturn`; otherwise a frozen job commits it to `stoppedAtUserReturn`. In either stopped location the scheduler stop bit is installed before the thread can execute another user instruction, and a terminal stop has no thaw release path.
        """#)

        DocText("Termination of an already stopped thread").docHeading(1).tocID("termination-of-an-already-stopped-thread")

        DocText(#"""
        A thread committed to `stoppedAtUserReturn` or `stoppedAtTerminalUserReturn` is already at the architectural boundary process termination needs. `terminateWithFreeze` supplies that evidence to the execution registry's condemnation sweep, and `requestThreadStopWithFreeze` supplies the same evidence to direct `Thread.kill` authority. The member ends in the same serialized edge and its stopped registration is erased there, so neither a later thaw nor the terminal gate can release an ended thread to the scheduler. Threads anywhere else keep the ordinary safe-point protocol.
        """#)

        DocText(#"""
        This does not change death attribution. The process-exit, kill, crash, job-kill or jetsam claimant remains the only process death cause; freeze location is proof about where the member thread is, never another claimant. Suspended members still end before start, running members that are not frozen still owe one completion, and members already stopping keep their first claimant.
        """#)

        DocText("Teardown ownership").docHeading(1).tocID("teardown-ownership")

        DocText(#"""
        Freeze registration is kernel execution state, so it cannot outlive the execution slot. Ending a thread directly from the freeze stopped set removes that registration immediately as thaw protection; `drainEndedThreadsWithFreeze` then performs the machine owner's teardown, erases any remaining freeze ownership and retires the generationed slot in one serialized successful edge. A refused teardown changes nothing and is retried by the bounded FIFO drain; a successful retirement cannot leave a stale kernel-global identifier that would block or poison a later admission.
        """#)

        DocText("Scale boundary").docHeading(1).tocID("scale-boundary")

        DocText(#"""
        Freeze admission is an expected-logarithmic treap lookup plus the execution registry's own indexed admission. Process condemnation remains proportional to the member threads that must be condemned; it never scans empty freeze capacity or unrelated processes. The scale test drives a 1,024-thread process whose members are all frozen at user return, terminates it in one sweep and retires every slot through bounded teardown.
        """#)
    }
}
