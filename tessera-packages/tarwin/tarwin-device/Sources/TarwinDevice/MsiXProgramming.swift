// MSI-X table programming and retirement sequencing for
// DeviceSlot.allocateVectors. The interrupt-remapping owner supplies the
// opaque message address/data and the platform supplies synchronous config and
// BAR accesses; this file owns the order that makes partial table programming
// safe: entries are written masked, verified masked, and only then is the
// function unmasked.

/// One kernel-selected MSI-X vector and the architecture's remapped message
/// for it. The message is deliberately opaque here: x64 interrupt-remapping,
/// Arm/RV64 interrupt translation and future controller formats do not share
/// one scalar layout. The controller owner must already have proven that the
/// pair routes this vector toward the driver process's CPUs.
public struct MsiXVectorAssignment: Equatable, Sendable {
  public let vector: UInt16
  public let messageAddress: UInt64
  public let messageData: UInt32

  public init?(vector: UInt16, messageAddress: UInt64, messageData: UInt32) {
    guard vector < 2048 else { return nil }
    self.vector = vector
    self.messageAddress = messageAddress
    self.messageData = messageData
  }

  /// The four little-endian double words of the MSI-X table entry, in the
  /// architected order address-low, address-high, data, control. Control is
  /// exactly one: masked, with every reserved bit zero. The entry is never
  /// published unmasked by this sequence; interrupt activation unmasks it
  /// through the port-bound interrupt path after the handle exists.
  public var maskedEntryWords: (UInt32, UInt32, UInt32, UInt32) {
    (
      UInt32(truncatingIfNeeded: messageAddress),
      UInt32(truncatingIfNeeded: messageAddress >> 32),
      messageData,
      1
    )
  }
}

/// Synchronous MSI-X config/BAR primitives. Every method is idempotent and
/// returns true only after the operation is known complete. False means the
/// answer is uncertain; the sequencer retries the same step rather than
/// advancing optimistically. Implementations serialize config access with the
/// hotplug/config lock and table access with the allocation owner.
public protocol MsiXTablePlatform: ~Copyable {
  /// Set MSI-X function mask (message-control bit 14), preserving every other
  /// architected bit. The bit must read back set before true is returned.
  mutating func setFunctionMask() -> Bool
  /// Write one complete entry with its masked-control word last. A partial
  /// failure is safe to retry because the entry never becomes unmasked here.
  mutating func writeMaskedEntry(
    table: MsiXBarStructure, assignment: MsiXVectorAssignment
  ) -> Bool
  /// Read back the complete entry and require exactly the assigned address,
  /// data and masked-control word. A mismatch is a hardware/racing-driver
  /// fault and is false, never a reason to skip verification.
  mutating func verifyMaskedEntry(
    table: MsiXBarStructure, assignment: MsiXVectorAssignment
  ) -> Bool
  /// Set MSI-X enable (bit 15) and clear function mask (bit 14), preserving
  /// other architected bits. The resulting state must read back before true.
  mutating func enableAndClearFunctionMask() -> Bool
  /// Mask one entry without disturbing its message words. Used before a
  /// vector batch is retired or replaced.
  mutating func maskEntry(table: MsiXBarStructure, vector: UInt16) -> Bool
  /// Verify one fully programmed entry's exact message and unmask it by
  /// writing control zero, as one serialized platform operation. True means
  /// the exact assignment read back unmasked; an already-unmasked exact entry
  /// is a successful idempotent retry, while a substituted message is not.
  mutating func unmaskEntry(table: MsiXBarStructure, assignment: MsiXVectorAssignment) -> Bool
}

public enum MsiXProgrammingPhase: Equatable, Sendable {
  case maskingFunction
  case writingEntry(Int)
  case verifyingEntry(Int)
  case enablingFunction
  case complete
}

private func validMsiXTable(_ capability: MsiXCapability) -> Bool {
  capability.tableSize != 0 && capability.tableSize <= 2048
    && capability.table.barIndex < 6 && capability.table.offset & 7 == 0
    && capability.table.bytes >= UInt64(capability.tableSize) * 16
}

/// One exact atomic vector-table programming batch. Input order is not the
/// hardware order: entries are written in ascending table-index order, which
/// makes retries and recordings deterministic. The batch changes no Swift
/// allocation state; `MsiXVectorAllocator` owns index lifetime, and the
/// controller owner owns interrupt-remapping lifetime.
public struct MsiXVectorProgramming: Equatable, Sendable {
  public let table: MsiXBarStructure
  public let assignments: [MsiXVectorAssignment]
  public private(set) var phase: MsiXProgrammingPhase = .maskingFunction

  public init?(capability: MsiXCapability, assignments: [MsiXVectorAssignment]) {
    guard validMsiXTable(capability),
      !assignments.isEmpty, assignments.count <= Int(capability.tableSize)
    else { return nil }
    var seen = Set<UInt16>()
    var ordered: [MsiXVectorAssignment] = []
    for assignment in assignments {
      guard assignment.vector < capability.tableSize,
        seen.insert(assignment.vector).inserted
      else { return nil }
      ordered.append(assignment)
    }
    ordered.sort { $0.vector < $1.vector }
    table = capability.table
    self.assignments = ordered
  }

