import TarwinObject

/// Geometry of one KMetal user-mode queue ring. Geometry is registered by the
/// trusted driver at context setup; it is never parsed from writable shared
/// memory. Slot size is part of the negotiated family profile.
public struct GpuUserQueueGeometry: Equatable {
  public let capacity: Int
  public let slotBytes: Int

  public init?(capacity: Int, slotBytes: Int) {
    // Tarwin's ring bound is 64…65,536 power-of-two entries (section 32).
    // The two self-contained slot widths are the same widths used by the
    // kernel ring ABI; larger or variable-size commands are referenced by
    // GPU address, never partially embedded in a ring slot.
    guard capacity >= 64, capacity <= 65_536, capacity.nonzeroBitCount == 1,
      slotBytes == 64 || slotBytes == 128
    else { return nil }
    self.capacity = capacity
    self.slotBytes = slotBytes
  }

  public var byteCount: UInt64 {
    128 + UInt64(capacity) * UInt64(slotBytes)
  }
}

/// Whether this ring carries work to the device or completions back to the
/// client. Both endpoints update ring positions, so either direction needs
/// bidirectional DMA access to the fixed control memory; the use remains part
/// of the proof so a completion ring cannot be substituted for a submission
/// ring by family code.
public enum GpuUserQueueUse: Equatable {
  case submission
  case completion
}

/// The scheduling class one GPU queue carries. The values are Tarwin's exact
/// LibTessera QoS ordering; `realtime` is the Deadline class and therefore
/// needs the realtime scheduling entitlement in addition to every GPU
/// operation entitlement. Queue priority is fixed for a queue generation: a
/// driver changes it by draining and publishing a replacement queue, so a
/// priority change can never reorder work already consumed by the device.
public enum GpuQueuePriority: UInt8, Equatable, Sendable {
  case background = 0
  case utility = 1
  case `default` = 2
  case userInitiated = 3
  case userInteractive = 4
  case realtime = 5

  /// Whether the client's current executable/job entitlement intersection
  /// admits this queue priority. Non-realtime classes need no entitlement
  /// beyond the queue's GPU operation classes.
  public static func currentlyPermitted(
    _ priority: GpuQueuePriority, client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> Bool {
    priority != .realtime
      || client.permitsEntitlement(TarwinEntitlement.schedulingRealtime, tree: tree)
  }
}

/// Trusted memory backing for one user-mode queue. The system-memory case
/// carries the exact charged Memory/DmaBuffer/IOMMU composition proof. The
/// device-local case carries a registered CPU-visible aperture record.
/// Validation proof for publishing one user-mode queue ring. This proof does
/// not own the Memory object, DMA mapping, aperture object, doorbell mapping
/// or slot; those owners invalidate it. A driver must discard it when any of
/// those owners, the context, the process or the slot epoch changes.
public struct GpuUserQueueBinding: Equatable {
  public let process: UInt64
  public let context: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let use: GpuUserQueueUse
  /// The unique charged allocation identity admitted for this ring. Aliases
  /// share this identity rather than becoming separate backing payloads.
  public let allocation: UInt64
  /// The byte offset of the charged payload inside its Memory object. A
  /// complete CPU-visible device-local object uses zero.
  public let backingOffset: UInt64
  public let memory: GpuMemoryBackingProof
  public let queueOffset: UInt64
  public let queueBytes: UInt64
  public let capacity: Int
  public let slotBytes: Int
  /// The submission doorbell page. Completion-only proofs have no CPU-write
  /// doorbell; a nil value never denotes doorbell page zero in a submission.
  public let doorbellPage: UInt64?

