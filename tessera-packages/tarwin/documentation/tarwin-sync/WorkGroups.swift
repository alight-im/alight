import DocKit

/// Conceptual contract for Tarwin's dynamically counted work group: how a
/// bounded active-work population drains to zero, how reuse differs from a
/// one-use latch and why timeout resolution remains inside the primitive.
@DocPage(title: "Tarwin work groups", path: "tarwin/sync/work-groups")
enum WorkGroups {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Kernel composition often needs to wait for a changing population of work rather than for one permanent countdown. CPU hot-plug preparation, device-tree teardown, update quiescence, memory revocation and multiprocessor maintenance can all admit new bounded work while older work is still completing. `KernelLatch` cannot express that shape because its producer count is immutable and its open edge is permanent. `KernelSemaphore` cannot express it because each permit is an independent passage rather than one active population whose zero crossing is the interesting edge. `KernelWorkGroup` closes that gap with exact dynamic accounting and one embedded FIFO wait queue beneath a single count gate.
        """#)

        DocText("Zero is a broadcast edge, not a reset").docHeading(1).tocID("zero-broadcast")

        DocText(#"""
        The active count is the number of unfinished work items, not the number of waiting threads and not a semaphore permit inventory. `add` publishes more unfinished work; `done` consumes finished work. When `done` drives the count to zero, every waiter already committed to the FIFO is released in order inside the same serialized edge. Later waits complete immediately while the count remains zero. A later `add` begins a new activity epoch over the same fixed storage, so the group is reusable without making reuse depend on allocation or object replacement.
        """#)

        DocText(#"""
        Adding work while waiters are queued is exact rather than a race. Because admission and counting share one gate, those waiters belong to the still-active accounting epoch and complete when that accounting next reaches zero. There is no generation token hidden in the count: a composition that needs to distinguish independent logical phases must use separate groups or a phaser whose registrations name the parties of the phase.
        """#)

        DocText("Batches are all or nothing").docHeading(1).tocID("batch-exactness")

        DocText(#"""
        `add(count:)` validates the complete batch against maximum capacity before mutation. Capacity overflow adds nothing and returns `.atMaximum`. `done(count:)` validates the complete batch against the active count before mutation. Underflow consumes nothing and returns `.underflow`; it is never clamped into a false zero transition. These edges are behavioral evidence a caller can use: when either operation reports success, the whole batch has exactly one serialized effect.
        """#)

        DocText(#"""
        The maximum activity count and the waiter capacity are separate fixed limits. The maximum protects accounting arithmetic and machine invariants. Waiter capacity protects fixed sleeper storage. A full wait is explicit backpressure and commits no waiter; it does not change the work count or consume a phantom completion.
        """#)

        DocText("Timeout races have one winner").docHeading(1).tocID("timeout-races")

        DocText(#"""
        Cancellation retracts only a still queued wait. It never adds work back, because producers own the activity count and spectators do not. If cancellation removes the exact ticket, timeout or cancellation won before the zero transition. If it fails for a ticket the scheduler knows was live, the zero transition had already removed that ticket and the blocking adapter reports `.inactive` even when the scheduler resume edge was timeout. This is the same grant-before-cancellation linearization used by latch, event, semaphore, barrier and phaser waits.
        """#)

        DocText(#"""
        Exact wait-ticket serials make fixed-slot reuse safe. A late timeout addressed to a released use of a slot cannot retract a successor waiter's ticket. The primitive itself never parks: `wait` returns immediate inactivity, backpressure or an exact ticket; `waitBlocking` composes that ticket with a `WaitQueueBlockingMachine`. Interrupt-safe forms mask only the count-gate edges, never the scheduler park.
        """#)

        DocText("No owner means no invented inheritance").docHeading(1).tocID("no-owner-inheritance")

        DocText(#"""
        A work group has no owner in the sense a mutex or address wait has one. Missing work items are a population of producer obligations, and the final completing thread does not own the threads it releases. Priority inheritance to one thread would misrepresent the dependency. When a composition knows which producer is important, that policy belongs in the scheduler or the subsystem that owns the producer rather than in a fabricated inheritance edge inside the counter.
        """#)

        DocText("Validation and scale evidence").docHeading(1).tocID("validation-scale")

        DocText(#"""
        The host tests exercise behavioral edges rather than representation constants: invalid geometry and zero-count batches are refused, overflow and underflow are non-destructive, zero releases the exact FIFO batch, later additions reuse the group, additions made while waiters are queued extend the same accounting epoch, cancellation does not restore work, stale tickets cannot retract reused slots, full waits are explicit backpressure, interrupt masks cover exactly the serialized edges and blocking adapters resolve timeout/zero races in the correct direction. A deterministic hostile stream of add, done, wait and cancellation operations is checked against an independent accounting model. Scale evidence includes concurrent exactly-once zero transition across 256 completions, fixed-capacity FIFO release at 128 waiters, turnover across many activity epochs and a hot-path epoch-turnover benchmark.
        """#)

        DocText(#"""
        Use `KernelLatch` when the fan-in count is immutable and single-use. Use `KernelWorkGroup` when bounded work can be admitted and retired dynamically and the meaningful edge is complete drainage to zero. Use a semaphore only when independent permits, rather than population drainage, are the semantic contract. In every case thread blocking, readiness, timeout delivery and machine-specific scheduling policy remain explicit composition surfaces rather than hidden side effects of the synchronization primitive.
        """#)
    }
}
