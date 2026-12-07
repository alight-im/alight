import DocKit

/// Conceptual architecture of the Tarwin section 15 synchronization package:
/// what the primitives themselves guarantee, where the scheduler boundary is
/// and why fixed pinned storage is part of the synchronization contract.
@DocPage(title: "Tarwin synchronization architecture", path: "tarwin/sync/architecture")
enum SynchronizationArchitecture {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin synchronization is split at a deliberate boundary. The synchronization primitives own the exactly-once state transitions: ticket issue, waiter insertion, donation publication, ownership handoff, sequence publication, cancellation and wake removal. The scheduler owns only the operations that require scheduler authority: donating or inheriting scheduling precedence, parking the current thread and readying a thread whose primitive edge has already won. A primitive never blocks a thread by itself and a scheduler never edits a primitive's waiter list by itself.
        """#)

        DocText(#"""
        This separation is what makes the implementation testable and allocation-free. Every primitive is initialized over storage pinned and initialized by its caller. Waiter slots, reader slots, hash buckets, epoch records and lock-order entries are fixed at initialization. The primitives contain no allocation, no dependent unsafe pointer arithmetic beyond the pinned-storage boundary, and no hidden object lifetime. A full result is explicit evidence that the machine has no capacity for the operation; it is not an allocation failure discovered after the state was already mutated.
        """#)

        DocText("Kernel locks").docHeading(1).tocID("kernel-locks")

        DocText(#"""
        `KernelSpinLock` is the short-critical-section primitive. Acquisition is one FIFO ticket claim followed by reads of the owner word, so waiting threads neither collapse into an unrelated memory-location retry loop nor starve behind later arrivals. `tryLock` succeeds only when no earlier ticket is outstanding. The shaped acquisition forms let an architecture place its bounded non-sleeping relaxation hint inside that same FIFO wait without changing ticket order. Architectures compose their interrupt mask and restore operations around exactly one lock critical section; interrupt-safe try acquisition returns the exact token only after ownership succeeds and restores it without consuming a ticket on contention. The lock does not invent a second meaning for the architecture token.
        """#)

        DocText(#"""
        `KernelMcsSpinLock` is the fixed-node scalable form of the same short-section contract. It keeps FIFO order through one atomic tail exchange, but each waiter spins on its own padded execution-context node rather than on one global owner word. The explicit node slab is part of the allocation-free contract: a CPU, non-migrating thread context or represented interrupt level uses its own record, overlapping use is refused as misuse evidence, and serial-numbered tickets with atomic release authority prevent an old or copied release from opening a reused node. This form is for hot gates whose contention can scale across many CPUs; it remains a spinlock, with no sleeping, timeout or priority inheritance.
        """#)

        DocText(#"""
        `KernelMutex` is the sleeping mutual-exclusion primitive. It performs a bounded adaptive spin while owner evidence says spinning is useful, then either acquires or inserts an intrusive FIFO waiter. The spin carries the architecture's caller-supplied non-sleeping relaxation hint and resamples ownership after every invocation; it is absent on immediate acquisition, stopped-owner evidence and proven paravirtual preemption. Waiter precedence forms a maximum-ordered inheritance view without disturbing FIFO ownership handoff. Every queued waiter whose precedence raises the current inheritance maximum publishes exact donation evidence for the current owner. Handoff transfers ownership inside the mutex gate before scheduler wake publication, so no later acquisition can overtake the transferred owner. `ownerState` is the scheduler's exact diagnostic or cancellation-adjacent snapshot of one owner's base and inherited state; because it is gate-serialized it is internally consistent, and because the mutex continues afterward it is evidence rather than ownership authority.
        """#)

        DocText(#"""
        `KernelRwLock` is the sleeping reader-writer primitive. Active readers occupy fixed reader slots rather than a detached count, so the implementation can validate duplicate release and exact ownership in debug surfaces. Writer preference means a queued writer blocks later readers. A writer grant is one exact ownership transfer; a reader grant is an atomic batch of all currently eligible readers. Inheritance evidence is frozen at the state-gate edge that creates it, because later scheduler activity must not rewrite evidence already delivered with a wake.
        """#)

        DocText(#"""
        Both sleeping locks also have nonblocking try forms for callers that cannot sleep. These are not weaker parallel locks: they use the same serialized fast paths and admission predicates, consume no waiter slot on failure and cannot overtake FIFO waiters or writer preference. Their typed evidence separates semantic contention, re-entry or invalid use and, for shared reader-writer acquisition, exhaustion of fixed active-reader storage.
        """#)

        DocText(#"""
        `KernelRwLock.downgradeWrite` is the atomic write-to-read conversion edge. It never passes through an unlocked state in which another writer can overtake the converting thread: writer ownership becomes active reader ownership inside the same state gate and the thread later releases with `unlockRead`. If no writer is queued, already queued readers that fit in fixed owner storage join the same batch in FIFO order. If a writer is queued, writer preference still blocks those readers until the downgraded owner and every other active reader release. Inheritance publication is recomputed and emitted inside the conversion gate before any wake evidence, so the scheduler never has to infer which owners a waiting thread now blocks.
        """#)

        DocText(#"""
        `KernelRwLock.upgradeRead` is the inverse read-to-write conversion edge. It also never passes through unlocked ownership, but shared ownership makes waiting deadlock-prone: two readers each waiting for the other to leave could otherwise sleep forever. The primitive therefore admits at most one conversion at a time. A sole active reader converts immediately, even ahead of writers that have not been granted; with peer readers it occupies the head of the writer FIFO as conversion evidence while retaining its read ownership. Cancellation or timeout retracts only that conversion wait, never the original read ownership. When every peer reader has drained, the final release converts the retained ownership directly to writer ownership and emits the conversion ticket's exact write wake evidence. A competing conversion receives typed refusal rather than joining a circular wait.
        """#)

        DocText(#"""
        `KernelSeqLock` is the publication primitive for read-mostly data. Writers hold the write side exclusively and bracket publication with odd/even sequence values. Readers copy payload between two sequence samples and retry if the sequence changed or was odd. `KernelBoundedSeqLock` in the advanced package adds the caller-selected retry bound and locked fallback so a reader cannot starve indefinitely behind a stream of writers.
        """#)

        DocText(#"""
        Epoch reclamation lets readers enter an epoch without locking a central word. Writers defer reclamation until every CPU or participant has left every epoch that could have observed the old object. `EpochReclaimer` keeps pending, grace-period and ready work in distinct intrusive chains and maintains their exact cardinalities incrementally, so a backpressure report is constant-time even when a large object population is waiting. Single retirement is one constant-time append; batch retirement links privately owned nodes in staging order outside the gate and then splices the completed chain with one constant-time append, preserving FIFO order without one gate round trip per object. `inspectLag` composes that backlog with the epoch domain's diagnostic scan. The scan is deliberately outside the reader fast path, visits exact participant slots and nested-read counts and rechecks the ticket after scanning; evidence from a grace period that completed during the scan is reported inactive rather than reused as a valid snapshot.
        """#)

        DocText(#"""
        `KernelEpochPublication` is the word-sized publication edge normally paired with that reclaimer. It serializes writers, release-publishes one replacement word and queues exactly the replaced nonzero predecessor for deferred reclamation. Readers acquire the word only inside the epoch scope, so a value copied out as evidence is distinct from storage lifetime. Conditional publication compares its expectation inside the writer gate; mismatch, live-word republication and missing predecessor retirement evidence are typed atomic non-mutations rather than partial replacement. The primitive protects one word of indirection, not multiword transactional shape.
        """#)

        DocText(#"""
        Fixed lock-free word rings cover evidence movement that has no executable owner and therefore no meaningful inheritance or cancellation edge. `KernelSpscWordRing` uses one-writer-per-side position ownership, `KernelMpscWordRing` lets many producers contend while one accountable drain owner consumes without a position compare-exchange, and `KernelMpmcWordRing` provides the general multi-producer/multi-consumer cell-generation protocol. All three use caller-pinned power-of-two storage, exact non-destructive full/empty outcomes and constant-time operations. `KernelBoundedWordQueue` is the separate blocking fixed-channel composition: one accounting edge serializes circular capacity, direct consumer handoff, retained producer transfer and exact-ticket FIFO waiting, so an awakened producer never has to race again for the position its grant already filled. The separation keeps sleeping ownership out of interrupt-capable rings while keeping capacity/backpressure policy out of the blocking queue's data contract.
        """#)

        DocText("Wait queues and completion").docHeading(1).tocID("wait-queues")

        DocText(#"""
        `KernelWaitQueue` is an intrusive FIFO sleeping queue. Its important operation is two-sided admission: a caller can insert and re-sample its condition while the queue gate is still held. If the condition is already true the insertion is retracted and no block/ready pair is synthesized. If insertion is committed, the queue owns the exactly-once race among wake, timeout and cancellation. `KernelCompletion` is the permanent-completion composition over the same queue: completion stores release-visible done state first, then drains all waiters.
        """#)

        DocText(#"""
        The advanced package exposes scheduler-boundary blocking adapters for mutex, reader-writer lock, wait queue, completion, edge wait queue, condition, once, semaphore, fixed-party and dynamically registered phase barriers, latch, resettable event, dynamically counted work group and bounded word queue. These adapters keep the primitive's cancellation inside the primitive after the machine resumes. If cancellation removes the ticket, timeout or cancellation won. If it does not, the primitive's handoff or wake already won and the caller reports acquisition, wake, completion or data transfer even though its scheduler edge was timeout. Ownership, edge-wake completion, permanent completion and signal or data transfer cannot be revoked by a losing cancellation edge.
        """#)

        DocText(#"""
        `KernelCondition` composes the wait queue with the sleeping mutex rather than adding a second kind of sleeper storage. A wait validates mutex ownership, inserts into the fixed FIFO queue before releasing the mutex, parks and then reacquires through ordinary mutex admission. Signal and broadcast validate the producer's ownership of the same mutex. That ordering is the condition-variable linearization: a producer cannot publish the condition and miss a waiter hidden in the release gap, while timeout and cancellation still resolve inside the wait primitive after the machine resumes. Full outcomes distinguish a resolved wait with the mutex reacquired from a resolved wait whose reacquisition failed, because those are different ownership states and must never be collapsed.
        """#)

        DocText(#"""
        `KernelOnce` covers exactly-once initialization at the same boundary. It selects one executor without running arbitrary initialization inside the primitive, queues later callers in fixed FIFO storage and makes successful completion permanent. A retryable uncommitted attempt can hand executor duty to the oldest waiter rather than thundering every waiter back into admission. Completion and execution grants are distinct evidence and remain occupied until the owner or a losing timeout consumes them; the blocking adapter therefore knows whether it must initialize or merely observe completion even when scheduler timeout and primitive grant race.
        """#)

        DocText(#"""
        `KernelSemaphore` is the fixed-storage counting composition. It has no owner and therefore no priority inheritance; its correctness contract is exact FIFO permit transfer. Waiting consumes one free permit or commits the caller to a fixed waiter slot. Signaling validates the complete batch against maximum capacity before mutation, grants queued waiters first in FIFO order and publishes only the unclaimed remainder as free permits. Cancellation after a machine timeout is resolved inside the semaphore gate: removing the ticket means timeout won, while failure after a live admission means the permit transfer had already won. There is no partial signal whose direct grants are visible but whose free-count overflow is retracted.
        """#)

        DocText(#"""
        `KernelBarrier` is the reusable fixed-party rendezvous. Its fixed waiter storage is validated at initialization for `parties - 1` queued arrivals, so an undersized composition is refused rather than becoming a rendezvous that can never complete. A generation commits exactly the configured number of arrivals; the final arrival resets the count, advances the generation and releases the already queued batch in FIFO order inside one gate edge. Cancellation of a still queued arrival retracts its contribution, while failure to cancel a live ticket means generation completion had already won. Ticket serials keep that answer exact even when a fast participant reuses the same fixed slot in a successor generation before the released thread resumes. Like a semaphore, a barrier has no single dependency owner and therefore no priority-inheritance edge.
        """#)

        DocText(#"""
        `KernelPhaser` is the dynamically registered generational rendezvous. Exact fixed registration capabilities, rather than bare thread identifiers, define the bounded parties of each phase. Registration joins the generation collecting arrivals; duplicate arrival in that generation is refused, and deregistration retires the party from future accounting. Retirement completes the generation immediately when the reduced denominator has already been reached, while an already committed arrival remains counted as the exact arrive-and-leave edge. Winning cancellation retracts both the numerator contribution and the same live registration's duplicate mark, so an explicit retry is possible without letting a predecessor ticket affect its replacement. Waiter capacity is proved at initialization for one fewer than the maximum registration population, so valid admission cannot dynamically exhaust storage. Phasers have no single dependency owner and no priority-inheritance edge.
        """#)

        DocText(#"""
        `KernelLatch` is the one-use countdown fan-in. Count-down events are producer evidence rather than thread ownership; the final event permanently opens the latch and releases the committed FIFO batch in the same gate edge, while later waits complete immediately. Producer-sized countdown batches consume exactly the prefix needed by the latch in one accounting edge, reject post-open events with exact consumption evidence and use one interrupt token pair for the complete masked batch. Cancellation of a waiter never restores producer count. Like semaphores and barriers, latches have no single dependency owner and no priority-inheritance edge.
        """#)

        DocText(#"""
        `KernelWorkGroup` is the reusable dynamically counted fan-in. Its active count may rise and fall as bounded machine work is admitted and completed; the meaningful edge is complete drainage to zero. The final completion releases every committed waiter in FIFO order inside the same gate edge, and a later addition begins a new activity epoch over the same fixed storage. Addition overflow and completion underflow validate complete batches before mutation. Cancellation retracts only the spectator wait and never fabricates work or erases a zero transition that already won.
        """#)

        DocText(#"""
        `KernelEvent` is the resettable signaling composition. Its signal state and embedded FIFO are serialized as one edge. Manual-reset mode broadcasts one set to the complete committed batch and remains visible until explicit reset; auto-reset mode transfers one signal to the oldest waiter or, with no waiter, latches exactly one token. Republishing a latched event is idempotent rather than a covert counting semaphore, and reset never retracts committed waiters or revokes transfer edges that already won. Events likewise have no dependency owner and no priority-inheritance edge.
        """#)

        DocText(#"""
        `KernelBoundedWordQueue` is the fixed FIFO word channel for streams whose correct full or empty behavior is to sleep. A queued consumer receives a new word directly as frozen wake evidence without that word entering circular storage. A queued producer retains its word beside its exact ticket; the dequeue that frees space inserts that word before publishing the producer wake. Cancellation is therefore a precise data-transfer race rather than a queue-length race: retracting a live ticket wins before transfer, while failure means the word was already frozen for the consumer or published into circular storage for the producer. Close is the monotonic teardown edge: it refuses future sends, terminates unpublished producer waits and unsatisfied consumer waits with typed close evidence, and preserves already transferred circular words for exact draining. Because payload words are arbitrary, close is per-slot typed evidence rather than a reserved data value. Nonblocking enqueue/dequeue batches serialize each caller-selected input or output prefix as one accounting edge for high-throughput machine streams, preserving the same FIFO and direct-transfer rules while replacing one gate or interrupt-mask round trip per word with one per batch. The channel has no single dependency owner and no priority-inheritance edge.
        """#)

        DocText("Wait on address and requeue").docHeading(1).tocID("wait-on-address")

        DocText(#"""
        Wait-on-address queues are keyed by physical page and offset rather than by a user virtual address, allowing shared-memory waiters in different processes to meet in one queue. Thirty-two-bit owner words can carry an owner thread identifier and a waiters flag. When the owner is known, a waiter donates its scheduling context to that owner. Requeue moves waiters without waking them. The source donation is removed exactly once, and a moved 32-bit waiter donates to the target owner sampled once at move time; it does not keep re-reading a changing target word and ambush an unrelated later owner.
        """#)

        DocText("Lock-order validation").docHeading(1).tocID("lock-order")

        DocText(#"""
        Debug lock-order validation records directed class edges in a dense fixed matrix and maintains a bounded held-lock stack per context. Entering an edge already present is a no-op. Entering an edge that reaches an already held class is a cycle and names the held and acquiring classes. Successful try acquisition is validated after ownership succeeds and before its critical section: it cannot already be a deadlock because it never waited, but once held it constrains later blocking acquisition exactly like a waited edge. The validator also has explicit depth and invalid evidence rather than silently dropping validation when fixed storage fills. The package's advanced depth/witness surface explains a cycle as a walk over the recorded class graph for diagnostics and tests. Classes name synchronization roles rather than implementation reuse: `KernelOnce`'s execution-generation gate therefore has its own class even though its FIFO shape resembles a wait queue.
        """#)

        DocText(#"""
        Validation is opt-in composition. The synchronization package provides the validator and the debug installation hooks; a kernel composition chooses the current-context callback and the cycle-report function. Therefore a passing package test proves the mechanism, not that a particular linked kernel enabled it.
        """#)

        DocText("Interrupt and paravirtual forms").docHeading(1).tocID("interrupt-paravirtual")

        DocText(#"""
        Interrupt-safe forms wrap one primitive state-gate critical section in caller-supplied architecture mask/restore operations. They are not a promise that parking or readying a thread is valid in interrupt context. In the blocking adapters the mask surrounds admission, release, cancellation and publication, while the actual scheduler park remains a thread-context operation outside the masked section.
        """#)

        DocText(#"""
        Paravirtual mutex forms consume exact owner-running steal-time evidence and may perform one bounded directed yield before sleeping. They do not create a second queue or bypass FIFO handoff. Their purpose is to avoid wasting a virtual CPU when the lock owner is descheduled; after admission the same donation, cancellation and handoff rules apply.
        """#)
    }
}
