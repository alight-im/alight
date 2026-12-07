import DocKit

/// Conceptual contract for Tarwin's fixed lock-free word rings: when they are
/// the right primitive, how their ownership and generation protocols work and
/// how sleeping policy remains outside the data-transfer fast path.
@DocPage(title: "Tarwin lock-free word rings", path: "tarwin/sync/lock-free-rings")
enum LockFreeRings {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Sleeping synchronization is not the correct shape for every kernel data-transfer edge. Interrupt publication, telemetry, fixed object-token handoff and bounded machine evidence often need a queue that can accept or deliver one word without owning a thread, inheriting priority or allocating a node. `KernelSpscWordRing`, `KernelMpscWordRing` and `KernelMpmcWordRing` are that layer of the synchronization vocabulary. They transfer word-sized evidence through caller-pinned storage with exact full and empty outcomes, while deliberate blocking remains a composition of the wait queues and scheduler-boundary adapters documented in the other synchronization pages.
        """#)

        DocText("Words are evidence tokens").docHeading(1).tocID("word-evidence")

        DocText(#"""
        The rings deliberately transfer `UInt64`, not arbitrary Swift values. Kernel object references, generation tickets, fixed table indices and small evidence words already have exact word representations. A wider payload belongs in fixed external storage whose token passes through the ring; copying a large payload into a variable-sized lock-free queue would hide allocation and lifetime policy inside a primitive that exists precisely to avoid both. A successful dequeue is the exact single consumption of one token publication. The consumer owns whatever external fixed record that token names only when the surrounding subsystem's lifetime rules say so.
        """#)

        DocText("Single-producer ownership split").docHeading(1).tocID("spsc-ownership")

        DocText(#"""
        `KernelSpscWordRing` is the specialized form for exactly one publication context and exactly one consumption context. Each position word has one writer. The producer writes the payload before releasing the producer position; the consumer acquires that position before reading the payload and releases the consumer position only after copying it. The producer acquires the consumer position before reusing the slot. No compare-exchange or gate is needed because the ownership split is part of the type contract.
        """#)

        DocText(#"""
        The positions are monotonically increasing wrapping positions rather than circular indexes. Capacity is therefore the complete pinned slot count: no slot is sacrificed to distinguish full from empty. A power-of-two capacity makes slot selection one mask operation. Because neither operation waits for the other's progress, the ring is naturally suitable for an interrupt path when that interrupt path is the sole producer or sole consumer. Reusing it with two producers or two consumers is not a performance trade-off; it violates the ownership protocol.
        """#)

        DocText("Single-owner batch edges").docHeading(1).tocID("spsc-batches")

        DocText(#"""
        `enqueueBatch` and `dequeueBatch` are caller-sized transfer edges, not hidden buffering or sleeping admission. The producer copies exactly the input prefix that fits at one capacity sample and publishes the complete prefix with one producer-position release edge, so a consumer cannot see half a batch through an intermediate position. The consumer copies every value visible at one admission sample into the output prefix before one consumer-position release edge makes all copied slots reusable. Partial results are exact ownership evidence: unpublished input positions remain the producer's words in order, and unwritten output positions are not consumption evidence. Cost and interrupt latency remain proportional to the caller-selected batch, never to capacity, position history or machine width.
        """#)

        DocText("Many producers, one drain owner").docHeading(1).tocID("mpsc-drain")

        DocText(#"""
        `KernelMpscWordRing` is the asymmetric form for machine evidence that many contexts produce and exactly one context drains. Producers use the same position-claim and cell-generation protocol as the general ring, so interruption, telemetry and object-token publication can contend without a gate. The consumer side is singular by contract and therefore needs no position compare-exchange: it observes its next position, recognizes exactly the occupied generation, copies the payload, releases the cell and only then advances its position. That is not merely a smaller implementation of the general ring; it is a stronger ownership contract with a cheaper hot consumer edge.
        """#)

        DocText(#"""
        A claimed but not yet published producer position can make the next cell look empty to the drain owner. That `.empty` answer is linearizable before the publication and does not skip the generation: the consumer never advances until the occupied sequence exists and the payload has been copied. Later cells can already be occupied behind that position, but position order means they are not allowed to overtake it. A subsystem needing work stealing or multiple drain owners must use the general multi-consumer ring rather than weakening this contract.
        """#)

        DocText(#"""
        The drain owner's `dequeueBatch` walks the contiguously published generation prefix, copies each payload before releasing that cell's free sequence and advances the consumer position once per batch rather than once per word. The walk stops at the first unpublished generation, so a claimed-but-unpublished producer position ends the batch exactly as a genuinely empty edge does. Per-cell sequence edges cannot be amortized, because every cell is independently reusable by a later generation; the position edge can, because the consumer position has exactly one writer. No producer batch exists for either multi-producer ring. Positions must be validated free before they are claimed, so a lock-free producer cannot atomically claim several contiguous positions, and a batch that merely looped single claims would invent a contiguity meaning the protocol cannot keep. Consumer batching is sound precisely because consumption is ordered after publication, while production is ordered before it.
        """#)

        DocText("Multi-producer generation protocol").docHeading(1).tocID("mpmc-generations")

        DocText(#"""
        `KernelMpmcWordRing` is the general lock-free form. Each padded cell carries a generation sequence beside its payload. A producer claims one producer position with a compare-exchange, writes the payload and publishes the occupied sequence for that exact generation. A consumer claims one consumer position, recognizes the matching occupied sequence, copies the payload and publishes the sequence that makes the cell free for the next lap. The value and its sequence stay in one cache-line-scale cell, while padding separates adjacent cells so unrelated transfers do not invalidate one another's metadata lines.
        """#)

        DocText(#"""
        This protocol is linearizable by position order but not thread-fair. A producer or consumer can retry when another context claims a position first, and `.full` or `.empty` describes capacity state at that admission edge, not a promise that the same thread will win a later retry. The ring must not quietly become a sleeping fair queue: exact FIFO thread service, donation and cancellation belong to the explicit sleeping primitives. Keeping those policies outside preserves a data path that can run in interrupt context and does not depend on scheduler authority.
        """#)

        DocText("Full and empty are exact, not fatal").docHeading(1).tocID("capacity-edges")

        DocText(#"""
        Fixed capacity is part of the synchronization contract. `.full` is non-destructive evidence that no free cell was available at the producer's admission edge; the word remains owned by its producer and may be retried, redirected or accounted as backpressure. `.empty` is non-destructive evidence that no publication was consumable at the consumer's edge. Neither result allocates, partially writes a cell nor waits inside the ring. The diagnostic position snapshot is intentionally separate: its two positions are independently loaded and are suitable for metrics, never as an admission predicate.
        """#)

        DocText(#"""
        A subsystem that wants blocking channel behavior uses `KernelBoundedWordQueue` rather than reconstructing one around these rings. That queue closes the admission race by serializing capacity, circular movement, direct handoff and exact-ticket sleeping admission as one edge, has atomic caller-sized nonblocking transfer batches for high-throughput machine streams, and has a monotonic typed close edge for owner teardown rather than a reserved payload sentinel. The separation remains deliberate: lock-free rings do not pay for sleeping ownership or close lifecycle they cannot use, while the blocking queue does not pretend its `.full` and `.empty` evidence is merely a caller policy problem.
        """#)

        DocText("Validation and scale evidence").docHeading(1).tocID("validation-scale")

        DocText(#"""
        The host tests exercise the behavioral contract rather than implementation constants: malformed capacities are refused, quiescent rings are FIFO, full and empty outcomes do not mutate state, generation reuse preserves slot ownership across wraparound, a concurrent single-producer transfer delivers every word exactly once, a four-producer/single-consumer transfer preserves exactly-once generation ownership without skipping a pending publication, and a four-producer/four-consumer transfer delivers every published word exactly once at fixed capacity. SPSC batches are checked for exact input/output prefixes at capacity and empty edges, copy-before-slot-release behavior across wraparound and concurrent exactly-once transfer when producer and consumer batch sizes deliberately differ. MPSC consumer batches are checked for exact FIFO prefixes across wraparound, full-ring drainage across generations, non-destructive empty and zero-length output edges, differential parity with an independent bounded-FIFO reference model, concurrent exactly-once delivery against four producers with a batch size deliberately misaligned with capacity and batch turnover cost. Benchmarks cover uncontended turnover for all three forms, contended multi-producer/single-consumer transfer and batched SPSC turnover, the hot paths that must remain constant-time rather than scanning capacity or publishing once per word inside a caller-sized batch.
        """#)

        DocText(#"""
        These rings do not replace mutexes, condition variables or sleeping queues. They occupy the layer beneath them: bounded evidence movement where no owner exists and no blocking edge is wanted. When a missing producer or consumer becomes a scheduling dependency, the correct design is to make that dependency visible through the synchronization primitives that carry inheritance and cancellation rather than burying it in a lock-free data structure.
        """#)
    }
}
