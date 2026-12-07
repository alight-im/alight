// MSI configuration programming for DeviceSlot.allocateVectors. MSI has no
// per-vector table: one exact power-of-two batch shares one message address,
// and hardware derives vector numbers in the low message-data bits. This file
// owns the exact batch validation and the ordering that makes reprogramming
// safe: disable delivery, replace the complete message while disabled, verify
// it, mask the batch when the capability supports masking, then enable MSI.

/// The base message for one exact MSI allocation. `count` is both the number
/// of contiguous logical vectors and the architected power-of-two multiple-
/// message count. The low log2(count) data bits must be zero because the
/// function owns them for vector selection.
public struct MsiVectorAssignment: Equatable, Sendable {
  public let count: UInt16
  public let messageAddress: UInt64
  public let messageData: UInt16

  public init?(count: UInt16, messageAddress: UInt64, messageData: UInt16) {
    guard count != 0, count <= 32, count & (count - 1) == 0,
      messageAddress & 3 == 0,
      messageData & (count - 1) == 0
    else { return nil }
    self.count = count
    self.messageAddress = messageAddress
    self.messageData = messageData
  }

  /// The value encoded in Multiple Message Enable (control bits 6...4).
  public var multipleMessageExponent: UInt16 {
    UInt16(count.trailingZeroBitCount)
  }

  /// The per-vector mask bits belonging to this batch. MSI has at most 32
  /// vectors, so vector zero is mask bit zero and the mask fits exactly.
  public var allocationMask: UInt32 {
    count == 32 ? UInt32.max : (UInt32(1) << count) - 1
  }
}

