import DocKit

/// Conceptual contract for Tarwin's sequence locks: why read-mostly data uses
/// sequence validation rather than a reader-writer lock, what the fence
/// protocol proves and how the bounded form keeps starving readers exact.
@DocPage(title: "Tarwin sequence locks", path: "tarwin/sync/sequence-locks")
enum SequenceLocksDocumentation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Some kernel state is read constantly and written almost never: machine configuration, clock calibration, feature admission, small descriptor snapshots. A reader-writer lock makes every reader mutate shared state, so the read-mostly shape pays a synchronization write on exactly the edge that should stay read-only. `KernelSeqLock` inverts the cost. Readers never write, never take a gate and never block. They validate a sequence before and after copying the payload and retry if it changed or if a writer was inside its section. Writers serialize against one another with an integral spinlock; readers queue nothing and inherit nothing.
        """#)

        DocText(#"""
        This inversion is only correct because the payload is versioned as a unit. A sequence lock is therefore the right primitive when the payload is small enough to copy and versioned as one consistent generation. It is the wrong primitive for mutually exclusive in-place mutation readers must observe partially, for payloads too large to copy inside a retry loop or for data whose readers need stable storage rather than a consistent snapshot. Epoch publication protects lifetime; sequence validation protects consistency. Neither replaces the other.
        """#)

        DocText("The ordering problem is fence-shaped").docHeading(1).tocID("fences")

        DocText(#"""
        The odd sequence store that opens a writer section must stay ahead of every payload write inside that section. No store ordering can promise that, because store orderings constrain only the accesses that precede them; a payload write could otherwise become visible before the odd publication and a reader could validate a torn payload against the still even sequence. The writer entry therefore follows the odd publication with an acquire-release fence. Symmetrically, the reader's payload copy must complete before the validation load, and no load ordering can keep the copy ahead of it because load orderings constrain only the accesses that follow. Read validation is therefore preceded by a sequentially consistent fence. The even completion store remains release-ordered, because the section's payload writes already precede it in program order.
        """#)

        DocText(#"""
        This is the use the memory-ordering documentation names canonical: standalone fences where the edge being ordered is two-way. Host evidence made the hole concrete before the fix — concurrent torn-payload validation failed roughly every other run when the ordering rested on atomic orderings alone. The behavioral test now hammers a writer against validating readers and requires that no validated payload is ever torn.
        """#)

        DocText("Writers are serialized, readers are not").docHeading(1).tocID("writer-reader-shape")

        DocText(#"""
        The writer gate is a classed `KernelSpinLock`, so writers keep FIFO ticket order against one another and participate in lock-order validation like every other short gate. Architecture compositions can pass their exact spin relaxation hint into writer entry, the scoped writer forms and the interrupt-safe forms; the hint runs only behind an earlier writer and never changes writer order or payload publication. Interrupt-context writers use the interrupt-safe entry and exit forms, whose mask runs before the gate is taken and whose restore runs only after the even publication and gate release; readers never need a mask because they never touch the gate. The scoped forms keep the begin and end paired across throwing bodies.
        """#)

        DocText(#"""
        A reader that keeps losing retries is correct but unbounded. The sequence lock's contract is starvation-free only where writes are rare; a machine that writes often enough to starve readers has chosen the wrong primitive. The bounded form exists for compositions that must bound every operation. `KernelBoundedSeqLock` keeps exactly the same synchronization protocol and adds the missing retry edge: after a caller-chosen number of losses the reader may exclude writers for one short copy through the writer gate, so a stream of writers cannot keep it in the retry loop forever. Retry delays are architecture-neutral exponential invocation shaping with a caller cap, no jitter inside the primitive and no pause after the final permitted loss. Writer entry, explicit reader exclusion and the convenience fallback can additionally carry the architecture's spin hint behind a busy gate without changing FIFO ownership or publication; the fallback keeps that gate hint distinct from retry-loss backoff because those are two different waiting edges. A reader that declines the fallback receives exact instability evidence — the precise count of lost attempts — rather than an unbounded loop, and the composition decides what loss means. The fallback is serialized with writers rather than being a second copy race, and because it runs inside a spin critical section it inherits the bounded-work rule rather than becoming a fair sleeping lock.
        """#)

        DocText("Validation evidence").docHeading(1).tocID("validation")

        DocText(#"""
        The behavioral tests prove the contract rather than the constants: a concurrent writer cannot produce a validated torn payload, writers serialize exactly, read retries terminate when the writer leaves its section, bounded-read loss is exact at the caller's cap with no pause after the final permitted loss, and turnover benchmarks cover uncontended read and write cost so the fast path cannot silently gain a scan or an allocation. The primitives compile in the no-allocation Embedded Swift profile as part of the package gate, because they are kernel synchronization surface rather than host-only utility.
        """#)
    }
}
