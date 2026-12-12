import TarwinObject

/// Negotiated behavior for an unbacked sparse-region read. Writes to an
/// unbacked region always fault; a zero-value read exists only when the
/// family profile explicitly negotiated it at context creation.
public enum GpuSparseUnbackedRead: Equatable {
  case fault
  case zero
}

/// Trusted sparse-resource geometry. `regionBytes` is the family-negotiated
/// fixed binding granularity and `regionCount` the exact number of regions in
/// this resource. Geometry never comes from writable client memory. This type
/// does not reinterpret family-private texel or compression layout.
public struct GpuSparseGeometry: Equatable {
  public let regionBytes: UInt64, regionCount: UInt32
  public let unbackedRead: GpuSparseUnbackedRead

  public init?(regionBytes: UInt64, regionCount: UInt32, unbackedRead: GpuSparseUnbackedRead) {
    guard regionBytes != 0, regionCount != 0 else { return nil }
    self.regionBytes = regionBytes
    self.regionCount = regionCount
    self.unbackedRead = unbackedRead
  }
}

/// One exact sparse-region backing composition. The allocation offset names a
/// subrange of the same charged allocation; binding a region neither creates
/// an alias nor charges the bytes again. The proof carries the residency
/// generation (process, context, device and slot epoch) and fixed region
/// granularity with the backing so memory ownership can compose the same
/// evidence inside the platform installation or invalidation callback without
/// borrowing the mutating residency table. It is validation state for the
/// driver and memory owner, never a client capability.
public struct GpuSparseBinding: Equatable {
  public let region: UInt32
  public let process: ProcessKey
  public let context: UInt64, device: UInt64, slotEpoch: UInt64
  public let regionBytes: UInt64
  public let allocation: UInt64, allocationOffset: UInt64
  public let backing: GpuMemoryBackingProof
  public let access: GpuTranslationAccess

  fileprivate init(
    region: UInt32, process: ProcessKey, context: UInt64, device: UInt64,
    slotEpoch: UInt64, regionBytes: UInt64, allocation: UInt64,
    allocationOffset: UInt64, backing: GpuMemoryBackingProof,
    access: GpuTranslationAccess
  ) {
    self.region = region
    self.process = process
    self.context = context
    self.device = device
    self.slotEpoch = slotEpoch
    self.regionBytes = regionBytes
    self.allocation = allocation
    self.allocationOffset = allocationOffset
    self.backing = backing
    self.access = access
  }
}

/// What the driver-visible sparse state permits for one region access. A
/// backed answer copies the exact validation composition. An unbacked write is
/// always `.fault`; an unbacked read is `.zero` only for negotiated zero-fill
/// sparse resources.
public enum GpuSparseAccess: Equatable {
  case backed(GpuSparseBinding)
  case zero
  case fault
}

/// Caller-owned fixed per-region record. Live records form an intrusive
/// doubly linked list so drain visits live regions only; region lookup
/// remains a direct index.
public struct GpuSparseRegionRecord: Equatable {
  public var payload: GpuSparseBinding?
  fileprivate var previousLive: Int
  fileprivate var nextLive: Int

  public init() {
    payload = nil
    previousLive = -1
    nextLive = -1
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.payload == rhs.payload
  }

  fileprivate var pristine: Bool {
    self == GpuSparseRegionRecord() && previousLive == -1 && nextLive == -1
  }
}

/// Kernel validation and lifetime state for one sparse resource in one
/// authenticated process context. The driver owns family layout, device page
/// tables and command execution; this table proves the charged allocation,
/// exact backing composition, fixed region granularity and invalidation
/// ordering. Bind and unbind callbacks are the driver/platform atomicity
/// boundary: they run while the caller serializes the resource against device
/// execution that can observe the change. An installation callback returns
/// true only after the new backing is atomically device-visible; when it
/// cannot install the change completely it removes every partial installation
/// and returns false. An invalidation callback returns true only after
/// execution using the old backing has drained and
/// device and IOMMU/ATC translations have been invalidated; false leaves the
/// region bound so its physical pages cannot be reused while a stale
/// translation may remain.
///
/// Rebinding requires an explicit successful unbind first. That fail-closed
/// rule prevents an old physical page and a replacement page from being mixed
/// inside one region while cache invalidation is still uncertain.
public struct GpuSparseResidency: ~Copyable {
  public let process: ProcessKey
  public let context: UInt64, device: UInt64, slotEpoch: UInt64
  public let geometry: GpuSparseGeometry
  private let records: UnsafeMutableBufferPointer<GpuSparseRegionRecord>
  private var liveHead = -1
  public private(set) var count: Int = 0
  public private(set) var disconnected = false

