import VirtioGuest

/// One virtio shared-memory region advertised by a PCI `virtio_pci_cap64`.
///
/// The offset and length are relative to the BAR named by `bar`, exactly as
/// the transport capability encodes them. They are device memory, not guest
/// physical addresses and not IOVAs; DeviceKit or virtual-machine composition
/// still has to prove how the BAR is placed and translated before any CPU
/// mapping is made.
public struct VirtioFSSharedMemoryRegion: Equatable, Sendable {
  public var id: UInt8
  public var bar: UInt8
  public var offset: UInt64
  public var length: UInt64

  public init(id: UInt8, bar: UInt8, offset: UInt64, length: UInt64) {
    self.id = id
    self.bar = bar
    self.offset = offset
    self.length = length
  }
}

/// The result of looking for virtio-fs shared-memory region zero.
public enum VirtioFSDaxWindowDiscovery: Equatable {
  /// No region with ID zero was advertised. Ordinary FUSE reads and writes
  /// remain the correct fallback.
  case absent
  /// Region zero was advertised exactly once and passes the placement rules
  /// Tarwin's DAX composition requires.
  case present(VirtioFSSharedMemoryRegion)
  /// The capability list or region shape was malformed. This is device damage,
  /// not an absent optional feature.
  case invalid
}

/// CPU-mapping operations supplied by the machine or memory-owner composition.
///
/// `map` must install exactly the requested window range with exactly the
/// requested writability and return an opaque nonzero ownership token, or nil
/// without installing anything. It is responsible for preflight validation of
/// every byte, BAR translation, cache attributes, IOMMU/device ownership and
/// revocation of conflicting mappings. `unmap` must quiesce and remove the
/// exact mapping named by its token before returning true. These operations
/// are deliberately outside this package because only the machine composition
/// knows the CPU translation and device-reset rules.
public struct VirtioFSDaxCpuBoundary {
  public var map: (_ windowOffset: UInt64, _ length: UInt64, _ writable: Bool) -> UInt64?
  public var unmap: (_ token: UInt64) -> Bool

  public init(
    map: @escaping (_ windowOffset: UInt64, _ length: UInt64, _ writable: Bool) -> UInt64?,
    unmap: @escaping (_ token: UInt64) -> Bool
  ) {
    self.map = map
    self.unmap = unmap
  }
}

/// Failures of DAX window ownership. A FUSE failure is preserved separately
/// from a CPU-mapping failure because their recovery authority differs.
public enum VirtioFSDaxError: Error, Equatable {
  case invalid
  case noSpace
  case cpuMap
  case cpuUnmap
  case closed
  case fuse(FuseClientError)
}

/// Access requested for one file range in the DAX window. Write access also
/// carries read access because scalar file accesses are not one-way and the
/// FUSE flags explicitly name both directions.
public enum VirtioFSDaxAccess: Equatable, Sendable {
  case read
  case readWrite
}

/// A live DAX allocation returned by `VirtioFSDaxWindow.setup`.
public struct VirtioFSDaxMappingHandle: Equatable, Sendable {
  public var id: UInt64
  public var windowOffset: UInt64
  public var length: UInt64

  public init(id: UInt64, windowOffset: UInt64, length: UInt64) {
    self.id = id
    self.windowOffset = windowOffset
    self.length = length
  }
}

