import TarwinObject

/// The residence class of one unique allocation payload. Firmware-resident
/// image memory is distinct because it is neither ordinary system memory nor
/// the device-local aperture; it still charges once to the process on whose
/// behalf the adapter image was admitted (Tarwin.md section 22.7 rule 1).
public enum GpuBacking: Equatable { case system, deviceLocal, firmwareResident }

/// Direction of device access to a pinned system-memory range. The values
/// mirror the device package's DMA directions without making this package
/// depend on the device registry's internals.
public enum GpuSystemMemoryAccess: Equatable {
  case deviceRead
  case deviceWrite
  case both
}

/// Trusted facts read from a live DMA mapping by the device registry. Driver
/// or client bytes never supply these fields. `memoryBytes` is supplied
/// separately because it belongs to the Memory object, not the DmaBuffer.
public struct GpuSystemMemoryMappingFacts: Equatable {
  public let mapping: UInt64, buffer: UInt64, memory: UInt64, domain: UInt64, device: UInt64
  public let offset: UInt64, bytes: UInt64, ioAddress: UInt64
  public let access: GpuSystemMemoryAccess

  public init?(
    mapping: UInt64, buffer: UInt64, memory: UInt64, domain: UInt64, device: UInt64,
    offset: UInt64, bytes: UInt64, ioAddress: UInt64, access: GpuSystemMemoryAccess
  ) {
    guard mapping != 0, buffer != 0, memory != 0, domain != 0, device != 0, bytes != 0
    else { return nil }
    self.mapping = mapping
    self.buffer = buffer
    self.memory = memory
    self.domain = domain
    self.device = device
    self.offset = offset
    self.bytes = bytes
    self.ioAddress = ioAddress
    self.access = access
  }
}

/// Validation proof for publishing one charged system-backed GPU allocation
/// to one device. This is a snapshot, not ownership: the caller already holds
/// the Memory and DmaBuffer object references whose destruction performs unpin
/// and IOTLB invalidation, and it must discard the proof when either object
/// or the device slot is retired.
public struct GpuSystemMemoryBinding: Equatable {
  public let allocation: UInt64, mapping: UInt64, buffer: UInt64, memory: UInt64, domain: UInt64, device: UInt64
  public let offset: UInt64, bytes: UInt64, ioAddress: UInt64
  public let access: GpuSystemMemoryAccess

  fileprivate init(
    allocation: UInt64, facts: GpuSystemMemoryMappingFacts
  ) {
    self.allocation = allocation
    mapping = facts.mapping
    buffer = facts.buffer
    memory = facts.memory
    domain = facts.domain
    device = facts.device
    offset = facts.offset
    bytes = facts.bytes
    ioAddress = facts.ioAddress
    access = facts.access
  }
}

/// Memory backing proof shared by GPU translations and user-mode queues. The
/// system case is the exact charged Memory/DmaBuffer/IOMMU composition; the
/// device-local case is a registered object inside the trusted aperture.
public enum GpuMemoryBackingProof: Equatable {
  case system(GpuSystemMemoryBinding)
  case deviceLocal(base: UInt64, bytes: UInt64)
  /// Shared virtual addressing: the device reaches the bytes through the
  /// process's own page tables, at the CPU address of the process's mapping
  /// of the Memory object. The outer translation or queue-ring proof carries
  /// the exact allocation identity and Memory-object byte offset; this case
  /// keeps the stable memory/address/extent shape used by memory composition
  /// and shared-virtual consumers.
  case processMapping(memory: UInt64, address: UInt64, bytes: UInt64)
}

/// Trusted facts of one CPU mapping in a process's address space, from the
/// virtual memory system: which Memory object is mapped, where, from which
/// object offset and with which CPU permissions. Never built from a client
/// command.
public struct GpuProcessMappingFacts: Equatable {
  public let process: ProcessKey
  public let memory: UInt64
  public let address: UInt64, offset: UInt64, bytes: UInt64
  public let read: Bool, write: Bool, execute: Bool