  public init?(
    process: ProcessKey, context: UInt64, device: UInt64, slotEpoch: UInt64,
    geometry: GpuSparseGeometry,
    storage: UnsafeMutableBufferPointer<GpuSparseRegionRecord>
  ) {
    guard process.id != 0, context != 0, device != 0, slotEpoch != 0,
      storage.count == Int(geometry.regionCount), !storage.isEmpty
    else { return nil }
    for record in storage where !record.pristine { return nil }
    self.process = process
    self.context = context
    self.device = device
    self.slotEpoch = slotEpoch
    self.geometry = geometry
    records = storage
  }

  private func index(_ region: UInt32) -> Int? {
    guard region < geometry.regionCount else { return nil }
    return Int(region)
  }

  public func binding(region: UInt32) -> GpuSparseBinding? {
    guard let index = index(region) else { return nil }
    return records[index].payload
  }

  /// Resolve the current access behavior of one exact region. The driver uses
  /// this when validating commands and reporting sparse faults; publication of
  /// hardware behavior remains device-specific.
  public func access(region: UInt32, write: Bool) -> GpuSparseAccess? {
    guard let index = index(region) else { return nil }
    if let binding = records[index].payload { return .backed(binding) }
    if write { return .fault }
    switch geometry.unbackedRead {
    case .fault: return .fault
    case .zero: return .zero
    }
  }

  private func rangeValid(_ allocation: borrowing GpuAllocation, offset: UInt64) -> Bool {
    allocation.chargedProcess == process && offset <= allocation.bytes
      && geometry.regionBytes <= allocation.bytes - offset
  }

  private func backingAligned(backingBase: UInt64, allocationOffset: UInt64) -> Bool {
    guard backingBase <= UInt64.max - allocationOffset else { return false }
    return (backingBase + allocationOffset) % geometry.regionBytes == 0
  }

  private func systemAccessValid(
    _ access: GpuTranslationAccess, _ system: GpuSystemMemoryBinding
  ) -> Bool {
    let deviceReads = system.access == .deviceRead || system.access == .both
    let deviceWrites = system.access == .deviceWrite || system.access == .both
    return (!(access.read || access.execute) || deviceReads)
      && (!access.write || deviceWrites)
  }