public extension VirtioFSDevice {
  /// Discover virtio shared-memory region zero from the same snapped PCI
  /// configuration bytes and validated MMIO BAR lengths used for transport
  /// discovery.
  ///
  /// A virtio shared-memory capability is a `virtio_pci_cap64`: the ordinary
  /// sixteen-byte capability followed by high halves of the offset and length.
  /// Tarwin accepts region zero only when it is nonzero, page-aligned in both
  /// offset and length, wholly inside its BAR and after every transport window
  /// in that BAR. Ordering after the transport registers is part of the
  /// machine composition decision VM-020; mere non-overlap would leave the BAR
  /// layout ambiguous to later memory placement. Duplicate shared-memory IDs,
  /// truncated capabilities and malformed capability lists are device damage.
  static func discoverDaxWindow(
    configBytes bytes: [UInt8], bars: [UInt64], transport: TransportWindows? = nil,
    placementGranularity: UInt64 = 4096
  ) -> VirtioFSDaxWindowDiscovery {
    func le32(_ at: Int) -> UInt32 {
      var value: UInt32 = 0
      for index in 0..<4 { value |= UInt32(bytes[at + index]) << (UInt32(index) * 8) }
      return value
    }
    func end(_ start: UInt64, _ length: UInt64) -> UInt64? {
      guard length != 0, length - 1 <= UInt64.max - start else { return nil }
      let last = start + length - 1
      // This ordering test needs a representable byte after the transport
      // window. A range ending exactly at the top of the address space is
      // valid nowhere a later shared-memory region can exist; treating it as
      // unordered is conservative and avoids overflowing host arithmetic.
      guard last != UInt64.max else { return nil }
      return last + 1
    }
    func afterTransport(_ region: VirtioFSSharedMemoryRegion) -> Bool {
      guard let transport else { return true }
      for window in [transport.common, transport.notify, transport.isr, transport.config]
      where window.bar == region.bar {
        guard let windowEnd = end(window.offset, window.length), region.offset >= windowEnd else {
          return false
        }
      }
      return true
    }

    guard bytes.count >= 256, bars.count == 6,
      placementGranularity != 0,
      placementGranularity & (placementGranularity - 1) == 0
    else { return .invalid }
    var visited: UInt64 = 0
    var ids = Set<UInt8>()
    var regionZero: VirtioFSSharedMemoryRegion?
    var at = Int(bytes[0x34])
    while at != 0 {
      guard at >= 64, at <= 252, at % 4 == 0 else { return .invalid }
      let mark = UInt64(1) << UInt64(at / 4)
      guard visited & mark == 0 else { return .invalid }
      visited |= mark
      let following = Int(bytes[at + 1])
      if bytes[at] == 9 {
        let capabilityBytes = Int(bytes[at + 2])
        guard capabilityBytes >= 4, capabilityBytes <= 256 - at else { return .invalid }
        if bytes[at + 3] == 8 {
          // VIRTIO_PCI_CAP_SHARED_MEMORY_CFG. Larger capabilities are legal
          // forward-compatible padding; shorter ones cannot even carry cap64.
          guard capabilityBytes >= 24 else { return .invalid }
          let bar = bytes[at + 4]
          let id = bytes[at + 5]
          guard bar < 6, bytes[at + 6] == 0, bytes[at + 7] == 0,
            ids.insert(id).inserted
          else { return .invalid }
          let offset = UInt64(le32(at + 8)) | (UInt64(le32(at + 16)) << 32)
          let length = UInt64(le32(at + 12)) | (UInt64(le32(at + 20)) << 32)
          guard length != 0, offset % placementGranularity == 0,
            length % placementGranularity == 0,
            offset <= bars[Int(bar)], length <= bars[Int(bar)] - offset
          else { return .invalid }
          let region = VirtioFSSharedMemoryRegion(id: id, bar: bar, offset: offset, length: length)
          guard afterTransport(region) else { return .invalid }
          if id == Self.daxSharedMemoryID { regionZero = region }
        }
      }
      at = following
    }
    if let regionZero { return .present(regionZero) }
    return .absent
  }
}

/// Owner of CPU-visible translations and window space for one virtio-fs DAX
/// shared-memory region.
///
/// The owner allocates disjoint window ranges. It deliberately never creates
/// overlapping live mappings, although the device must support overlap: exact
/// disjoint allocation is the only representation that lets Tarwin prove which
/// CPU translation authorizes a byte before SETUPMAPPING succeeds. A CPU
/// translation is installed before the FUSE operation and is removed before
/// REMOVEMAPPING. Consequently a FUSE failure never exposes file bytes through
/// a range whose CPU mapping could not be installed, and no CPU access can race
/// ahead of removal. If a removal transaction fails after CPU unmapping, the
/// allocation stays owned so the exact server operation can be retried without
/// first exposing the window range again.
///
/// `alignmentShift` is the log2 alignment negotiated as FUSE `map_alignment`;
/// VM-020 applies it to file offset, window offset and length. Resetting the
/// device, ending the FUSE session or re-running INIT invalidates every server
/// mapping without a REMOVEMAPPING transaction: call `dropSessionMappings` in
/// exactly those cases so CPU ownership is retired before window memory can be
/// reused. The object is serialized by its caller, as is the `FuseClient`.
public final class VirtioFSDaxWindow {
  /// Best-fit ordering of one free window extent. Start breaks ties so every
  /// extent has one total-order key and equal-sized extents cannot collide.
  private struct FreeKey: Comparable {
    var length: UInt64
    var start: UInt64

