import TarwinMM

/// The sharing shape of the object backing a mapping. This is distinct from
/// instantaneous residency: a file-cache page can be resident and still be a
/// file page for lease and writeback ownership, and a clone can be resident
/// while retaining copy-on-write ownership.
public enum VirtObjectBackingShape: UInt8, Equatable, Sendable {
  case anonymous = 1
  case fileShared = 2
  case filePrivate = 3
  case physical = 4
  case contiguous = 5
  case code = 6
}

/// Derive backing shape from the memory-object kind and the mapping's private
/// file semantics. `shared` is a write-through window over backing owned by
/// its target object, so it takes the anonymous shape here unless the target's
/// own shape is substituted by the integrator; the shape question is backing
/// ownership, not the object-view kind.
public func virtObjectBackingShape(
  _ kind: MemoryObjectKind, privateMapping: Bool
) -> VirtObjectBackingShape? {
  switch kind {
  case .anonymous, .clone, .shared:
    return .anonymous
  case .file:
    return privateMapping ? .filePrivate : .fileShared
  case .physical:
    return .physical
  case .contiguous:
    return .contiguous
  case .code:
    return .code
  case .empty:
    return nil
  }
}

/// Join the object owner's instantaneous fault classification with the
/// backing shape that residency alone cannot express. Nil means the two kinds
/// of evidence cannot describe one legal backing page: a file hole in memory
/// that is not file-backed, or a non-file object whose instantaneous state is
/// the file-cache hole state.
public func virtBackingKind(
  shape: VirtObjectBackingShape, faultBacking: FaultBacking
) -> VirtBackingKind? {
  switch faultBacking {
  case .demandZero:
    return shape == .anonymous ? .demandZero : nil
  case .copyOnWrite:
    return shape == .anonymous || shape == .filePrivate ? .copyOnWrite : nil
  case .compressed:
    return shape == .anonymous || shape == .filePrivate ? .compressed : nil
  case .swapped:
    return shape == .anonymous || shape == .filePrivate ? .swapped : nil
  case .file:
    switch shape {
    case .fileShared: return .fileShared
    case .filePrivate: return .filePrivate
    case .anonymous, .physical, .contiguous, .code: return nil
    }
  case .resident:
    switch shape {
    case .anonymous: return .resident
    case .fileShared: return .fileShared
    case .filePrivate: return .filePrivate
    case .physical: return .physical
    case .contiguous: return .contiguous
    case .code: return .code
    }
  }
}

/// Architecture geometry of one user address space at the fault boundary.
/// The memory owner and the architecture port must agree exactly; a wider or
/// narrower fault request is not a mapping miss, it is invalid composition.
public struct VirtAddressSpaceGeometry: Equatable, Sendable {
  public let architecture: MemoryArchitecture
  public let userBits: UInt8
  public let pageSize: UInt64

  public init?(architecture: MemoryArchitecture, userBits: UInt8) {
    guard validUserAddressWidth(architecture, userBits: userBits) else { return nil }
    self.architecture = architecture
    self.userBits = userBits
    self.pageSize = architecture == .aarch64 ? 16384 : 4096
  }

  public var userLimit: UInt64 { UInt64(1) << UInt64(userBits) }

  public func containsUser(address: UInt64) -> Bool {
    address < userLimit
  }

  public func containsUserRange(base: UInt64, length: UInt64) -> Bool {
    length != 0 && base < userLimit && length <= userLimit - base
  }

  public func validates(_ request: VirtFaultRequest) -> Bool {
    request.valid && request.userBits == userBits && request.pageSize == pageSize
  }
}

/// Validate architecture agreement before a trap frame reaches fault policy.
/// Device requests use the same geometry because section 13.12 binds the
/// process's own tables and permissions rather than a device-specific range.
public func virtFaultGeometryValid(
  _ request: VirtFaultRequest, geometry: VirtAddressSpaceGeometry
) -> Bool {
  geometry.validates(request)
}
