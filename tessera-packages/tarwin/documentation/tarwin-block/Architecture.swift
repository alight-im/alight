import DocKit

/// Conceptual architecture of the Tarwin block storage package: the wire,
/// the fixed-capacity kernel scheduler, the device control plane, restart
/// and removal, and the evidence boundary of the hosted backend.
@DocPage(title: "Tarwin block storage architecture", path: "tarwin/block/architecture")
enum TarwinBlockArchitecture {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin block storage separates three kinds of fact. A data ring carries one operation or one completion. A control record carries device evidence: registration, media shape and health. A kernel scheduler owns ordering and lifecycle. The package keeps those planes distinct because confusing them is what turns a control-plane mistake into data corruption.
        """#)

        DocText("Planes and ownership").docHeading(1).tocID("planes")

        DocText(#"""
        `TarwinBlockWire` is the ABI surface. It defines operation kinds, quality-of-service classes, zone actions, status values, DMA vectors, requests, completions, strict registration records and strict health records. It performs fixed-size encoding and validation only; it does not know which driver, node or scheduler produced a record. A record kind outside the operation range is control evidence and must never be admitted to a data ring.
        """#)

        DocText(#"""
        `TarwinBlock` is the kernel composition surface. `BlockQueue` accepts validated commands into caller-pinned pending-operation storage, publishes them into a caller-pinned data ring, orders them by urgency and device constraints, validates exact completions and survives driver restart by replaying still-outstanding operations in their original acceptance order. `PortBlockQueue` is the same scheduler contract with completion delivery through IPC ports. `BlockDeviceControl` is the control-plane projection of registered devices: it binds the serving driver instance, stores exact registration and health evidence, rejects replacement shape changes and removes the device identity when media leaves.
        """#)

        DocText(#"""
        The composition, not the wire or scheduler, connects those pieces. It authenticates a driver against the kernel-only Block family endpoint, decides the stable nonzero device identity, allocates ring memory and pending slabs, binds a control session for the driver instance, constructs the device scheduler with its registered hardware-queue lanes and publishes probe events. The package deliberately does not hide those decisions behind a global registry: ownership remains explicit and auditable.
        """#)

        DocText("Registration truth").docHeading(1).tocID("registration")

        DocText(#"""
        A registration is a complete device-shape declaration. Geometry includes capacity, logical block bytes, physical block bytes when known, optimal transfer blocks when known, maximum scatter or gather vectors, queue count and per-queue depth. Features include flush, forced unit access, discard, write-zeroes, read-only media, atomic-write units and zone geometry. The declaration also states the zoned-device model, write-cache truth and inline-encryption form. Inline encryption useful to TRFS is AES-256-XTS with hardware-wrapped keys plus the number of simultaneously programmed key slots. Every one of those facts is inside the sixteen words of a 64-byte control record; a fact that falls outside the transport boundary would be indistinguishable from absence and is therefore a wire bug, not implementation freedom.
        """#)

        DocText(#"""
        Zero is evidence of absence only where the contract says so. Zero physical block bytes or optimal transfer blocks means the driver does not know; it is not permission to invent the logical block size or a one-block optimum. Legacy registrations that already carried nonzero zone geometry are interpreted as host-managed because the scheduler's existing sequential-write ordering was host-managed. New drivers should declare the explicit model.
        """#)

        DocText(#"""
        Health is dynamic evidence rather than immutable registration. Wear uses thousandths of percent of rated endurance, with `UInt32.max` meaning unavailable. Temperature uses millikelvin, with zero meaning unavailable. The media-error count uses `UInt64.max` when no such counter exists. Self-test evidence is explicit: unknown, passed, failed, aborted or running. A zero report generation is malformed.
        """#)

        DocText("Control transport").docHeading(1).tocID("control-transport")

        DocText(#"""
        `BlockControlSession` is the ordered consumer of one driver instance's control ring. It is created only after the composition authenticates the kernel-only family connection and chooses the stable device identity, so the session itself never guesses which device a record describes. Its role is part of that authentication boundary: an initial session creates the control entry with its first registration; a replacement session may only reproduce the currently published shape exactly.
        """#)

        DocText(#"""
        The session enforces control-plane order without retaining history. Health before registration and a second registration are protocol violations. A malformed or directory-rejected record is consumed once and reported once, but does not rewrite previously admitted truth. Cursor corruption is stronger evidence than a bad record: the shared-memory endpoint has failed Appendix A.4 ordering, so the driver instance must be treated as faulty rather than given another chance to mutate interpretation.
        """#)

        DocText(#"""
        `BlockControlWriter` is the symmetric producer surface for one driver instance. It owns the request-direction producer endpoint, transfers the immutable registration before any health report and stores at most one unpublished health value. When the kernel is behind, newer health replaces older unpublished health rather than building driver-side history; when the ring is full, the same record remains pending unchanged for a bounded retry. A wrong endpoint or corrupted peer cursor is terminal for the writer, just as it is for the consumer. The producer still proves publication only: admission remains the authenticated kernel session's decision.
        """#)

        DocText(#"""
        Draining control records is deliberately bounded. The caller chooses the budget, receives the count, stop reason and producer-notification evidence, and pays cost only for records actually consumed. This keeps control ingestion proportional to control traffic rather than to the number of registered devices or the length of earlier health history. In the kernel composition, `BlockKernelControlRing` binds that authenticated session to the consumer endpoint constructed from the same control mapping, so registration and health evidence cannot be reattributed by passing a producer endpoint or another connection's endpoint at a later drain call.
        """#)

        DocText(#"""
        Data rings receive the same treatment in the kernel composition. `BlockKernelRingPair` binds one hardware queue number to the request and completion endpoints constructed from one ring mapping. Publication is a bounded pass that leaves unwritten work pending at capacity; completion consumption is a bounded pass that consumes hostile malformed or stale records exactly once without letting them mutate scheduler truth. `BlockKernelRingSet` is the fixed fanout over the pinned per-queue pairs: persistent round-robin lane cursors plus lane, per-lane-record and total-record budgets keep one full or payload-blocked hardware queue from starving the others without scanning scheduler history. Hardware-queue fanout therefore remains a property of the ring attachment rather than a convention repeated at every endpoint call. `BlockKernelPortDevice` closes the composition: it can exist only for a device already admitted by the control plane, derives scheduler geometry from that admission, submits only stamped QoS work and makes replacement or removal an ordered drain-and-epoch transition rather than a set of independently ordered calls.
        """#)

        DocText("Scheduling and quality of service").docHeading(1).tocID("scheduling")

        DocText(#"""
        The scheduler's pending slab is fixed at boot-composition time and indexed by operation identity, acceptance order, flush membership, replay order, expiry, per-queue readiness and overlapping media ranges. Operations never wait in unindexed arrays. Interactive and initiated work bypass utility and background work, while background work receives a bandwidth share that rises when the device is otherwise idle and falls when foreground work is present. The user-visible target is that an interactive 4 KiB read waits behind at most one already in-flight lower-class operation per queue.
        """#)

        DocText(#"""
        Zone ordering is conservative. Where zone geometry exists, writes and zone actions that overlap one sequential zone are ordered through range indices rather than being allowed to reorder merely because their quality-of-service classes differ. Flush operations join the device-order flush list because their durability scope is not a byte range. Completion validation is exact: the driver cannot invent an identifier, use the wrong epoch, complete a stale restart operation or complete the same operation twice.
        """#)

        DocText("Restart, removal and health").docHeading(1).tocID("lifecycle")

        DocText(#"""
        Driver restart is not a fresh device. The same device identity remains live, outstanding operations keep their order and the replacement driver instance must declare the same registration shape. A replacement that narrows queues, drops a feature or otherwise changes the shape is refused because accepting it would redefine media underneath existing clients. The restarted driver drains its old backend first; only then does the scheduler replay outstanding operations into the new ring epoch.
        """#)

        DocText(#"""
        Health reports are admitted only from the serving driver instance. Inside one instance, generations must advance. Across a replacement boundary the first report is admitted even when its numeric generation is lower, because the authenticated instance transition is itself the ordering boundary. Reports from stale driver instances are evidence of restart confusion and never merge into current device health.
        """#)

        DocText(#"""
        Device removal is terminal. The scheduler completes every still-pending operation as removed and the control directory erases the device identity. Terminal release remains separate from completion: a completion proves the operation will not execute further, while release happens only when the composition proves stale ring copies and pinned buffers can no longer resurrect it.
        """#)

        DocText("Hosted evidence boundary").docHeading(1).tocID("hosted")

        DocText(#"""
        The hosted backend is a production implementation of the same wire and scheduler contracts against sparse host files. It supports flush, forced unit access, discard, write-zeroes, zoned media sidecars and crash-atomic write units through a write-ahead journal. Its DMA validation is deliberately conservative because host memory is not the final kernel DMA mechanism.
        """#)

        DocText(#"""
        Hosted media evidence must remain truthful. The driver may declare the emulated logical and physical block shape it enforces and the write-back nature of host file caching. It must not invent physical wear, a media temperature sensor, a media-error counter or a device self-test. Its health report uses the wire's unknown sentinels for those facts. A successful hosted loopback proves production logic on a host file; it never proves NVMe, UFS, USB or virtio hardware behaviour by itself.
        """#)
    }
}