    static func < (left: FreeKey, right: FreeKey) -> Bool {
      left.length != right.length ? left.length < right.length : left.start < right.start
    }
  }

  /// One node of the height-balanced free-extent tree. The tree is indexed
  /// by (length, start), so allocation is a best-fit lower-bound search and
  /// insertion/removal stay logarithmic as fragmentation accumulates.
  private final class FreeNode {
    var key: FreeKey
    var left: FreeNode?
    var right: FreeNode?
    var height: Int

    init(_ key: FreeKey) {
      self.key = key
      height = 1
    }
  }

  private struct Mapping {
    var serverNode: UInt64
    var fuseHandle: UInt64
    var windowOffset: UInt64
    var length: UInt64
    var writable: Bool
    var cpuToken: UInt64
    var cpuMapped: Bool
  }

  public let length: UInt64
  public let alignmentShift: UInt8
  private let cpu: VirtioFSDaxCpuBoundary
  private var freeRoot: FreeNode?
  private var freeByStart: [UInt64: UInt64] = [:]
  private var freeByEnd: [UInt64: UInt64] = [:]
  private var mappings: [UInt64: Mapping] = [:]
  private var tokens = Set<UInt64>()
  private var nextID: UInt64 = 1
  public private(set) var broken = false

  private static func unit(_ shift: UInt8) -> UInt64? {
    guard shift < 63 else { return nil }
    return UInt64(1) << UInt64(shift)
  }

  private static func aligned(_ value: UInt64, unit: UInt64) -> Bool {
    value & (unit - 1) == 0
  }

  /// Create an owner from a negotiated FUSE session. Nil is the ordinary
  /// no-DAX outcome when the server did not accept FUSE_MAP_ALIGNMENT; it is
  /// also the fail-closed outcome for a session whose published log2 alignment
  /// cannot address the window. Composition decides whether to continue with
  /// ordinary READ/WRITE or reject the mount.
  public convenience init?(length: UInt64, session: FuseSession, cpu: VirtioFSDaxCpuBoundary) {
    guard session.flags & FuseWire.mapAlignmentFlag != 0,
      let shift = session.mapAlignment, shift < 63
    else { return nil }
    self.init(length: length, alignmentShift: UInt8(shift), cpu: cpu)
  }

  /// Create an owner for one validated window. The window length itself must
  /// be nonzero and aligned, which the PCI discovery above already enforces
  /// for production devices.
  public init?(length: UInt64, alignmentShift: UInt8, cpu: VirtioFSDaxCpuBoundary) {
    guard let unit = Self.unit(alignmentShift), length != 0,
      Self.aligned(length, unit: unit)
    else { return nil }
    self.length = length
    self.alignmentShift = alignmentShift
    self.cpu = cpu
    insertFree(start: 0, length: length)
  }

  public var liveMappingCount: Int { mappings.count }

  /// Number of tree nodes visited by the most recent allocator operations.
  /// Tests use this behavioral counter to prove setup/removal cost grows with
  /// tree height rather than with the number of fragmented free extents.
  var freeProbeCount = 0

  private func height(_ node: FreeNode?) -> Int { node?.height ?? 0 }

  private func updateHeight(_ node: FreeNode) {
    node.height = max(height(node.left), height(node.right)) + 1
  }

  private func rotateRight(_ y: FreeNode) -> FreeNode {
    guard let x = y.left else { return y }
    let middle = x.right
    x.right = y
    y.left = middle
    updateHeight(y)
    updateHeight(x)
    return x
  }

  private func rotateLeft(_ x: FreeNode) -> FreeNode {
    guard let y = x.right else { return x }
    let middle = y.left
    y.left = x
    x.right = middle
    updateHeight(x)
    updateHeight(y)
    return y
  }

  private func rebalance(_ node: FreeNode) -> FreeNode {
    updateHeight(node)
    let balance = height(node.left) - height(node.right)
    if balance > 1 {
      if let left = node.left, height(left.left) < height(left.right) {
        node.left = rotateLeft(left)
      }
      return rotateRight(node)
    }
    if balance < -1 {
      if let right = node.right, height(right.right) < height(right.left) {
        node.right = rotateRight(right)
      }
      return rotateLeft(node)
    }
    return node
  }

