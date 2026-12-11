import TarwinDevice

/// The aligned end of a range `invalidateRange` may spend granules on, or
/// nil when its shape cannot be a memory-revocation range.
@inline(__always)
private func sharedVirtualRangeEnd(base: UInt64, size: UInt64) -> UInt64? {
  guard size != 0, base & 4095 == 0, size & 4095 == 0, base <= UInt64.max - size else { return nil }
  return base + size
}

/// The device-lane evidence an IOMMU shared-virtual adapter cannot produce
/// itself (Tarwin §13.12, §19.4 item 5).
///
/// The IOMMU adapters below own the detach, IOMMU-invalidation, ATC
/// invalidation and page-table-release order. They deliberately do not know
/// how a GPU or accelerator stops issuing page requests or how its already
/// accepted writes are drained: those are device-lane operations and differ
/// between paravirtual, PCI and platform devices. Both operations must be
/// idempotent. `.uncertain` and `.fault` both keep the PASID and the process
/// page-table pin quarantined for retry; `.complete` is the only answer that
/// advances the retirement order.
public protocol GpuSharedVirtualDeviceLane: ~Copyable {
  /// Stop new device page requests for `pasid` of `group`. After completion
  /// no new faulting translation can be installed for the binding.
  mutating func stopSharedVirtualPageRequests(group: UInt64, pasid: UInt32) -> SvaCompletion
  /// Drain writes the device accepted through `pasid` of `group`. Completion
  /// means no write of the binding can still reach memory after the final
  /// page-table release.
  mutating func drainSharedVirtualWrites(group: UInt64, pasid: UInt32) -> SvaCompletion
}

/// The memory manager and architecture port as a VT-d shared-virtual
/// context sees them. `pin` pins the process's CPU page-table root and
/// answers its exact VT-d shape; the pin belongs to the adapter until the
/// corresponding successful `release`. `release` runs only after the PASID
/// context, IOTLB, ATC and device writes have all retired.
public protocol GpuVtdProcessTableProvider: ~Copyable {
  mutating func pinVtdProcessTables(of process: UInt64) -> VtdProcessTables?
  mutating func releaseVtdProcessTables(of process: UInt64, tables: VtdProcessTables)
}

/// One adapter slot, indexed directly by PASID minus one. The storage is
/// caller-pinned because PASID retirement can sleep in composition-owned
/// polling loops but can never allocate.
public struct GpuVtdSharedVirtualSlot {
  fileprivate var process: UInt64 = 0
  fileprivate var tables: VtdProcessTables? = nil
  public init() {}
}

/// A VT-d scalable-mode implementation of ``GpuSharedVirtualHardware``.
///
/// The adapter joins the kernel-chosen PASID to a `VtdScalableDomain`, the
/// process table provider and the device lane. `requesters` is the exact
/// set of requester identifiers bound to this domain. ATC invalidation is
/// repeated for each of them because VT-d device-TLB invalidation is
/// requester-scoped, while process-entry and translation invalidation are
/// domain/PASID-scoped. Retrying a step is idempotent: invalidation commands
/// may complete for a subset of requesters and are simply issued again.
///
/// The referenced domain, memory, registers, provider, lane and slot storage
/// are pinned composition objects that outlive the adapter. Nothing here
/// allocates or scans PASIDs; one PASID's work is bounded by the fixed
/// requester count of its group.
@safe
public struct GpuVtdSharedVirtualHardware<
  M: VtdTableMemory & ~Copyable,
  R: VtdRegisters & ~Copyable,
  T: GpuVtdProcessTableProvider & ~Copyable,
  L: GpuSharedVirtualDeviceLane & ~Copyable
