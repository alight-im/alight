import DocKit

/// Conceptual contract for Tarwin's wait-on-address table: why waits key on
/// the physical page, how width, object key spaces and requeue selection stay
/// exact, and why sleep tickets name their issuing table.
@DocPage(title: "Tarwin wait on address", path: "tarwin/sync/wait-on-address")
enum WaitOnAddress {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `Sync.wait32`, `Sync.wait64`, `Sync.wake` and `Sync.requeue` are the cross-process sleeping primitive beneath every userspace lock, so the wait table cannot key on anything process-local. `AddressQueue` queues waiters on a hash of the physical frame and offset: two mappings of one page in two processes meet on one queue, which is exactly what shared-memory priority-inheritance locking requires. The table is one fixed array of buckets, one ticket spin gate per bucket, and two buckets are ever nested only inside `requeue`, in index order. The scheduler owns one pinned sleeper slot per thread for the thread's whole lifetime; the table never allocates, and the scheduler never edits queue state.
        """#)

        DocText("Key spaces and width").docHeading(1).tocID("key-spaces")

        DocText(#"""
        Three kinds of sleeper share the table without ever meeting. Physical address waits carry a zero object mask and are what `wake` and `requeue` select. Object waits carry a nonzero object mask as their key-space tag: object koids and physical frame-offset pairs are distinct logical spaces even though both use the same storage, so a numeric collision can never let a physical wake consume or move an object waiter. Plain sleepers — `Thread.sleep` sharing the table's deadline and cancellation handling — queue under the key of their own slot with an odd offset that no aligned word can duplicate, so every sleeper is alone under its key. One intrusive sleeper record per thread is the whole storage cost of all three kinds.
        """#)

        DocText(#"""
        Width is a property of the waiter, not of the call. A 32-bit and a 64-bit waiter can share one aligned address, and a wake takes only the address, so both are woken through the same key. The width matters only at move validation: a 64-bit waiter cannot be requeued onto a merely 32-bit-aligned target, because its later wait would then be impossible. Each sleeper records which width it armed, and object waits use the 32-bit value only as a tag because they live in their own queue.
        """#)

        DocText("Object waits are level-triggered snapshots").docHeading(1).tocID("object-waits")

        DocText(#"""
        An object wait completes at the signal publication that satisfies its mask, not when the thread resumes. The satisfying publication snapshots the complete object signal word into atomic per-sleeper state beside the ticket; timeout, cancellation and rearming clear or supersede it, and completion never samples the object again. Resampling would let a later clear erase the very bits that completed the wait, or substitute unrelated later state. Admission samples the word once before queue insertion and once after insertion but before the scheduler block is committed, so a publication racing insertion either is observed by the post-insertion recheck or reaches the already-inserted waiter — a post-insertion match retracts the queued slot privately and synthesizes no block/ready event pair.
        """#)

        DocText("Requeue is an atomic selection").docHeading(1).tocID("requeue")

        DocText(#"""
        `Sync.requeue` validates the exact FIFO selection before mutating anything: waiters consumed by the wake count and waiters beyond the move count do not constrain the target, and a 64-bit waiter inside the exact move selection against a narrow target fails the whole operation while both bucket locks are still held, before anyone is woken or moved. The pre-scan costs no more than the scan the operation already performs. The call returns only the number of waiters actually woken — a requeued sleeper remains asleep, so it is not woken — while the queue internally reports both counts so donation transfer and diagnostics account for moves exactly.
        """#)

        DocText(#"""
        Priority inheritance follows the word. A 32-bit wait resolves the owner bits of the expected word once at queue insertion, and the queue reports block, move and ready evidence the scheduler turns into donation edges. A moved 32-bit waiter stops donating to the owner of the word it left and donates to the owner the target word names, read once at the move with both bucket locks held; a 64-bit waiter never samples or inherits an owner, because the owner-identifier encoding exists only in 32-bit wait words. Donation evidence is exactly what the queue observed — the primitive does not re-read words afterward, and the specification leaves open who waiters lend to once the word names a new owner.
        """#)

        DocText("Tickets name their table").docHeading(1).tocID("tickets")

        DocText(#"""
        A kernel runs more than one wait table with the same sleeper slots, each numbering its sleeps independently, so the nth sleep of a slot in one table is numerically indistinguishable from the nth in another. A `SleepTicket` therefore carries the address of its issuing table's bucket storage beside the slot and serial: `finish` refuses another table's ticket, and a late timer completing whatever ticket it holds can never end the wrong wait. Tickets are serial-numbered within their table as well, so reuse of a slot cannot resurrect a completed sleep.
        """#)

        DocText("Interrupt discipline").docHeading(1).tocID("interrupts")

        DocText(#"""
        The wait table is shared by scheduler sleeping, synchronous object waiting, timeout timers, cancellation and interrupt-driven publication. The interrupt-safe forms mask before taking bucket gates and restore the exact caller token only after every acquired gate is released; requeue uses one mask across the ordered source and target pair. Admission keeps its pinned-word or object-level samples, clock sample, insertion or private retraction and scheduler block publication inside the same masked section — masking only the spin itself would move the word and clock edges outside the atomic publication edge. The unmasked forms remain for callers that already hold outer interrupt exclusion, with identical semantics.
        """#)

        DocText("Validation evidence").docHeading(1).tocID("validation")

        DocText(#"""
        Host tests drive hostile widths, alignments, physical words, owners, deadlines, stale tickets, object-wait collisions and requeue shapes through the production interface and compare results and event order against an independent FIFO model; interrupt tests prove every masked form masks exactly its publication edges. Benchmarks hold hundreds of thousands of standing waits while wake, timeout, cancellation and requeue rotate, proving per-operation cost stays bounded by the bucket structure rather than the table population. Bucket gates are the same wrapping-ticket FIFO mechanism as the package spinlock, so a continuous stream of wake and timeout operations cannot starve an earlier waiter behind later arrivals. Compile evidence is the kernel-profile gate: freestanding Embedded Swift, strict memory safety and no allocation on every target.
        """#)
    }
}
