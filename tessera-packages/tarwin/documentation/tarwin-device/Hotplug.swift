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
        Mechanical evidence is part of that same state machine. A manually operated retention latch that is open makes the card logically absent even when presence pins still report it, because slot power is removed; opening the latch under a running card is surprise removal and closing it over a seated card is insertion. Presence, latch and link edges remain loss evidence even when the level has recovered before the next poll, because the old card may have been replaced or power-cycled between the two looks. An electromechanical interlock is engaged while the slot serves a card and disengaged only when power is released or the slot is empty. Because its control bit toggles rather than encodes a desired level, the controller tracks the target state and emits the pulse exactly once per transition.
        """#)

        DocText(#"""
        The controller is deliberately polled by the port owner through interrupt and timer service. It neither allocates nor takes a lock. Command completion, link training, settle time and retry time are explicit machine states, so a stalled command or link is visible rather than hidden behind an asynchronous callback.
        """#)

        DocText("Resource assignment").docHeading(1).tocID("resource-assignment")

        DocText(#"""
        A card inserted after firmware boot normally has no BAR addresses. `assignHotPluggedBars` uses the bus numbers and memory windows firmware reserved below the hot-plug port, disables decode and bus mastering in every discovered function, sizes memory BARs and assigns whole-granule apertures. Prefetchable and non-prefetchable windows are distinct, 32-bit BARs remain below 4 GiB, and no two apertures share a memory-management granule.
        """#)

        DocText(#"""
        I/O port BARs are served inside the I/O window firmware forwards below the port, at each aperture's own natural alignment because a port range is never memory-mapped and owes no granule page. Every route stays inside the architected 16-bit port space: the specification's 32-bit decode exists in bridge type nibbles but has no system architecture behind it on any machine Tarwin runs, so upper base and limit words are read exactly and written exactly while allocation never uses them. A bridge below the card whose hierarchy needs ports receives a 4 KiB granular window of its own, recursively sized like its memory windows, and a bridge with nothing to forward is written base above limit so a card exchange never leaves stale routing behind. A port that forwards no I/O window at all, the common PCI Express case, leaves every I/O BAR unassigned as exact unroutable evidence (`ioPort`) rather than a shortage; when routing exists but cannot hold an aperture the answer is `noRoom`, and sizing evidence outside what the specification allows is `malformed`.
        """#)

        DocText(#"""
        Hot-plugged bridge hierarchies are numbered depth first inside firmware's reserved bus range. Child bridge windows are recursively sized from the exact demand below them and written back with megabyte granularity. Unplaceable BARs and unconfigurable bridges are exact evidence; the rest of the hierarchy is served rather than the whole card being rejected by one unrelated failure.
        """#)

        DocText(#"""
        Alternative Routing-ID Interpretation is enumeration evidence, not a guessing license. Function 0 is reached conventionally first. Forwarding is enabled only when that function carries ARI evidence and its immediate upstream bridge supports forwarding, and is cleared for a conventional device so functions 1 through 7 remain reachable. Once enabled, the ARI next-function chain is authoritative up to function 255; functions absent from the chain are not probed, and malformed or non-monotonic chain evidence terminates the walk rather than repeating a function or making enumeration unbounded.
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

        The same path rule is applied to hardware identity. `AcpiDevice.parentPath` records the enclosing device's stable namespace path beside the interpreter's renumberable node key, and `MachineFirmwareDevice` derives `DeviceLocation.firmware` from a digest of the canonical path. ACPI therefore cannot turn pure namespace-node renumbering into a false removal/addition generation; unrelated paths colliding in the 64-bit registry key remain invalid evidence rather than being merged.
        """#)

        DocText(#"""
        Comparison is indexed by path before either side is walked. Its cost is linear in the inventory being reconciled rather than quadratic in the number of namespace devices or notifications. `AcpiHotPlugMachineOwner` is the serialized machine-scope adapter above that decision boundary: enumeration directives convert the exact accepted namespace inventory into a complete `MachineInventory` in the same service call, while unrelated notifications and eject requests remain deferred rather than becoming false hardware generations. Kernel admission freezing and `publishHotplug` remain the caller's boundary. Native SHPC register handling and platform-specific interrupt delivery remain separate hardware evidence problems.
        """#)

        DocText(#"""
        ACPI notifications also carry replacement-generation evidence. Device Check, Device Check Light and Bus Check mean hardware at or below the notified object may have appeared or disappeared, so `AcpiHotPlugMachinePublication.replacementLocations` marks that stable namespace subtree even when re-enumeration content compares unchanged. ACPI companion objects enter the scope through the PCI function they describe, and descendants inherit the mark through the machine inventory's hardware topology. This is deliberately conservative: an unchanged neighboring device keeps its generation, while an identical remove/reinsert inside the notified subtree cannot escape teardown merely because every visible resource is the same. The kernel registry drops markers for hardware the old machine never had.
        """#)

        DocText(#"""
        Orderly ACPI ejection has a separate authority boundary. After DeviceKit's prepare and stop calls finish, `AcpiHotPlugMachineOwner.eject` looks up the stable path in the reconciler's accepted baseline — never a caller-invented namespace string or renumberable node — validates that `_EJ0` is a zero-argument method exactly below that device, and evaluates it once. `_EJ0` carries no architected return status, so completion means only that firmware completed the eject operation; it is not removal evidence. Absence is `unsupported`, a wrong method shape or faulted inventory entry fails closed, and evaluation failure is `uncertain` because firmware may already have touched the machine. Baseline lookup is indexed by path, so ejection cost does not scan the namespace. Whether the device actually left is decided only by the next complete inventory reconciliation.
        """#)

        DocText("Kernel reconciliation").docHeading(1).tocID("kernel-reconciliation")

        DocText(#"""
        Arrival and removal both require a complete machine inventory. `HardwareRegistry.stage` compares the snapshot with the committed machine, expands changed groups and descendants, orders removals leaf first and additions parent first, and freezes slot admission while a transaction is staged. `commit` retires affected groups through the same idempotent teardown sequence used by restart.
        """#)

        DocText(#"""
        The kernel-side publication boundary is `KernelDeviceSpace.publishHotplug`. It freezes admission before enumeration, accepts only a complete caller-pinned `DeviceHotplugInventory`, stages it centrally and runs restart-aware commit. This is the point at which removal stops being a slot observation and becomes registry, lease, DMA and data-path truth.
        """#)

        DocText(#"""
        The DMA/doorbell-aware commit overloads close the object-side half of that boundary. Client doorbell pages are unmapped with CPU register mappings, domain translations are detached and invalidated with DMA retirement, and the registry reports each group only after its ordered revocation completes. That exact report queues the corresponding still-open slot object for withdrawal through a constant-time group index; hardware removal never depends on the departed device's driver closing its handle politely.
        """#)

        DocText(#"""
        `KernelHotplugInventory` is the fixed-buffer handoff into that boundary. Enumeration must build its complete machine inventory while admission is frozen, and a frozen machine may not wait on the kernel heap, so the composition sizes the publication buffer once at boot in caller-pinned storage beside the registry. Building a publication is serialized in three steps: `begin` only after any earlier publication has left the boundary, one exact append per device in parent-first order with capacity overflow as refusal evidence rather than truncation, and then the generation rule.
        """#)

        DocText(#"""
        The generation rule is what content comparison cannot decide. `HardwareRegistry.stage` treats identical hardware at an identical address as the same device generation, yet a card removed and reinserted between two reconciliations can produce byte-identical enumeration evidence. Slot power evidence is the only truth that separates the two: every device downstream of a port whose slot reported an event is a new generation because its power was cycled or it left the machine since the committed revision. `markReplaced` applies that rule from the composition's downstream predicate, which `PciHotPlugDownstreamWindow` makes exact register evidence rather than topology guessing. `PciHotPlugPortOwner` carries that window in every inventory publication: for arrival it is captured after resource assignment, and for removal before the slot service may power the hierarchy down or rewrite its bus numbers. The registry then tears the old generation down and republishes the node under a new identity even when nothing else changed. Replacement evidence for hardware the committed machine never had is inert rather than an invented removal.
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
        The QEMU hot-plug guest exercises slot control, BAR assignment, registry reconciliation, SMMU teardown, block-request completion and reinsertion over a real booted kernel image on the model machine. Hosted machine tests exercise the register state machine and ACPI notification reconciliation in a different evidence class. Neither is physical hot-plug acceptance, and neither covers Thunderbolt or every firmware latch/interlock variant.
        """#)

        DocText("Standard Hot-Plug Controller registers").docHeading(1).tocID("shpc")

        DocText(#"""
        Conventional PCI and PCI-X hot-plug predates the PCI Express slot capability: one memory-mapped Standard Hot-Plug Controller behind a bridge drives up to 31 slots of the bus segment below it, and ACPI firmware names that controller the hot-plug owner of its subtree. `ShpcController` (`Sources/TarwinDevice/ShpcHotPlug.swift`) is the register-level decision core for that interface, serialized and non-allocating exactly like its PCI Express counterpart: capabilities are decoded once and fail closed (zero slots or a programming interface other than 1 or 2 is not a controller), command bytes are exact architected encodings with reserved and vendor codes unrepresentable, mode-B bus speed commands are refused at the interface boundary on a programming-interface-1 controller rather than being left for hardware to reject, and slot operations carry the architected one-based target number while controller-wide commands carry zero.
        """#)

        DocText(#"""
        The serial command interface is never assumed idle. `issue` observes the architected busy bit clear before writing the command word even when the machine believes no command is in flight, because an expired command or foreign firmware may have left the controller mid-operation. Completion is observed in the same busy bit through the caller-driven `service`; a finished command decodes its error field exactly (latch open, invalid command, invalid speed/mode, or the undefined-encoding evidence the specification assigns no meaning), and a second of silence is exact `uncertain` evidence rather than an eternal wait. An expired interface stays occupied until `recoverExpired` observes the busy bit actually clear; a stray completion afterwards is never credited to a newer command.
        """#)

        DocText(#"""
        Slot events are interrupt-locator-driven rather than polled per slot: a slot whose locator bit is clear is never read, because a read of every slot on every event would cost the machine a register transaction per slot per interrupt. Latch acknowledgement is exact RW1C arithmetic — the write carries ones in precisely the latched bits of the value read, preserves the interrupt and SERR masks, drives reserved bits to zero and writes zero to unlatched event bits, so an event arriving after the read can never be erased by the acknowledgement of its predecessor. Power-fault evidence is decoded inverted exactly once at the register boundary (the hardware bit reads clear in the fault), and presence encoding three is the only empty answer, every other code being a present card whose power budget the encoding numbers. The SHPC state machine above these registers — attention-button removal policy, the 5-second cancel interval and slot power sequencing — is composition over this core shared with the PCI Express path's policy, and native SHPC interrupt delivery on a booted kernel remains integration evidence.
        """#)
    }
}
