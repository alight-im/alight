import DocKit

/// Conceptual documentation for Tarwin hardware-driver evidence and ownership.
///
/// The page defines the common contract that storage and platform drivers
/// implement: exact device evidence at binding, write-nothing refusal before
/// publication, per-queue completion ownership and explicit limits on what
/// simulation or device-model tests prove.
@DocPage(title: "Driver evidence and ownership", path: "tarwin/drivers/evidence-ownership")
enum DriverEvidenceOwnership {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A Tarwin hardware driver is an evidence pipeline, not a best-effort adapter. Binding evidence decides whether the device is the device the driver can control. Admission evidence decides whether one operation can be published exactly once. Completion evidence decides which caller-owned resources may leave the driver. These are separate decisions and must not be collapsed into a success boolean.
        """#)

        DocText("Binding evidence").docHeading(1).tocID("binding")

        DocText(#"""
        A driver starts only from a cold, exclusively assigned device and pages supplied for that device epoch. It validates controller capabilities, versions, queue geometry, namespace or function identity and feature bits before publishing a block device or platform service. Unsupported semantics are binding refusals when the upper-layer contract cannot represent them. A conservative refusal is correct even when Linux or another driver accepts the device through emulation Tarwin does not implement.
        """#)

        DocText(#"""
        Evidence must come from architected fields, never from a vendor byte merely because it looks compatible. Optional structures need their own support evidence. If a controller advertises a discovery mechanism, absence or malformed packing of the mandatory answer is contradictory firmware evidence. If the mechanism itself did not exist in an older revision and the controller does not advertise it, a well-defined legacy fallback may remain.
        """#)

        DocText("Write-nothing refusal").docHeading(1).tocID("write-nothing-refusal")

        DocText(#"""
        Validation is ordered. Shape and epoch validation happen before vector-table access. Vector and transfer-limit validation happen before payload construction. Payload construction and private-page allocation happen before submission-entry writes. The doorbell is last. A refused operation must therefore leave no partial entry, no reused private descriptor, no spurious doorbell and no resource ownership ambiguity. Tests should prove that ordering by observing device-visible writes, not only by checking that an error was thrown.
        """#)

        DocText(#"""
        The same ordering applies to semantic no-data commands such as flush, write-zeroes, discard and zone management. Their drivers must not inspect or authorize a data-vector grant merely because the shared record format has a payload union. Hardware encodings differ; the driver owns the translation and the upper-layer enum is never passed through as a raw device value.
        """#)

        DocText("Queue ownership").docHeading(1).tocID("queue-ownership")

        DocText(#"""
        Tarwin's one block ring pair per hardware queue maps to one hardware submission/completion queue pair. Wire queue zero is the first hardware queue; additional wire queues are identifiers in composition order. A record's queue word is part of admission, not a routing hint the driver may rewrite. A queue absent from the composition is refused before publication. Completions are polled on the hardware queue that produced them and carry that wire queue back to the caller.
        """#)

        DocText(#"""
        Queue-private resources must complete independently. If PRP lists, descriptors or command-private pages were shared across queues, a completion ordering bug in one queue could free memory still visible to another. Each queue therefore owns its private pool for the lifetime of each outstanding command. Device-wide transfer ceilings use the smallest established pool so an admitted request fits every queue it can legally name.
        """#)

        DocText("Terminal evidence").docHeading(1).tocID("terminal-evidence")

        DocText(#"""
        A malformed completion or command timeout is terminal device evidence, not a retry prompt. Validated completions already copied into driver-owned pending state remain exact evidence and may drain without further device access. New admissions stop. Later polls repeat the terminal error after that exact evidence is gone. The driver must not read or write the controller again merely to appear clean.
        """#)

        DocText(#"""
        Timeout is not evidence that DMA stopped. DeviceKit retains the slot, IOMMU domain, queue pages and authorized grants through reset and positive drain. This ownership rule is why completion validation is strict about queue identifier, phase, command identifier and reported submission head. Releasing memory early would turn a device fault into a host-memory corruption primitive.
        """#)

        DocText("Evidence language").docHeading(1).tocID("evidence-language")

        DocText(#"""
        Documentation must name the evidence level precisely. A portable register/DMA simulation proves byte-level encoding and ownership behavior in the driver. A QEMU device-model fixture additionally proves interaction with an independent implementation of that model. Neither is a booted Tarwin storage stack, physical-device validation or power-loss evidence. A driver page must never broaden one successful fixture into hardware support the test did not exercise.
        """#)

        DocText(#"""
        Scale evidence follows the operation shape. Fixed-size payload-free commands should remain fixed-cost up to the bounded queue capacity; chained data structures should scale linearly with the bytes they must describe and never with unrelated history. Because queue depth is architecturally bounded, a full queue is a concurrency limit rather than unbounded input scale. Benchmarks and behavior tests should show both the asymptotic shape and the exact capacity refusal.
        """#)
    }
}
