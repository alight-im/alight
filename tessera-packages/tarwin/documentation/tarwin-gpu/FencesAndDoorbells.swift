import DocKit

/// Conceptual documentation for Tarwin's GPU fence timelines, wait queues,
/// QoS donation and doorbell grants (Tarwin.md sections 22.2, 22.3 and 22.4).
///
/// This page carries the concepts; the exact API contracts are inline on
/// `FenceObject`, `FenceCalls`, `KernelFenceSpace` and `DoorbellPageSet`.
@DocPage(title: "GPU fences and doorbells", path: "tarwin/gpu/fences-doorbells")
enum GpuFencesAndDoorbellsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        KMetal synchronization is timeline based, and a CPU-visible shared event is a Tarwin fence: a 64-bit monotonically advancing value in memory visible to both CPUs and devices, plus a kernel wait queue keyed by value. The fence is the only completion currency the GPU subsystem has — queueing work, writing shared memory or arriving at a deadline is never completion. This page covers how fences are made, who may advance them, what waiters cost, and how a client process comes to ring a doorbell without a system call.
        """#)

        DocText("One timeline, exact rights").docHeading(1).tocID("one-timeline")

        DocText(#"""
        A fence is created by the driver that holds a device slot, and its timeline word lives inside a Memory object the driver names with Read and Write. The kernel pins that word for the life of the fence — committed, resident, unmovable and mapped in the kernel — and writes the exact initial value before any handle exists, overwriting whatever prior-generation bytes the page held. Creation belongs to the device slot object and through it to the slot's lease: the fence dies with the lease, not with any client. Signaling requires the `Signal` right and waiting requires `Wait`; a transferred, rights-reduced handle still addresses the same timeline, because export preserves the timeline and may narrow but never expand rights. DeviceKit timeline tokens are a user-space face of this object; they are not the object.
        """#)

        DocText(#"""
        Only the exact completion or explicit failure of work may advance the exported value (section 22.9 rule 1). Device completion handling writes the coherent value before waking any waiter — a release store precedes the wakes — so no observer can see a waiter running ahead of the value that woke it. Reset and teardown must complete or fail every outstanding timeline exactly once: positive completion evidence already published is never rewritten as failure, and uncertain work is failed rather than left indeterminate forever.
        """#)

        DocText("Waiting without scanning").docHeading(1).tocID("wait-queue-storage")

        DocText(#"""
        The wait queue is preallocated, caller-owned storage: one fixed record per waiter, a same-capacity minimum heap keyed by timeline value for signaling order, a maximum heap keyed by waiter QoS for donation, and a bounded open-addressed ticket index with backward-shift deletion. Wait admission, exact cancellation, value-ordered wake and QoS donation are logarithmic or constant in live waiters and never scan unrelated waiters, never allocate, and never depend on how many fences or processes exist. Empty or malformed provisioning fails object creation rather than falling back to a linear structure, because the kernel profile admits no implicit allocation anywhere on this path.
        """#)

        DocText(#"""
        Each blocked thread holds a distinct object reference and a fence-local ticket, so cancellation is exact: interrupting one thread can never wake or strand another. Device unplug wakes outstanding tickets with `deviceRemoved` — a terminal answer, not an indefinite sleep. These invariants are what make the fence a safe composition leaf: a scheduler, an object space and a driver each see only the transition they own.
        """#)

        DocText("QoS donation").docHeading(1).tocID("qos-donation")

        DocText(#"""
        Fence waits propagate the waiter's QoS to the driver's completion-handling threads (section 22.4). The donation follows the highest remaining wait priority: when a waiter with higher QoS than the completion thread blocks, the scheduler lends that class to every thread the driver registered for the device's completions, and the donation drops when the waiters drain. Registration is exact — a thread handles the completions of one device group at a time, and `DeviceSlot.setCompletionThread` both starts and ends that binding, ending cleanly even when the slot's lease is already gone. The donation graph is itself caller-owned fixed storage, so priority inheritance cannot allocate on the wake path of a realtime client.
        """#)

        DocText("Doorbells: write-only or nothing").docHeading(1).tocID("doorbell-enforcement")

        DocText(#"""
        A doorbell grant is a write-only, uncached, never-executable mapping of one designated page of a device's MMIO aperture into a client process. The enforcement rule (`DoorbellEnforcement.decide`) takes two trusted inputs — what the client's own translation can enforce, and what stands behind the designated page — and answers `translation`, `deviceModel` or a refusal. No supported instruction set has a store-only user leaf the kernel controls, so a doorbell page of ordinary device memory is never granted to a native process; that client is served through mediated queues instead. A page whose every access reaches a device model that faults loads and fetches — the paravirtual GPU's doorbell page — is granted, because write-only is enforced beneath the kernel rather than by the page tables.
        """#)

        DocText(#"""
        The important property of the rule is what it refuses to do: a platform unable to enforce write-only, uncached and NX must refuse the mapping, not substitute read/write access. A readable doorbell page would let a client observe device or other-client state the write-only contract exists to hide. Grants are recorded against the driver's slot and revoked with it: the table's preallocated records retain each process until both unmap and CPU translation invalidation finish, a partially installed mapping closes the range to new grants until teardown, and a hotplug freeze stops new grants immediately while a failed unmap keeps the replacement node unpublished. Lookup over a large aperture is a binary search of a strictly ascending read-only page table validated once at designation, so enforcement cost does not grow with aperture size.
        """#)

        DocText("Ring notification, not ring state").docHeading(1).tocID("notification")

        DocText(#"""
        The doorbell exists because ring notification is outside the ring bytes (section 22.8 rule 6). After release-publishing a submission position the client may write only its granted byte range in the designated doorbell page; the device or driver raises the bound interrupt only after release-publishing completion positions. Neither ring performs a kernel call, an allocation or an implicit notification, and edges coalesce because positions are authoritative — a doorbell rung twice before the driver looks means one look at one position, never two commands.
        """#)
    }
}
