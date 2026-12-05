/// Negotiated behavior for an unbacked sparse-region read (Tarwin.md
/// section 22.7 rule 5). Writes to an unbacked region always fault; a
/// zero-value read exists only when the family profile explicitly
/// negotiated it, never by default.
public enum KMetalSparseUnbackedRead: Equatable {
  case fault
  case zero
}

/// Trusted sparse-resource geometry (Tarwin.md section 22.7 rules 4 and 5).
/// `regionBytes` is the family-negotiated fixed binding granularity and
/// `regionCount` the exact number of regions in the resource. Geometry is
/// stated by the family after it validates support, never read back from
/// writable client memory; the table does not reinterpret family-private
/// texel or compression layout.
public struct KMetalSparseGeometry: Equatable {
  public let regionBytes: UInt64
  public let regionCount: UInt32
  public let unbackedRead: KMetalSparseUnbackedRead

  public init?(regionBytes: UInt64, regionCount: UInt32, unbackedRead: KMetalSparseUnbackedRead) {
    guard regionBytes != 0, regionCount != 0 else { return nil }
    self.regionBytes = regionBytes
    self.regionCount = regionCount
    self.unbackedRead = unbackedRead
  }
}

/// One exact sparse-region backing composition. The backing is a subrange
/// of one open buffer of the same context and epoch; binding a region
/// neither creates an alias nor charges the bytes again. The buffer's use
/// count holds its memory for the binding's life, so a physical page of it
/// cannot be reused while the region may still translate to it (Tarwin.md
/// section 22.7 rule 5). Binding memory never carries execute access:
/// device programs enter the machine only through the verified-program
/// admission of section 22.11, never as sparse data backing.
public struct KMetalSparseBinding: Equatable {
  public let region: UInt32
  public let buffer: KMetalBuffer
  /// The local object binding of the backing buffer.
  public let backingBinding: UInt64
  /// Offset of the backing in the buffer.
  public let offset: UInt64
  /// GPU address of the backing's first byte.
  public let address: UInt64
  /// The device access the binding carries: device read, device write or
  /// both.
  public let access: UInt64

  internal init(
    region: UInt32, buffer: KMetalBuffer, backingBinding: UInt64,
    offset: UInt64, address: UInt64, access: UInt64
  ) {
    self.region = region
    self.buffer = buffer
    self.backingBinding = backingBinding
    self.offset = offset
    self.address = address
    self.access = access
  }
}

/// What the validated sparse state permits for one region access. A backed
/// answer copies the exact validation composition. An unbacked write is
/// always `.fault`; an unbacked read is `.zero` only for a negotiated
/// zero-fill sparse resource (Tarwin.md section 22.7 rule 5).
public enum KMetalSparseAccess: Equatable {
  case backed(KMetalSparseBinding)
  case zero
  case fault
}

/// Caller-owned fixed per-region record. Live records form an intrusive
/// doubly linked list so a drain visits live regions only; a region lookup
/// remains a direct index.
public struct KMetalSparseRegionRecord: Equatable {
  public var payload: KMetalSparseBinding?
  internal var previousLive: Int
  internal var nextLive: Int

  public init() {
    payload = nil
    previousLive = -1
    nextLive = -1
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.payload == rhs.payload && lhs.previousLive == rhs.previousLive
      && lhs.nextLive == rhs.nextLive
  }

  internal var pristine: Bool {
    payload == nil && previousLive == -1 && nextLive == -1
  }
}

/// The sparse-binding validation and lifetime state of one sparse resource
/// of one context's epoch (Tarwin.md section 22.7 rule 5). The driver owns
/// family layout, device page tables and command execution; this table
/// proves the fixed region granularity, the exact backing composition of
/// every bound region and the invalidation ordering.
///
/// Bind and unbind callbacks are the driver's atomicity boundary: they run
/// while the caller serializes the resource against device execution that
/// can observe the change. An install callback returns true only after the
/// new backing is atomically device-visible; when it cannot install the
/// change completely it removes every partial installation and returns
/// false. An invalidate callback returns true only after execution using
/// the old backing has drained and device and IOMMU translations of it have
/// been invalidated; false leaves the region bound, so its backing buffer's
/// memory cannot be reused while a stale translation may remain.
///
/// Rebinding requires an explicit successful unbind first. That fail-closed
/// rule prevents an old physical page and a replacement page from being
/// mixed inside one region while cache invalidation is still uncertain.
public struct KMetalSparseResidency: ~Copyable {
  /// The binding token of the resource this residency serves, nonzero.
  public let resource: UInt64
  public let context: UInt64
  public let epoch: UInt64
  public let geometry: KMetalSparseGeometry
  private let records: UnsafeMutableBufferPointer<KMetalSparseRegionRecord>
  private var liveHead = -1
  public private(set) var count = 0
  public private(set) var disconnected = false