  /// Advance as far as synchronously proven. False leaves the sequence at the
  /// first uncertain step with the function masked or with every written entry
  /// individually masked; no retry can expose an incompletely written vector.
  @discardableResult
  public mutating func advance<P: MsiXTablePlatform & ~Copyable>(
    platform: inout P
  ) -> Bool {
    while true {
      switch phase {
      case .maskingFunction:
        guard platform.setFunctionMask() else { return false }
        phase = .writingEntry(0)
      case .writingEntry(let index):
        guard index < assignments.count else { return false }
        guard platform.writeMaskedEntry(table: table, assignment: assignments[index])
        else { return false }
        phase = index + 1 == assignments.count ? .verifyingEntry(0) : .writingEntry(index + 1)
      case .verifyingEntry(let index):
        guard index < assignments.count else { return false }
        guard platform.verifyMaskedEntry(table: table, assignment: assignments[index])
        else { return false }
        phase = index + 1 == assignments.count ? .enablingFunction : .verifyingEntry(index + 1)
      case .enablingFunction:
        guard platform.enableAndClearFunctionMask() else { return false }
        phase = .complete
      case .complete:
        return true
      }
    }
  }
}

public enum MsiXEntryActivationPhase: Equatable, Sendable {
  case verifyingEntry
  case unmaskingEntry
  case complete
}

/// First activation of one programmed MSI-X vector. The programmed batch
/// leaves every entry masked. Before the bound interrupt can be unmasked,
/// prove that the table still carries the exact remapped message for that
/// vector; never unmask a stale or substituted entry. The platform's table
/// lock serializes this check-and-unmask sequence against kernel allocation
/// and retirement operations.
public struct MsiXEntryActivation: Equatable, Sendable {
  public let table: MsiXBarStructure
  public let assignment: MsiXVectorAssignment
  public private(set) var phase: MsiXEntryActivationPhase = .verifyingEntry

  public init?(capability: MsiXCapability, assignment: MsiXVectorAssignment) {
    guard validMsiXTable(capability), assignment.vector < capability.tableSize,
      capability.tableEntryOffset(assignment.vector) != nil
    else { return nil }
    table = capability.table
    self.assignment = assignment
  }

  /// Advance verification and unmasking as far as synchronously proven. A
  /// false answer never skips verification and never publishes a partially
  /// activated vector; retrying is idempotent because unmasking the same exact
  /// entry is idempotent.
  @discardableResult
  public mutating func advance<P: MsiXTablePlatform & ~Copyable>(
    platform: inout P
  ) -> Bool {
    while true {
      switch phase {
      case .verifyingEntry:
        guard platform.verifyMaskedEntry(table: table, assignment: assignment)
        else { return false }
        phase = .unmaskingEntry
      case .unmaskingEntry:
        guard platform.unmaskEntry(table: table, assignment: assignment)
        else { return false }
        phase = .complete
      case .complete:
        return true
      }
    }
  }
}

public enum MsiXRetirementPhase: Equatable, Sendable {
  case maskingFunction
  case maskingEntry(Int)
  case restoringFunction
  case complete
}

/// Mask an exact batch of MSI-X entries before interrupt-remapping messages
/// or vector indices are released. Message words are retained: they are
/// unreachable while masked, and overwriting them on the next allocation is
/// sufficient. Clearing them would add writes without closing a race because
/// the mask is the only delivery gate.
public struct MsiXVectorRetirement: Equatable, Sendable {
  public let table: MsiXBarStructure
  public let vectors: [UInt16]
  public private(set) var phase: MsiXRetirementPhase = .maskingFunction

  public init?(capability: MsiXCapability, vectors: [UInt16]) {
    guard validMsiXTable(capability),
      !vectors.isEmpty, vectors.count <= Int(capability.tableSize)
    else { return nil }
    var seen = Set<UInt16>()
    var ordered: [UInt16] = []
    for vector in vectors {
      guard vector < capability.tableSize, seen.insert(vector).inserted else { return nil }
      ordered.append(vector)
    }
    ordered.sort()
    table = capability.table
    self.vectors = ordered
  }

  /// Advance masking as far as synchronously proven. The function mask is
  /// cleared only after every batch entry is individually masked, so a driver
  /// using unrelated vectors regains delivery without exposing a retired one.
  @discardableResult
  public mutating func advance<P: MsiXTablePlatform & ~Copyable>(
    platform: inout P
  ) -> Bool {
    while true {
      switch phase {
      case .maskingFunction:
        guard platform.setFunctionMask() else { return false }
        phase = .maskingEntry(0)
      case .maskingEntry(let index):
        guard index < vectors.count else { return false }
        guard platform.maskEntry(table: table, vector: vectors[index]) else { return false }
        phase = index + 1 == vectors.count ? .restoringFunction : .maskingEntry(index + 1)
      case .restoringFunction:
        guard platform.enableAndClearFunctionMask() else { return false }
        phase = .complete
      case .complete:
        return true
      }
    }
  }
}
