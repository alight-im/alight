import DocKit

/// Conceptual contract for Tarwin's fixed-node scalable queued spinlock:
/// when the MCS form is the right short-section primitive, how execution
/// contexts own nodes, and why fairness and cache-line behavior are separate
/// requirements.
@DocPage(title: "Tarwin queued spinlocks", path: "tarwin/sync/queued-spinlocks")
enum QueuedSpinLocks {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `KernelSpinLock` is the small general spin gate of Tarwin: one FIFO ticket claim, one owner word and no storage beyond the lock itself. That is the right shape for the many gates whose contention is short and sparse. It is not free at the extreme end of the machine scale rule. Every waiter reads the same owner word, so a heavily contended handoff can pull one cache line around hundreds or thousands of CPUs even when the protected critical section is only a few instructions.
        """#)

        DocText(#"""
        `KernelMcsSpinLock` is the scalable queued form for the same kind of short non-sleeping critical section. It preserves FIFO ownership order, but every waiter spins on its own padded node. Acquisition performs one atomic tail exchange, links behind the predecessor when a predecessor exists and then reads only the local waiting word. Release either retires an unlinked tail or writes the successor's node once. Neither operation scans the machine, allocates memory or asks the scheduler for help.
        """#)

        DocText("Nodes are execution-context evidence").docHeading(1).tocID("context-nodes")

        DocText(#"""
        The node is explicit because MCS queuing cannot otherwise be allocation-free and exact. A caller supplies one fixed node for every execution context that can enter the lock: for example one per CPU when the composition proves only one context on that CPU can enter, one per non-co-rescheduled thread context, or one per explicitly represented interrupt level. Passing that node's index identifies the waiting record. The node remains committed to the acquisition until its matching unlock returns.
        """#)

        DocText(#"""
        One node must not serve two simultaneous acquisitions. The primitive detects overlap and answers `.contextBusy` instead of corrupting the queue, but that answer is misuse evidence rather than a feature to build on. Re-entering the same spinlock from one context is still a deadlock in the design. In a debug lock-order image the classed acquisition records the order before waiting, so the normal cycle validation catches recursive or inconsistent nesting before the machine wedges.
        """#)

        DocText("FIFO order and local spinning").docHeading(1).tocID("fifo-local-spinning")

        DocText(#"""
        The lock tail is one word containing zero for empty or one plus the tail node index. An acquisition atomically exchanges that word. The value it replaces is the exact predecessor evidence: zero means the caller acquired an empty lock immediately, while a nonzero value names the node after which this caller is queued. Because the exchange itself forms the queue order, later arrivals cannot overtake an earlier waiter.
        """#)

        DocText(#"""
        A releasing owner first looks for a linked successor. If none is linked it attempts to compare-exchange the tail back to empty. Failure of that compare-exchange is not contention ambiguity; it proves a successor has already exchanged the tail but may not yet have published its link. The owner waits only for that one independent store, then clears the successor's waiting word. The handoff is therefore exact without making the successor copy or scan queue state.
        """#)

        DocText(#"""
        Both bounded waiting windows can carry the architecture composition's relaxation hint. Acquisition invokes the hint only after linking behind an earlier owner; immediate empty-tail acquisition does not pay a pause instruction or a closure-shaped policy hook. Release invokes it only while waiting for that already committed successor's link publication; empty-tail retirement and an already visible successor do not. The shaped interrupt forms execute the hint with interrupts masked, so the contract is deliberately narrow: a bounded non-sleeping machine hint such as `pause`, `yield` or the exact no-op on an architecture without one, never scheduler blocking and never code that can enter another lock. Hinting changes energy and cache pressure, not FIFO order, ownership identity or interrupt tokens.
        """#)

        DocText(#"""
        This is still a spinlock. FIFO order does not mean a stopped CPU makes progress, and the primitive does not inherit priority, sleep or donate a scheduling context. If a missing owner is a thread dependency, the correct primitive is `KernelMutex` or another sleeping primitive. The MCS lock belongs below that layer: short sections where blocking machinery would cost more than the protected work and where interrupt discipline is already explicit.
        """#)

        DocText("Tickets, misuse and interrupts").docHeading(1).tocID("tickets-interrupts")

        DocText(#"""
        Every successful acquisition returns a ticket carrying the caller-visible node and a private serial. Release authority itself is one atomic lifecycle transition, so even racing copies of a live ticket cannot perform two handoffs: exactly one copy reaches the queue mutation and the others receive `.stale`. Releasing the same node after it has been reused cannot be opened by an older ticket either. A node outside the fixed slab returns `.invalid`. These outcomes are non-destructive because misuse must never become a second way to release or enter the lock.
        """#)

        DocText(#"""
        The interrupt forms use the architecture composition's mask and restore closures. The mask is taken before admission, so an interrupt on the same CPU cannot enter the same lock unmasked and spin behind the interrupted owner. Successful admission returns the lock ticket together with the exact interrupt token; release transfers or retires ownership first and restores that token afterwards. Failed admission restores the token before returning so no interrupt state is leaked by a contended or invalid attempt.
        """#)

        DocText("Choosing the spinlock form").docHeading(1).tocID("choosing-form")

        DocText(#"""
        Use `KernelSpinLock` when the gate is small, contention is sparse or per-context pinned node storage would cost more than the contended cache-line behavior it saves. Use `KernelMcsSpinLock` for fixed hot gates whose contention can include many CPUs, especially machine-wide tables or queues that must remain short-section spin constraints rather than sleeping locks. Both forms are FIFO and allocation-free; the choice is a memory-system trade-off, not a difference in the ownership contract.
        """#)

        DocText(#"""
        The fixed-node form is not a replacement for sleeping locks. It has no adaptive spinning, priority inheritance, timeout or cancellation, because those are properties of a scheduler-owned wait. If profiling shows an owner being held off the CPU for a meaningful time, the correct response is to shorten the section or move to a sleeping primitive, not to add a second hidden waiting policy inside the spinlock.
        """#)

        DocText("Validation evidence").docHeading(1).tocID("validation")

        DocText(#"""
        The host tests prove the behavioral contract rather than implementation constants: invalid indexes are refused, overlapping node use is non-destructive evidence that records no lock-order edge, failed try acquisition retires its node completely, stale tickets cannot release reused nodes, racing copies of one ticket have exactly one release winner, deterministic queue formation hands ownership in exact FIFO order, acquisition pauses run only behind an earlier owner while empty-edge release never invokes its successor-link hint, interrupt tokens survive only successful admission and are restored on failure, and concurrent workers never overlap critical sections at fixed-node scale. Benchmarks cover uncontended turnover and contended turnover so the hot path remains constant-time rather than scanning the node population.
        """#)

        DocText(#"""
        Compile evidence is equally part of the contract. The implementation lives in `TarwinSync` and is held to the same freestanding Embedded Swift, strict-memory-safety and no-allocation kernel-profile gates as the package's other locks. Host concurrency evidence does not by itself prove a booted kernel composition; it proves the portable synchronization protocol whose object code is then audited for the kernel targets.
        """#)
    }
}
