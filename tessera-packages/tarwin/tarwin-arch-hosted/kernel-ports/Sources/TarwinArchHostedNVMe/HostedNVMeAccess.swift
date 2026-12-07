import KCore
import NVMeDriver
import TarwinArchHostedMachine

#if os(macOS)
  import Darwin
#elseif os(Linux)
  import Glibc
#endif

// The production NVMe driver over the hosted machine's NVM Express
// controller. The driver owns queue formation, PRP construction, feature
// negotiation and completion validation; the hosted controller owns register,
// DMA, timing, medium and reset behavior. This target is only the boundary
// between them: device registers reached through machine MMIO, coherent DMA
// memory reached through the same pages the IOMMU serves, machine time for
// timeouts and explicit ordering at the driver's acquire/release edges.

/// Bytes in one controller page. NVMe queue, PRP and PRP-list alignment in
/// the hosted composition is 4 KiB even when the hosted IOMMU or the host
/// operating system uses a larger translation granule.
public let hostedNVMeControllerPageBytes = 4096

/// One contiguous coherent DMA window owned for a hosted NVMe controller.
///
/// The window is one host allocation mapped contiguously into one IOMMU
/// domain. Its first 4 KiB controller page is at `iovaBase`; later controller
/// pages are dense after it even when the unit's translation granule is
/// larger, which lets a validation composition use the same queue layout on
/// every host. The allocation is zeroed before it is published.
///
/// The owner of the device binding must stop and drain the controller before
/// the window dies. Destruction removes the table entries, invalidates the
/// domain and the device's own translation cache, and only then frees the
/// host pages. That teardown mirrors section 19.4's quarantine rule; it is
/// not a substitute for ending commands the driver has already submitted.
public final class HostedNVMeDmaWindow: @unchecked Sendable {
  public let unit: HostedIOMMU
  public let domain: HostedDMADomain
  /// The requester identity whose device translation cache is invalidated
  /// during teardown.
  public let device: UInt64
  /// The first device-visible address of the contiguous window.
  public let iovaBase: UInt64
  /// Number of dense 4 KiB controller pages exposed through `iova(page:)`.
  public let nvmePageCount: Int
  /// Bytes of host memory allocated and mapped. This is `nvmePageCount`
  /// controller pages rounded up to the IOMMU granule.
  public let byteCount: Int
  /// Bytes addressable as dense controller pages. When the IOMMU granule
  /// rounds `byteCount` up, padding is mapped only because translation is
  /// granular; it is not part of the coherent window this object exposes.
  public let exposedByteCount: Int
  /// Number of IOMMU granules the mapping occupies.
  public let mappedUnitPageCount: Int
  /// Base of the host allocation. Callers treat it as coherent memory and
  /// normally use `hostPointer(forIOVA:byteCount:)` rather than translating
  /// addresses themselves.
  public let memory: UnsafeMutableRawPointer