>: GpuSharedVirtualHardware, ~Copyable {
  public let group: UInt64
  private let domain: UnsafeMutablePointer<VtdScalableDomain>
  private let unit: VtdScalableUnit
  private let memory: UnsafeMutablePointer<M>
  private let registers: UnsafeMutablePointer<R>
  private let tables: UnsafeMutablePointer<T>
  private let lane: UnsafeMutablePointer<L>
  private let requesters: UnsafeBufferPointer<UInt16>
  private let endpointCount: Int
  private let slots: UnsafeMutableBufferPointer<GpuVtdSharedVirtualSlot>
  private let pasidCapacity: Int

  /// `slots` has one slot for every PASID the domain may use, indexed by
  /// PASID minus one. `requesters` is pinned for the adapter's life and
  /// must contain every requester bound to the domain.
  // Invariant: every pointer and buffer is the caller's pinned storage for
  // the life of the adapter, and no other writer mutates the slots.
  @_semantics("tarwin.context.any")
  public init?(
    group: UInt64, domain: UnsafeMutablePointer<VtdScalableDomain>, unit: VtdScalableUnit,
    memory: UnsafeMutablePointer<M>, registers: UnsafeMutablePointer<R>,
    tables: UnsafeMutablePointer<T>, lane: UnsafeMutablePointer<L>,
    requesters: UnsafeBufferPointer<UInt16>,
    slots storage: UnsafeMutableBufferPointer<GpuVtdSharedVirtualSlot>
  ) {
    guard group != 0, !storage.isEmpty, storage.count <= SvaDomain.maximumCapacity,
      !requesters.isEmpty
    else { return nil }
    self.group = group
    unsafe self.domain = domain
    self.unit = unit
    unsafe self.memory = memory
    unsafe self.registers = registers
    unsafe self.tables = tables
    unsafe self.lane = lane
    endpointCount = requesters.count
    unsafe self.requesters = requesters
    unsafe self.slots = storage
    pasidCapacity = storage.count
    for at in storage.indices { unsafe storage[at] = GpuVtdSharedVirtualSlot() }
  }

  @inline(never)
  private mutating func abandon(_ at: Int, process: UInt64, tables processTables: VtdProcessTables) {
    unsafe slots[at] = GpuVtdSharedVirtualSlot()
    unsafe tables.pointee.releaseVtdProcessTables(of: process, tables: processTables)
  }

  /// Pin `process`'s page tables and install exactly `pasid` for them.
  /// Failure publishes neither the context nor the slot and cannot leave a
  /// pin behind.
  @_semantics("tarwin.context.any")
  public mutating func attach(group: UInt64, pasid: UInt32, process: UInt64) -> Bool {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity) else { return false }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process == 0,
      let processTables = unsafe tables.pointee.pinVtdProcessTables(of: process)
    else { return false }
    let installed = unsafe domain.pointee.installContext(
      pasid: pasid, tables: processTables, unit: unit, memory: &memory.pointee)
    guard installed else {
      unsafe tables.pointee.releaseVtdProcessTables(of: process, tables: processTables)
      return false
    }
    unsafe slots[at].process = process
    unsafe slots[at].tables = processTables
    return true
  }

  /// Run one mandatory retirement step for a live binding. IOMMU command
  /// failure is uncertain rather than completion; missing adapter state is a
  /// fault because the PASID can no longer be proved quarantined.
  @_semantics("tarwin.context.any")
  public mutating func retire(_ step: SvaStep, group: UInt64, pasid: UInt32) -> SvaCompletion {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity) else { return .fault }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process != 0, let processTables = unsafe slots[at].tables else {
      return .fault
    }
    switch step {
    case .stoppingRequests:
      return unsafe lane.pointee.stopSharedVirtualPageRequests(group: group, pasid: pasid)
    case .detaching:
      return unsafe domain.pointee.detachContext(pasid: pasid, memory: &memory.pointee)
        ? .complete : .uncertain
    case .invalidatingIotlb:
      return unsafe domain.pointee.invalidateContext(
        pasid: pasid, unit: unit, memory: &memory.pointee, registers: &registers.pointee)
        ? .complete : .uncertain
    case .invalidatingAtc:
      // A unit without device TLBs cannot have translations cached in the
      // device, so this step is vacuously complete there.
      guard unit.deviceTlb else { return .complete }
      var atRequester = 0
      while atRequester < endpointCount {
        let requester = unsafe requesters[atRequester]
        guard unsafe unit.invalidateDeviceCache(
          requester: requester, pasid: pasid, address: 0, span: 52,
          registers: &registers.pointee, memory: &memory.pointee)
        else { return .uncertain }
        atRequester += 1
      }
      return .complete
    case .drainingWrites:
      return unsafe lane.pointee.drainSharedVirtualWrites(group: group, pasid: pasid)
    case .releasingPageTables:
      guard unsafe domain.pointee.releaseContext(pasid: pasid, memory: &memory.pointee)
      else { return .uncertain }
      let process = unsafe slots[at].process
      abandon(at, process: process, tables: processTables)
      return .complete
    }
  }

  /// Invalidate every cached translation of each 4 KiB granule in the live
  /// range. The IOMMU and the requester's device cache are both completed
  /// for one granule before the next; a timeout leaves later granules
  /// untouched and the whole range quarantined for the memory owner's retry.
  @_semantics("tarwin.context.any")
  public mutating func invalidateRange(group: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity),
      let end = sharedVirtualRangeEnd(base: base, size: size)
    else { return false }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process != 0 else { return false }
    var address = base
    while address < end {
      guard unsafe domain.pointee.invalidateContextPage(
        pasid: pasid, address: address, unit: unit, memory: &memory.pointee,
        registers: &registers.pointee)
      else { return false }
      if unit.deviceTlb {
        var atRequester = 0
        while atRequester < endpointCount {
          let requester = unsafe requesters[atRequester]
          guard unsafe unit.invalidateDeviceCache(
            requester: requester, pasid: pasid, address: address, span: 0,
            registers: &registers.pointee, memory: &memory.pointee)
          else { return false }
          atRequester += 1
        }
      }
      address += 4096
    }
    return true
  }
}

