import DocKit

/// Conceptual reference for kcore synchronization primitives and the exact
/// ordering, waking and ownership boundaries between kcore and the scheduler.
@DocPage(title: "kcore synchronization", path: "tarwin/kcore/synchronization")
enum KernelCoreSynchronization {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        kcore synchronization primitives split mechanism from policy. kcore owns fixed-storage atomic state machines: who may enter, how publication is ordered, when a wait can be lost and when a wake is chained. The architecture owns interrupt masking and processor relaxation. The scheduler owns thread identity, runnability, sleep queues, interruption and priority inheritance. No primitive hides one of those ownership boundaries behind a convenient package-local abstraction.
        """#)

        DocText("Interrupt-masking spin locks").docHeading(1).tocID("interrupt-spin-locks")

        DocText(#"""
        RawSpinLock is atomic mutual exclusion for a short any-context critical section. TicketSpinLock adds FIFO admission: a locker takes the next ticket and owns the lock when the owner counter equals it. Neither knows what an interrupt is. InterruptMaskingSpinLock and InterruptMaskingTicketSpinLock are generic over KernelInterruptMask, so kcore never reads DAIF, EFLAGS, sie or another privileged register directly.
        """#)

        DocText(#"""
        The ordering is part of the primitive. Masking happens before the first acquisition atomic; restoration happens after the unlock release edge. A failed try masks and immediately restores and transfers no token. A successful lock returns the architecture's complete prior mask token, and the caller must present exactly that token on the same CPU. A boolean cannot represent nesting correctly because an inner restore must not reopen interrupts that an outer critical section had already masked.
        """#)

        DocText("Sequence locking").docHeading(1).tocID("sequence-locking")

        DocText(#"""
        KernelSeqLock carries writer exclusion in the low bit of its sequence word. A writer compare-exchanges an even sequence to the next odd value with acquire ordering and publishes completion with a release increment. Readers take an acquire begin, copy bounded protected data, and validate with a system-scope seq-cst fence and sequence reload. A retry means the copy may have spanned a publication; a successful validation means the copy did not tear.
        """#)

        DocText(#"""
        Reader bodies must be bounded copy-out transactions. Returning a reference into protected storage would defeat validation because the writer can change the referent after the sequence check. Sequence locking is appropriate only where readers can retry or fall back and writers are short; it is not a replacement for sleeping reader-writer exclusion.
        """#)

        DocText("Sleeping mutex").docHeading(1).tocID("sleeping-mutex")

        DocText(#"""
        KernelMutex implements the owner-word shape required for priority inheritance: low bits hold a nonzero scheduler-owned owner token and the high bit represents wait demand. kcore owns the exact compare-exchange state machine. KernelSleepLockBackend is the narrow scheduler boundary for current thread token, owner runnability, bounded spin pause, atomic wait-on-address queueing, wake and priority propagation.
        """#)

        DocText(#"""
        Acquisition spins adaptively only while the backend says the owner can run, then publishes demand before entering the backend's atomic wait. Wakeups do not receive forged ownership; they race the ordinary acquisition path again, so a killed, mis-woken or reprioritized waiter cannot become owner by accident. The demand bit is chained exactly: unlock leaves it in the free word while a fixed-storage count says waiters may still be asleep, and the owner that observes it clears it only when that count reaches zero.
        """#)

        DocText("Reader-writer lock").docHeading(1).tocID("reader-writer-lock")

        DocText(#"""
        KernelRwLock uses one fixed 64-bit state word: active shared owners, the exact joined waiting-writer count and the exclusive-active bit. The first waiting writer closes the lock to new shared owners, providing writer preference without pretending writer FIFO ordering is required. Readers and writers sleep on separate generation words so progress for one class does not wake the other unnecessarily.
        """#)

        DocText(#"""
        Multiple shared owners cannot be represented in one owner word. The backend therefore owns ownership registration for priority inheritance and applies late registration retroactively to already queued waiters. kcore still owns admission and generation ordering; the scheduler still owns thread identity and donation. Ownership tokens are validated fail-closed, and an invalid or non-owner unlock is a kernel programming error.
        """#)

        DocText("Completions and condition wait queues").docHeading(1).tocID("wait-queues")

        DocText(#"""
        KernelCompletion is one-shot fixed storage. It has no reset operation because resetting creates an ABA ambiguity for threads already committed to the scheduler queue; another epoch needs another completion object. Completion publishes the word transition before wakeups so a woken thread can observe writes ordered before completion.
        """#)

        DocText(#"""
        KernelWaitQueue is a condition-generation primitive, not a condition evaluator. The caller checks its own condition under its own serialization, samples the generation in that serialization, releases the serialization and waits on the sample. A signaler changes the condition first and then advances the generation, even if no waiter exists. The backend queues the waiter only while the watched word still equals the sample, closing the transition between condition checking and sleep.
        """#)

        DocText(#"""
        The waiter count is only a wake-avoidance hint. Waiters increment before loading the watched word and decrement after leaving the backend; signalers publish the transition before loading the count. In the seq-cst total order either the waiter observes the transition or the signaler observes the waiter. A transient overestimate costs only an extra wake and never becomes correctness evidence.
        """#)

        DocText("Epoch reclamation").docHeading(1).tocID("epochs")

        DocText(#"""
        KernelEpochDomain coordinates read-side critical sections through caller-owned per-CPU slots. Enrollment publishes the slot and rereads the global epoch in the seq-cst order before protected access. Nesting preserves the outermost reader, including the transient unvalidated state needed when an interrupting enter observes an interrupted first publication. Reclamation scans exactly the online CPU slots and may retire only what every active reader has provably passed.
        """#)

        DocText(#"""
        KernelEpochReclamationQueue is the writer-side mechanism for compositions that want bounded deferred destruction. Retiring an object stamps its caller-embedded node with the current retirement epoch and publishes it on a lock-free multi-producer chain. The maintenance consumer examines at most a caller-selected quantum: ready nodes transfer wholly to the reclaim callback, while unready nodes move behind younger work instead of being rescanned in the same pass. An object may be freed inside a consumed callback because the queue unlinks its node completely before invoking the callback.
        """#)

        DocText(#"""
        The epoch object still does not decide when memory is retired, when epochs advance or which destruction context is legal. Those decisions belong to the subsystem that knows object lifetime. The queue only makes the deferred ownership transition exact. Exhaustion of the finite monotonic epoch space fails closed rather than wrapping into an unproven reuse claim.
        """#)

        DocText("Lock-order validation").docHeading(1).tocID("lock-order")

        DocText(#"""
        Debug lock-order validation is a fixed-storage directed graph. Lock-class identities are interned in bounded slots, each execution context carries a bounded inline held-class list, and acquisition inserts edges from every held class to the new class. Before insertion the validator rejects an acquisition when the new class already reaches a held class transitively. Edges are never removed during a boot because releasing a lock does not erase an ordering that can participate in a later deadlock.
        """#)

        DocText(#"""
        The validator deliberately contains no hidden synchronization domain. A debug composition serializes it and calls validation before the primitive can block; validating after blocking would diagnose a deadlock only by entering it. Capacity exhaustion is explicit composition state, never silent loss of cycle evidence.
        """#)

        DocText(#"""
        KernelOrderValidatedRawSpinLock, KernelOrderValidatedTicketSpinLock, their interrupt-masking forms, KernelOrderValidatedSeqLock, KernelOrderValidatedMutex and KernelOrderValidatedRwLock are the primitive-side join. Each carries one nonzero class identity and takes the serialized domain plus the caller execution context at acquisition and release. A blocking or spinning acquisition validates before it can wait; a failed nonblocking try records nothing; a successful try records the order after ownership exists and backs the primitive out before panicking if validation rejects it. Release removes the context entry only after the real atomic ownership transition, while the graph edge remains boot-lifetime evidence.
        """#)

        DocText(#"""
        KernelLockOrderSerialization is the narrow composition boundary for graph mutation. The primitive calls it only for the fixed-size domain transition and never holds that private serialization while spinning or sleeping for the validated lock, because holding it across acquisition would make the validator gate an unrecorded outer lock. KernelLockOrderDirectSerialization serves already serialized lanes; KernelLockOrderInterruptSerialization is the multiprocessor form, a FIFO interrupt-masking ticket gate whose relaxation hint comes from the architecture's KernelInterruptMask rather than a stored closure. The scheduler still knows which context belongs to a thread or nested interrupt lane. Shared and exclusive ownership of one reader-writer lock intentionally use the same class because they are ownership of one primitive; recursive shared acquisition is not an exemption.
        """#)

        DocText("Composition rules").docHeading(1).tocID("composition-rules")

        DocText(#"""
        Use raw or ticket spin locks only for bounded any-context sections. Use interrupt-masking forms when an interrupt handler on the same processor could otherwise enter the section. Use sleeping locks when exclusion can block or must participate in priority inheritance. Use completion and wait queues for one-shot and condition synchronization rather than rebuilding generation words in every subsystem. Use epochs only when read-side cost must stay near zero and reclamation ownership is explicit.
        """#)

        DocText(#"""
        Every one of these primitives is fixed storage. None allocates a waiter node, grows a queue or captures a sleeping allocation context. That is what allows the kernel profile to reason about allocation and blocking at package boundaries. A composition that adds hidden allocation behind a backend has moved outside the contract even if the kcore state machine itself remains correct.
        """#)
    }
}