  /// Publishes `nvmePageCount` zeroed controller pages in `domain`.
  ///
  /// `iovaBase` must be aligned to the IOMMU granule and the rounded range
  /// must fit the unit's address width. Nil maps nothing: any allocation is
  /// released before the initializer returns.
  public init?(
    unit: HostedIOMMU, domain: HostedDMADomain, device: UInt64,
    iovaBase: UInt64, nvmePageCount: Int
  ) {
    guard nvmePageCount > 0,
      nvmePageCount <= Int.max / hostedNVMeControllerPageBytes,
      nvmePageCount * hostedNVMeControllerPageBytes <= Int.max - unit.pageBytes,
      iovaBase & UInt64(unit.pageBytes - 1) == 0
    else { return nil }
    let requestedBytes = nvmePageCount * hostedNVMeControllerPageBytes
    let granule = unit.pageBytes
    let byteCount = (requestedBytes + granule - 1) / granule * granule
    let unitPages = byteCount / granule
    // Let the unit perform the authoritative aperture, alignment and wrap
    // validation; the arithmetic above only keeps host allocation exact.
    guard unitPages > 0 else { return nil }
    let memory = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: granule)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
    guard unit.map(
      domain, address: iovaBase, host: memory, pageCount: unitPages,
      access: [.deviceRead, .deviceWrite])
    else {
      memory.deallocate()
      return nil
    }
    self.unit = unit
    self.domain = domain
    self.device = device
    self.iovaBase = iovaBase
    self.nvmePageCount = nvmePageCount
    self.byteCount = byteCount
    exposedByteCount = requestedBytes
    mappedUnitPageCount = unitPages
    self.memory = memory
  }

  deinit {
    if unit.unmap(domain, address: iovaBase, pageCount: mappedUnitPageCount) != nil {
      _ = unit.invalidateAll(domain)
      _ = unit.invalidateDevice(
        device, address: iovaBase, pageCount: mappedUnitPageCount)
    }
    memory.deallocate()
  }

  /// The device-visible address of dense controller page `page`, nil when it
  /// is outside the window or its address arithmetic overflows.
  public func iova(page: Int) -> UInt64? {
    guard page >= 0, page < nvmePageCount else { return nil }
    let (offset, overflow) = UInt64(page).multipliedReportingOverflow(
      by: UInt64(hostedNVMeControllerPageBytes))
    guard !overflow else { return nil }
    let (address, addOverflow) = iovaBase.addingReportingOverflow(offset)
    return addOverflow ? nil : address
  }

  /// CPU access to `byteCount` bytes beginning at device-visible `address`.
  /// Nil unless the whole range is inside this window and its arithmetic is
  /// exact. The returned memory is owned by the window; it is never copied.
  public func hostPointer(
    forIOVA address: UInt64, byteCount requestedBytes: Int = 1
  ) -> UnsafeMutableRawPointer? {
    guard requestedBytes >= 0, requestedBytes <= exposedByteCount,
      address >= iovaBase
    else { return nil }
    let offset64 = address - iovaBase
    guard offset64 <= UInt64(exposedByteCount), let offset = Int(exactly: offset64),
      requestedBytes <= exposedByteCount - offset
    else { return nil }
    return memory + offset
  }

  /// Zeroes the controller page through its CPU mapping. False when the
  /// page is outside the window.
  @discardableResult
  public func zero(page: Int) -> Bool {
    guard let address = iova(page: page),
      let pointer = hostPointer(
        forIOVA: address, byteCount: hostedNVMeControllerPageBytes)
    else { return false }
    pointer.initializeMemory(
      as: UInt8.self, repeating: 0, count: hostedNVMeControllerPageBytes)
    return true
  }
}

/// The queue and scratch pages of one driver epoch laid out in a
/// `HostedNVMeDmaWindow`.
///
/// `pages` is the production driver's startup value. `firstDataPage` is the
/// first dense controller page not occupied by queues, Identify scratch or
/// per-queue PRP-list pools, so validation callers can place vector lists
/// and payloads without overlapping memory the driver owns.
public struct HostedNVMeQueueLayout {
  public let pages: NVMePages
  public let queuePairCount: Int
  public let firstDataPage: Int
}

/// `NVMeAccess` implemented at the hosted machine boundary.
///
/// Register operations are four-byte MMIO accesses to one mapped BAR. DMA
/// operations are little-endian dword accesses inside one coherent window;
/// an access outside that window reads as all ones or is dropped and counted
/// in `strayAccessCount`, never directed at unrelated host memory. The
/// driver is serialized by its caller, so these counts need no additional
/// synchronization beyond the acquire/release fences already in the access
/// contract.
///
/// `pause` advances a manual machine counter by `pauseTicks`. That is the
/// validation edge that lets controller commands, enable transitions and
/// shutdown complete in machine time rather than by polling a register as a
/// side effect. On a host-counter machine `advanceCounter` refuses and the
/// pause yields to the host scheduler.
public final class HostedNVMeAccess: NVMeAccess, @unchecked Sendable {
  public let machine: HostedMachine
  public let registers: HostedDeviceMapping
  public let window: HostedNVMeDmaWindow
  public let pauseTicks: UInt64
  public private(set) var strayAccessCount: UInt64 = 0

  /// Nil unless the mapping covers the controller register block and
  /// `pauseTicks` is nonzero.
  public init?(
    machine: HostedMachine, registers: HostedDeviceMapping,
    window: HostedNVMeDmaWindow, pauseTicks: UInt64 = 100
  ) {
    guard registers.byteCount >= HostedNVMeController.registerBytes,
      pauseTicks > 0
    else { return nil }
    self.machine = machine
    self.registers = registers
    self.window = window
    self.pauseTicks = pauseTicks
  }

  public var barBytes: UInt64 { registers.byteCount }

  /// Reads one little-endian BAR dword. A machine refusal is the all-ones
  /// answer a driver sees for absent or removed device memory.
  public func register(_ offset: UInt64) -> UInt32 {
    guard offset <= registers.byteCount - 4,
      let value = machine.mmioLoad(registers.base + offset, width: 4)
    else { return UInt32.max }
    return UInt32(truncatingIfNeeded: value)
  }