  /// A sparse bind is a client-visible memory operation, not only internal
  /// residency bookkeeping. The proof must name this exact live context and
  /// operation class, and the executable/job entitlement intersection is
  /// queried again because a job ceiling may have tightened after the proof
  /// was resolved. Unbind has no such gate: teardown and revocation must
  /// always be able to reduce exposure and drain backing.
  private func operationValid(
    context proof: GpuContextProof, operations: UInt64,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> Bool {
    client.member == process && proof.process == process && proof.context == context
      && proof.device == device && proof.slotEpoch == slotEpoch
      && proof.permits(operations)
      && GpuOperationClass.liveAndPermitted(operations, client: client, tree: tree)
  }

  private mutating func publish(
    _ binding: GpuSparseBinding, installAtomically: (GpuSparseBinding) -> Bool
  ) -> GpuSparseBinding? {
    // The empty-slot check happened before the platform operation under the
    // caller's serialization. Publish only after the callback reports an
    // atomic device-visible installation; a failed install leaves no kernel
    // evidence that could authorize later backing reuse.
    guard installAtomically(binding) else { return nil }
    let index = Int(binding.region)
    records[index].payload = binding
    records[index].previousLive = -1
    records[index].nextLive = liveHead
    if liveHead >= 0 { records[liveHead].previousLive = index }
    liveHead = index
    count += 1
    return binding
  }

  /// Bind one currently unbacked region to a subrange of a charged
  /// system-memory allocation. The trusted Memory/DmaBuffer/IOMMU facts are
  /// the exact composition for the whole allocation; `allocationOffset` selects
  /// this region's backing within it. Binding does not charge the allocation
  /// again, however many regions or aliases use it.
  public mutating func bindSystem(
    region: UInt32,
    context proof: GpuContextProof, operations: UInt64,
    client: borrowing ProcessExecution, tree: borrowing JobTree,
    allocation: borrowing GpuAllocation,
    memory: UnsafePointer<ObjectHeader>, memoryBytes: UInt64,
    buffer: UnsafePointer<ObjectHeader>, domain: UnsafePointer<ObjectHeader>,
    facts: GpuSystemMemoryMappingFacts,
    allocationOffset: UInt64, access: GpuTranslationAccess,
    installAtomically: (GpuSparseBinding) -> Bool
  ) -> GpuSparseBinding? {
    guard !disconnected, let index = index(region), records[index].payload == nil,
      operationValid(context: proof, operations: operations, client: client, tree: tree),
      rangeValid(allocation, offset: allocationOffset),
      let system = allocation.validateSystemBinding(
        memory: memory, memoryBytes: memoryBytes, buffer: buffer, domain: domain,
        facts: facts),
      system.device == device, systemAccessValid(access, system),
      backingAligned(backingBase: system.offset, allocationOffset: allocationOffset),
      backingAligned(backingBase: system.ioAddress, allocationOffset: allocationOffset)
    else { return nil }
    return publish(
      GpuSparseBinding(
        region: region, process: process, context: context, device: device,
        slotEpoch: slotEpoch, regionBytes: geometry.regionBytes,
        allocation: allocation.id, allocationOffset: allocationOffset,
        backing: .system(system), access: access),
      installAtomically: installAtomically)
  }

  /// Bind one currently unbacked region to a subrange of the exact registered
  /// device-local object backing a charged allocation. CPU visibility is not
  /// required: this is device backing, and CPU exposure remains the separate
  /// resizable-BAR mapping boundary.
  public mutating func bindDeviceLocal(
    region: UInt32,
    context proof: GpuContextProof, operations: UInt64,
    client: borrowing ProcessExecution, tree: borrowing JobTree,
    allocation: borrowing GpuAllocation,
    memoryBase: UInt64, memoryBytes: UInt64,
    table: borrowing DeviceMemoryTable,
    allocationOffset: UInt64, access: GpuTranslationAccess,
    installAtomically: (GpuSparseBinding) -> Bool
  ) -> GpuSparseBinding? {
    guard !disconnected, let index = index(region), records[index].payload == nil,
      operationValid(context: proof, operations: operations, client: client, tree: tree),
      allocation.backing == .deviceLocal,
      rangeValid(allocation, offset: allocationOffset),
      allocation.bytes == memoryBytes, allocation.deviceMemoryBase == memoryBase,
      allocation.deviceMemoryDevice == device, table.device == device,
      backingAligned(backingBase: memoryBase, allocationOffset: allocationOffset),
      let registered = table.lookup(base: memoryBase, bytes: memoryBytes),
      registered.allocation == allocation.id,
      registered.memoryObject == allocation.deviceMemoryObject,
      registered.memoryObject != 0
    else { return nil }
    return publish(
      GpuSparseBinding(
        region: region, process: process, context: context, device: device,
        slotEpoch: slotEpoch, regionBytes: geometry.regionBytes,
        allocation: allocation.id, allocationOffset: allocationOffset,
        backing: .deviceLocal(base: memoryBase, bytes: memoryBytes), access: access),
      installAtomically: installAtomically)
  }

  private mutating func unlinkAndClear(_ index: Int) {
    let previous = records[index].previousLive
    let next = records[index].nextLive
    if previous >= 0 {
      records[previous].nextLive = next
    } else {
      liveHead = next
    }
    if next >= 0 { records[next].previousLive = previous }
    records[index] = GpuSparseRegionRecord()
    count -= 1
  }

  /// Unbind one exact region only after the callback proves the old backing
  /// cannot be observed by execution and no stale device/IOMMU translation
  /// remains. Failure preserves the binding, so the allocation owner still
  /// has positive drain evidence before backing reuse.
  public mutating func unbind(
    region: UInt32,
    invalidateAtomically: (GpuSparseBinding) -> Bool
  ) -> Bool {
    guard let index = index(region), let binding = records[index].payload,
      invalidateAtomically(binding)
    else { return false }
    unlinkAndClear(index)
    return true
  }

  /// Stop new bindings. Existing bindings remain drain evidence until each
  /// exact invalidation succeeds.
  public mutating func disconnect() {
    disconnected = true
  }

  /// Drain live bindings only, in reverse publication order. A failed
  /// invalidation leaves that binding and every not-yet-visited binding in
  /// force; already drained regions do not reappear.
  public mutating func drain(invalidateAtomically: (GpuSparseBinding) -> Bool) -> Bool {
    disconnected = true
    while liveHead >= 0 {
      let index = liveHead
      guard let binding = records[index].payload, invalidateAtomically(binding)
      else { return false }
      unlinkAndClear(index)
    }
    return true
  }
}
