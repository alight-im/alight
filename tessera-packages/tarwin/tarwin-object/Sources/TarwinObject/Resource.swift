/// Privileged authorities named by Tarwin §9.4. Values are kernel-internal;
/// the kind never becomes a user-visible handle encoding.
public enum TarwinResourceKind: UInt32 {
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

public enum ResourceRegistration {
  case created
  case wrongType
  case wrongRights
  case duplicate
  case sealed
  case tableFull
}

public struct ResourceSlot {
  fileprivate var kind: TarwinResourceKind?
  fileprivate var koid: UInt64 = 0
  public init() {}
}

/// Boot-time singleton registry for Resource objects. KIDs are never reused,
/// so an entry cannot authorize a later object. The registry is caller-storage
/// only; object references and destruction remain with the normal object
/// lifetime path, which must call remove when the final reference is dropped.
public struct ResourceDirectory: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<ResourceSlot>
  private var sealed = false

  /// Resource handles must be passable from tessera.init to their one service
  /// but must not be duplicable. Authority comes from the singleton kind; no
  /// read/write bit substitutes for it.
  public static var maximumRights: UInt64 { TarwinRights.transfer | TarwinRights.inspect }

  @unsafe public init?(slots: UnsafeMutableBufferPointer<ResourceSlot>) {
    guard slots.count >= TarwinResourceKind.kindCount else { return nil }
    for slot in slots where slot.kind != nil || slot.koid != 0 { return nil }
    self.slots = slots
  }

  public var isSealed: Bool { sealed }

  /// Create registrations only before sealing at the end of kernel boot.
  public mutating func register(
    _ header: borrowing ObjectHeader, kind: TarwinResourceKind
  ) -> ResourceRegistration {
    guard !sealed else { return .sealed }
    guard header.kind == TarwinKind.resource else { return .wrongType }
    guard header.maximumRights == Self.maximumRights else { return .wrongRights }
    var free = -1
    for i in slots.indices {
      if slots[i].kind == kind { return .duplicate }
      if free < 0 && slots[i].kind == nil { free = i }
    }
    guard free >= 0 else { return .tableFull }
    slots[free].kind = kind
    slots[free].koid = header.koid
    return .created
  }

  public mutating func seal() { sealed = true }

  public func kind(of header: borrowing ObjectHeader) -> TarwinResourceKind? {
    guard header.kind == TarwinKind.resource else { return nil }
    for slot in slots where slot.koid == header.koid { return slot.kind }
    return nil
  }

  /// Authority check used by privileged syscall providers after type/rights
  /// resolution. The object identity is the authority; user integers are not.
  public func authorizes(_ header: borrowing ObjectHeader, kind required: TarwinResourceKind) -> Bool {
    kind(of: header) == required
  }

  public mutating func remove(_ header: borrowing ObjectHeader) -> Bool {
    for i in slots.indices where slots[i].koid == header.koid {
      slots[i] = ResourceSlot()
      return true
    }
    return false
  }
}