  fileprivate init(
    process: UInt64, context: UInt64, device: UInt64, slotEpoch: UInt64,
    use: GpuUserQueueUse, allocation: UInt64, backingOffset: UInt64,
    memory: GpuMemoryBackingProof, queueOffset: UInt64,
    queueBytes: UInt64, geometry: GpuUserQueueGeometry, doorbellPage: UInt64?
  ) {
    self.process = process
    self.context = context
    self.device = device
    self.slotEpoch = slotEpoch
    self.use = use
    self.allocation = allocation
    self.backingOffset = backingOffset
    self.memory = memory
    self.queueOffset = queueOffset
    self.queueBytes = queueBytes
    capacity = geometry.capacity
    slotBytes = geometry.slotBytes
    self.doorbellPage = doorbellPage
  }
}

/// The validated submission/completion pair for one user-mode queue. Ring
/// validations are intentionally separate so each direction can be bound to
/// its exact memory object; this pair proof is the point at which the driver
/// may publish them as one lane. It carries no ownership and becomes stale
/// with either ring, the context or the slot epoch.
public struct GpuUserQueuePair: Equatable {
  public let submission: GpuUserQueueBinding
  public let completion: GpuUserQueueBinding
  /// The operation classes this queue was admitted to use. Low-latency
  /// presentation is an additional class bit when the family negotiates it;
  /// it is not implied by render.
  public let operations: UInt64
  /// The frozen scheduling class of this queue generation.
  public let priority: GpuQueuePriority

  fileprivate init(
    submission: GpuUserQueueBinding, completion: GpuUserQueueBinding, operations: UInt64,
    priority: GpuQueuePriority
  ) {
    self.submission = submission
    self.completion = completion
    self.operations = operations
    self.priority = priority
  }
}

/// Kernel-side composition checks for KMetal user-mode queues. The kernel does
/// not parse family commands and does not treat writable ring bytes as
/// registration evidence. It proves only that the charged allocation, exact
/// device access, registered geometry, process context and doorbell grant
/// belong together before the driver publishes the queue. Pair publication is also the point at which the live context proof re-checks the queue operation class against the client entitlement set.
public enum GpuUserQueue {
  private static func rangesOverlap(
    _ firstBase: UInt64, _ firstBytes: UInt64, _ secondBase: UInt64, _ secondBytes: UInt64
  ) -> Bool {
    if firstBase <= secondBase { return secondBase - firstBase < firstBytes }
    return firstBase - secondBase < secondBytes
  }