  /// `resource` is the driver-established binding of the sparse object.
  /// `storage` is caller-owned, exactly one pristine record per region.
  public init?(
    context: borrowing KMetalContext, resource: UInt64, geometry: KMetalSparseGeometry,
    storage: UnsafeMutableBufferPointer<KMetalSparseRegionRecord>
  ) {
    guard context.acceptsWork, resource != 0,
      storage.count == Int(geometry.regionCount), !storage.isEmpty
    else { return nil }
    for record in storage where !record.pristine { return nil }
    self.resource = resource
    self.context = context.id
    epoch = context.epoch
    self.geometry = geometry
    records = storage
  }

  private func index(_ region: UInt32) -> Int? {
    guard region < geometry.regionCount else { return nil }
    return Int(region)
  }

  /// The exact backing composition of one region, or nil when the region is
  /// out of range or unbound.
  public func binding(region: UInt32) -> KMetalSparseBinding? {
    guard let index = index(region) else { return nil }
    return records[index].payload
  }

  /// Resolve the current access behavior of one exact region. The driver
  /// uses this when validating commands and reporting sparse faults;
  /// publication of hardware behavior remains device-specific. nil when the
  /// region is out of range.
  public func access(region: UInt32, write: Bool) -> KMetalSparseAccess? {
    guard let index = index(region) else { return nil }
    if let binding = records[index].payload { return .backed(binding) }
    if write { return .fault }
    switch geometry.unbackedRead {
    case .fault: return .fault
    case .zero: return .zero
    }
  }

  private mutating func publish(
    _ binding: KMetalSparseBinding, installAtomically: (KMetalSparseBinding) -> Bool
  ) -> KMetalSparseBinding? {
    // The empty-slot check happened before the device operation under the
    // caller's serialization. Publish only after the callback reports an
    // atomic device-visible installation; a failed install leaves no driver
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

  /// Bind one currently unbacked region to `geometry.regionBytes` at
  /// `offset` of `buffer`, a buffer of the same context and epoch
  /// (Tarwin.md section 22.7 rule 5). The device access of the binding must
  /// be read, write or both and never execute, and must fit inside the
  /// buffer's own access; the backing's GPU address must be aligned to the
  /// region granularity, since the device translates whole regions. The
  /// buffer counts one use for the binding's life, so its memory and GPU
  /// addresses cannot be released while the region may still name them.
  /// nil when anything refuses; a failed installation publishes nothing and
  /// holds nothing.
  public mutating func bind(
    region: UInt32, context: borrowing KMetalContext,
    buffer: KMetalBuffer, buffers: inout KMetalBufferTable,
    offset: UInt64, access: UInt64,
    installAtomically: (KMetalSparseBinding) -> Bool
  ) -> KMetalSparseBinding? {
    let dataAccess = KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite
    guard !disconnected, context.acceptsWork, context.id == self.context,
      context.epoch == epoch,
      let index = index(region), records[index].payload == nil,
      access != 0, access & ~dataAccess == 0,
      let range = buffers.range(
        of: buffer, offset: offset, bytes: geometry.regionBytes, access: access,
        context: context),
      range.address % geometry.regionBytes == 0,
      buffers.beginUse(buffer, context: context)
    else { return nil }
    let binding = KMetalSparseBinding(
      region: region, buffer: buffer, backingBinding: range.binding,
      offset: offset, address: range.address, access: access)
    guard let published = publish(binding, installAtomically: installAtomically) else {
      buffers.endUse(buffer)
      return nil
    }
    return published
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
    records[index] = KMetalSparseRegionRecord()
    count -= 1
  }

  /// Unbind one exact region only after the callback proves the old backing
  /// cannot be observed by execution and no stale device or IOMMU
  /// translation remains (Tarwin.md section 22.7 rule 5). Failure preserves
  /// the binding and its hold on the backing buffer, so the memory owner
  /// still has positive drain evidence before backing reuse. Unbind has no
  /// context gate: teardown and revocation must always be able to reduce
  /// exposure and drain backing.
  public mutating func unbind(
    region: UInt32, buffers: inout KMetalBufferTable,
    invalidateAtomically: (KMetalSparseBinding) -> Bool
  ) -> Bool {
    guard let index = index(region), let binding = records[index].payload,
      invalidateAtomically(binding)
    else { return false }
    unlinkAndClear(index)
    buffers.endUse(binding.buffer)
    return true
  }

  /// Stop new bindings. Existing bindings remain drain evidence until each
  /// exact invalidation succeeds.
  public mutating func disconnect() {
    disconnected = true
  }

  /// Drain live bindings only, in reverse publication order. A failed
  /// invalidation leaves that binding and every not-yet-visited binding in
  /// force; already drained regions do not reappear. True when every region
  /// is unbound.
  public mutating func drain(
    buffers: inout KMetalBufferTable,
    invalidateAtomically: (KMetalSparseBinding) -> Bool
  ) -> Bool {
    disconnected = true
    while liveHead >= 0 {
      let index = liveHead
      guard let binding = records[index].payload, invalidateAtomically(binding)
      else { return false }
      unlinkAndClear(index)
      buffers.endUse(binding.buffer)
    }
    return true
  }
}