  /// Writes one little-endian BAR dword. Out-of-mapping stores go nowhere,
  /// as they do through the machine.
  public func setRegister(_ offset: UInt64, _ value: UInt32) {
    guard offset <= registers.byteCount - 4 else {
      strayAccessCount &+= 1
      return
    }
    _ = machine.mmioStore(UInt64(value), to: registers.base + offset, width: 4)
  }

  /// Reads one little-endian dword from coherent DMA memory. The byte-wise
  /// form keeps unalignedIdentify fields exact without pretending the
  /// transport performed a wide unaligned device access.
  public func load(_ iova: UInt64) -> UInt32 {
    guard let pointer = window.hostPointer(forIOVA: iova, byteCount: 4) else {
      strayAccessCount &+= 1
      return UInt32.max
    }
    var value: UInt32 = 0
    for byte in 0..<4 {
      value |= UInt32(pointer.load(fromByteOffset: byte, as: UInt8.self)) << UInt32(8 * byte)
    }
    return value
  }

  /// Writes one little-endian dword into coherent DMA memory.
  public func store(_ iova: UInt64, _ value: UInt32) {
    guard let pointer = window.hostPointer(forIOVA: iova, byteCount: 4) else {
      strayAccessCount &+= 1
      return
    }
    for byte in 0..<4 {
      pointer.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt32(8 * byte)),
        toByteOffset: byte, as: UInt8.self)
    }
  }

  /// Acquire ordering for completion and payload reads after the driver
  /// observes the device's publication. The hosted memory is host memory,
  /// but the ordering edge remains explicit because it is part of the
  /// driver transport contract rather than an implementation accident.
  public func acquire() { kernelMemoryFenceAcquire() }

  /// Release ordering for queue entries, payloads and PRP lists before a
  /// doorbell publication. This orders ordinary memory only; MMIO ordering
  /// is supplied by the machine's device-memory access path.
  public func release() { kernelMemoryFenceRelease() }

  /// The machine counter is nanoseconds on every hosted machine.
  public func nowNs() -> UInt64 { machine.counter() }

  /// Advances validation time, or yields when the counter is host-driven.
  public func pause() {
    if !machine.advanceCounter(by: pauseTicks) {
      #if os(macOS) || os(Linux)
        sched_yield()
      #endif
    }
  }
}

/// A complete standalone hosted NVMe validation composition: one IOMMU,
/// domain, controller, register mapping, coherent window and access object.
///
/// This is the simple non-PCI composition. It gives the controller a stable
/// requester identity directly, which is the right shape when the behavior
/// under test is the production NVMe driver rather than PCI enumeration.
/// PCI validation can compose the same `HostedNVMeAccess` and window around
/// a controller inserted into `HostedPCIHostBridge`; neither object assumes
/// the standalone topology.
public final class HostedNVMeDriverComposition: @unchecked Sendable {
  public let machine: HostedMachine
  public let unit: HostedIOMMU
  public let domain: HostedDMADomain
  public let device: UInt64
  public let controller: HostedNVMeController
  public let registers: HostedDeviceMapping
  public let window: HostedNVMeDmaWindow
  public let access: HostedNVMeAccess

  /// Builds and wires the whole composition. Nil changes no medium because
  /// construction either reaches the mapped, attached state or unwinds the
  /// pieces already made. `nvmePageCount` is the size of the contiguous
  /// coherent window in dense 4 KiB controller pages.
  public init?(
    machine: HostedMachine,
    namespaces: [HostedNVMeNamespaceDescription],
    nvmePageCount: Int,
    device: UInt64 = 0x20,
    queueCapacity: Int = 4,
    iovaBase: UInt64 = 0x4000_0000,
    executionTicks: UInt64 = 100,
    readyTicks: UInt64 = 50
  ) {
    guard device != 0,
      let unit = HostedIOMMU(
        pageBytes: hostedNVMeControllerPageBytes, addressBits: 48,
        domainCapacity: 4, translationCacheEntries: 64),
      let controller = HostedNVMeController(
        machine: machine, memoryAccess: unit, namespaces: namespaces,
        queueCapacity: queueCapacity, executionTicks: executionTicks,
        readyTicks: readyTicks, standaloneDevice: device),
      let domain = unit.createDomain(),
      unit.attach(device: device, to: domain),
      let window = HostedNVMeDmaWindow(
        unit: unit, domain: domain, device: device,
        iovaBase: iovaBase, nvmePageCount: nvmePageCount),
      let registers = machine.mapDeviceMemory(
        controller, byteCount: HostedNVMeController.registerBytes),
      let access = HostedNVMeAccess(
        machine: machine, registers: registers, window: window,
        pauseTicks: max(executionTicks / 4, 1))
    else { return nil }
    self.machine = machine
    self.unit = unit
    self.domain = domain
    self.device = device
    self.controller = controller
    self.registers = registers
    self.window = window
    self.access = access
  }

