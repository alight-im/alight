import DocKit

/// Conceptual documentation for Tarwin's GPU submission boundaries: user-mode
/// queue rings, mediated queues and completion ordering (Tarwin.md section
/// 22.8 and 22.9 rules 1 through 3).
///
/// This page carries the concepts; the exact API contracts are inline on
/// `GpuUserQueueComposition`, `GpuMediatedQueue` and `GpuCompletionOrder`.
@DocPage(title: "GPU submission and queues", path: "tarwin/gpu/queues")
enum GpuQueuesGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Submission is explicit. Commands never execute because bytes appeared in a shared cache line, because a local object happens to exist, or because a deadline passed. Tarwin gives a driver exactly two submission shapes — the user-mode queue, where an entitled client publishes without a system call on the fast path, and the mediated queue, where every command crosses driver-private memory before validation — and both are compositions over the same memory, epoch and entitlement evidence. This page explains what makes each shape honest.
        """#)

        DocText("The user-mode ring pair").docHeading(1).tocID("ring-pair")

        DocText(#"""
        A user-mode queue is a pair of single-producer/single-consumer fixed-slot rings in charged shared memory: the client produces submission slots and consumes completion slots; the device or driver consumes submissions and produces completions. Geometry — capacity, slot size, ring addresses — is negotiated at context setup and never read from writable memory, because writable geometry would let one side redefine the other's validation. Each ring has a monotonically increasing 64-bit producer position at offset 0, a cache-line-separated consumer position at offset 64, and fixed-size slots from offset 128. Positions never wrap; a slot index is the position modulo capacity.
        """#)

        DocText(#"""
        The publication protocol is the whole correctness story. The producer copies the complete slot and then publishes the next position with release ordering; the consumer reads the position with acquire ordering, copies the slot into private memory, validates only that private copy, and publishes its consumer position with release ordering. Valid positions satisfy `consumer <= producer` and `producer - consumer <= capacity`. A regression, a capacity-window violation, an external rewrite or a wrap is transport corruption: the lane is quarantined and drained, and later shared-memory bytes cannot rehabilitate the lost ordering evidence. Initial ring memory is zeroed before either endpoint is published.
        """#)

        DocText(#"""
        Ring memory validates as one composition before publication — exact allocation, Memory object, DMA mapping, IOMMU domain, direction, byte count, process charge, context, device and slot epoch — and overlapping submission and completion storage cannot validate as two independent objects. Each ring needs bidirectional device access to its fixed control memory because both endpoints update positions, but payload direction still decides which endpoint may write the slots. A device-local ring must be registered CPU-visible device-local memory. A full valid submission ring is definite non-submission: it is honest backpressure, never a dropped command, and the client raises no doorbell edge for work it could not publish.
        """#)

        DocText("Ownership, not transport").docHeading(1).tocID("ownership-not-transport")

        DocText(#"""
        The decisive difference between a ring and a queue is acceptance. Copying a command out of the ring is acceptance into driver ownership, and every accepted command must receive success or failure exactly once. The device half therefore consumes a command only when a bounded ownership record exists for its terminal evidence; when every record is active or still retaining completion evidence, the next command stays ringed. It is never consumed speculatively, dropped or completed early to make room. The completion side is symmetric: evidence is retained in FIFO order inside its fixed record until it can be published, so a full completion ring cannot lose evidence and newer evidence cannot bypass older unfinished work.
        """#)

        DocText(#"""
        Accepted work keeps private ownership after the shared rings stop being evidence. `KMetalUserQueueDevice` links accepted commands as they are consumed, so reset or quarantine drain walks only outstanding work in consumption order and never scans the fixed completion table. `takeActiveCommandForDrain` moves one accepted command exactly once into a generation-tagged drain lease; the lane owner then makes the exact timeline failure or other terminal transition and drains every family reference before `finishDrain` recycles the record. `takeRetainedCompletionForDrain` copies the oldest retained receipt into caller memory before the same lease transfer. Neither operation publishes through a corrupted ring or raises an interrupt, neither is accepted while the lane is live, and an unfinished lease keeps `transportDrained` false. Positive drain of a quarantined lane is therefore exact private ownership evidence; corrupt shared positions are never reinterpreted as proof that memory is reusable.
        """#)

        DocText("Admission control and thermal limits").docHeading(1).tocID("admission-thermal")

        DocText(#"""
        Realtime priority and the low-latency presentation class are constrained queue admissions, not merely labels on a ring. `KMetalCommandQueueTable` is adapter-scoped and owns the driver's current trusted admission epoch, thermal state and separate live capacities for the two classes. Creation consumes capacity only after the authenticated context, operation entitlement and, for realtime priority, current scheduler authority all validate. Closing the client reference does not return that capacity: the admission belongs to the queue generation while device consumption, CPU access and mappings drain, and is returned exactly at generation release. A tight capacity is therefore backpressure for a new queue; a capacity tightened below the live count also blocks further uses until enough generations really drain. Neither rule rewrites work already admitted to the device — it remains owned and completes or fails exactly once.
        """#)

        DocText(#"""
        Thermal enforcement is continuing rather than creation-time. While the authority reports thermal closure, a constrained queue cannot be created and cannot begin another use even if it was admitted earlier; ordinary queues are unaffected because they hold no realtime or low-latency guarantee. Reopening the same authority generation permits the surviving queues again. Replacing the authority epoch is stronger: the table advances an internal admission generation, so old constrained admissions stay retired even if a numeric epoch is later reused, while a replacement queue can be admitted under the new authority after the old generation drains.
        """#)

        DocText("Mediated queues").docHeading(1).tocID("mediated-queues")

        DocText(#"""
        Drivers that cannot safely expose a user-mode ring — including every native client whose doorbell page cannot be write-only — submit through `GpuMediatedQueue`. Its slot bytes are driver-private: exactly one charged system-memory allocation of the driver process, validated before the queue is published and never shared with the client. Submission zeroes one bounded slot, copies the complete client command into it, validates only that private copy through the family callback, and publishes a nonzero monotonic queue-local sequence only after validation succeeds. Full storage, malformed family input, overlap with the private memory, uncharged or wrongly owned storage, a stale device epoch or a tightened executable/job entitlement intersection are definite non-submission.
        """#)

        DocText(#"""
        Consumption is strictly FIFO, and retiring a slot means only that execution no longer needs its bytes — never timeline completion. The queue composes the live context proof, the operation-class entitlement and the current priority entitlement on every submission rather than at creation, so a copied proof or a tightened job ceiling cannot keep admitting work. A realtime queue created with positive admission evidence stops submitting the moment the ceiling loses realtime authority; each submission ticket carries the queue generation's frozen priority, because priority changes never reorder work already consumed by the device.
        """#)

        DocText("Completion order").docHeading(1).tocID("completion-order")

        DocText(#"""
        Completion is exact attribution, and ordering is a driver-side contract the hardware does not get to reinterpret. `GpuCompletionOrder` admits nonzero monotonically increasing sequence values into caller-owned direct-indexed slots for one queue generation. Hardware or firmware completion evidence is terminal only for the exact live sequence it names: duplicate, stale, future or exact-order-violating evidence faults the lane instead of completing a neighbour. Where execution order is uncertain the driver completes work only after the earliest uncertain earlier work is known terminal (section 22.9 rule 2) — valid later evidence waits in its fixed slot rather than being published out of order, and the serialized publication callback emits finished and failed events only in submission order.
        """#)

        DocText(#"""
        Reset drains every outstanding record exactly once: positive finished evidence is preserved, uncertain work is failed, and the generation is then retired. A completion is never reinterpreted across a generation boundary, so a replacement queue after reset cannot inherit evidence meant for the old epoch's work. Timeline signaling is the composition's job, not the ordering table's — the ordering boundary answers what finished, and the driver alone maps that to the exact timeline success or failure transition.
        """#)

        DocText("Teardown order").docHeading(1).tocID("teardown-order")

        DocText(#"""
        Queue teardown is a fixed order of positive evidence, not a best-effort cleanup (section 22.8 rule 7): stop doorbells, stop interrupts, stop device consumption, drain GPU access, drain CPU access, invalidate mappings — and only then release or reuse memory. Each step is polled until it reports complete and never polled again, and later evidence is not consumed behind an incomplete earlier step. A malformed, corrupt or nonmatching completion is not retried forever: it quarantines the lane while the exact outstanding resources drain behind the same order. In that drain the lane owner transfers every accepted active command and every retained completion into exactly-once leases, makes or preserves each terminal transition, finishes the leases only after references drain, and treats transport memory as reusable only when those leases are empty together with the outer access and mapping steps. This is what makes teardown composable with reset — the memory rules, the fence rules and the queue rules all terminate in drain evidence rather than in hope.
        """#)
    }
}
