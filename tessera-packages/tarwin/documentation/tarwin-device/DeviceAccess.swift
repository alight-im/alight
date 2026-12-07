import DocKit

/// Conceptual guide to Tarwin's device-access boundary: how trusted
/// enumeration becomes a registry node, how DeviceRoot leases that node to a
/// driver, and how drivers touch registers, configuration space, interrupts
/// and DMA without receiving ownership of the machine.
@DocPage(title: "Tarwin device access", path: "tarwin/device/access")
enum TarwinDeviceAccessGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Device access in Tarwin is a chain of narrowing authority. Firmware enumeration and trusted bus enumeration describe the machine; the hardware registry turns that description into nodes and inseparable IOMMU groups; DeviceRoot creates a slot for one driver process and one exact lease epoch; the driver then uses mediated objects whose operations are validated against that lease. No driver receives raw authority over a bus, an IOMMU, interrupt routing or another device's register aperture.
        """#)

        DocText("The authority chain").docHeading(1).tocID("authority-chain")

        DocText(#"""
        The first boundary is enumeration evidence. PCI evidence comes from configuration-space walks and capability decoding. Device-tree evidence comes from the immutable boot tree, including translated register windows, interrupt topology, DMA coherence and IOMMU mapping cells. ACPI evidence comes from the namespace interpreter and table readers. These sources are evidence, not authority: malformed, overlapping, ambiguous or uncovered descriptions fail closed and never become identity DMA or a guessed interrupt route.
        """#)

        DocText(#"""
        `HardwareRegistry` reconciles a complete parent-first machine snapshot. It never allocates during reconciliation, indexes nodes by identifier, location, group and stable identity, and emits removals leaf first followed by additions parent first. A device in no IOMMU group can be listed, but it is unassignable: publishing inventory is not permission to use hardware.
        """#)

        DocText(#"""
        `KernelDeviceSpace` is the kernel object owner behind DeviceRoot. Creating a `DeviceSlot` requires the registered DeviceRoot resource, a live node, a vacant group and successful isolation of the complete group in a fresh hardware domain. The object lease carries node, group, process and epoch. Operations resolve all four before touching hardware state, so a stale handle cannot act on the replacement for its original device.
        """#)

        DocText("Mediated access surfaces").docHeading(1).tocID("mediated-access")

        DocText(#"""
        Register access is split into a portable typed driver surface and a kernel object surface. `Registers<Layout>` validates natural alignment, exact width, direction, block bounds and acquire or release ordering before entering its backend. `VolatileMmioRegisterBackend` performs the one volatile access for a user-space mapping. Inside the kernel, `MmioRange` objects are created with their slot and are revoked before a replacement lease can receive a mapping of the same group.
        """#)

        DocText(#"""
        Configuration access is filtered from trusted enumeration, never from a driver-supplied bitmap. Reads and writes are width- and alignment-checked, extended-capability ownership is policy, and registers with side effects or security effect are not raw-writable. PCI power and reset requests are serialized state machines: uncertain hardware completion is retried idempotently, a different in-flight target is busy, and no driver-initiated reset silently escalates to a wider reset kind.
        """#)

        DocText(#"""
        Interrupt access is object authority. Wired interrupts are inventoried with the slot, MSI or MSI-X vectors are allocated atomically for the live group and epoch, and delivery is bound to a port with explicit completion. The kernel masks and drains during teardown; a failed drain keeps ownership evidence rather than dropping an interrupt reservation.
        """#)

        DocText(#"""
        Message-signaled programming is split the same way. `PciMsiConfigPlatform` turns one mediated PCI configuration dword access into exact MSI control, address, data and per-vector-mask primitives; `PciMsiXTablePlatform` combines that configuration access with the trusted volatile MSI-X BAR mapping and writes address/data words before the masked entry-control word. `EcamMsiConfigAccess` and `BarMsiXTableAccess` are the production memory adapters below them: one immutable validated ECAM function address calculation and one bounded BAR-relative dword mapping over a volatile device-memory endpoint. None of these types allocates memory, sleeps or asks a driver for offsets. A failed transaction is uncertainty, the already written steps are idempotent, and true requires exact readback before a vector may be unmasked. Interrupt-remapping still owns the architectural meaning and routing of the message address/data pair.
        """#)

        DocText(#"""
        DMA access begins only after isolation. A slot can carry an `IommuDomain`, buffers name memory objects and directions, the kernel chooses IOVAs under the domain lock, and unmapping is synchronous through translation invalidation, device ATC invalidation where required, write drainage and pin release. An uncertain retirement quarantines the IOVA and pages; it is never recycled optimistically.
        """#)

        DocText(#"""
        PCI Advanced Error Reporting is owned as serialized evidence rather than as a driver-visible configuration bitmap. `PciAdvancedErrorService` samples the five architecturally fixed registers once for an interrupt, applies the exact correctable/nonfatal/fatal masks and severity split, emits the driver event before recovery or transparent restart, then acknowledges only the status bits captured in that sample. Masked status is still owned and cleared without inventing driver evidence. An uncertain RW1C acknowledgement is retried idempotently without resampling or duplicating the event; malformed reserved bits and non-completing transactions fail the service once instead of being reinterpreted.
        """#)

        DocText(#"""
        Shared virtual addressing is demand faulting, not consent by device assertion. AMD-Vi units service peripheral page requests only when the same unit also has nonzero-PASID guest translation and the enhanced page-request format that carries exact permissions. `AmdViUnit` publishes a fresh kernel-owned PPR ring, drains exactly once by advancing its head, preserves overflow loss as explicit evidence and restarts logging only after the ring drains. A valid `AmdViPageRequest` is converted into the portable `SvaPageRequest` permission model, including execute permission; malformed or privileged requests are never serviced and answerable groups are failed with COMPLETE_PPR_REQUEST. `AmdViPageRequestService` is the serialized composition above that ring: it indexes exact `(requester, PASID, tag)` group identities through fixed storage, preserves interleaved groups in ring order, offers only live-PASID requests to the process fault service, answers a group only at its last record, and treats exact identity reuse while its response is still uncertain as device-conflict evidence rather than letting it steal that group's response. Overflow fails every still-collecting group after the ring drains; never-opened lost requests remain explicit conservative evidence. Response submission is the same serialized command-queue evidence as every other IOMMU operation, so uncertainty retries the exact response instead of inventing a new tag or PASID.

        The service owns 512 group records — the PPR ring's record count — behind a fixed 1,024-entry open-addressed index, so a lookup remains bounded beside a full group population rather than scanning PASIDs or devices. Groups can outlive the ring records that opened them; if every record is occupied, the next consumed record is held inside the service and the drain reports `capacityLimited` instead of dropping the record or servicing later ring evidence first. Platform composition must size outstanding-page-request allocation so this remains overload evidence. A malformed but answerable record poisons its exact group with failure but still waits for the architected last-page mark, because answering before that mark would fabricate group-completion evidence. The process fault closure is synchronous and exact: it either establishes the requested read/write/execute permissions in the bound process or answers false without partial-success evidence.
        """#)

        DocText(#"""
        Mediated firmware services carry the same narrowing rule. A driver names only an index in the immutable table trusted enumeration published for its exact device; it never names a namespace path, control-method object, channel or memory address. `AcpiFirmwareServiceBinding` is the generic scalar ACPI assembly layer for such a table: machine-owned definitions declare exact four-byte direct-child method names, input arity and output counts, binding refuses duplicate methods, wrong AML arity, absent required methods and kernel-owned power/reset methods, and invocation dispatches the fixed index without another namespace lookup or driver-controlled shape. Optional methods hold their positions and answer unsupported; a completed answer with fewer, more or non-scalar words is malformed evidence. `AcpiTimeAlarmBinding` is the purpose-built ACPI Time and Alarm composition binder above the same publication rule: service numbers zero through six always mean `_GCP`, `_GRT`, `_SRT`, `_GWS`, `_CWS`, `_STP` and `_STV`, even when optional timer methods are absent. Discovery validates method ownership and ACPI arity once, `_SRT` marshals its sixteen-byte time buffer as two little-endian scalar words, `_GRT` performs the inverse only for an exactly sixteen-byte answer, and malformed shapes write no output. A missing optional method is a definite unsupported answer rather than a reason to shift later service numbers.

        `ScmiFirmwareServiceBinding` is the equivalent scalar SCMI assembly boundary. Trusted machine definitions declare the exact protocol and message identifiers plus each logical scalar's 32-bit or 64-bit width; the binding marshals wide values as little-endian low-then-high payload cells, rejects a 32-bit scalar with nonzero upper bits and never lets a driver choose or reshape a message. Duplicate protocol/message evidence, absent required messages, unknown support evidence and kernel-owned power-state or reset operations fail table publication, while absent optional messages hold fixed positions and answer unsupported. Invocation dispatches by index through the machine's serialized synchronous transport without allocation or rediscovery, consumes SCMI's success status as transport evidence rather than a service output, requires exactly the declared payload-cell count, maps `NOT_SUPPORTED` to a definite unsupported answer and preserves uncertainty rather than retrying a command firmware may already have executed.
        """#)

        DocText("Scale and failure rules").docHeading(1).tocID("scale-failure-rules")

        DocText(#"""
        The kernel device space uses caller-pinned slabs and chained indexes. Slot lookup, range lookup, interrupt publication, DMA-buffer lookup and doorbell lookup do not scan unrelated devices. Registry reconciliation is the deliberately linear exception because it replaces the machine inventory; ordinary lookup, assignment, close, revocation and restart work are indexed and benchmarked beside thousands of unrelated devices.
        """#)

        DocText(#"""
        Failure handling is part of the access contract. A faulting configuration read is not a successful all-ones register value, a non-completing power or reset transaction is distinct from a definite refusal, and hot removal completes pending work as device removal rather than as a transparent restart. Every exact diagnostic carries the node and lease generation it concerns so hot-plug replacement cannot misattribute failure ownership.
        """#)

        DocText("What remains integration evidence").docHeading(1).tocID("integration-evidence")

        DocText(#"""
        The portable package and kernel package implement the decision logic, object ownership, ordering, scale behaviour, generic scalar ACPI and SCMI service-table assembly and the fixed ACPI Time and Alarm service binding. Physical IOMMU programming, board interrupt routing, serialized SCMI transport composition, physical firmware round-trip timing and enumeration composition remain trusted-platform work. Evidence over hosted or QEMU machines proves those compositions only on the machines actually exercised; it is not physical-hardware acceptance.
        """#)
    }
}