/// The memory manager and architecture port as an SMMUv3 shared-virtual
/// context sees them.
public protocol GpuSmmuv3ProcessTableProvider: ~Copyable {
  mutating func pinSmmuv3ProcessTables(of process: UInt64) -> Smmuv3ProcessTables?
  mutating func releaseSmmuv3ProcessTables(of process: UInt64, tables: Smmuv3ProcessTables)
}

public struct GpuSmmuv3SharedVirtualSlot {
  fileprivate var process: UInt64 = 0
  fileprivate var tables: Smmuv3ProcessTables? = nil
  public init() {}
}

/// An SMMUv3 implementation of ``GpuSharedVirtualHardware``. `streams` is
/// the exact set of stream identifiers bound to the domain: SMMUv3 context
/// configuration invalidation and ATS invalidation are stream-scoped, while
/// ASID translation invalidation accompanies every stream's context
/// invalidation. Storage and locking follow the VT-d adapter.
@safe
public struct GpuSmmuv3SharedVirtualHardware<
  M: Smmuv3Memory & ~Copyable,
  R: Smmuv3Registers & ~Copyable,
  T: GpuSmmuv3ProcessTableProvider & ~Copyable,
  L: GpuSharedVirtualDeviceLane & ~Copyable
>: GpuSharedVirtualHardware, ~Copyable {
  public let group: UInt64
  private let domain: UnsafeMutablePointer<Smmuv3Domain>
  private let unit: Smmuv3Unit
  private let memory: UnsafeMutablePointer<M>
  private let registers: UnsafeMutablePointer<R>
  private let tables: UnsafeMutablePointer<T>
  private let lane: UnsafeMutablePointer<L>
  private let streams: UnsafeBufferPointer<UInt32>
  private let endpointCount: Int
  private let slots: UnsafeMutableBufferPointer<GpuSmmuv3SharedVirtualSlot>
  private let pasidCapacity: Int

  // Invariant: as for `GpuVtdSharedVirtualHardware.init`.
  @_semantics("tarwin.context.any")
  public init?(
    group: UInt64, domain: UnsafeMutablePointer<Smmuv3Domain>, unit: Smmuv3Unit,
    memory: UnsafeMutablePointer<M>, registers: UnsafeMutablePointer<R>,
    tables: UnsafeMutablePointer<T>, lane: UnsafeMutablePointer<L>,
    streams: UnsafeBufferPointer<UInt32>,
    slots storage: UnsafeMutableBufferPointer<GpuSmmuv3SharedVirtualSlot>
  ) {
    guard group != 0, !storage.isEmpty, storage.count <= SvaDomain.maximumCapacity,
      !streams.isEmpty
    else { return nil }
    self.group = group
    unsafe self.domain = domain
    self.unit = unit
    unsafe self.memory = memory
    unsafe self.registers = registers
    unsafe self.tables = tables
    unsafe self.lane = lane
    endpointCount = streams.count
    unsafe self.streams = streams
    unsafe self.slots = storage
    pasidCapacity = storage.count
    for at in storage.indices { unsafe storage[at] = GpuSmmuv3SharedVirtualSlot() }
  }

  @inline(never)
  private mutating func abandon(_ at: Int, process: UInt64, tables processTables: Smmuv3ProcessTables) {
    unsafe slots[at] = GpuSmmuv3SharedVirtualSlot()
    unsafe tables.pointee.releaseSmmuv3ProcessTables(of: process, tables: processTables)
  }

  @_semantics("tarwin.context.any")
  public mutating func attach(group: UInt64, pasid: UInt32, process: UInt64) -> Bool {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity) else { return false }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process == 0,
      let processTables = unsafe tables.pointee.pinSmmuv3ProcessTables(of: process)
    else { return false }
    let installed = unsafe domain.pointee.installContext(
      substream: pasid, tables: processTables, unit: unit, memory: &memory.pointee)
    guard installed else {
      unsafe tables.pointee.releaseSmmuv3ProcessTables(of: process, tables: processTables)
      return false
    }
    unsafe slots[at].process = process
    unsafe slots[at].tables = processTables
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func retire(_ step: SvaStep, group: UInt64, pasid: UInt32) -> SvaCompletion {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity) else { return .fault }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process != 0, let processTables = unsafe slots[at].tables else {
      return .fault
    }
    switch step {
    case .stoppingRequests:
      return unsafe lane.pointee.stopSharedVirtualPageRequests(group: group, pasid: pasid)
    case .detaching:
      return unsafe domain.pointee.detachContext(substream: pasid, memory: &memory.pointee)
        ? .complete : .uncertain
    case .invalidatingIotlb:
      var atStream = 0
      while atStream < endpointCount {
        let stream = unsafe streams[atStream]
        guard unsafe domain.pointee.invalidateContext(
          substream: pasid, asid: processTables.asid, stream: stream, unit: unit,
          memory: &memory.pointee, registers: &registers.pointee)
        else { return .uncertain }
        atStream += 1
      }
      return .complete
    case .invalidatingAtc:
      // Without ATS no device address-translation cache exists.
      guard unit.ats else { return .complete }
      var atStream = 0
      while atStream < endpointCount {
        let stream = unsafe streams[atStream]
        guard unsafe unit.invalidateDeviceCache(
          stream: stream, substream: pasid, address: 0, span: 52,
          registers: &registers.pointee, memory: &memory.pointee)
        else { return .uncertain }
        atStream += 1
      }
      return .complete
    case .drainingWrites:
      return unsafe lane.pointee.drainSharedVirtualWrites(group: group, pasid: pasid)
    case .releasingPageTables:
      guard unsafe domain.pointee.releaseContext(substream: pasid, memory: &memory.pointee)
      else { return .uncertain }
      let process = unsafe slots[at].process
      abandon(at, process: process, tables: processTables)
      return .complete
    }
  }

  /// Invalidate every cached translation of each 4 KiB granule in the live
  /// range. The ASID invalidation is unit-wide; the ATC invalidation remains
  /// stream-scoped and is completed for every bound stream before the
  /// operation advances to the next granule.
  @_semantics("tarwin.context.any")
  public mutating func invalidateRange(group: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity),
      let end = sharedVirtualRangeEnd(base: base, size: size)
    else { return false }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process != 0, let processTables = unsafe slots[at].tables else {
      return false
    }
    var address = base
    while address < end {
      guard unsafe domain.pointee.invalidateContextPage(
        substream: pasid, asid: processTables.asid, address: address, unit: unit,
        memory: &memory.pointee, registers: &registers.pointee)
      else { return false }
      if unit.ats {
        var atStream = 0
        while atStream < endpointCount {
          let stream = unsafe streams[atStream]
          guard unsafe unit.invalidateDeviceCache(
            stream: stream, substream: pasid, address: address, span: 0,
            registers: &registers.pointee, memory: &memory.pointee)
          else { return false }
          atStream += 1
        }
      }
      address += 4096
    }
    return true
  }
}

