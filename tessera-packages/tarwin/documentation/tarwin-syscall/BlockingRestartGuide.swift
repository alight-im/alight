import DocKit

/// Conceptual guide to blocking system calls: exactly-once completion,
/// deadline admission, freeze and termination interaction, and the
/// primitive-aware restart edges of the kernel's park machinery.
@DocPage(title: "Tarwin blocking-call edges", path: "tarwin/syscall/blocking-restart")
enum BlockingRestartGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A blocking system call is a race between four events: the condition the thread waits for, its deadline, a cancellation and the end of the thread itself. The user-visible contract is exactly once — one completion, one outcome, never two, never none while the thread lives — but the specification does not name the kernel-internal arbitration that delivers it. That arbitration is the lane's park machinery, and its correctness comes from a small number of exact edges rather than from the size of any wait queue. Every decision the machinery makes is a pure function of the park state and the event, so conformance evidence can pin the semantics independently of any scheduler.
        """#)

        DocText("Exactly once").docHeading(1).tocID("exactly-once")

        DocText(#"""
        Completion, timeout, cancellation and termination race through one exactly-once park-state claim. The first non-pending claimant owns the user-visible outcome; a late event is discarded rather than producing a second completion or mutating the result. This is stronger than careful locking: events arrive on different processors under different locks — a timer interrupt, a channel close, a peer's destruction, a kill — and no lock ordering can serialize them all. The atomic fixed-word claim can, at constant cost, with no allocation and no scan of wait queues. Once the token is terminal, nothing manufactures a second result, and whichever event won decides everything the caller observes.
        """#)

        DocText(#"""
        Publication is the dangerous interval. A restartable blocking call first examines its condition under the condition owner's serialization: if the condition already holds, no waiter is ever published and the call finishes before publishing. Only when the condition is false does the call publish its waiter — and publishing is exactly what makes completion visible to the waiter. After publication the condition and the park token are rechecked before sleeping. A terminal token wins even over a simultaneously true condition, because exactly once outranks promptness. And a waiting thread that itself observes the condition true at the recheck must claim completion and unlink its own waiter rather than sleeping: sleeping would wait for a wake that has, in every ordering that matters, already happened.
        """#)

        DocText("Deadlines").docHeading(1).tocID("deadlines")

        DocText(#"""
        A deadline equal to the current monotonic time is already expired. Admitting the park and then waking the thread for the same instant would invent an ordering the words "deadline passes" do not contain, so a call first examining an expired deadline publishes no waiter at all. What expiry means is the primitive's own contract, not a shared error: for `Thread.sleep` expiry is the call's successful completion — sleeping is itself the deadline operation, and deadline zero is a yield — while for a bounded wait expiry is Timeout, because the deadline there is only the wait's bound. `UInt64.max` never expires; it is the infinite deadline, not a very large finite one.
        """#)

        DocText("Freeze, termination and cancellation").docHeading(1).tocID("freeze-termination")

        DocText(#"""
        Job freeze does not cancel or restart a blocking system call. Freeze stops threads at the next return to user; it does not rewind kernel operations. The thread remains parked in the operation, and the freeze gate applies only when that operation produces its real result and the thread next returns to user. Inventing a restart would make an asynchronous completion possibly observe a call its owner never completed. Termination is stronger: a terminating thread never resumes, so its park ends without a user-visible result at all. There is no generic interrupted error anywhere in the design — where a primitive's own contract admits cancellation or timeout, the exact outcome is that contract's outcome, and nothing else exists.
        """#)

        DocText(#"""
        Process termination causes have no priority order either. The first of last-thread exit, an explicit process exit, a manage kill or jetsam to claim the process termination bit owns the one transition; later causes are superseded. Ranking simultaneous causes would be machinery for a distinction no observer can make. Cleanup publishes in a fixed order — handles, memory, the terminated observers, then job accounting — because publication after resource release is what prevents an observer from racing live handles or memory.
        """#)

        DocText("Primitive-aware restart edges").docHeading(1).tocID("restart-edges")

        DocText(#"""
        There is no uniform restart rule, because the primitives' contracts differ. A spurious wake of a wait-on-address may simply succeed to user code: the caller loops on its own condition, that is the primitive's documented shape. A spurious wake of a sleep revalidates only the deadline. Object and queue waits revalidate their condition. No cancellation is invented for sleeps, wait-on-address, ports or object waits — their contracts do not admit one. A virtual CPU's cancelled run finishes as its successful cancelled-run exit, because the run's own contract makes cancellation an exit kind rather than an error, while a cancelled fence wait finishes Cancelled. Freeze never changes any of these outcomes. Applying one rule to every blocking call would create results the individual contracts do not admit; the edge layer therefore decides events per primitive, and the conformance oracle pins each pairing.
        """#)

        DocText("Cost shape and composition").docHeading(1).tocID("composition")

        DocText(#"""
        Every decision here is fixed-cost word comparison: the admission check, the exactly-once claim, the terminal-edge precedence and the per-primitive event resolution are all independent of the number of waiters, threads or outstanding operations. What remains for a kernel composition is to route its real events — timer interrupts, object destruction, peer closure, kills — into the same edges. A composition that answers them differently has not tuned the policy; it has forked the externally visible completion contract, because the outcome of a raced completion is observable user evidence.
        """#)
    }
}
