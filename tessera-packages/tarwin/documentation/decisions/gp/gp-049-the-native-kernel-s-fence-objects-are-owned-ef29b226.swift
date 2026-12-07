import DocKit

/// DocKit conversion of `GP-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-049 — The native kernel's Fence objects are owned by TarwinGPUKernel (tarwin-gpu/gpu-kernel)…", path: "tarwin/decisions/gp/gp-049-the-native-kernel-s-fence-objects-are-owned-ef29b226")
enum DecisionGP049TheNativeKernelSFenceObjectsEF29B226 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's `Fence` objects are owned by `TarwinGPUKernel` (`tarwin-gpu/gpu-kernel`), a package of its own because the call context and the device slots it joins are above tarwin-gpu; its folder is not `kernel` because SwiftPM identifies a local package by its folder name and it depends on `tarwin-device/kernel`. `KernelFenceSpace` holds the GP-047 pool over caller-pinned storage and conforms the pool's `FenceMachine` to the kernel's `CallMachine`: a fence wait is a sleep in the object space's address wait table that only its ticket ends (`AddressQueue.armSleep`), recorded like `Thread.sleep`, so a thread told to stop while it waits (`KernelObjectSpace.interrupt`) leaves with `Cancelled`; lookups run in the object space's read epoch, and a destroyed fence keeps its pool slot and its word until a grace period of that epoch has passed (`reclaim`, driven by every fence call). A fence is created by `KernelGpuFenceContext.createFence(slot:memory:offset:initial:)`, a context operation with no call number, as slot creation is (DV-096): the caller names its `DeviceSlot` with `MANAGE` and, with `READ` and `WRITE`, the Memory object whose 64-bit word at an offset that is a multiple of eight is the timeline value. The kernel asks the Memory owner to pin that word (`FenceCallMachine.pinFenceWord`) for the life of the fence and writes the initial value before the handle exists. Only the process the slot's lease names may create; a new handle carries `DUPLICATE`, `TRANSFER`, `SIGNAL`, `WAIT` and `INSPECT`. Failures are Devices statuses: InvalidArgument (offset, or the Memory owner refuses the word), InvalidHandle, WrongType, AccessDenied, code 22 (what the device calls return for "cannot be done now", DV-096) when the slot object still carries a previous lease's fences, OutOfMemory when no fence or handle is free, DeviceLost when the lease is revoked. The fences of a slot belong to its lease (group and epoch): `revoke(group:)`, which the composition calls from `GroupTeardown.maskInterrupts` before it reports the step done, finds the slot through a hash of the group and disconnects its fences, and a slot object granted again disconnects whatever an earlier lease left before it makes a fence. The scheduler's half is two members of `FenceCallMachine`: the caller's effective QoS and `donate(fence:priority:)`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.2 says the value is "in memory visible to CPUs and devices" and that drivers signal, and section 21.1's DeviceKit names `Fence.create(initial)`, but the private call bank has no creation call and no text says where the word lives or who may create. A word in a Memory object the driver already shares with its device (a DMA buffer) and maps into clients is the only memory all three can read without a new mapping kind; pinning it lets a signal store the value from any context. Tying creation to the slot's lease makes revocation of the device the revocation of its fences (section 19.6) with no list to walk beyond that slot's own fences, and doing it in the first teardown step means no waiter outlives the interrupts that would have signalled it. The rights are what section 22.2 lists for the two kinds of holder plus what export needs. `FenceSpaceTests` runs it with host threads over the real task, handle, device and wait tables; `FenceSpaceBenchmarkTests` holds a call, a fence's life and a slot's revocation flat beside 4,000 fences on 4,000 slots; `check-embedded.sh` compiles it freestanding without allocation for the three targets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2517, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