/// The memory manager and architecture port as a RISC-V IOMMU shared-
/// virtual context sees them.
public protocol GpuRiscvIommuProcessTableProvider: ~Copyable {
  mutating func pinRiscvIommuProcessTables(of process: UInt64) -> RiscvIommuProcessTables?
  mutating func releaseRiscvIommuProcessTables(of process: UInt64, tables: RiscvIommuProcessTables)
}

public struct GpuRiscvIommuSharedVirtualSlot {
  fileprivate var process: UInt64 = 0
  fileprivate var tables: RiscvIommuProcessTables? = nil
  public init() {}
}

/// A RISC-V IOMMU implementation of ``GpuSharedVirtualHardware``.
/// `devices` is the exact set of device identifiers bound to the domain.
/// Process-context invalidation is device-scoped and ATC invalidation is
/// device/PASID-scoped, so both loops are bounded by that fixed group shape.
@safe
public struct GpuRiscvIommuSharedVirtualHardware<
  M: RiscvIommuMemory & ~Copyable,
  R: RiscvIommuRegisters & ~Copyable,
  T: GpuRiscvIommuProcessTableProvider & ~Copyable,
  L: GpuSharedVirtualDeviceLane & ~Copyable
>: GpuSharedVirtualHardware, ~Copyable {
  public let group: UInt64
  private let domain: UnsafeMutablePointer<RiscvIommuDomain>
  private let unit: RiscvIommuUnit
  private let memory: UnsafeMutablePointer<M>
  private let registers: UnsafeMutablePointer<R>
  private let tables: UnsafeMutablePointer<T>
  private let lane: UnsafeMutablePointer<L>
  private let devices: UnsafeBufferPointer<UInt32>
  private let endpointCount: Int
  private let slots: UnsafeMutableBufferPointer<GpuRiscvIommuSharedVirtualSlot>
  private let pasidCapacity: Int

  // Invariant: as for `GpuVtdSharedVirtualHardware.init`.
  @_semantics("tarwin.context.any")
  public init?(
    group: UInt64, domain: UnsafeMutablePointer<RiscvIommuDomain>, unit: RiscvIommuUnit,
    memory: UnsafeMutablePointer<M>, registers: UnsafeMutablePointer<R>,
    tables: UnsafeMutablePointer<T>, lane: UnsafeMutablePointer<L>,
    devices: UnsafeBufferPointer<UInt32>,
    slots storage: UnsafeMutableBufferPointer<GpuRiscvIommuSharedVirtualSlot>
  ) {
    guard group != 0, !storage.isEmpty, storage.count <= SvaDomain.maximumCapacity,
      !devices.isEmpty
    else { return nil }
    self.group = group
    unsafe self.domain = domain
    self.unit = unit
    unsafe self.memory = memory
    unsafe self.registers = registers
    unsafe self.tables = tables
    unsafe self.lane = lane
    endpointCount = devices.count
    unsafe self.devices = devices
    unsafe self.slots = storage
    pasidCapacity = storage.count
    for at in storage.indices { unsafe storage[at] = GpuRiscvIommuSharedVirtualSlot() }
  }

  @inline(never)
  private mutating func abandon(_ at: Int, process: UInt64, tables processTables: RiscvIommuProcessTables) {
    unsafe slots[at] = GpuRiscvIommuSharedVirtualSlot()
    unsafe tables.pointee.releaseRiscvIommuProcessTables(of: process, tables: processTables)
  }

  @_semantics("tarwin.context.any")
  public mutating func attach(group: UInt64, pasid: UInt32, process: UInt64) -> Bool {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity) else { return false }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process == 0,
      let processTables = unsafe tables.pointee.pinRiscvIommuProcessTables(of: process)
    else { return false }
    let installed = unsafe domain.pointee.installContext(
      process: pasid, tables: processTables, unit: unit, memory: &memory.pointee)
    guard installed else {
      unsafe tables.pointee.releaseRiscvIommuProcessTables(of: process, tables: processTables)
      return false
    }
    unsafe slots[at].process = process
    unsafe slots[at].tables = processTables
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func retire(_ step: SvaStep, group: UInt64, pasid: UInt32) -> SvaCompletion {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity) else { return .fault }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process != 0, let processTables = unsafe slots[at].tables else {
      return .fault
    }
    switch step {
    case .stoppingRequests:
      return unsafe lane.pointee.stopSharedVirtualPageRequests(group: group, pasid: pasid)
    case .detaching:
      return unsafe domain.pointee.detachContext(process: pasid, memory: &memory.pointee)
        ? .complete : .uncertain
    case .invalidatingIotlb:
      var atDevice = 0
      while atDevice < endpointCount {
        let device = unsafe devices[atDevice]
        guard unsafe domain.pointee.invalidateContext(
          process: pasid, space: processTables.space, device: device, unit: unit,
          memory: &memory.pointee, registers: &registers.pointee)
        else { return .uncertain }
        atDevice += 1
      }
      return .complete
    case .invalidatingAtc:
      // Without ATS no device address-translation cache exists.
      guard unit.ats else { return .complete }
      var atDevice = 0
      while atDevice < endpointCount {
        let device = unsafe devices[atDevice]
        guard unsafe unit.invalidateDeviceCache(
          device: device, process: pasid, address: 0, span: 52,
          registers: &registers.pointee, memory: &memory.pointee)
        else { return .uncertain }
        atDevice += 1
      }
      return .complete
    case .drainingWrites:
      return unsafe lane.pointee.drainSharedVirtualWrites(group: group, pasid: pasid)
    case .releasingPageTables:
      guard unsafe domain.pointee.releaseContext(process: pasid, memory: &memory.pointee)
      else { return .uncertain }
      let process = unsafe slots[at].process
      abandon(at, process: process, tables: processTables)
      return .complete
    }
  }

  /// Invalidate every cached translation of each 4 KiB granule in the live
  /// range. The address-space invalidation uses the exact identifier of the
  /// pinned process tables and is unit-wide; the ATC invalidation remains
  /// device-scoped and is completed for every bound device before the
  /// operation advances to the next granule.
  @_semantics("tarwin.context.any")
  public mutating func invalidateRange(group: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity),
      let end = sharedVirtualRangeEnd(base: base, size: size)
    else { return false }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process != 0, let processTables = unsafe slots[at].tables else {
      return false
    }
    var address = base
    while address < end {
      guard unsafe domain.pointee.invalidateContextPage(
        process: pasid, space: processTables.space, address: address, unit: unit,
        memory: &memory.pointee, registers: &registers.pointee)
      else { return false }
      if unit.ats {
        var atDevice = 0
        while atDevice < endpointCount {
          let device = unsafe devices[atDevice]
          guard unsafe unit.invalidateDeviceCache(
            device: device, process: pasid, address: address, span: 0,
            registers: &registers.pointee, memory: &memory.pointee)
          else { return false }
          atDevice += 1
        }
      }
      address += 4096
    }
    return true
  }
}

