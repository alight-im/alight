import DocKit

/// Conceptual guide to the kernel side of DeviceKit: object tables,
/// revocation order, restart-aware registry commit and the boundary between
/// portable kernel machinery and platform composition.
@DocPage(title: "DeviceKit kernel side", path: "tarwin/device/kernel")
enum TarwinDeviceKernelGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The kernel side of DeviceKit is not a driver framework running inside the kernel. It is the small ownership layer that makes user-space drivers safe: registry leases, fixed-memory slot objects, register-range and interrupt objects, IOMMU domains, DMA buffers, doorbell grants, power and reset serialization, and restart-aware teardown. Drivers remain user processes; the kernel mediates only the authority that cannot safely be delegated.
        """#)

        DocText("Object ownership").docHeading(1).tocID("object-ownership")

        DocText(#"""
        `KernelDeviceSpace` owns `DeviceSlot` objects in a fixed pool sized by composition. A slot stands for exactly one registry lease: node, IOMMU group, driver process and epoch. Its handle cannot be duplicated. When the last closeable handle disappears, whether by explicit close or process death, the object enters ordered teardown rather than merely becoming unreachable.
        """#)

        DocText(#"""
        Range, interrupt, domain, DMA-buffer and doorbell objects are parallel fixed-memory state associated with the slot. Object storage is not reused while a lookup epoch can still see the old header. Child objects keep the slot's backing parking until their own references end, but they answer device loss rather than hardware after revocation. This separation is what lets memory reclamation proceed without making stale object memory type-confused.
        """#)

        DocText("Revocation order").docHeading(1).tocID("revocation-order")

        DocText(#"""
        Teardown order is deliberate: outstanding work is preserved, interrupts are masked, register mappings are revoked, DMA mappings are retired and only then is the device reset. Every step is idempotent. An uncertain completion leaves the group fenced at that step and is retried; it is never treated as success merely because the hardware stopped answering.
        """#)

        DocText(#"""
        The same order serves ordinary close, driver death, transparent restart and hot removal. What differs is the final meaning. A restart admits a strictly newer epoch of the same group after containment. Removal never does: pending operations complete with device removal and replacement authority is rejected for the departed generation.
        """#)

        DocText("Hot-plug publication").docHeading(1).tocID("hotplug-publication")

        DocText(#"""
        A hardware change is a machine-consistency event, not a local slot event. The kernel-side publication boundary freezes admission before bus enumeration or hot-plug resource assignment runs, requires a complete parent-first inventory, stages it in the registry and commits the staged transaction through restart-aware teardown. This prevents a driver from acquiring a lease for a generation that the machine already knows is leaving.
        """#)

        DocText(#"""
        `DeviceHotplugInventory` is the caller-pinned complete snapshot used by that boundary. `KernelDeviceSpace.publishHotplug` returns three exact outcomes: committed, commit pending while an uncertain idempotent teardown step is retried, or inventory refused when enumeration cannot produce trustworthy evidence. Inventory refusal leaves admission frozen because the hardware change has already been noticed; a later repaired publication is required.
        """#)

        DocText("Restart composition").docHeading(1).tocID("restart-composition")

        DocText(#"""
        `KernelDeviceRestarts` tracks leased groups in fixed records indexed by group and node. Admission of a replacement lease replays retained block work, resumes network queues and signals one stream gap only after the old epoch's containment has completed. Removal walks the exact revision's removal events and completes affected work as removed instead of waiting for a replacement that cannot legitimately arrive.
        """#)

        DocText(#"""
        The restart coordinator does not own queue formats. `tarwin-device/restart-paths` connects the coordinator to the real block and network queues and to display, audio and input stream ownership. That separation keeps the kernel object layer small while proving replay over production data paths rather than a queue-shaped test double.
        """#)

        DocText("Platform boundary").docHeading(1).tocID("platform-boundary")

        DocText(#"""
        The kernel package supplies ordering and validation. It does not invent platform primitives. Composition must supply group isolation and translation invalidation, interrupt controller operations, configuration access, firmware methods, power domains, reset primitives, clock and diagnostic sinks. Those primitives must be idempotent and must report uncertainty honestly: the kernel's retry machinery depends on that contract.
        """#)

        DocText(#"""
        Hosted tests and QEMU guests are evidence that real production state machines compose over the machines exercised. They do not remove the need for physical IOMMU, routing and reset validation on each supported board. The correct integration path is to bind platform primitives to these interfaces, not to bypass them with ad hoc register writes in a driver or board package.
        """#)
    }
}
