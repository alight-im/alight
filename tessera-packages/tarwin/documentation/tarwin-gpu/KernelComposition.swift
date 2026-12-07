import DocKit

/// Conceptual documentation for the kernel-side GPU composition: how the
/// section-22 call providers are assembled and how their teardown ordering
/// composes with hardware-registry device removal.
///
/// The exact API contracts are inline on `KernelGpuCallProvider`,
/// `KernelGpuLifecycle` and `KernelGpuGroupTeardown`.
@DocPage(title: "GPU kernel composition", path: "tarwin/gpu/kernel-composition")
enum GpuKernelCompositionGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin section 22 is not one syscall family glued to one queue. Its kernel surface is the composition of fence objects, driver fence creation and completion-thread registration, device-local-memory charging and mapping, doorbell grants, and per-process GPU address-space placement. If a kernel image wires these providers by hand, every omitted provider is a missing capability and every ad-hoc teardown order is a lifecycle bug. `TarwinGPUKernel` therefore exposes composition objects that make the correct assembly the short path while leaving every authority decision in the provider that owns it.
        """#)

        DocText("One call provider, no hidden authority").docHeading(1).tocID("one-call-provider")

        DocText(#"""
        `KernelGpuCallProvider` composes the exact section-22 call surface for one calling thread: public fence wait and signal, driver fence creation, completion-thread registration, the four device-local-memory operations, doorbell grant, and the two address-reservation operations. It uses nested `CallProviderRouter` values and fixed pinned kernel spaces, so composition itself performs no allocation, type erasure or global lookup. Each number still belongs to one provider; the router's duplicate-hiding rule remains a composition failure rather than a dispatch policy.
        """#)

        DocText(#"""
        The provider is deliberately per-thread. It receives the native `KernelCallContext` for the thread whose registers are being interpreted and borrows the pinned fence, memory, doorbell and address spaces of the kernel image. Sharing the spaces is safe because their own locks and object lifetimes define concurrency; sharing a call context across threads would not be. The composition changes only wiring, never authority: handle rights, process ownership, slot leases, memory charging, translation enforcement and object type checks remain in `KernelGpuFenceContext`, `KernelGpuMemoryContext`, `KernelGpuDoorbellContext` and `KernelGpuAddressContext`.
        """#)

        DocText(#"""
        This distinction is the security boundary. A complete provider cannot mint a fence, map device memory or place a GPU address space merely because it knows a call number. It can only dispatch the call to the context that rechecks the caller's table and the live device lease. Conversely, a kernel that registers only some pieces cannot accidentally expose a partial GPU model in which memory exists without teardown or doorbells outlive the lease that authorized them.
        """#)

        DocText("Teardown is staged, not collapsed").docHeading(1).tocID("staged-teardown")

        DocText(#"""
        Hardware removal is staged because different kinds of reachability end at different times. `KernelGpuGroupTeardown` wraps the machine's ordinary `GroupTeardown` implementation and inserts the GPU-owned steps at their exact stages. Fence revocation runs before interrupts are reported masked: waiters receive terminal device-lost transitions rather than sleeping into a teardown that no longer owns their completion device. Doorbell mappings, CPU mappings of device-local memory and address reservations are revoked before the mapping step is reported complete. DMA retirement and reset remain entirely the wrapped platform provider's business.
        """#)

        DocText(#"""
        False answers are ownership evidence, not errors to hide. A doorbell or device-memory unmap may be installed in some CPUs and still syncing through others; until the platform reports positive removal, the GPU spaces keep the pending record and the adapter answers false. The hardware registry retries the same step. On retry the spaces resume exactly those pending records, the wrapped platform mapping step is not run early, and the device cannot be reset or its replacement published while old translations remain. Already removed records make the pass idempotent rather than being unmapped twice.
        """#)

        DocText(#"""
        Address reservations are included in that same revocation pass even though they are not CPU mappings. They are ranges of a client process's GPU address region placed under the authority of one driver lease. If they outlived the lease, a replacement driver or device could observe an address-space layout it did not create and the kernel could not prove which translations the original driver retired. Their release is immediate fixed-table work, while the mappings that can block completion remain the doorbell and device-memory records.
        """#)

        DocText("Client exit is separate from driver loss").docHeading(1).tocID("client-exit")

        DocText(#"""
        Driver-group teardown and client-process teardown are different ownership events. A fence belongs to the driver's device slot lease, so a client exit never revokes it; other clients and the driver may still wait on or signal the same timeline. The client's doorbell and device-local-memory CPU mappings do belong to its address space and are withdrawn with it. `KernelGpuLifecycle.withdrawClient` touches the client's GPU address reservations only after both unmapping spaces report complete. Incomplete unmapping returns false and retains both the mapping records and the reservations, so process teardown cannot publish address reuse while device access may still reach the old pages.
        """#)

        DocText(#"""
        This ordering is why lifecycle composition cannot live in one space alone. Fence teardown must not wait on CPU unmaps; doorbell unmapping must not erase device-memory charging evidence; reservations must not be confused with either. The composition object has no storage of its own and therefore no second source of truth. It encodes the ordering once and delegates the exact records to the spaces that own them.
        """#)

        DocText("Scale and failure shape").docHeading(1).tocID("scale-failure")

        DocText(#"""
        Composition adds constant-time dispatch and fixed-storage lifecycle work. It does not scan clients, processes or retired history: provider ownership is a switch over call numbers, and each space keeps its own indexes and pending records. Reclaiming destroyed fences remains an explicit maintenance operation through `KernelGpuLifecycle.reclaimFences`, so object-space grace-period work is not confused with terminal device revocation and never runs implicitly on a hot teardown path.
        """#)

        DocText(#"""
        The composition also preserves failure honesty. A platform unable to enforce write-only, uncached, never-executable doorbells still refuses the doorbell mapping inside the doorbell space. A client footprint limit still refuses device memory before publication. A missing user translation still refuses a device-memory or doorbell install. The adapter never substitutes success, retry loops or best-effort reset for these exact answers; it only prevents correct pieces from being omitted or ordered incorrectly.
        """#)
    }
}