/// The memory manager and architecture port as an AMD-Vi shared-virtual
/// context sees them. `pin` pins the process's CPU page-table root and
/// answers its exact AMD-Vi shape; the pin belongs to the adapter until the
/// corresponding successful `release`. The table value also carries the
/// port's proof that privileged requests cannot reach supervisor-only
/// pages: AMD-Vi has no per-context privilege filter in the PASID table, so
/// `AmdViSharedDomain` refuses a context without that proof. `release` runs
/// only after the PASID context, process translations, device ATCs and
/// device writes have all retired.
public protocol GpuAmdViProcessTableProvider: ~Copyable {
  mutating func pinAmdViProcessTables(of process: UInt64) -> AmdViProcessTables?
  mutating func releaseAmdViProcessTables(of process: UInt64, tables: AmdViProcessTables)
}

/// One adapter slot, indexed directly by PASID minus one. The storage is
/// caller-pinned because PASID retirement can sleep in composition-owned
/// polling loops but can never allocate.
public struct GpuAmdViSharedVirtualSlot {
  fileprivate var process: UInt64 = 0
  fileprivate var tables: AmdViProcessTables? = nil
  public init() {}
}

/// An AMD-Vi implementation of ``GpuSharedVirtualHardware``.
///
/// The adapter joins the kernel-chosen PASID to an `AmdViSharedDomain`, the
/// process table provider and the device lane. `devices` is the exact set
/// of device identifiers bound to this domain. Process-context and guest
/// translation invalidation are domain/PASID-scoped and therefore run once;
/// device address-translation-cache invalidation is device/PASID-scoped and
/// is repeated for every bound device. When the unit does not implement
/// ATS, no device cache exists and that step completes vacuously. Retrying
/// a step is idempotent: commands may complete for a subset of devices and
/// are simply issued again.
///
/// The referenced domain, memory, registers, provider, lane and slot
/// storage are pinned composition objects that outlive the adapter. Nothing
/// here allocates or scans PASIDs; one PASID's work is bounded by the fixed
/// device count of its group.
@safe
public struct GpuAmdViSharedVirtualHardware<
  M: AmdViMemory & ~Copyable,
  R: AmdViRegisters & ~Copyable,
  T: GpuAmdViProcessTableProvider & ~Copyable,
  L: GpuSharedVirtualDeviceLane & ~Copyable
