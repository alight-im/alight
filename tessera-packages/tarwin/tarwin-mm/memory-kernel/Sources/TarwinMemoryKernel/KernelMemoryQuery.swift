import TarwinMM

// The memory space's own range query (decision MM-259). `Memory.query` is a
// call a process makes on an address it can name, copying a fixed wire record
// into user memory; the kernel subsystems that build, inspect or roll back a
// process address space own no such call and no user destination. They still
// need exactly the same serialized answer — whether an address is a mapping
// or reservation, which object and object offset the mapping names, and how
// much of its backing is committed — because layout validation made beside
// the memory owner would otherwise race the mapping, protection, commit and
// object-ownership state it inspects.

/// The mapping half of a composition range query. This is the typed form of
/// `Memory.query`'s mapping record, with the memory owner's exact object
/// handle in place of a user handle: the handle is identity and composition
/// evidence only, never a new ownership reference. `objectKoid` is the
/// user-visible kernel object identity `Memory.query` would report, or zero
/// for composition-owned internal memory with no process-visible source.
public struct KernelMemoryMappingQuery: Equatable, Sendable {
  public let base: UInt64
  public let size: UInt64
  public let objectOffset: UInt64
  public let protection: MemoryProtection
  public let options: UInt32
  public let object: MemoryObjectHandle
  public let objectKoid: UInt64
  public let committedBytes: UInt64
  public let readRight: Bool
  public let writeRight: Bool
  public let executeRight: Bool

  public init(
    base: UInt64, size: UInt64, objectOffset: UInt64,
    protection: MemoryProtection, options: UInt32,
    object: MemoryObjectHandle, objectKoid: UInt64, committedBytes: UInt64,
    readRight: Bool, writeRight: Bool, executeRight: Bool
  ) {
    self.base = base
    self.size = size
    self.objectOffset = objectOffset
    self.protection = protection
    self.options = options
    self.object = object
    self.objectKoid = objectKoid
    self.committedBytes = committedBytes
    self.readRight = readRight
    self.writeRight = writeRight
    self.executeRight = executeRight
  }
}

/// What one address of a live address space is. Mapping evidence wins over
/// reservation evidence exactly as `Memory.query` answers it: a fixed
/// reservation can span addresses its later mappings occupy, and only the
/// mapping record carries object backing for those addresses.
public enum KernelMemoryRangeQuery: Equatable, Sendable {
  case mapping(KernelMemoryMappingQuery)
  case reservation(base: UInt64, size: UInt64)
}

extension KernelMemorySpace {
  /// Query the mapping or reservation containing `address` in the live
  /// address space `map` names (decision MM-259), for a kernel subsystem
  /// that owns no Memory call of its own. The contract is `Memory.query`'s
  /// own lookup minus its caller mechanics: there is no user output pointer
  /// to validate or copy through, and no fixed wire-format capacity. A
  /// mapping containing the address answers its exact base, size,
  /// protection, mapping options and protection-right ceilings, object,
  /// in-object offset and committed backing bytes; when no mapping
  /// contains it, a reservation containing it answers the reservation's
  /// exact interval. The lookup is read-only: it materializes no backing,
  /// publishes no translation and changes no footprint or object ownership.
  ///
  /// This is the one path composition code may inspect live user ranges
  /// through. Reading `UserAddressSpace` beside the memory space would
  /// race the serialized map, protect, commit, unmap and object-retirement
  /// operations whose state makes the answer meaningful, and reaching into
  /// the object space separately could pair mapping metadata with object
  /// state from a different serialized instant.
  ///
  /// The outer nil is a caller that may not sleep. The inner nil means
  /// `map` names no live address space or the address is neither mapped
  /// nor reserved there; composition code that must distinguish those two
  /// composition errors can validate the space name before querying. The
  /// returned object handle does not transfer ownership: objects installed
  /// by `mapObject` remain mapping-owned, and objects created through a
  /// process-visible Memory handle remain owned by that handle and its
  /// mappings under the memory composition's ordinary rules.
  // Invariant: the memory lock makes the address-space slot, mapping and
  // reservation indexes, object state and internal query identity one
  // serialized snapshot, as for every memory-space operation.
  @_semantics("tarwin.context.sleepable")
  public func queryRange(at address: UInt64, in map: UInt64) -> KernelMemoryRangeQuery?? {
    return serialized {
      guard let slot = slot(ofAddressSpace: map) else { return nil }
      if let info = withAddressSpace(slot, { $0.queryMapping(address) }) {
        let pageSize = UInt64(memory.objects.pageSize)
        let firstPage = Int(info.objectOffset / pageSize)
        let pageCount = Int(info.size / pageSize)
        let committed = memory.objects.committedBytes(
          info.object, pageRange: firstPage..<(firstPage + pageCount)) ?? 0
        return .mapping(
          KernelMemoryMappingQuery(
            base: info.base, size: info.size, objectOffset: info.objectOffset,
            protection: info.protection, options: info.options,
            object: info.object,
            objectKoid: memory.queryKoid(forObject: info.object) ?? 0,
            committedBytes: committed,
            readRight: info.readRight, writeRight: info.writeRight,
            executeRight: info.executeRight))
      }
      if let reservation = withAddressSpace(slot, { $0.queryReservation(address) }) {
        return .reservation(base: reservation.base, size: reservation.size)
      }
      return nil
    }
  }
}
