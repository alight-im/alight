import DocKit

/// Conceptual contract for Tarwin's sleeping kernel locks: how adaptive
/// spinning, FIFO handoff and priority inheritance compose without the lock
/// ever blocking a thread itself, why cancellation publishes exact evidence,
/// and how paravirtual owner evidence shapes spinning in a guest.
@DocPage(title: "Tarwin sleeping kernel locks", path: "tarwin/sync/sleeping-locks")
enum SleepingKernelLocks {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `KernelMutex` and `KernelRwLock` are sleeping locks that never sleep. The primitive owns every exactly-once state transition — admission, donation, ownership handoff, cancellation and inheritance recomputation — and the scheduler owns the one act that requires scheduler authority: parking the thread behind a ticket the primitive issued. This is the same boundary the whole synchronization package keeps, and it is what makes the locks testable on a host, composable into any scheduler and correct under the kernel profile: nothing inside the gates allocates, sleeps or faults, so the gates can run in any context the composition chooses.
        """#)

        DocText("Admission, spinning and handoff").docHeading(1).tocID("admission")

        DocText(#"""
        Mutex admission performs a bounded adaptive spin while owner evidence says spinning is useful, then either acquires or inserts an intrusive FIFO waiter. The spin carries the architecture composition's non-sleeping relaxation hint: the hint runs only while ownership exists and budget remains, never on immediate acquisition, never as a hidden scheduler yield, and the owner word is sampled again after every invocation so a release inside the hint is observed before queueing. Handoff is FIFO, not priority order: ownership order is a fairness contract, while precedence only shapes inheritance. The waiter array carries both the FIFO chain and a binary maximum-precedence heap in the same fixed storage — an entry's `heapSlot` is heap storage for the position with that entry's index, so admission, cancellation and donation removal are logarithmic in the live queue rather than scans of capacity. On a machine of Tarwin's scale, a hot lock whose cost grows with its waiter capacity would violate the scale rule even when most slots are idle.
        """#)

        DocText(#"""
        The reader-writer lock adds writer preference and shared ownership. Readers and writers keep separate kind-specific FIFO chains for admission while sharing the same inheritance heap representation. Active readers are recorded in an intrusive thread-identifier treap over the fixed reader array — mixed thread identifiers as heap priorities give expected-logarithmic lookup, release and reacquire in caller-supplied storage — plus a FIFO active-owner chain, so inheritance publication walks only active owners and never probes inactive capacity. Writer preference is normative: a queued writer stops later readers from overtaking it, and reader activation happens in exact batches whose members do not donate to one another.
        """#)

        DocText(#"""
        Continuous conversion is asymmetric. `downgradeWrite` needs no wait because one exclusive owner can safely become shared inside one gate. `upgradeRead` may have to wait for peer readers, so it has an explicit conversion protocol rather than pretending read-to-write is an ordinary writer acquisition: the converting thread retains read ownership, at most one conversion exists, the conversion occupies the writer FIFO head, and admission donates to every peer reader that is now keeping the conversion from completing. The final peer release removes the conversion waiter and transfers continuous ownership to write in the same gate edge that emits its exact ticketed wake. Cancelling the conversion leaves read ownership intact. A second competing conversion is refused atomically because permitting both would create a circular wait no priority inheritance can resolve.
        """#)

        DocText("Priority inheritance is published evidence").docHeading(1).tocID("inheritance")

        DocText(#"""
        Every queued waiter whose precedence raises the inheritance maximum publishes exact donation evidence naming the current owner. Among equal-precedence waiters the inheritance maximum may name any of them, because equal precedence cannot change the inherited value. Ownership transfer happens inside the lock gate before scheduler wake publication, so no later acquisition can overtake the transferred owner and the donation edge is never ambiguous about which owner it applies to. `ownerState` is the scheduler's exact gate-serialized snapshot of one owner's base and inherited state — internally consistent evidence, not ownership authority, because the lock continues afterward.
        """#)

        DocText(#"""
        Cancellation publishes inside the same state gate as the waiter removal. Mutex cancellation reports the sole owner's exact post-cancellation base and inherited state; reader-writer cancellation activates readers admitted by cancelling a writer, publishes every active owner's exact final inheritance and only then emits their wake evidence. Publishing inside the gate is the root fix for a race no outer snapshot can close: once the gate is released, another admission, handoff or cancellation can make a recomputed snapshot describe a different queue. The cost is bounded by the work cancellation already performs — heap removal for the mutex, the active-owner pass the reader-writer lock needed anyway.
        """#)

        DocText("Cancellation, timeout and exactly-once resolution").docHeading(1).tocID("cancellation")

        DocText(#"""
        A sleeping wait ends exactly once, but two edges race to end it: the scheduler's timeout or cancellation, and ownership handoff. Only the lock gate can linearize that race, so the blocking adapter cancels the ticket after the machine resumes rather than letting the machine retract primitive state. A cancellation that removes a still-queued waiter is a timeout; one that finds the waiter already granted is an acquisition, even when the scheduler edge that resumed the thread was its deadline. Cancellation can be driven by a thread other than the waiter, so the waiter node itself carries the validating lock-order context — removing an ungranted acquisition from the wrong thread's held stack would corrupt the order record, and a cancelled wait still observed its ordering, so recorded class edges are never retracted.
        """#)

        DocText("Paravirtual owner evidence").docHeading(1).tocID("paravirtual")

        DocText(#"""
        In a guest, a lock owner whose virtual CPU is host-preempted cannot make progress no matter how long the waiter spins. The paravirtual admission forms consume caller-supplied owner evidence through non-escaping closures, so guest scheduler and architecture state is read without a kernel allocation. Consistent preemption evidence ends spinning immediately; when directed yield is available the acquisition issues at most one yield and then rechecks the owner word, because yield is only a hint and correctness remains the ordinary FIFO sleeping queue. Missing or negative evidence is exactly the architectural bounded spin, including its caller-supplied relaxation hint — the primitive never invents a hint. Probe, hypercall and relaxation stay before the interrupt mask and outside every gate, because none belongs in a critical section. Positive preemption evidence does not burn relaxation budget: neither the no-yield form nor the bounded one-yield form invokes pause behind an owner that cannot run.
        """#)

        DocText("Interrupt forms and lock-order validation").docHeading(1).tocID("interrupts-order")

        DocText(#"""
        A sleeping lock cannot itself be acquired in interrupt context, but its timeout, cancellation, wake evidence and ownership publication can be driven by timer or device interrupts on the same CPU as an interrupted thread-context operation. The interrupt-safe forms mask immediately before the state gate and restore the exact caller token only after it is released, with donation, wake and owner evidence publications inside the masked section. Adaptive spinning stays outside the mask because it holds no gate. Without these forms there is no correct caller-side discipline for the sharing: masking only the spin acquisition would move the mutation edge outside the architecture mask, and forgetting the mask deadlocks the interrupt on the gate its victim held.
        """#)

        DocText(#"""
        In a debug lock-order image the sleeping locks are locks, not merely their internal gates: a classed acquisition enters the waiting thread's validator context before it spins or queues and stays there while the thread sleeps, because the opposite order in another thread is already a deadlock cycle whether or not the acquisition ever completes. Ownership transfer makes the waiter's pre-sleep acquisition the exact held entry when it resumes. A successful try-lock validates and records the same nesting order before its critical section — it did not wait, so a violation still cannot already be a deadlock, but once held it constrains every later blocking acquisition — and release removes the class wherever it is in the context's held classes, because release order cannot deadlock.
        """#)

        DocText("Validation evidence").docHeading(1).tocID("validation")

        DocText(#"""
        The host tests prove behavior rather than constants: FIFO handoff order under contention, writer preference across grants and cancellations, donation publication at admission and inheritance retreat at cancellation, batched reader activation that does not donate within the batch, continuous downgrade and upgrade conversion including competition refusal and cancellation that preserves read ownership, handoff winning against machine timeout, exact cancellation publication order, architectural pause placement and release rechecking, paravirtual yield and fallback edges, interrupt mask placement on every gate-protected operation and lock-order participation through sleep, cancellation, conversion and handoff. The benchmarks hold maximum-size mixed-precedence queues occupied while admission, handoff, cancellation publication, owner snapshots, conversion timeout and blocking timeout composition rotate through them, proving the hot paths stay bounded by the intrusive structures rather than growing with waiter capacity. Compile evidence is the freestanding Embedded Swift, strict-memory-safety and no-allocation kernel profile the package gates enforce on every target.
        """#)
    }
}