  /// Facts of the older two-permission form. Execute means the same as read
  /// there because the form cannot separate them; the memory manager's
  /// exact path uses the three-permission initializer below. The generic
  /// value does not refuse a writable-executable fact: it records the CPU
  /// permissions a trusted virtual-memory system reported, while TarwinMM's
  /// protection set never produces that pair.
  public init?(
    process: ProcessKey, memory: UInt64, address: UInt64, offset: UInt64, bytes: UInt64,
    read: Bool, write: Bool
  ) {
    self.init(
      process: process, memory: memory, address: address, offset: offset, bytes: bytes,
      read: read, write: write, execute: read)
  }

  public init?(
    process: ProcessKey, memory: UInt64, address: UInt64, offset: UInt64, bytes: UInt64,
    read: Bool, write: Bool, execute: Bool
  ) {
    guard memory != 0, bytes != 0, bytes - 1 <= UInt64.max - address,
      bytes - 1 <= UInt64.max - offset, read || write || execute
    else { return nil }
    self.process = process
    self.memory = memory
    self.address = address
    self.offset = offset
    self.bytes = bytes
    self.read = read
    self.write = write
    self.execute = execute
  }
}

/// Unique kernel payload for the allocation. CPU and GPU views share this
/// record; neither the allocation size nor its owner is supplied by a client.
public struct GpuAllocation: ~Copyable {
  public let id: UInt64, bytes: UInt64, backing: GpuBacking
  fileprivate enum State: Equatable {
    case fresh
    case charged(ProcessKey)
    case retired(ProcessKey)
  }
  fileprivate var state: State = .fresh
  /// The exact registered device-local physical object backing this unique
  /// allocation. System memory has no such base. This is kernel composition
  /// state, never a driver-supplied alias or object-local ID; `DeviceMemoryTable`
  /// binds it once after charging and before any CPU, GPU or queue translation.
  var deviceMemoryBase: UInt64?
  /// Kernel object identity of that registered physical memory object.
  var deviceMemoryObject: UInt64?
  /// Nonzero kernel device identity of the aperture table that created the
  /// binding. Resource admission compares this trusted identity with the
  /// context device so one GPU's aperture object cannot become another GPU's
  /// object merely because both registrations are internally consistent.
  var deviceMemoryDevice: UInt64?
  public init?(id: UInt64, bytes: UInt64, backing: GpuBacking) {
    guard id != 0, bytes != 0 else { return nil }
    self.id = id
    self.bytes = bytes
    self.backing = backing
    deviceMemoryBase = nil
    deviceMemoryObject = nil
    deviceMemoryDevice = nil
  }
}

extension GpuAllocation {
  /// The process charged for this allocation, when it is live. Composition
  /// validation uses this kernel accounting identity; it never trusts the
  /// owner named in a driver or client request.
  public var chargedProcess: ProcessKey? {
    guard case .charged(let process) = state else { return nil }
    return process
  }

  /// The process this allocation was charged to, including after terminal
  /// footprint release retired the owner. This is composition identity
  /// evidence, not permission to publish or use the allocation: admission
  /// operations still require the live ``chargedProcess`` projection, while
  /// terminal charge-completion evidence may legitimately arrive only after
  /// the kernel footprint release has retired that projection.
  public var chargedProcessIdentity: ProcessKey? {
    switch state {
    case .fresh: return nil
    case .charged(let process), .retired(let process): return process
    }
  }

  /// Whether any device-local aperture binding remains in the allocation
  /// owner's authoritative state. All three fields are nil both before the
  /// first bind and after `DeviceMemoryTable.unbindAllocation`; partial
  /// disagreement is conservatively treated as still bound because only the
  /// complete unbound state proves that physical-object reuse is divorced
  /// from this allocation. System memory never has such a binding. The
  /// predicate is terminal-lifetime evidence for composition, not permission
  /// to publish: publication still requires the exact registered object.
  public var hasDeviceMemoryBinding: Bool {
    backing == .deviceLocal
      && (deviceMemoryBase != nil || deviceMemoryObject != nil || deviceMemoryDevice != nil)
  }

  /// Whether the allocation is device-local memory completely bound to a
  /// registered aperture object of `device`. Compositions outside the kernel
  /// memory module use this exact projection instead of reading aperture
  /// internals or trusting a driver-restated object identity.
  public func deviceMemoryBindingMatches(device: UInt64) -> Bool {
    backing == .deviceLocal && deviceMemoryBase != nil && deviceMemoryObject != nil
      && deviceMemoryDevice == device
  }

