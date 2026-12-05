/// Privileged authorities named by Tarwin §9.4. Values are kernel-internal;
/// the kind never becomes a user-visible handle encoding.
public enum TarwinResourceKind: UInt32, Sendable {
  case launch = 0
  case deviceRoot = 1
  case namespace = 2
  case power = 3
  case clock = 4
  case debug = 5
  case probe = 6
  case security = 7
  case network = 8
  case hypervisor = 9
  public static let kindCount = 10
}

public enum ResourceRegistration: Equatable, Sendable {
  case created
  case wrongType
  case wrongRights
  case duplicate
  case sealed
}

public struct ResourceSlot {
  fileprivate var kind: TarwinResourceKind?
  fileprivate var koid: UInt64 = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Boot-time singleton registry for Resource objects. KIDs are never reused,
/// so an entry cannot authorize a later object. Each kind has exactly its
/// numbered slot, making authority checks constant-time and letting the
/// destruction of one resource write no slot another resource uses. The
/// registry is caller-storage only; object references and destruction remain
/// with the normal object lifetime path, which must call remove when the
/// final reference is dropped.
public struct ResourceDirectory: ~Copyable {
  private let slots: PinnedSlab<ResourceSlot>
  private var sealed = false

  /// Resource handles must be passable from tessera.init to their one service
  /// but must not be duplicable. Authority comes from the singleton kind; no
  /// read/write bit substitutes for it.
  public static var maximumRights: UInt64 {
    @_semantics("tarwin.context.any") get { TarwinRights.transfer | TarwinRights.inspect }
  }

  // Invariant: The caller's promise, taken once (see the type's comment): the
  // storage is pinned, reached only through this value and stays alive for as
  // long as it exists.
  @_semantics("tarwin.context.any")
  @unsafe public init?(slots: UnsafeMutableBufferPointer<ResourceSlot>) {
    guard slots.count >= TarwinResourceKind.kindCount else { return nil }
    let slots = unsafe PinnedSlab(slots)
    for i in slots.indices where slots[i].kind != nil || slots[i].koid != 0 { return nil }
    self.slots = slots
  }

  public var isSealed: Bool {
    @_semantics("tarwin.context.any") get { sealed }
  }

  /// Create registrations only before sealing at the end of kernel boot.
  @_semantics("tarwin.context.any")
  public mutating func register(
    _ header: borrowing ObjectHeader, kind: TarwinResourceKind
  ) -> ResourceRegistration {
    guard !sealed else { return .sealed }
    guard header.kind == TarwinKind.resource else { return .wrongType }
    guard header.maximumRights == Self.maximumRights else { return .wrongRights }
    let slot = Int(kind.rawValue)
    if slots[slot].kind != nil { return .duplicate }
    // One object must not answer as two resource kinds. The scan is the
    // fixed boot table, never a cost that grows with objects or processes.
    for i in slots.indices where slots[i].koid == header.koid { return .duplicate }
    slots[slot].kind = kind
    slots[slot].koid = header.koid
    return .created
  }

  @_semantics("tarwin.context.any")
  public mutating func seal() { sealed = true }

  /// Authority check used by privileged syscall providers after type/rights
  /// resolution. The object identity is the authority; user integers are not.
  @_semantics("tarwin.context.any")
  public func authorizes(_ header: borrowing ObjectHeader, kind required: TarwinResourceKind) -> Bool {
    guard header.kind == TarwinKind.resource else { return false }
    let slot = Int(required.rawValue)
    return slots[slot].kind == required && slots[slot].koid == header.koid
  }

  /// Diagnostic and destruction-path visibility: whether this exact,
  /// never-reused object identity is still registered. This is not authority;
  /// privileged operations must resolve the Resource handle and call
  /// `authorizes` with its object.
  @_semantics("tarwin.context.any")
  public func registers(koid: UInt64, kind required: TarwinResourceKind) -> Bool {
    let slot = Int(required.rawValue)
    return slots[slot].kind == required && slots[slot].koid == koid
  }

  @_semantics("tarwin.context.any")
  public mutating func remove(_ header: borrowing ObjectHeader, kind: TarwinResourceKind) -> Bool {
    let slot = Int(kind.rawValue)
    guard slots[slot].koid == header.koid, slots[slot].kind == kind else { return false }
    slots[slot] = ResourceSlot()
    return true
  }
}