  /// Composition destruction is itself the final missed-teardown guard: the
  /// requester is blocked while the coherent window is still a live property,
  /// before destruction of that window can unmap and free its memory. This
  /// does not drain commands; it only prevents a forgotten detach from
  /// reordering the quarantine after memory reuse becomes possible.
  deinit {
    _ = unit.detach(device: device)
  }

  /// Detaches the controller's requester after the production driver has
  /// been shut down or its terminal state has drained DMA. The window's
  /// destruction still performs the table invalidation and device-cache
  /// invalidation; this method is the explicit blocked-device edge before
  /// that teardown.
  @discardableResult
  public func detachDevice() -> Bool {
    unit.detach(device: device)
  }

  /// Removes the kernel's register mapping. After this succeeds the access
  /// object reads the mapping's absence as all ones and its stores go nowhere,
  /// which is the machine's device-removal behavior rather than a transport
  /// shortcut. The caller still owns driver shutdown and requester detach.
  @discardableResult
  public func unmapRegisters() -> Bool {
    machine.unmapDeviceMemory(registers)
  }

  /// The ordinary end-of-validation teardown after the production driver is
  /// shut down or terminally drained: block the requester first, then remove
  /// the kernel register window. Both independent steps are attempted and
  /// both must succeed. DMA-window unmap, translation invalidation and host
  /// memory release remain the window owner's destruction contract.
  @discardableResult
  public func teardown() -> Bool {
    let detached = detachDevice()
    let unmapped = unmapRegisters()
    return detached && unmapped
  }

  /// Lays out the pages `NVMeController.start` requires inside `window`.
  ///
  /// The layout is deterministic: admin submission, admin completion, first
  /// I/O submission, first I/O completion, Identify scratch, then each
  /// queue's private PRP-list pool and each additional pair's submission,
  /// completion and list pages. Every additional pair is backed by real
  /// distinct memory. Nil when the requested pair or pool count cannot be
  /// represented by the driver, exceeds the controller's hardware queues or
  /// does not fit the window.
  public func makeQueueLayout(
    additionalQueuePairs: Int = 0, listPagesPerQueue: Int = 0
  ) -> HostedNVMeQueueLayout? {
    guard additionalQueuePairs >= 0, additionalQueuePairs < 64,
      listPagesPerQueue >= 0, listPagesPerQueue <= 63,
      1 + additionalQueuePairs <= controller.queueCapacity
    else { return nil }
    func page(_ index: Int) -> UInt64? { window.iova(page: index) }
    var next = 5
    guard next + listPagesPerQueue <= window.nvmePageCount,
      let adminSubmission = page(0), let adminCompletion = page(1),
      let submission = page(2), let completion = page(3), let identify = page(4)
    else { return nil }
    var firstLists: [UInt64] = []
    if listPagesPerQueue != 0 {
      for _ in 0..<listPagesPerQueue {
        guard let list = page(next) else { return nil }
        firstLists.append(list)
        next += 1
      }
    }
    var extras: [NVMeIOQueuePages] = []
    for _ in 0..<additionalQueuePairs {
      guard next + 2 + listPagesPerQueue <= window.nvmePageCount,
        let extraSubmission = page(next), let extraCompletion = page(next + 1)
      else { return nil }
      next += 2
      var lists: [UInt64] = []
      for _ in 0..<listPagesPerQueue {
        guard let list = page(next) else { return nil }
        lists.append(list)
        next += 1
      }
      guard let extra = NVMeIOQueuePages(
        submission: extraSubmission, completion: extraCompletion, prpLists: lists)
      else { return nil }
      extras.append(extra)
    }
    guard let pages = NVMePages(
      adminSubmission: adminSubmission, adminCompletion: adminCompletion,
      submission: submission, completion: completion, identify: identify,
      prpLists: firstLists, ioQueues: extras)
    else { return nil }
    return HostedNVMeQueueLayout(
      pages: pages, queuePairCount: 1 + additionalQueuePairs, firstDataPage: next)
  }
}