  private func insertNode(_ node: FreeNode?, _ key: FreeKey) -> FreeNode {
    freeProbeCount += 1
    guard let node else { return FreeNode(key) }
    if key < node.key {
      node.left = insertNode(node.left, key)
    } else if node.key < key {
      node.right = insertNode(node.right, key)
    } else {
      return node
    }
    return rebalance(node)
  }

  private func deleteNode(_ node: FreeNode?, _ key: FreeKey) -> FreeNode? {
    guard let node else { return nil }
    freeProbeCount += 1
    if key < node.key {
      node.left = deleteNode(node.left, key)
    } else if node.key < key {
      node.right = deleteNode(node.right, key)
    } else {
      if node.left == nil { return node.right }
      if node.right == nil { return node.left }
      var successor = node.right
      while let left = successor?.left { successor = left }
      guard let replacement = successor else { return node.left }
      node.key = replacement.key
      node.right = deleteNode(node.right, replacement.key)
    }
    return rebalance(node)
  }

  private func lowerBoundNode(_ key: FreeKey) -> FreeNode? {
    var node = freeRoot
    var answer: FreeNode?
    while let current = node {
      freeProbeCount += 1
      if key < current.key || key == current.key {
        answer = current
        node = current.left
      } else {
        node = current.right
      }
    }
    return answer
  }

  private func insertFree(start: UInt64, length: UInt64) {
    guard length != 0 else { return }
    freeRoot = insertNode(freeRoot, FreeKey(length: length, start: start))
    freeByStart[start] = length
    freeByEnd[start + length] = start
  }

  private func removeFree(start: UInt64, length: UInt64) {
    freeRoot = deleteNode(freeRoot, FreeKey(length: length, start: start))
    freeByStart.removeValue(forKey: start)
    freeByEnd.removeValue(forKey: start + length)
  }

  /// Allocate at the lowest offset of the smallest sufficient free extent.
  /// Best-fit lower bound is not merely a fragmentation policy: it makes the
  /// search a tree descent rather than a scan of every small free extent left
  /// by long-lived mappings.
  private func allocate(_ count: UInt64) -> UInt64? {
    guard let candidate = lowerBoundNode(FreeKey(length: count, start: 0)) else { return nil }
    let start = candidate.key.start
    let length = candidate.key.length
    removeFree(start: start, length: length)
    if length != count {
      insertFree(start: start + count, length: length - count)
    }
    return start
  }

  /// Return one exact extent, coalescing through constant-time boundary maps.
  /// Only extents that share a byte boundary can merge; overlap cannot occur
  /// because every live mapping owns its range exclusively.
  private func release(start: UInt64, length: UInt64) {
    var mergedStart = start
    var mergedEnd = start + length
    if let previousStart = freeByEnd[mergedStart],
      let previousLength = freeByStart[previousStart]
    {
      removeFree(start: previousStart, length: previousLength)
      mergedStart = previousStart
    }
    if let nextLength = freeByStart[mergedEnd] {
      removeFree(start: mergedEnd, length: nextLength)
      mergedEnd += nextLength
    }
    insertFree(start: mergedStart, length: mergedEnd - mergedStart)
  }

  private func fuseError(_ error: Error) -> VirtioFSDaxError {
    if let error = error as? FuseClientError { return .fuse(error) }
    return .fuse(.transport)
  }

