import DocKit

/// Conceptual guide to PCI Express hot-plug and machine inventory
/// reconciliation: slot events, resource assignment, registry publication,
/// removal commitment and addition discovery as one ordering problem.
@DocPage(title: "Device hot-plug reconciliation", path: "tarwin/device/hotplug")
enum TarwinDeviceHotplugGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Hot-plug is not complete when a pin changes state or a driver process is restarted. It is a serialized machine transition: hardware events are noticed, new requesters are fenced, resources are assigned, a complete inventory is reconciled, old generations are torn down, removal is committed in DeviceKit supervision and only then are additions matched and probed. Skipping any ordering edge can expose two machine generations at once.
        """#)

        DocText("Slot control").docHeading(1).tocID("slot-control")

        DocText(#"""
        `PciHotPlugSlot` is the register-level controller for one PCI Express hot-plug slot. It acknowledges latched slot-status events, applies power and indicator policy, waits for link and configuration readiness without sleeping, reports arrival only after function zero answers, implements the attention-button abort interval, supports software eject and reports surprise removal before writing further slot state.
        """#)

        DocText(#"""
        The controller is deliberately polled by the port owner through interrupt and timer service. It neither allocates nor takes a lock. Command completion, link training, settle time and retry time are explicit machine states, so a stalled command or link is visible rather than hidden behind an asynchronous callback.
        """#)

        DocText("Resource assignment").docHeading(1).tocID("resource-assignment")

        DocText(#"""
        A card inserted after firmware boot normally has no BAR addresses. `assignHotPluggedBars` uses the bus numbers and memory windows firmware reserved below the hot-plug port, disables decode and bus mastering in every discovered function, sizes memory BARs and assigns whole-granule apertures. Prefetchable and non-prefetchable windows are distinct, 32-bit BARs remain below 4 GiB, and no two apertures share a memory-management granule.
        """#)

        DocText(#"""
        Hot-plugged bridge hierarchies are numbered depth first inside firmware's reserved bus range. Child bridge windows are recursively sized from the exact demand below them and written back with megabyte granularity. Unplaceable BARs and unconfigurable bridges are exact evidence; the rest of the hierarchy is served rather than the whole card being rejected by one unrelated failure.
        """#)

        DocText("Port ownership").docHeading(1).tocID("port-ownership")

        DocText(#"""
        `PciHotPlugPortOwner` is the serialized composition object for one hot-plug port. It treats slot control, resource assignment and inventory construction as one evidence path rather than as three optional pieces a platform may wire inconsistently. On arrival it assigns the hierarchy's BARs and bridge windows before constructing the complete machine inventory in the same service call. On removal it constructs that inventory without touching the departed card. A removal request remains a DeviceKit driver-stop handshake: slot power is released only after the driver stop path calls back.
        """#)

        DocText(#"""
        The mediated endpoint contract is intentionally exact. `PciHotPlugAccess` supplies dword enumeration access, a real 16-bit configuration write for Slot Control and RW1C Slot Status, and the nanosecond clock. `PciHotPlugConfigAccess` maps the slot controller's bridge and function-zero targets onto that endpoint. A read-modify-write dword emulation of a half-word write is not conforming because it can clear or rewrite the neighboring half of a write-sensitive register.
        """#)

        DocText(#"""
        The owner returns a typed outcome for every event: no event, removal requested, slot failure, a publication containing the exact assignment and complete inventory, or the exact assignment/enumeration refusal. It does not stage the registry itself. That separation preserves the kernel's admission-freeze and restart-aware commit boundary while removing the platform's freedom to enumerate before resources exist or to publish only the hot-plugged subtree.
        """#)

        DocText("ACPI notification reconciliation").docHeading(1).tocID("acpi-notifications")

        DocText(#"""
        ACPI firmware reports insertion, removal and ejection through Notify values whose meaning is distinct from inventory evidence. `AcpiHotPlugReconciler` keeps the last accepted namespace inventory, resolves Bus Check, Device Check, Device Check Light and Eject Request into explicit directives and compares complete before/after device rows. Namespace node identifiers are deliberately not identity: firmware may reuse or renumber them, so the stable absolute path is the comparison key.
        """#)

        DocText(#"""
        The reconciler returns exact arrivals, modifications and removals in inventory order rather than forcing a shell to infer them from a node event. Duplicate namespace paths reject the candidate inventory without replacing the baseline, because either answer would be an invention. An eject request produces `prepareEject` but is not removal evidence by itself; removal is reported only when the subsequent complete inventory no longer contains the device.
        """#)

        DocText(#"""
        Comparison is indexed by path before either side is walked. Its cost is linear in the inventory being reconciled rather than quadratic in the number of namespace devices or notifications. This is the firmware-notification decision boundary; native SHPC register handling and platform-specific interrupt delivery remain separate hardware evidence problems.
        """#)

        DocText("Kernel reconciliation").docHeading(1).tocID("kernel-reconciliation")

        DocText(#"""
        Arrival and removal both require a complete machine inventory. `HardwareRegistry.stage` compares the snapshot with the committed machine, expands changed groups and descendants, orders removals leaf first and additions parent first, and freezes slot admission while a transaction is staged. `commit` retires affected groups through the same idempotent teardown sequence used by restart.
        """#)

        DocText(#"""
        The kernel-side publication boundary is `KernelDeviceSpace.publishHotplug`. It freezes admission before enumeration, accepts only a complete caller-pinned `DeviceHotplugInventory`, stages it centrally and runs restart-aware commit. This is the point at which removal stops being a slot observation and becomes registry, lease, DMA and data-path truth.
        """#)

        DocText("DeviceKit batch closure").docHeading(1).tocID("devicekit-batch")

        DocText(#"""
        The manager-side DeviceRoot boundary is a strict evidence pipeline rather than a byte-copy helper. `DeviceRootWire` decodes fixed little-endian node and event records with reserved-word, aperture, topology and duplicate-identity validation. `DeviceRootInventoryReader` reads exactly one complete snapshot or delta and does not consume its revision until the asynchronous hot-plug transaction commits. This prevents a crash or partial publication from acknowledging hardware history DeviceKit has not made true.
        """#)

        DocText(#"""
        `DeviceRootHotplugConsumer` is the serialized composition shells use: at most one registry generation is active, revision bytes are never read past an outstanding batch, removal completion and publication retire the generation before the revision is consumed, and a newer kernel notification waits rather than overtaking the older machine state. Capabilities remain shell-owned process, transport, channel and timer implementations; the consumer owns ordering, not policy hidden in effect switches.
        """#)

        DocText(#"""
        DeviceKit removal is asynchronous because prepare and stop are driver calls. `DeviceKitHardwareRemovalCoordinator` commits every scripted node before the first call, keeps independent subtrees concurrent and each subtree serialized, and retires nodes exactly once at the batch-wide barrier. A crash or hang during removal does not consume restart budget or launch a replacement for hardware that is leaving.
        """#)

        DocText(#"""
        `DeviceKitHotplugReconciliation` closes the whole batch. Registry publication is inert until the removal barrier; when the barrier completes, supervision retirement precedes mirror application, stable-identity policy is installed before first match, and parent-first probe actions are emitted only after that. Malformed policy fails closed before addition mutation, while already removed hardware still leaves the registry because removal has priority.
        """#)

        DocText(#"""
        Driver-update ownership is part of the same lifecycle closure rather than a shell side table. Removal commitment retires every scripted node's `DeviceKitDriverUpdateCenter` row before the first prepare or stop invocation, so a late idle timer or replacement answer cannot start update work for hardware that is leaving. When addition discovery later commits a node to matching or reports it unmatched, the same serialized publication admits exactly that node lifetime to the update center before any probe effect can run. Nodes never committed to the registry acquire no update state.
        """#)

        DocText(#"""
        The manager shell should not reimplement that ordering as switch statements over effect arrays. `DeviceKitHotplugShellExecutor` is the canonical adapter: exact tokened prepare and stop invocations reach driver transport, a transport retry is retokened before invocation, stale answers invoke nothing, and lifecycle retirement, probes, process actions, health pings and restart timers are dispatched only from the transaction's serialized outcomes. Capabilities remain the shell-owned process, channel, DeviceRoot and timer implementations; invocation never doubles as completion evidence.
        """#)

        DocText("Partial failure").docHeading(1).tocID("partial-failure")

        DocText(#"""
        Partial completion is explicit. An uncertain hardware teardown keeps the registry transaction pending. A partial registry mirror application names committed and uncommitted rows rather than pretending either total success or total failure. A retry continues the same transaction suffix after capacity or inventory evidence is repaired. Late transport answers are stale by token and generation.
        """#)

        DocText(#"""
        Coalescing is allowed only where identity cannot be lost. Repeated hardware notifications freeze admission again and can supersede an unfinished enumeration, but the complete snapshot reconciled afterwards must represent the machine as it is then. Removal evidence must remain stronger than addition enthusiasm: no addition may be probed before the removal barrier that protects its generation.
        """#)

        DocText("Evidence boundaries").docHeading(1).tocID("evidence-boundaries")

        DocText(#"""
        The QEMU hot-plug guest exercises slot control, BAR assignment, registry reconciliation, SMMU teardown, block-request completion and reinsertion over a real booted kernel image on the model machine. Hosted machine tests exercise the register state machine and ACPI notification reconciliation in a different evidence class. Neither is physical hot-plug acceptance, and neither covers native ACPI SHPC register control, Thunderbolt or every firmware latch/interlock variant.
        """#)
    }
}