  /// Validate the exact trusted Memory/DmaBuffer/IommuDomain composition
  /// before a system-backed allocation is published into a GPU address space.
  /// The caller holds all three object references under the slot/registry
  /// lock; this method checks identities and range shape but does not pin,
  /// map, invalidate or take ownership itself.
  public func validateSystemBinding(
    memory: UnsafePointer<ObjectHeader>, memoryBytes: UInt64,
    buffer: UnsafePointer<ObjectHeader>, domain: UnsafePointer<ObjectHeader>,
    facts: GpuSystemMemoryMappingFacts
  ) -> GpuSystemMemoryBinding? {
    guard backing == .system, memoryBytes != 0, facts.bytes == bytes,
      facts.offset < memoryBytes, facts.bytes <= memoryBytes - facts.offset,
      memory.pointee.kind == TarwinKind.memory,
      buffer.pointee.kind == TarwinKind.dmaBuffer,
      domain.pointee.kind == TarwinKind.iommuDomain,
      facts.memory == memory.pointee.koid,
      facts.buffer == buffer.pointee.koid,
      facts.domain == domain.pointee.koid
    else { return nil }
    guard case .charged = state else { return nil }
    return GpuSystemMemoryBinding(allocation: id, facts: facts)
  }
}

/// Embed one ledger in each process payload. Serialize updates with the
/// job tree and the VM footprint writer. nonGpu is their current synchronized
/// resident-private + compressed-stored + charged-kernel total for this process,
/// excluding GPU-backed pages. Charged kernel memory includes the member's
/// immutable fixed backing (Tarwin §13.13): the job tree admitted it as the
/// initial footprint and every replacement total must continue to carry it.
/// Never use a user-provided accounting snapshot.
public struct GpuFootprint: ~Copyable {
  public let member: ProcessKey, limit: UInt64, objectLimit: UInt32
  public private(set) var used: UInt64 = 0, count: UInt32 = 0

  public init(member: ProcessKey, limit: UInt64, objectLimit: UInt32) {
    self.member = member
    self.limit = limit
    self.objectLimit = objectLimit
  }

  /// Called before publishing the memory or mapping. The device manager
  /// has authenticated the driver and slot; hold the driver's handle read epoch.
  /// The handle only names the client: no right is asked of it, since
  /// DeviceKit gives a driver its client's handle with neither Manage nor
  /// Inspect (Tarwin.md section 22.1 rule 2, TW-037).
  public mutating func charge(
    _ allocation: inout GpuAllocation, client: borrowing ProcessExecution, name: UInt64,
    driver: HandleReadView, nonGpu: UInt64, tree: borrowing JobTree,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard allocation.state == .fresh, count < objectLimit, allocation.bytes <= limit - used,
      client.member == member, client.exit == nil, tree.returnGate(member) != .terminate,
      case .found(let grant) = driver.pinWithinEpoch(
        name, kind: TarwinKind.process, need: 0)
    else { return false }
    let matches = grant.header == client.header
    grant.drop(retire: retire)
    let next = used + allocation.bytes
    let (total, overflow) = nonGpu.addingReportingOverflow(next)
    guard matches, !overflow, tree.resizeFootprint(member, to: total) else { return false }
    allocation.state = .charged(member)
    used = next
    count += 1
    return true
  }

  /// Closing a handle does not retire memory. The final owner checks that
  /// *all* mappings and DMA have drained outside these locks; isRetired only
  /// observes that terminal state. Drain all charges before detaching the job member.
  public mutating func release(
    _ allocation: inout GpuAllocation, nonGpu: UInt64, tree: borrowing JobTree,
    isRetired: (UInt64) -> Bool
  ) -> Bool {
    guard allocation.state == .charged(member), count != 0, used >= allocation.bytes,
      allocation.backing == .system || !allocation.hasDeviceMemoryBinding,
      isRetired(allocation.id)
    else { return false }
    let next = used - allocation.bytes
    let (total, overflow) = nonGpu.addingReportingOverflow(next)
    guard !overflow, tree.resizeFootprint(member, to: total) else { return false }
    allocation.state = .retired(member)
    used = next
    count -= 1
    return true
  }
}