  /// Allocate window space, install its CPU translation and then publish the
  /// exact FUSE SETUPMAPPING operation. `handle` must be an open server handle
  /// whose access authorizes the requested mapping. Ownership of that handle
  /// transfers to the window only when SETUPMAPPING succeeds, because VM-020
  /// does not permit a pinned host extent to outlive the handle that
  /// authorized it; on failure the caller still owns and must release it. The
  /// returned handle is the only way to remove this allocation; window offsets
  /// must never be guessed from file offsets because the allocator, not the
  /// server, owns window placement.
  public func setup(
    client: FuseClient, node: UInt64, handle: UInt64,
    fileOffset: UInt64, length count: UInt64,
    access: VirtioFSDaxAccess
  ) throws -> VirtioFSDaxMappingHandle {
    guard !broken else { throw VirtioFSDaxError.closed }
    guard let unit = Self.unit(alignmentShift), count != 0, node != 0, nextID != 0,
      Self.aligned(fileOffset, unit: unit), Self.aligned(count, unit: unit),
      fileOffset <= UInt64.max - count, count <= length
    else { throw VirtioFSDaxError.invalid }
    guard let windowOffset = allocate(count) else { throw VirtioFSDaxError.noSpace }
    let writable = access == .readWrite
    guard let token = cpu.map(windowOffset, count, writable) else {
      release(start: windowOffset, length: count)
      throw VirtioFSDaxError.cpuMap
    }
    guard token != 0, !tokens.contains(token) else {
      // A duplicate or zero token makes CPU ownership ambiguous. The window is
      // terminal rather than pretending that unmapping it would retire a
      // distinct translation.
      broken = true
      throw VirtioFSDaxError.cpuMap
    }
    let flags: UInt64 = writable ? 3 : 2
    do {
      try client.setupMapping(
        node: node, handle: handle, fileOffset: fileOffset, length: count,
        flags: flags, windowOffset: windowOffset)
    } catch {
      if cpu.unmap(token) {
        tokens.remove(token)
        release(start: windowOffset, length: count)
      } else {
        broken = true
      }
      throw fuseError(error)
    }
    let id = nextID
    nextID &+= 1
    tokens.insert(token)
    mappings[id] = Mapping(
      serverNode: node, fuseHandle: handle, windowOffset: windowOffset,
      length: count, writable: writable, cpuToken: token, cpuMapped: true)
    return VirtioFSDaxMappingHandle(id: id, windowOffset: windowOffset, length: count)
  }

  /// Remove one mapping. CPU translation is revoked before the server is
  /// asked. A failed FUSE REMOVEMAPPING leaves the allocation and its
  /// authorizing open handle owned but with no CPU access, making a later
  /// exact retry safe; a successful transaction is the only path that returns
  /// the range to the allocator, and the authorizing handle is released only
  /// after that success so the pinned extent never outlives it.
  public func remove(_ mapping: VirtioFSDaxMappingHandle, client: FuseClient) throws {
    guard !broken else { throw VirtioFSDaxError.closed }
    guard var live = mappings[mapping.id],
      live.windowOffset == mapping.windowOffset, live.length == mapping.length
    else { throw VirtioFSDaxError.invalid }
    if live.cpuMapped {
      guard cpu.unmap(live.cpuToken) else {
        broken = true
        throw VirtioFSDaxError.cpuUnmap
      }
      tokens.remove(live.cpuToken)
      live.cpuMapped = false
      mappings[mapping.id] = live
    }
    do {
      try client.removeMappings(
        node: live.serverNode,
        ranges: [(start: live.windowOffset, length: live.length)])
    } catch {
      throw fuseError(error)
    }
    mappings.removeValue(forKey: mapping.id)
    release(start: live.windowOffset, length: live.length)
    // The authorizing open handle must live for exactly the server mapping's
    // lifetime. Once REMOVEMAPPING succeeded there is no pinned extent left
    // for it to authorize; releasing it is part of completing removal. A
    // release failure makes session state uncertain, so the window is terminal
    // even though the direct-access extent itself has already been withdrawn.
    do { try client.release(node: live.serverNode, handle: live.fuseHandle) }
    catch {
      broken = true
      throw fuseError(error)
    }
  }

  /// Drop every server-side mapping after device reset, FUSE DESTROY or a
  /// re-INIT, the three events VM-020 defines as ending mapping ownership
  /// without REMOVEMAPPING. Those events also end the authorizing open
  /// handles, so no RELEASE is invented on a dead session. Every CPU
  /// translation is still revoked exactly.
  /// False means at least one revocation failed and the object is terminal;
  /// successfully revoked ranges are still released rather than leaked twice.
  @discardableResult
  public func dropSessionMappings() -> Bool {
    var complete = true
    for id in mappings.keys.sorted() {
      guard var live = mappings[id] else { continue }
      if live.cpuMapped {
        if cpu.unmap(live.cpuToken) {
          tokens.remove(live.cpuToken)
          live.cpuMapped = false
        } else {
          complete = false
        }
      }
      if !live.cpuMapped {
        mappings.removeValue(forKey: id)
        release(start: live.windowOffset, length: live.length)
      } else {
        mappings[id] = live
      }
    }
    if !complete { broken = true }
    return complete
  }

  /// Mark the object terminal without touching CPU or device state. Machine
  /// teardown uses this after it has already performed the exact reset and
  /// revocation path; it is not a substitute for `dropSessionMappings`.
  public func close() { broken = true }
}
