import DocKit

/// Conceptual contract for the advanced synchronization package: race-exact
/// parking, two-phase edge waits, bounded sequence-lock reads, condition,
/// once, semaphore, barrier, countdown-latch, resettable-event and dynamic
/// work-group and bounded-word-queue compositions and the scheduler-boundary
/// blocking adapters.
@DocPage(title: "Advanced Tarwin synchronization edges", path: "tarwin/sync/advanced")
enum AdvancedBlocking {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The advanced synchronization package does not replace the base primitives. It supplies the edge semantics needed when those primitives meet a scheduler or when the simple form of a primitive is not enough: exact park/unpark token behavior, two-phase condition admission, mutex/condition-variable composition, fixed-storage counting semaphores, reusable fixed-party barriers, dynamically registered phase barriers, one-use countdown latches, reusable auto-reset and manual-reset events, dynamically counted work groups, bounded blocking word queues with atomic caller-sized transfer batches, timed waits, frozen wake snapshots, bounded sequence-lock fallback, lock-order witness analysis and blocking compositions for the sleeping primitives.
        """#)

        DocText("Parking is evidence, not a hint").docHeading(1).tocID("parking-evidence")

        DocText(#"""
        `ThreadParker` implements the small but dangerous part of thread blocking. At most one unpark token exists for a parked object. Multiple unparks before one park coalesce, an unpark that precedes park is consumed without sleeping, and an unpark racing admission cannot be lost. Timeout or cancellation is not simply a scheduler return value: it is resolved against the exact wake ticket. If wake won first the waiter observes notification; if timeout won first any concurrently published token remains available for the next park rather than being consumed retroactively.
        """#)

        DocText(#"""
        The token itself carries a publication generation beside its present bit. Unpark freezes that generation into the edge wake snapshot. Owner-side wake consumption and a losing timeout or cancellation consume exactly the snapshot's generation, never merely “the token currently present.” This distinction matters because the fixed edge slot remains occupied until owner consumption: an independent unpark published in that interval is evidence for the successor park. Consuming it as though it belonged to the old wake would erase a notification and make the successor park sleep despite the unpark.
        """#)

        DocText(#"""
        Sleeping locks need an additional discipline on top of a generic park token. A stale coalesced token may mean “this thread was once ready”; it does not mean “this mutex handoff belongs to this thread.” The blocking machine protocols therefore require `.woken` to be matched to the exact ticket being parked. `MutexHandoff` and `RwWake` carry that exact ticket beside the thread, context and frozen inheritance state, as do `WaitWake`, `EdgeWake` and `OnceWake`; thread identity is only scheduler routing evidence, never wait-generation identity. Implementations may use `ThreadParker` internally, but they must correlate primitive wake evidence with that ticket before reporting `.woken` for a sleeping-lock acquisition.
        """#)

        DocText("Blocking acquisition race").docHeading(1).tocID("blocking-acquisition")

        DocText(#"""
        A blocking mutex or reader-writer acquisition has three separate edges. First the primitive either acquires immediately or commits a ticket. Then the machine parks the thread. Finally the machine reports wake, timeout or cancellation. Only the primitive can resolve timeout against grant, because only its state gate knows whether the ticket was already removed by a handoff or wake. The machine therefore never cancels the primitive ticket itself. It resumes, and the adapter calls the primitive cancellation operation.
        """#)

        DocText(#"""
        If cancellation removes the ticket, timeout or cancellation won. If cancellation returns false, grant already won. For a mutex the result is `.acquired`; for a reader-writer lock it is likewise `.acquired`; for a wait queue it is `.woken`; for permanent completion it is `.complete`. This is not a race being hidden. It is the correct linearization: ownership or wake removal happened before the cancellation edge and cannot be revoked because the scheduler happened to resume the thread for a timeout.
        """#)

        DocText(#"""
        Donation and inheritance publication retain their primitive positions. Mutex donation evidence is returned with queued admission and is applied before the machine parks. Mutex cancellation inheritance publication and reader-writer inheritance publication can run inside the primitive gate; scheduler implementations must treat those callbacks as bounded, non-sleeping, non-faulting and non-allocating fixed work. They may record or publish already-owned scheduler state, but they must not re-enter the primitive or perform an operation that can sleep.
        """#)

        DocText("Two-phase wait admission").docHeading(1).tocID("two-phase-admission")

        DocText(#"""
        `EdgeWaitQueue` and `KernelWaitQueue.prepareUnless` implement the same necessary condition race shape. The condition is sampled before insertion, the waiter is inserted privately, and the condition is sampled again while the queue edge is still atomic. A satisfying second sample retracts the insertion locally and synthesizes no block/ready pair. Once insertion is committed, wake, timeout and cancellation are exactly-once outcomes for that ticket.
        """#)

        DocText(#"""
        The blocking wait adapters preserve this shape. The scheduler park happens only after admission returns a committed ticket. An exclusion answer means no park happened at all. A timeout answer invokes primitive cancellation, and failure to cancel is reported as `.woken`, not timeout. This prevents the classic missed wake where a producer stores the condition and wakes before a consumer has atomically committed its waiter.
        """#)

        DocText(#"""
        Edge queues add one more owner-side edge: consumption. Wake removal readies the owner, but the fixed slot is not reusable until the owner consumes that completion and receives the frozen snapshot. The edge blocking adapter therefore consumes a winning wake before returning `.satisfied`. A timeout that resumes first is still not authoritative: `finish` may report that wake had already won, in which case the adapter consumes that completion and returns the publication snapshot rather than timeout. This is the same grant-before-cancellation linearization as a sleeping lock, with the additional fixed-storage reclamation rule made explicit.
        """#)

        DocText("Mutex/condition composition").docHeading(1).tocID("mutex-condition")

        DocText(#"""
        `KernelCondition` closes the remaining condition-variable race that a bare wait queue cannot close by itself: the waiter must be visible before the associated mutex is released. Its blocking adapter validates that the caller owns the mutex, inserts the fixed waiter slot, releases the mutex and only then parks. A producer that validates the same ownership before signalling therefore cannot publish the condition and wake in the gap between insertion and release. The mutex release and later reacquisition are not separate semantic locks: they use the same `KernelMutex` admission, donation, cancellation, FIFO handoff and interrupt-safe forms as any other blocking acquisition. In particular the composed wait carries the caller's architectural relaxation hint into the reacquisition spin; the hint remains outside interrupt masks and is absent from condition admission, scheduler parking and uncontended fast-path reacquisition.
        """#)

        DocText(#"""
        The full wait outcome is deliberately two-dimensional. `.complete` means the condition wait was resolved and the caller owns the mutex again, whether the wait outcome was signal, timeout or cancellation. `.reacquireFailed` means the condition ticket was already resolved exactly once but mutex reacquisition did not produce ownership; the carried acquisition evidence distinguishes timeout, cancellation, full fixed storage and invalid use. This prevents a convenience composition from silently converting a lockless thread into one that believes it owns the mutex. `waitBlockingUntil` evaluates its predicate only with mutex ownership: before release, or after each successful reacquisition.
        """#)

        DocText(#"""
        Paravirtual guests use the same composition rather than open-coding the queue-before-release edge. The `Paravirtual` and `ParavirtualYield` condition forms sample owner steal-time evidence only during mutex reacquisition. Positive preemption ends useless spinning before sleeping admission, negative or missing evidence keeps the bounded architectural fallback and its relaxation hint, and a detected directed-yield interface issues at most one hypercall outside the interrupt mask. Predicate-looping variants preserve that policy on every reacquisition instead of only on the first wait.
        """#)

        DocText("Continuous ownership conversion").docHeading(1).tocID("ownership-conversion")

        DocText(#"""
        `downgradeWriteBlocking` is deliberately not a parking operation. The converting owner remains continuously owned while `KernelRwLock` changes exclusive ownership into shared ownership inside one gate; the adapter only forwards recomputed inheritance publications and same-edge reader wake evidence. A queued writer keeps writer preference across that conversion, so readers behind it do not receive an unfair early batch merely because the converting owner became shared.
        """#)

        DocText(#"""
        `upgradeReadBlocking` is the one blocking conversion form in the reader-writer contract. Immediate sole-reader conversion never parks. A shared conversion commits a ticket and parks it with write-kind evidence, while the caller's original read ownership remains continuously owned. Timeout or cancellation therefore has a narrower meaning than acquisition timeout: winning cancellation retracts only the conversion request and the caller still owns the read side; failure to cancel means the final peer-drain edge had already converted ownership to write and the outcome is `.acquired`. Competing conversions are typed `.upgradeContended`, never queued into a circular reader deadlock.
        """#)

        DocText("Counting semaphore edges").docHeading(1).tocID("counting-semaphores")

        DocText(#"""
        `KernelSemaphore` uses one private wait queue beneath its counting gate rather than exposing two independently serialized objects. That nesting is what makes the count and FIFO admission one edge: a waiter cannot queue behind a permit that a concurrent signal has already published, and a signal cannot pass a committed waiter without transferring a permit to it. Signal overflow is validated for the complete batch before mutation, so `.atMaximum` is non-destructive rather than a half-applied producer operation.
        """#)

        DocText(#"""
        Semaphores deliberately carry no donation or inheritance interface. A thread that signals is not the owner of permits held by others, so there is no exact dependency owner to boost. Scheduler blocking uses the same exactly-once ticket rule as the sleeping locks: timeout or cancellation first resumes the machine, the adapter retracts the ticket inside the primitive, and failure to retract a live ticket means the permit grant had already won.
        """#)

        DocText("Reusable barrier generations").docHeading(1).tocID("reusable-barriers")

        DocText(#"""
        `KernelBarrier` is the fixed-party reusable rendezvous. Initialization proves the fixed queue can hold `parties - 1` arrivals, refusing a shape that could never complete. A generation commits exactly the configured number of arrivals: earlier arrivals occupy FIFO fixed storage, the final arrival resets the count and advances the generation in the same edge that releases the queued batch, and exact ticket serials separate a late timeout for the completed generation from reuse of the same slot in a successor generation. The final arrival never parks, so one party cannot be made to sleep merely because it completed the rendezvous.
        """#)

        DocText(#"""
        Barrier cancellation is explicit arithmetic rather than a broken-barrier flag. If timeout or cancellation removes a still queued arrival, that arrival no longer counts and the remaining participants keep their exact dependency. If removal fails for a live ticket, generation completion had already won and the blocking adapter reports release even though the machine resumed for timeout. A barrier has no single dependency owner, so it carries no priority-inheritance interface; a composition that needs donation across a rendezvous must represent the missing-participant set in scheduler policy rather than pretending the final arrival owns the others.
        """#)

        DocText("One-use countdown latches").docHeading(1).tocID("countdown-latches")

        DocText(#"""
        `KernelLatch` is the single-use fan-in counterpart of a reusable barrier. A fixed number of independent count-down events opens it permanently; producers never park, waiters commit to fixed FIFO storage only while the count is nonzero, and the final count-down drains the exact batch in FIFO order inside the same gate that publishes the open edge. Later waits complete immediately without consuming storage.
        """#)

        DocText(#"""
        Producer completion often already arrives as a batch rather than as independent events. `countDownBatch` consumes the exact prefix needed by the latch as one serialized accounting edge, without admitting another producer or waiter between the events that reach the edge. It does not consume events beyond opening: those are the same extras repeated single count-down calls would reject, but the caller receives exact consumption evidence instead of losing them silently. The masked form uses one interrupt token pair for complete prefix accounting and FIFO release rather than one mask edge per event, so high-throughput fan-in does not scale gate or interrupt round trips linearly with machine batch size.
        """#)

        DocText(#"""
        Latch cancellation is intentionally different from barrier cancellation: a timed-out waiter removes only itself and never restores a count-down event. The count belongs to producers, not to the threads observing it. Exact ticket serials still make the completion race precise, so a waiter resumed by timeout after the final count-down reports `.open` rather than pretending the latch is unfinished. A latch has no dependency owner and therefore no priority-inheritance edge.
        """#)

        DocText("Dynamically counted work groups").docHeading(1).tocID("work-groups")

        DocText(#"""
        `KernelWorkGroup` is the reusable fan-in edge for a bounded population of unfinished work rather than for a fixed one-use count. Addition and completion batches are validated whole before mutation: capacity overflow adds nothing and completion underflow consumes nothing. Waiting is admission to one embedded FIFO only while work is active. The completion that reaches zero releases every committed waiter in order inside the same gate edge, while later additions begin another activity epoch over the same fixed storage.
        """#)

        DocText(#"""
        Work-group cancellation never changes producer accounting. A spectator that times out removes only its own wait; failure to remove a live ticket means drainage to zero had already won and the blocking adapter reports `.inactive`. Like latches, semaphores, barriers, phasers and events, work groups have no single dependency owner and no priority-inheritance interface. A composition that knows which missing producer matters must represent that policy explicitly in scheduler or subsystem state.
        """#)

        DocText("Resettable signal events").docHeading(1).tocID("resettable-events")

        DocText(#"""
        `KernelEvent` is the reusable signaling edge that neither a semaphore nor a one-use latch expresses directly. Manual-reset mode releases the complete committed FIFO batch when set and remains signaled until an explicit reset, so every waiter arriving before reset completes without consuming the signal. Auto-reset mode instead transfers a signal to exactly one committed waiter when one exists, or latches exactly one token for a later wait when the FIFO is empty. Republishing an already latched signal is idempotent rather than a hidden counting semaphore.
        """#)

        DocText(#"""
        Reset is deliberately narrow: it clears only unconsumed latched state and never retracts committed waiters or revokes a transfer edge that already won. Event cancellation follows the same exactly-once rule as the other scheduler-boundary primitives. If cancellation removes the ticket, timeout or cancellation won; if it does not, the signal had already been transferred and the blocking adapter reports `.signaled`. Events have no dependency owner and therefore no priority-inheritance edge.
        """#)

        DocText("Bounded blocking word queues").docHeading(1).tocID("bounded-word-queues")

        DocText(#"""
        Lock-free word rings deliberately answer `.full` or `.empty` and leave policy to their caller. `KernelBoundedWordQueue` is the adjacent fixed-channel composition for streams whose correct policy is sleeping FIFO waiting. One outer accounting edge serializes circular occupancy, direct transfer and edge-wait admission, so a consumer can be queued only at zero occupancy and a producer only at capacity. Those invariants make waiting order the same as data-transfer order rather than a merely statistical fairness property.
        """#)

        DocText(#"""
        Direct handoff is publication, not permission to retry. An enqueue reaching a queued consumer places the word directly in that consumer's frozen wake snapshot. A producer queued behind full storage retains its word beside its exact fixed ticket; the dequeue that frees a position copies that word into circular storage before publishing the producer wake. Unlike a semaphore pair around a circular buffer, the awakened producer does not race other producers for the position its grant already filled.
        """#)

        DocText(#"""
        `tryEnqueueBatch` and `tryDequeueBatch` are the high-throughput nonblocking forms for peers that already have several pinned input words or output positions. They are not relaxed ordering operations. One batch is a single serialized accounting edge: enqueue consumes an exact input prefix and reports how much entered circular storage versus direct frozen consumer handoff; dequeue fills an exact output prefix in FIFO order and performs every oldest-producer transfer created by those removals before publishing each producer wake. A partial enqueue leaves the unaccepted suffix with the caller in original order, while positions beyond a partial dequeue output are not data. This removes one gate or interrupt-mask round trip per word without turning the channel into a semaphore-pair approximation.
        """#)

        DocText(#"""
        Batch length is caller-selected because the primitive deliberately has no hidden batching or allocation buffer. Work and interrupt latency are proportional to the selected batch and independent of queue history. The interrupt forms perform one exact architecture mask/restore pair around the complete batch edge; kernel policy chooses the batch size when latency matters. These forms never admit a waiter by themselves: when a prefix cannot transfer or fit, waiting admission remains the explicit single-word sleeping operation.
        """#)

        DocText(#"""
        Cancellation is therefore a precise data-transfer race. Retracting a still queued ticket means timeout or cancellation won. Failure means the word was already frozen for the consumer or inserted into circular storage for the producer. Owner-side wake consumption remains necessary before the fixed edge slot can be re-armed, so capacity pressure honestly includes unconsumed completions. The channel carries no priority inheritance because no single peer owns future publication or free space; a subsystem that knows which missing peer matters must express that scheduling dependency explicitly.
        """#)

        DocText(#"""
        Close is the channel's monotonic teardown edge rather than a reset. It refuses future publication, preserves already circular words for exact draining and terminates every producer still waiting for space without publishing its retained word. A producer whose transfer won before close is never revoked. Consumers queued at the close edge receive exact close evidence, while consumers arriving after close drain remaining circular words and then observe terminal `.closed` rather than forming a sleep that can never finish.
        """#)

        DocText(#"""
        Close evidence is typed beside each fixed waiter rather than encoded as a reserved word. Queue payloads may be any `UInt64`, including zero and `UInt64.max`, so treating one value as a close sentinel would silently corrupt the data contract. The per-slot transfer/close discriminator is frozen and consumed through the same exactly-once owner-side edge as the wake itself. Timeout or cancellation racing close therefore has one winner: retraction means the end won first, while typed `.closed` evidence means the close edge had already completed the wait.
        """#)

        DocText(#"""
        Nonblocking forms use the same serialized fast paths without waiting admission. Their full, empty and closed answers are exact at the accounting edge and never bypass a waiting peer. Interrupt-safe forms mask only primitive accounting, including close's monotonic transition and the waiter terminations folded into it; scheduler parking remains outside the mask. Choose this queue when sleeping FIFO waiting is the desired semantics, and choose a lock-free ring when full or empty backpressure evidence is itself the desired result.
        """#)

        DocText("Frozen wake snapshots").docHeading(1).tocID("frozen-wake-snapshots")

        DocText(#"""
        Wake evidence is frozen at the edge that creates it. A mutex handoff carries the waiter thread, its original context and the inherited context/precedence computed at handoff. Reader-writer wake evidence carries the grant kind and the same inherited scheduling state. A wait wake carries the exact waiting thread and context. The scheduler must consume this frozen evidence rather than re-querying primitive state after the gate has been released; re-querying can attach the wake to a later owner or to no owner at all.
        """#)

        DocText("Exactly-once initialization").docHeading(1).tocID("exactly-once-initialization")

        DocText(#"""
        `KernelOnce` arbitrates initialization without running the initialization closure inside synchronization state. The first caller becomes the executor; later callers occupy fixed FIFO waiter slots. Successful execution calls `finish`, making completion permanent and granting every waiter completion evidence in FIFO order. A retryable attempt whose partial effects were never committed, or were rolled back, calls `abandon`: the oldest waiter becomes the next executor inside the same gate edge, so no new arrival can overtake that handoff. Abandonment after a committed initialization edge is a caller contract violation, not a primitive outcome.
        """#)

        DocText(#"""
        Once waiting carries priority inheritance because every waiter depends on the one executor. Queued waiters use the same intrusive maximum-precedence heap discipline as the sleeping mutex while FIFO order decides execution handoff. Cancellation recomputes and publishes executor inheritance inside the primitive gate. Grant storage is not reusable when the publisher removes a waiter: completion and execution grants remain occupied until the woken owner consumes the grant or a losing timeout/cancellation consumes it while resolving the race. This is what lets the blocking adapter distinguish timeout-before-grant from grant-before-timeout without depending on the order in which scheduler threads happen to resume.
        """#)

        DocText("Interrupt-safe composition").docHeading(1).tocID("interrupt-safe-composition")

        DocText(#"""
        Interrupt-safe blocking forms mask precisely the primitive critical sections: admission, cancellation and release/publication. The actual park is not inside the architecture mask. This distinction matters both for correctness and for review. A machine implementation that tries to sleep while interrupts are masked has violated the scheduler contract even if a test happens to pass on one host.
        """#)

        DocText("Validation evidence").docHeading(1).tocID("validation-evidence")

        DocText(#"""
        The package tests are behavioral and race-oriented. They cover FIFO handoff, donation retreat, cancellation inside the gate, exact interrupt-token masking, continuous ownership downgrade/upgrade conversion including timeout or cancellation that retains read ownership and a parked conversion racing final peer drainage, bounded seqlock fallback, torn-pair exclusion, park-token coalescing, condition queue-before-release signaling, condition reacquisition failure evidence, semaphore overflow/FIFO grant accounting, barrier cancellation/generation reuse, dynamic registration/serial lifecycle, latch open/admission race exactness and batch prefix-consumption parity, resettable-event token/broadcast semantics, work-group batch/drainage exactness, bounded-word-queue direct handoff/retained-producer transfer exactness, monotonic close/drain/typed-evidence races and the ownership race in which handoff wins before a machine timeout answer. Scale tests measure fixed-storage behavior and concurrent payload consistency where concurrency is meaningful; they do not assert tunable constants as requirements.
        """#)

        DocText(#"""
        Compile evidence is separate. The advanced package's freestanding gate compiles the production target for the kernel architectures under Embedded Swift, strict memory safety and the no-allocation restriction, including lock-order-enabled variants. Host XCTest evidence proves behavior of the portable implementation but does not by itself prove a linked kernel boots or that a kernel composition enabled lock-order validation.
        """#)
    }
}