/// Synchronous MSI configuration primitives. Every method is idempotent and
/// returns true only after the operation is known complete. False means the
/// answer is uncertain; the sequencer retries the same step. Implementations
/// serialize the function's configuration space with the hotplug/config lock.
public protocol MsiConfigPlatform: ~Copyable {
  /// Clear MSI enable (control bit zero) while preserving the rest of the
  /// architected control state. The cleared bit must read back before true.
  mutating func disableMsi(capability: MsiCapability) -> Bool
  /// Write the complete message address while MSI is disabled. A 32-bit
  /// capability must reject a nonzero high address; a 64-bit capability
  /// writes both halves as one serialized primitive.
  mutating func writeMessageAddress(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool
  /// Write exactly the base 16-bit message data while MSI is disabled.
  mutating func writeMessageData(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool
  /// Write the exact multiple-message-enable exponent while keeping MSI
  /// disabled. Capability bits are read-only hardware properties, never
  /// values this operation may change.
  mutating func writeMultipleMessageCount(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool
  /// Read back the exact address, base data and multiple-message count. The
  /// low vector-selection data bits are part of the comparison even though
  /// hardware owns them after delivery is enabled.
  mutating func verifyMessage(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool
  /// Set every per-vector mask bit in the exact allocation. This method is
  /// called only when the capability advertises per-vector masking.
  mutating func maskAllocatedVectors(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool
  /// Set MSI enable while preserving the verified multiple-message count.
  /// The enabled state and exact count must read back before true.
  mutating func enableMsi(
    capability: MsiCapability, assignment: MsiVectorAssignment
  ) -> Bool
  /// Verify the exact message and clear one allocation mask bit as one
  /// serialized platform operation. An already-unmasked exact vector is a
  /// successful idempotent retry; a substituted message is not.
  mutating func unmaskVector(
    capability: MsiCapability, assignment: MsiVectorAssignment, vector: UInt16
  ) -> Bool
}

extension MsiCapability {
  /// Offset of the MSI message-control word in conventional configuration
  /// space. The geometry validator bounds the sum inside the 256-byte
  /// conventional capability area before a platform uses it.
  public var controlOffset: UInt32 { offset + 2 }
  /// Offset of the low message-address dword.
  public var messageAddressLowOffset: UInt32 { offset + 4 }
  /// Offset of the high message-address dword, present only in the 64-bit
  /// capability layout.
  public var messageAddressHighOffset: UInt32? {
    uses64BitAddress ? offset + 8 : nil
  }
  /// Offset of the architected 16-bit message-data field in this layout.
  public var messageDataOffset: UInt32 {
    uses64BitAddress ? offset + 12 : offset + 8
  }

  /// Exact message-control content for one allocation state. Static
  /// capability bits — including the read-only multiple-message-capable
  /// encoding — are included so readback comparison is complete even though
  /// config writes to those read-only bits are ignored by hardware.
  /// Dynamic reserved bits are zero; no firmware or device state is inherited.
  public func controlValue(enabled: Bool, count: UInt16) -> UInt16? {
    guard validMsiCapability(self), supportsExactAllocation(count: count)
    else { return nil }
    var value = UInt16(count.trailingZeroBitCount) << 4
    value |= UInt16(capableVectorCount.trailingZeroBitCount) << 1
    if uses64BitAddress { value |= 0x80 }
    if perVectorMasking { value |= 0x100 }
    if enabled { value |= 1 }
    return value
  }
}

private func validMsiCapability(_ capability: MsiCapability) -> Bool {
  guard capability.offset >= 0x40, capability.offset <= 0xfe,
    capability.offset & 3 == 0,
    capability.capableVectorCount != 0, capability.capableVectorCount <= 32,
    capability.capableVectorCount & (capability.capableVectorCount - 1) == 0
  else { return false }
  let dataOffset = capability.uses64BitAddress ? capability.offset + 12 : capability.offset + 8
  var end = dataOffset + 2
  if capability.perVectorMasking {
    let expectedMask = capability.uses64BitAddress ? capability.offset + 16 : capability.offset + 12
    let expectedPending = capability.uses64BitAddress ? capability.offset + 20 : capability.offset + 16
    guard capability.maskOffset == expectedMask, capability.pendingOffset == expectedPending
    else { return false }
    end = expectedPending + 4
  } else {
    guard capability.maskOffset == nil, capability.pendingOffset == nil else { return false }
  }
  return end <= 0x100
}

private func validAssignment(
  _ capability: MsiCapability, _ assignment: MsiVectorAssignment
) -> Bool {
  validMsiCapability(capability)
    && capability.supportsExactAllocation(count: assignment.count)
    && (capability.uses64BitAddress || assignment.messageAddress <= 0xffff_ffff)
}

public enum MsiProgrammingPhase: Equatable, Sendable {
  case disabling
  case writingAddress
  case writingData
  case selectingCount
  case verifyingMessage
  case maskingVectors
  case enabling
  case complete
}

/// Program one exact MSI allocation. MSI permits only one multiple-message
/// configuration per function, so this object represents the whole allocation,
/// not one independently reusable vector table entry.
public struct MsiVectorProgramming: Equatable, Sendable {
  public let capability: MsiCapability
  public let assignment: MsiVectorAssignment
  public private(set) var phase: MsiProgrammingPhase = .disabling

  public init?(capability: MsiCapability, assignment: MsiVectorAssignment) {
    guard validAssignment(capability, assignment) else { return nil }
    self.capability = capability
    self.assignment = assignment
  }

  /// Advance as far as synchronously proven. False leaves MSI disabled or
  /// leaves every allocated vector masked, never publishing a partially
  /// written message.
  @discardableResult
  public mutating func advance<P: MsiConfigPlatform & ~Copyable>(
    platform: inout P
  ) -> Bool {
    while true {
      switch phase {
      case .disabling:
        guard platform.disableMsi(capability: capability) else { return false }
        phase = .writingAddress
      case .writingAddress:
        guard platform.writeMessageAddress(capability: capability, assignment: assignment)
        else { return false }
        phase = .writingData
      case .writingData:
        guard platform.writeMessageData(capability: capability, assignment: assignment)
        else { return false }
        phase = .selectingCount
      case .selectingCount:
        guard platform.writeMultipleMessageCount(capability: capability, assignment: assignment)
        else { return false }
        phase = .verifyingMessage
      case .verifyingMessage:
        guard platform.verifyMessage(capability: capability, assignment: assignment)
        else { return false }
        phase = capability.perVectorMasking ? .maskingVectors : .enabling
      case .maskingVectors:
        guard platform.maskAllocatedVectors(capability: capability, assignment: assignment)
        else { return false }
        phase = .enabling
      case .enabling:
        guard platform.enableMsi(capability: capability, assignment: assignment)
        else { return false }
        phase = .complete
      case .complete:
        return true
      }
    }
  }
}

public enum MsiVectorActivationPhase: Equatable, Sendable {
  case verifyingMessage
  case unmaskingVector
  case complete
}

/// First activation of one MSI vector. Without per-vector masking, enabling
/// MSI is the only hardware delivery gate and activation is already complete;
/// correct device ordering is that the driver binds its port before causing
/// device interrupt traffic. With per-vector masking, prove the exact base
/// message before clearing the vector's mask bit.
public struct MsiVectorActivation: Equatable, Sendable {
  public let capability: MsiCapability
  public let assignment: MsiVectorAssignment
  public let vector: UInt16
  public private(set) var phase: MsiVectorActivationPhase

  public init?(
    capability: MsiCapability, assignment: MsiVectorAssignment, vector: UInt16
  ) {
    guard validAssignment(capability, assignment), vector < assignment.count else { return nil }
    self.capability = capability
    self.assignment = assignment
    self.vector = vector
    phase = capability.perVectorMasking ? .verifyingMessage : .complete
  }

  /// Advance verification and unmasking as far as synchronously proven.
  /// Retrying the same object after uncertainty never skips verification and
  /// is idempotent when the exact vector was already unmasked.
  @discardableResult
  public mutating func advance<P: MsiConfigPlatform & ~Copyable>(
    platform: inout P
  ) -> Bool {
    while true {
      switch phase {
      case .verifyingMessage:
        guard platform.verifyMessage(capability: capability, assignment: assignment)
        else { return false }
        phase = .unmaskingVector
      case .unmaskingVector:
        guard platform.unmaskVector(
          capability: capability, assignment: assignment, vector: vector)
        else { return false }
        phase = .complete
      case .complete:
        return true
      }
    }
  }
}

public enum MsiRetirementPhase: Equatable, Sendable {
  case disabling
  case maskingVectors
  case complete
}

/// Retire the whole MSI allocation. Unlike MSI-X there is no independently
/// live batch to re-enable: MSI has one function-wide multiple-message
/// configuration. The message is retained but disabled (and masked when the
/// hardware has mask bits) until a complete replacement is programmed.
public struct MsiVectorRetirement: Equatable, Sendable {
  public let capability: MsiCapability
  public let assignment: MsiVectorAssignment
  public private(set) var phase: MsiRetirementPhase = .disabling

  public init?(capability: MsiCapability, assignment: MsiVectorAssignment) {
    guard validAssignment(capability, assignment) else { return nil }
    self.capability = capability
    self.assignment = assignment
  }

  @discardableResult
  public mutating func advance<P: MsiConfigPlatform & ~Copyable>(
    platform: inout P
  ) -> Bool {
    while true {
      switch phase {
      case .disabling:
        guard platform.disableMsi(capability: capability) else { return false }
        phase = capability.perVectorMasking ? .maskingVectors : .complete
      case .maskingVectors:
        guard platform.maskAllocatedVectors(capability: capability, assignment: assignment)
        else { return false }
        phase = .complete
      case .complete:
        return true
      }
    }
  }
}