  /// Compose the two independently validated rings into one lane. The pair
  /// must belong to the same charged client, context, device and live slot
  /// epoch. When both rings are subranges of one unique charged allocation,
  /// their byte ranges must be disjoint. Allocation aliases share that
  /// identity rather than creating a second payload, while a device-local
  /// aperture object can bind at most one allocation. This is the
  /// aliasing boundary required before publication: independent ring proofs
  /// alone cannot see whether the two directions address the same bytes.
  public static func validatePair(
    submission: GpuUserQueueBinding, completion: GpuUserQueueBinding,
    context proof: GpuContextProof, operations: UInt64,
    priority: GpuQueuePriority = .default,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> GpuUserQueuePair? {
    guard submission.use == .submission, completion.use == .completion,
      proof.permits(operations), proof.process == client.member,
      GpuOperationClass.liveAndPermitted(operations, client: client, tree: tree),
      GpuQueuePriority.currentlyPermitted(priority, client: client, tree: tree),
      submission.process == completion.process,
      submission.context == completion.context,
      submission.device == completion.device,
      submission.slotEpoch == completion.slotEpoch,
      submission.process == proof.process.id,
      submission.context == proof.context,
      submission.device == proof.device,
      submission.slotEpoch == proof.slotEpoch,
      submission.doorbellPage != nil, completion.doorbellPage == nil
    else { return nil }
    if submission.allocation == completion.allocation,
      rangesOverlap(
        submission.queueOffset, submission.queueBytes,
        completion.queueOffset, completion.queueBytes)
    {
      return nil
    }
    return GpuUserQueuePair(
      submission: submission, completion: completion, operations: operations,
      priority: priority)
  }

  /// Establish the initial ring image before either endpoint is published.
  /// Geometry comes from the trusted registration, not a header in the image.
  /// The image is zeroed so both positions begin at exactly zero and no stale
  /// slot can become evidence after the first publication. This initializer
  /// is necessarily linear in the queue's fixed capacity; it is not in any
  /// submission or completion path.
  public static func initializeMemoryImage(
    _ memory: UnsafeMutableRawBufferPointer, geometry: GpuUserQueueGeometry
  ) -> Bool {
    guard memory.count == Int(geometry.byteCount), let base = memory.baseAddress,
      UInt(bitPattern: base) % 64 == 0
    else { return false }
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    return true
  }

  private static func accessAllows(_ access: GpuSystemMemoryAccess) -> Bool {
    access == .both
  }

  private static func range(
    _ geometry: GpuUserQueueGeometry, _ queueOffset: UInt64, _ backingBytes: UInt64
  ) -> Bool {
    let bytes = geometry.byteCount
    return queueOffset % 64 == 0 && queueOffset <= backingBytes
      && bytes <= backingBytes - queueOffset
  }

  private static func doorbellValid(
    _ grant: DoorbellGrant, process: ProcessKey, liveEpoch: UInt64,
    designated: borrowing DoorbellPageSet
  ) -> Bool {
    liveEpoch != 0 && grant.process != 0 && grant.process == process.id
      && grant.slotEpoch == liveEpoch && designated.contains(grant.page)
  }

  private static func validateSystem(
    _ use: GpuUserQueueUse, geometry: GpuUserQueueGeometry,
    allocation: borrowing GpuAllocation,
    memory: UnsafePointer<ObjectHeader>, memoryBytes: UInt64,
    buffer: UnsafePointer<ObjectHeader>, domain: UnsafePointer<ObjectHeader>,
    facts: GpuSystemMemoryMappingFacts,
    queueOffset: UInt64,
    process: ProcessKey, context: UInt64, device: UInt64,
    doorbellPage: UInt64?, liveEpoch: UInt64
  ) -> GpuUserQueueBinding? {
    guard context != 0, device != 0, process.id != 0, liveEpoch != 0,
      allocation.chargedProcess == process,
      let system = allocation.validateSystemBinding(
        memory: memory, memoryBytes: memoryBytes, buffer: buffer, domain: domain,
        facts: facts),
      system.device == device,
      accessAllows(system.access),
      range(geometry, queueOffset, system.bytes)
    else { return nil }
    return GpuUserQueueBinding(
      process: process.id, context: context, device: device, slotEpoch: liveEpoch,
      use: use, allocation: allocation.id, backingOffset: system.offset,
      memory: .system(system), queueOffset: queueOffset,
      queueBytes: geometry.byteCount, geometry: geometry, doorbellPage: doorbellPage)
  }

  /// Validate a system-memory ring whose device endpoint consumes commands.
  /// The doorbell grant must already name the same client process and live
  /// slot epoch; installation and revocation remain the device provider's
  /// write-only/uncached/NX mapping operation.
  public static func validateSystemSubmission(
    geometry: GpuUserQueueGeometry,
    allocation: borrowing GpuAllocation,
    memory: UnsafePointer<ObjectHeader>, memoryBytes: UInt64,
    buffer: UnsafePointer<ObjectHeader>, domain: UnsafePointer<ObjectHeader>,
    facts: GpuSystemMemoryMappingFacts,
    queueOffset: UInt64,
    process: ProcessKey, context: UInt64, device: UInt64,
    doorbell: DoorbellGrant, designated: borrowing DoorbellPageSet,
    liveEpoch: UInt64
  ) -> GpuUserQueueBinding? {
    guard doorbellValid(
      doorbell, process: process, liveEpoch: liveEpoch, designated: designated)
    else { return nil }
    return validateSystem(
      .submission, geometry: geometry, allocation: allocation, memory: memory,
      memoryBytes: memoryBytes, buffer: buffer, domain: domain, facts: facts,
      queueOffset: queueOffset, process: process, context: context, device: device,
      doorbellPage: doorbell.page, liveEpoch: liveEpoch)
  }

  /// Validate a system-memory ring whose device endpoint publishes
  /// completions. Because the device also reads the consumer position, the
  /// mapping requires bidirectional device access; no CPU-write doorbell is
  /// part of the completion direction.
  public static func validateSystemCompletion(
    geometry: GpuUserQueueGeometry,
    allocation: borrowing GpuAllocation,
    memory: UnsafePointer<ObjectHeader>, memoryBytes: UInt64,
    buffer: UnsafePointer<ObjectHeader>, domain: UnsafePointer<ObjectHeader>,
    facts: GpuSystemMemoryMappingFacts,
    queueOffset: UInt64,
    process: ProcessKey, context: UInt64, device: UInt64,
    liveEpoch: UInt64
  ) -> GpuUserQueueBinding? {
    validateSystem(
      .completion, geometry: geometry, allocation: allocation, memory: memory,
      memoryBytes: memoryBytes, buffer: buffer, domain: domain, facts: facts,
      queueOffset: queueOffset, process: process, context: context, device: device,
      doorbellPage: nil, liveEpoch: liveEpoch)
  }

  private static func validateSharedVirtual(
    _ use: GpuUserQueueUse, geometry: GpuUserQueueGeometry,
    allocation: borrowing GpuAllocation,
    memory: UnsafePointer<ObjectHeader>, memoryBytes: UInt64,
    mapping: GpuProcessMappingFacts,
    queueOffset: UInt64,
    space: borrowing GpuAddressSpace,
    process: ProcessKey, context: UInt64, device: UInt64,
    doorbellPage: UInt64?, liveEpoch: UInt64
  ) -> GpuUserQueueBinding? {
    guard context != 0, device != 0, process.id != 0, liveEpoch != 0,
      case .sharedVirtual = space.kind, !space.disconnected,
      space.process == process, space.context == context,
      space.device == device, space.slotEpoch == liveEpoch,
      allocation.backing == .system, allocation.chargedProcess == process,
      memory.pointee.kind == TarwinKind.memory,
      mapping.process == process, mapping.memory == memory.pointee.koid,
      mapping.read, mapping.write,
      mapping.bytes == allocation.bytes,
      mapping.offset < memoryBytes, mapping.bytes <= memoryBytes - mapping.offset,
      range(geometry, queueOffset, mapping.bytes),
      let access = GpuTranslationAccess(read: true, write: true, execute: false)
    else { return nil }
    // In a shared-virtual address space the GPU address of the ring is the
    // client CPU address of the same bytes. Both endpoints update ring
    // positions, so the admitted translation must prove device reads and
    // writes regardless of which payload direction this ring carries.
    let ringAddress = mapping.address + queueOffset
    guard let translation = space.resolve(
      gpuAddress: ringAddress, bytes: geometry.byteCount, access: access),
      translation.allocation == allocation.id,
      case .processMapping(let backingMemory, let backingAddress, let backingBytes) =
        translation.backing,
      backingMemory == mapping.memory, backingAddress == mapping.address,
      backingBytes == mapping.bytes
    else { return nil }
    return GpuUserQueueBinding(
      process: process.id, context: context, device: device, slotEpoch: liveEpoch,
      use: use,
      allocation: allocation.id, backingOffset: mapping.offset,
      memory: .processMapping(memory: mapping.memory, address: mapping.address, bytes: mapping.bytes),
      queueOffset: queueOffset, queueBytes: geometry.byteCount, geometry: geometry,
      doorbellPage: doorbellPage)
  }

  /// Validate a system-memory ring reached through the process's own page
  /// tables by a shared-virtual GPU address space. The ring is not admitted
  /// merely because the CPU can write it: the exact charged allocation,
  /// Memory object, process mapping, context, PASID-backed space, device and
  /// slot epoch must already compose, and the space must resolve the ring's
  /// whole fixed byte range for both device reads and device writes.
  public static func validateSharedVirtualSubmission(
    geometry: GpuUserQueueGeometry,
    allocation: borrowing GpuAllocation,
    memory: UnsafePointer<ObjectHeader>, memoryBytes: UInt64,
    mapping: GpuProcessMappingFacts,
    queueOffset: UInt64,
    space: borrowing GpuAddressSpace,
    process: ProcessKey, context: UInt64, device: UInt64,
    doorbell: DoorbellGrant, designated: borrowing DoorbellPageSet,
    liveEpoch: UInt64
  ) -> GpuUserQueueBinding? {
    guard doorbellValid(
      doorbell, process: process, liveEpoch: liveEpoch, designated: designated)
    else { return nil }
    return validateSharedVirtual(
      .submission, geometry: geometry, allocation: allocation, memory: memory,
      memoryBytes: memoryBytes, mapping: mapping, queueOffset: queueOffset,
      space: space, process: process, context: context, device: device,
      doorbellPage: doorbell.page, liveEpoch: liveEpoch)
  }

  /// Validate the completion ring of the same shared-virtual lane. It has
  /// no client doorbell, but it needs the same bidirectional device access
  /// because the device writes completion slots and reads the client's
  /// consumer position.
  public static func validateSharedVirtualCompletion(
    geometry: GpuUserQueueGeometry,
    allocation: borrowing GpuAllocation,
    memory: UnsafePointer<ObjectHeader>, memoryBytes: UInt64,
    mapping: GpuProcessMappingFacts,
    queueOffset: UInt64,
    space: borrowing GpuAddressSpace,
    process: ProcessKey, context: UInt64, device: UInt64,
    liveEpoch: UInt64
  ) -> GpuUserQueueBinding? {
    validateSharedVirtual(
      .completion, geometry: geometry, allocation: allocation, memory: memory,
      memoryBytes: memoryBytes, mapping: mapping, queueOffset: queueOffset,
      space: space, process: process, context: context, device: device,
      doorbellPage: nil, liveEpoch: liveEpoch)
  }

  private static func validateDeviceLocal(
    _ use: GpuUserQueueUse, geometry: GpuUserQueueGeometry,
    allocation: borrowing GpuAllocation,
    memoryBase: UInt64, memoryBytes: UInt64,
    table: borrowing DeviceMemoryTable,
    queueOffset: UInt64,
    process: ProcessKey, context: UInt64, device: UInt64,
    doorbellPage: UInt64?, liveEpoch: UInt64
  ) -> GpuUserQueueBinding? {
    guard context != 0, device != 0, process.id != 0, liveEpoch != 0,
      allocation.backing == .deviceLocal, allocation.chargedProcess == process,
      allocation.bytes == memoryBytes, allocation.deviceMemoryBase == memoryBase,
      allocation.deviceMemoryDevice == device,
      table.device == device,
      let record = table.lookup(base: memoryBase, bytes: memoryBytes),
      record.allocation == allocation.id, record.cpuVisible,
      range(geometry, queueOffset, memoryBytes)
    else { return nil }
    return GpuUserQueueBinding(
      process: process.id, context: context, device: device, slotEpoch: liveEpoch,
      use: use, allocation: allocation.id, backingOffset: 0,
      memory: .deviceLocal(base: memoryBase, bytes: memoryBytes),
      queueOffset: queueOffset, queueBytes: geometry.byteCount, geometry: geometry,
      doorbellPage: doorbellPage)
  }

  /// Validate a CPU-visible device-local ring whose device endpoint consumes
  /// commands. The object must already be registered in the trusted aperture
  /// table; a driver cannot make non-CPU-visible VRAM a user queue by mapping
  /// it through a doorbell or another client alias.
  public static func validateDeviceLocalSubmission(
    geometry: GpuUserQueueGeometry,
    allocation: borrowing GpuAllocation,
    memoryBase: UInt64, memoryBytes: UInt64,
    table: borrowing DeviceMemoryTable,
    queueOffset: UInt64,
    process: ProcessKey, context: UInt64, device: UInt64,
    doorbell: DoorbellGrant, designated: borrowing DoorbellPageSet,
    liveEpoch: UInt64
  ) -> GpuUserQueueBinding? {
    guard doorbellValid(
      doorbell, process: process, liveEpoch: liveEpoch, designated: designated)
    else { return nil }
    return validateDeviceLocal(
      .submission, geometry: geometry, allocation: allocation, memoryBase: memoryBase,
      memoryBytes: memoryBytes, table: table, queueOffset: queueOffset,
      process: process, context: context, device: device, doorbellPage: doorbell.page,
      liveEpoch: liveEpoch)
  }

  /// Validate a CPU-visible device-local ring whose device endpoint publishes
  /// completions. Completion access is inherent in the device owning its local
  /// aperture; CPU visibility is still required because the client consumes
  /// the completion slots directly.
  public static func validateDeviceLocalCompletion(
    geometry: GpuUserQueueGeometry,
    allocation: borrowing GpuAllocation,
    memoryBase: UInt64, memoryBytes: UInt64,
    table: borrowing DeviceMemoryTable,
    queueOffset: UInt64,
    process: ProcessKey, context: UInt64, device: UInt64,
    liveEpoch: UInt64
  ) -> GpuUserQueueBinding? {
    validateDeviceLocal(
      .completion, geometry: geometry, allocation: allocation, memoryBase: memoryBase,
      memoryBytes: memoryBytes, table: table, queueOffset: queueOffset,
      process: process, context: context, device: device, doorbellPage: nil,
      liveEpoch: liveEpoch)
  }
}
