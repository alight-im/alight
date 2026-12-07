import DocKit

/// DocKit conversion of `GP-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-047 — Fence.wait and Fence.signal reach the kernel through FenceCalls…", path: "tarwin/decisions/gp/gp-047-fence-wait-and-fence-signal-reach-the-kernel-08dd5e64")
enum DecisionGP047FenceWaitAndFenceSignalReach08DD5E64 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Fence.wait` and `Fence.signal` reach the kernel through `FenceCalls` (`tarwin-gpu/Sources/TarwinGPU/FenceCalls.swift`), a call provider taking the fence handle and the timeline value in registers and answering with a Devices status: success, InvalidArgument for a signal below the current value, InvalidHandle, WrongType, AccessDenied, OutOfMemory when the fence's wait queue is full, Cancelled, and DeviceLost once the driver's device slot is revoked. A wait for a value already reached never sleeps. The fences live in `KernelFences`, a pool over caller-pinned storage: a fence is found from the resolved handle by the address of its header, a sleeping thread from its ticket through an open-addressed index, and a device slot's fences through a per-slot chain, so no call scans. Each fence has its own lock, taken with interrupts off; the pool's gate is a leaf under it. A destroyed fence keeps its slot until the handle read epoch has drained (`recycle`). The rest of the kernel is behind one protocol, `FenceMachine`: the caller's thread slot and effective QoS, the interrupt mask, the handle read epoch, marking a thread blocked or ready under the fence lock, parking after it, the donation target, and object retirement. The private call bank has no call that creates a fence, so creation is a kernel entry, `KernelFences.create(owner:...)`, for the device layer to call on behalf of the driver holding a device slot; `disconnect(owner:)` is the slot's revocation. A wait is cancelled by thread (`cancel(thread:)`), for interruption and exit; closing the handle a wait went through does not end it, because the waiter holds its own reference to the fence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.2 defines the fence object and its rights, section 9 assigns the two call numbers, and DeviceKit names `Fence.create(initial)`, but nothing says how the calls decode, what they return or how a fence comes to exist. The statuses are the existing codes whose meaning fits. A waiter that outlives the last handle still gets its signal or the removal, which is what a client that passed its fence on expects. Adding a creation call would renumber the DeviceKit bank and its generated copies; the kernel entry leaves the choice of the driver-facing route to the device layer without blocking the calls that exist. One machine protocol follows EX-134, and the conformance guest conforms to it with threads blocked on other processors.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2431, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
