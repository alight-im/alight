import DocKit

/// Conceptual documentation for Tarwin's GPU memory charging, the exact
/// Memory/DmaBuffer/IOMMU composition, device-local apertures and CPU
/// mappings (Tarwin.md section 22.1, 22.7 rules 1 and 2).
///
/// This page carries the concepts; the exact API contracts are inline on
/// `GpuMemoryCharging`, `DeviceMemoryTable`, `KernelGpuFootprints` and
/// `KMetalMemoryAccountant`.
@DocPage(title: "GPU memory charging and apertures", path: "tarwin/gpu/memory")
enum GpuMemoryChargingGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        GPU memory is charged before admission, never after use. Tarwin.md section 22.7 rule 1 makes charging the first fact of an allocation's existence: every byte allocated on behalf of a process enters that process's footprint before any device, CPU mapping or client may reach it, and rule 2 makes publication to a device impossible before the charge succeeds. This page explains why the subsystem is organized around that order and what the exact composition is that a charge binds.
        """#)

        DocText("One allocation, one owner charge").docHeading(1).tocID("one-allocation-one-charge")

        DocText(#"""
        The kernel's unit of accounting is the unique allocation, not the handle, the mapping or the object. `GpuAllocation` carries a nonzero kernel identity, an exact byte count and its backing kind — system memory, device-local memory or firmware-resident image memory — and neither the size nor the owner is ever supplied by a client. Charging moves the allocation from its fresh state to exactly one owning process. Aliases created by sharing export and import name the same allocation and share its charge: re-export through an alias can narrow rights but can never create a second charge or a second owner, so memory accounting survives any pattern of cross-process duplication. Retirement of the charge is not handle death either — it waits for every CPU mapping, GPU translation, DMA translation, scanout use and device execution reference to drain behind positive evidence, so a dropped handle or a failed retirement acknowledgement never refunds bytes early.
        """#)

        DocText(#"""
        `KernelGpuFootprints` is the ledger that makes the charge real inside a kernel. It holds each process's GPU bytes beside the memory package's bytes and publishes their sum through the task space's footprint machinery, which is where job memory limits actually terminate processes. Because the two terms are set atomically per process, a GPU allocation cannot hide from the pressure policy of section 13.10, and a driver cannot defeat jetsam or job limits by keeping memory in shared pools — section 22.7 rule 1's honesty rule is structural rather than a driver promise. Charging is exact byte arithmetic against the job tree's enforced limit: a charge that would exceed the limit is refused before the allocation is publishable, so memory pressure fails admission rather than killing the client after the bytes are already in use.
        """#)

        DocText(#"""
        The process footprint is not by itself the adapter's pressure report. `KMetalMemoryAccountant` is the driver-side ledger for that report: it admits a unique allocation only with evidence that the kernel charge already succeeded, rejects duplicate publication of the same payload, and keeps system, device-local and firmware-resident byte totals separate while reporting protected memory as an exact subset. Object aliases add lifetime but no second charge: the sharing bridge pairs every export and import with a memory-accountant alias after validating the exact allocation, charged process, backing, byte count, adapter epoch and protectedness, and retires the two registry lifetimes together. Exact generation-ticketed CPU, GPU, DMA, scanout, execution, firmware and compositor references must drain before retirement. Capture, debugging, compression and swap uses of protected memory have no admission form, and unprotected CPU exposure of protected memory is refused. Because every total is updated incrementally, the pressure snapshot is constant-time and honest even beside thousands of live allocations; a shared or internal pool cannot become an invisible place to put memory.
        """#)

        DocText(#"""
        The boundary into KMetal object publication is a composition too. `GpuKMetalMemoryComposition` admits an allocation only by pairing the accountant proof with the exact kernel backing proof — the validated Memory/DmaBuffer/IOMMU composition for system memory, or the registered physical Memory object over the trusted aperture for device-local memory — and with the device registry's trusted adapter, device and slot-epoch triple. Admission is the one operation that binds the kernel device identity in the memory proof to the driver adapter identity contexts use; a foreign device, adapter or epoch, or a slot already being replaced, never enters the pressure ledger. Publishing a memory-backed KMetal buffer then revalidates that the admission, process, adapter, slot epoch, byte count, backing class and object access are the same facts before it takes one object alias and the exact translation references. A system buffer holds both DMA-translation and GPU-translation references; device-local memory has no DMA mapping but still holds its object alias and GPU translation. If the buffer table, GPU address allocator or family-private translation install refuses, every reference taken by the operation is rolled back before the refusal is visible, so there is no half-published object and no memory-accounting leak. Ending a lease is separate from closing the client object and validates every generation ticket before consuming any of them, because object close, translation drain and memory retirement are distinct positive evidence in section 22.7 rule 2.
        """#)

        DocText("System memory is one composition").docHeading(1).tocID("system-memory-composition")

        DocText(#"""
        A system-backed allocation is published to a device only as one composition of exact facts: the Memory object, the DmaBuffer over it, the IOMMU domain, the device, the byte offset and count, the DMA direction and the slot epoch. `GpuSystemMemoryMappingFacts` is read from the live DMA mapping by the device registry — driver or client bytes never supply any field of it — and the validation snapshot in `GpuSystemMemoryBinding` is proof for one composition step, not ownership. The object references whose destruction performs unpin and IOTLB invalidation are what keep the pages alive; the proof must be discarded when either object or the device slot retires.
        """#)

        DocText(#"""
        Direction is device access, not CPU access (section 22.7 rule 3). Device reads and executable fetches need device-read DMA access; device writes need device-write access. The payload direction of a user-mode queue ring therefore decides which endpoint may write its slots, and validation never substitutes one direction for the other — a completion ring validated as device-write is not evidence the command ring may be written. A GPU translation is never both writable and executable, so the only translation access a verified program binary is ever offered is read and execute.
        """#)

        DocText("Device-local memory over the trusted aperture").docHeading(1).tocID("device-local-aperture")

        DocText(#"""
        Device-local memory is physical memory described by the driver over the device's aperture, and its validation is bound to the trusted aperture descriptor and the nonzero kernel device identity that came with the device slot — never to limits or a device number inside a driver request. A described range must be page-aligned, nonzero, inside the aperture, non-overlapping and composable only with a context of the same kernel device identity; when it is CPU-visible it must additionally fit wholly inside the resizable-BAR subwindow. The kernel validates all of this before a Memory object or any kernel object identity for the range is published, so there is no moment at which device memory is visible without an owner.
        """#)

        DocText(#"""
        `DeviceMemoryTable` keeps each aperture's registered objects in caller-owned fixed storage linked as an intrusive AVL tree by base address. Lookup, insertion, exact removal and overlap-neighbour discovery are logarithmic in the live objects of that one aperture, and free-slot selection is constant-time — validation cost never grows with unrelated devices, processes or retired history. Overlap comparisons subtract the lower base rather than adding an end address, because an aperture that ends at the top of physical memory must not alias zero. CPU-visible device memory is never executable, and it is drained before unbinding, footprint release or aperture removal: the order is drain, then invalidation, then release, so no physical frame can be reused while a stale translation might still reach it.
        """#)

        DocText("Firmware-resident image memory").docHeading(1).tocID("firmware-resident-memory")

        DocText(#"""
        Firmware image memory follows the same charge-first rule even when its residence class is neither ordinary system memory nor aperture memory. `GpuBacking.firmwareResident` lets the memory owner state that residence honestly, while `GpuKMetalFirmwareImageBacking` binds the frozen verified-image memory proof, exact residence class, byte extent, trusted device identity and slot epoch into one composition fact. Because the backing enum carries the proof rather than a separate integer class, an allocation cannot be charged as one residence and pressure-reported as another.
        """#)

        DocText(#"""
        `GpuKMetalFirmwareMemoryComposition` is the boundary between the firmware controller and the memory accountant. Admission pairs three facts atomically from the caller's serialized point of view: the controller's exact verified-image admission, the accountant's unique allocation admission and the first generation-ticketed firmware use. If the accountant or its fixed use storage refuses after the controller has admitted image evidence, the never-published controller admission is discarded through its explicit rollback path; nothing in the operation pretends that rollback is device-drain evidence, because admission alone never installed execution state. The process charge remains the allocation owner's charge after a refusal, but no firmware object or pressure reference half-exists.
        """#)

        DocText(#"""
        Start transactions have memory lifetime independent of whether firmware successfully runs. A start may install device or IOMMU state before the family returns refusal, so the composition pairs every `beginStart` transaction with a second exact firmware memory use. Positive device/IOMMU drain evidence is consumed only when the controller still holds the matching undrained start reference and the use ticket resolves to the same allocation; active firmware or an in-flight transaction is never drain evidence. Image retirement closes admission first, waits for those references and translation drain, and only then consumes the admission-lifetime memory use. The unique bytes stay in the pressure report until every use drains and positive kernel charge-release evidence arrives, satisfying section 22.7 rule 2 for firmware images rather than treating image close as memory retirement.
        """#)

        DocText("CPU mappings and drain").docHeading(1).tocID("cpu-mappings")

        DocText(#"""
        A CPU mapping of GPU memory shares the allocation's charge rather than creating one. Mapping validation composes the live process, the exact object, the offset and extent and the access the client is entitled to; unmapping is a drain operation that remains available even after the object stops admitting new work. For CPU-visible device-local memory, `GpuKMetalMemoryComposition.publishDeviceLocalCpuMapping` makes that sharing explicit: it revalidates the admitted allocation, charged process, adapter, context and trusted aperture proof as one composition, then pairs the memory table's exact CPU-alias ticket with a memory-accountant CPU-mapping reference. A failed platform install rolls the accountant reference back before the refusal is visible. Charge retirement remains draining while the alias exists, and `endDeviceCpuMappingLease` consumes the aperture alias and memory reference only after the platform's synchronized unmap, so neither side can be drained twice or left unaccounted. Terminal teardown is ordered by `unbindDeviceLocalAllocation`: every object alias and external use must already be gone, then the exact physical Memory object leaves the trusted aperture, and only after that unbind does the composition ask whether the kernel process-footprint charge was released. If charge-release evidence is not yet positive, the aperture stays unbound while the bytes remain counted and closed to new references; `completeDeviceLocalChargeRetirement` is then the only completion path, revalidating the exact admission, backing proof, charged-process composition, accountant generation and authoritative unbound allocation state before asking the kernel charge question again. Because positive kernel evidence may already have run the footprint release that retires the allocation owner, completion does not require the owner's optional live charged-process projection; the owner's terminal charged-process identity, admission and accountant must still agree exactly. It never asks while the allocation is still bound, and a failed device-drain or table validation instead leaves binding and charge paired. Because the charge outlives every individual view, teardown order is the safety-critical part: execution references drain first, then device and IOMMU invalidation, then CPU unmapping, aperture unbinding, and only then does the footprint release. A failed unmap or invalidation is never papered over by releasing the charge anyway — the bytes remain charged and quarantined until positive evidence arrives, which is the only ordering under which physical-page reuse cannot resurrect a stale device or CPU view of memory a new owner already writes.
        """#)
    }
}