>: GpuSharedVirtualHardware, ~Copyable {
  public let group: UInt64
  private let domain: UnsafeMutablePointer<AmdViSharedDomain>
  private let unit: AmdViUnit
  private let memory: UnsafeMutablePointer<M>
  private let registers: UnsafeMutablePointer<R>
  private let tables: UnsafeMutablePointer<T>
  private let lane: UnsafeMutablePointer<L>
  private let devices: UnsafeBufferPointer<UInt16>
  private let endpointCount: Int
  private let slots: UnsafeMutableBufferPointer<GpuAmdViSharedVirtualSlot>
  private let pasidCapacity: Int

  /// `slots` has one slot for every PASID the domain may use, indexed by
  /// PASID minus one. `devices` is pinned for the adapter's life and must
  /// contain every device bound to the domain.
  // Invariant: every pointer and buffer is the caller's pinned storage for
  // the life of the adapter, and no other writer mutates the slots.
  @_semantics("tarwin.context.any")
  public init?(
    group: UInt64, domain: UnsafeMutablePointer<AmdViSharedDomain>, unit: AmdViUnit,
    memory: UnsafeMutablePointer<M>, registers: UnsafeMutablePointer<R>,
    tables: UnsafeMutablePointer<T>, lane: UnsafeMutablePointer<L>,
    devices: UnsafeBufferPointer<UInt16>,
    slots storage: UnsafeMutableBufferPointer<GpuAmdViSharedVirtualSlot>
  ) {
    guard group != 0, !storage.isEmpty, storage.count <= SvaDomain.maximumCapacity,
      !devices.isEmpty
    else { return nil }
    self.group = group
    unsafe self.domain = domain
    self.unit = unit
    unsafe self.memory = memory
    unsafe self.registers = registers
    unsafe self.tables = tables
    unsafe self.lane = lane
    endpointCount = devices.count
    unsafe self.devices = devices
    unsafe self.slots = storage
    pasidCapacity = storage.count
    for at in storage.indices { unsafe storage[at] = GpuAmdViSharedVirtualSlot() }
  }

  @inline(never)
  private mutating func abandon(_ at: Int, process: UInt64, tables processTables: AmdViProcessTables) {
    unsafe slots[at] = GpuAmdViSharedVirtualSlot()
    unsafe tables.pointee.releaseAmdViProcessTables(of: process, tables: processTables)
  }

  /// Pin `process`'s page tables and install exactly `pasid` for them.
  /// Failure publishes neither the context nor the slot and cannot leave a
  /// pin behind, including the AMD-Vi-specific refusal of process tables
  /// that do not exclude privileged access to supervisor-only pages.
  @_semantics("tarwin.context.any")
  public mutating func attach(group: UInt64, pasid: UInt32, process: UInt64) -> Bool {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity) else { return false }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process == 0,
      let processTables = unsafe tables.pointee.pinAmdViProcessTables(of: process)
    else { return false }
    let installed = unsafe domain.pointee.installContext(
      pasid: pasid, tables: processTables, memory: &memory.pointee)
    guard installed else {
      unsafe tables.pointee.releaseAmdViProcessTables(of: process, tables: processTables)
      return false
    }
    unsafe slots[at].process = process
    unsafe slots[at].tables = processTables
    return true
  }

  /// Run one mandatory retirement step for a live binding. IOMMU command
  /// failure is uncertain rather than completion; missing adapter state is a
  /// fault because the PASID can no longer be proved quarantined.
  @_semantics("tarwin.context.any")
  public mutating func retire(_ step: SvaStep, group: UInt64, pasid: UInt32) -> SvaCompletion {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity) else { return .fault }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process != 0, let processTables = unsafe slots[at].tables else {
      return .fault
    }
    switch step {
    case .stoppingRequests:
      return unsafe lane.pointee.stopSharedVirtualPageRequests(group: group, pasid: pasid)
    case .detaching:
      return unsafe domain.pointee.detachContext(pasid: pasid, memory: &memory.pointee)
        ? .complete : .uncertain
    case .invalidatingIotlb:
      return unsafe domain.pointee.invalidateContext(
        pasid: pasid, unit: unit, memory: &memory.pointee, registers: &registers.pointee)
        ? .complete : .uncertain
    case .invalidatingAtc:
      // Without ATS no device address-translation cache exists.
      guard unit.ats else { return .complete }
      var atDevice = 0
      while atDevice < endpointCount {
        let device = unsafe devices[atDevice]
        guard unsafe unit.invalidateDeviceCache(
          device: device, pasid: pasid, address: 0, span: 52,
          registers: &registers.pointee, memory: &memory.pointee)
        else { return .uncertain }
        atDevice += 1
      }
      return .complete
    case .drainingWrites:
      return unsafe lane.pointee.drainSharedVirtualWrites(group: group, pasid: pasid)
    case .releasingPageTables:
      guard unsafe domain.pointee.releaseContext(pasid: pasid, memory: &memory.pointee)
      else { return .uncertain }
      let process = unsafe slots[at].process
      abandon(at, process: process, tables: processTables)
      return .complete
    }
  }

  /// Invalidate every cached translation of each 4 KiB granule in the live
  /// range. AMD-Vi's translation invalidation covers upper walk levels as
  /// well as the leaf, matching the process-table revocation that reaches
  /// this edge, and every bound device's ATC answer is completed for the
  /// same granule before the operation advances.
  @_semantics("tarwin.context.any")
  public mutating func invalidateRange(group: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool {
    guard group == self.group, pasid != 0, pasid <= UInt32(pasidCapacity),
      let end = sharedVirtualRangeEnd(base: base, size: size)
    else { return false }
    let at = Int(pasid) - 1
    guard unsafe slots[at].process != 0 else { return false }
    var address = base
    while address < end {
      guard unsafe domain.pointee.invalidateContextPage(
        pasid: pasid, address: address, unit: unit, memory: &memory.pointee,
        registers: &registers.pointee)
      else { return false }
      if unit.ats {
        var atDevice = 0
        while atDevice < endpointCount {
          let device = unsafe devices[atDevice]
          guard unsafe unit.invalidateDeviceCache(
            device: device, pasid: pasid, address: address, span: 0,
            registers: &registers.pointee, memory: &memory.pointee)
          else { return false }
          atDevice += 1
        }
      }
      address += 4096
    }
    return true
  }
}
