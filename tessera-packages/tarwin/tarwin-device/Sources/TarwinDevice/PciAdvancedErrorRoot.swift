// PCI Express Advanced Error Reporting root-error ownership (DeviceKit.md
// section 10.1). A Root Port or Root Complex Event Collector receives error
// messages from downstream functions; these types own the architected root
// command, status and source-identification registers without turning them
// into endpoint error policy. The PCI-family shell still owns interrupt
// controller wiring and the topology lookup that sends each requester ID to
// that function's serialized endpoint service.

/// The architected root-error command bits. Every other bit is reserved: a
/// raw driver or shell must not use read/modify/write recycling to carry
/// unknown control state through a Tarwin-mediated interrupt transition.
public struct PciAdvancedErrorRootCommand: OptionSet, Equatable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  /// Generate an interrupt when an ERR_COR message is received.
  public static let correctableReporting = PciAdvancedErrorRootCommand(rawValue: 1 << 0)
  /// Generate an interrupt when an ERR_NONFATAL message is received.
  public static let nonfatalReporting = PciAdvancedErrorRootCommand(rawValue: 1 << 1)
  /// Generate an interrupt when an ERR_FATAL message is received.
  public static let fatalReporting = PciAdvancedErrorRootCommand(rawValue: 1 << 2)

  public static let validBits: UInt32 = 0x0000_0007
  public static let all = PciAdvancedErrorRootCommand(rawValue: validBits)

  public static func validated(_ rawValue: UInt32) -> PciAdvancedErrorRootCommand? {
    rawValue & ~validBits == 0 ? PciAdvancedErrorRootCommand(rawValue: rawValue) : nil
  }
}

/// One validated root-error status dword. Bits 0...6 are RW1C evidence;
/// bits 27...31 carry the Advanced Error Interrupt Message Number. Bits
/// 7...26 are reserved and reject the whole sample fail-closed.
public struct PciAdvancedErrorRootStatus: Equatable, Sendable {
  public static let rw1cBits: UInt32 = 0x0000_007f
  public static let validBits: UInt32 = 0xf800_007f

  public let rawValue: UInt32

  public init?(rawValue: UInt32) {
    guard rawValue & ~Self.validBits == 0 else { return nil }
    self.rawValue = rawValue
  }

  public var correctableReceived: Bool { rawValue & (1 << 0) != 0 }
  public var multipleCorrectableReceived: Bool { rawValue & (1 << 1) != 0 }
  public var uncorrectableReceived: Bool { rawValue & (1 << 2) != 0 }
  public var multipleUncorrectableReceived: Bool { rawValue & (1 << 3) != 0 }
  public var firstUncorrectableFatal: Bool { rawValue & (1 << 4) != 0 }
  public var nonfatalMessagesReceived: Bool { rawValue & (1 << 5) != 0 }
  public var fatalMessagesReceived: Bool { rawValue & (1 << 6) != 0 }

  /// The Advanced Error Interrupt Message Number hardware associates with
  /// this root-error interrupt source. It is evidence for interrupt routing,
  /// never a count of error messages.
  public var interruptMessageNumber: UInt8 {
    UInt8((rawValue >> 27) & 0x1f)
  }

  /// Whether any RW1C error evidence is present. This is wider than routing:
  /// a prior owner can have cleared a reception bit while leaving severity
  /// residue behind, and the root owner still must acknowledge that residue.
  public var hasErrorEvidence: Bool {
    rawValue & Self.rw1cBits != 0
  }

  /// Exactly the RW1C bits in this capture. The read-only interrupt message
  /// number is never written back as part of acknowledgement.
  public var acknowledgementBits: UInt32 {
    rawValue & Self.rw1cBits
  }
}

/// The root Error Source Identification register split into its two
/// architected requester-ID halves. A half is meaningful only while the
/// matching reception bit is present in the accompanying status sample; the
/// value type preserves both halves exactly rather than inventing validity
/// or comparing them with topology state.
public struct PciAdvancedErrorRootSource: Equatable, Sendable {
  public let correctableRequesterID: UInt16
  public let uncorrectableRequesterID: UInt16

  public init(rawValue: UInt32) {
    correctableRequesterID = UInt16(rawValue & 0xffff)
    uncorrectableRequesterID = UInt16(rawValue >> 16)
  }
}

/// Correctable evidence captured from one root-error interrupt sample.
public struct PciAdvancedErrorRootCorrectableEvent: Equatable, Sendable {
  public let requesterID: UInt16
  public let multiple: Bool

  public init(requesterID: UInt16, multiple: Bool) {
    self.requesterID = requesterID
    self.multiple = multiple
  }
}

/// Uncorrectable evidence captured from one root-error interrupt sample.
/// Fatal and nonfatal message-received bits are both preserved: they are
/// independent architectural evidence, and folding one away would make a
/// mixed burst indistinguishable from a single-message interrupt.
public struct PciAdvancedErrorRootUncorrectableEvent: Equatable, Sendable {
  public let requesterID: UInt16
  public let multiple: Bool
  public let firstFatal: Bool
  public let nonfatalMessagesReceived: Bool
  public let fatalMessagesReceived: Bool

  public init(
    requesterID: UInt16, multiple: Bool, firstFatal: Bool,
    nonfatalMessagesReceived: Bool, fatalMessagesReceived: Bool
  ) {
    self.requesterID = requesterID
    self.multiple = multiple
    self.firstFatal = firstFatal
    self.nonfatalMessagesReceived = nonfatalMessagesReceived
    self.fatalMessagesReceived = fatalMessagesReceived
  }
}

/// One exact root-error capture. Correctable evidence is ordered before
/// uncorrectable evidence by the architecture's error-message handling rule;
/// both may exist in the same capture. Acknowledgement is bounded to this
/// capture so messages hardware receives afterwards remain owned by a later
/// interrupt sample.
public struct PciAdvancedErrorRootSample: Equatable, Sendable {
  public let status: PciAdvancedErrorRootStatus
  public let source: PciAdvancedErrorRootSource
  public let correctable: PciAdvancedErrorRootCorrectableEvent?
  public let uncorrectable: PciAdvancedErrorRootUncorrectableEvent?

  /// Construct one capture. Nil means either malformed status or no RW1C
  /// evidence at all. A non-nil sample need not produce a routable event:
  /// multiplicity or severity residue can remain after another owner's
  /// partial clear, and it is still exact root-owned evidence to acknowledge.
  public init?(statusRawValue: UInt32, sourceRawValue: UInt32) {
    guard let status = PciAdvancedErrorRootStatus(rawValue: statusRawValue),
      status.hasErrorEvidence
    else { return nil }
    let source = PciAdvancedErrorRootSource(rawValue: sourceRawValue)
    self.status = status
    self.source = source
    correctable = status.correctableReceived
      ? PciAdvancedErrorRootCorrectableEvent(
        requesterID: source.correctableRequesterID,
        multiple: status.multipleCorrectableReceived)
      : nil
    uncorrectable = status.uncorrectableReceived
      ? PciAdvancedErrorRootUncorrectableEvent(
        requesterID: source.uncorrectableRequesterID,
        multiple: status.multipleUncorrectableReceived,
        firstFatal: status.firstUncorrectableFatal,
        nonfatalMessagesReceived: status.nonfatalMessagesReceived,
        fatalMessagesReceived: status.fatalMessagesReceived)
      : nil
  }

  public var interruptMessageNumber: UInt8 {
    status.interruptMessageNumber
  }
}

/// The result of replacing the root-error command. An invalid command is
/// refused before any configuration write rather than being masked into a
/// different interrupt policy.
public enum PciAdvancedErrorRootCommandWrite: Equatable, Sendable {
  case complete
  case invalidCommand(rawValue: UInt32)
  case transactionFault(offset: UInt32)
}

/// Root-error acknowledgement, with the same ownership rule as endpoint AER:
/// exact captured RW1C bits only, never an all-ones clear and never the
/// read-only interrupt message number.
public enum PciAdvancedErrorRootAcknowledgement: Equatable, Sendable {
  case complete
  case uncertain(offset: UInt32)
  case transactionFault(offset: UInt32)
  case malformedStatus(offset: UInt32, rawValue: UInt32)
}

/// Serialized root-error register access for one Root Port or Root Complex
/// Event Collector. Construction requires enumeration's trusted root-error
/// evidence as well as the AER capability offset; no interrupt-time
/// capability-list scan exists and endpoint facts cannot construct the
/// machine even if the same offsets happen to answer.
public struct PciAdvancedErrorRootReporter<Access: PciAdvancedErrorConfigAccess & ~Copyable>: ~Copyable {
  public var access: Access
  public let capability: PciAdvancedErrorCapabilityFacts
  public let rootCommandOffset: UInt32
  public let rootStatusOffset: UInt32
  public let errorSourceOffset: UInt32

  public init?(access: consuming Access, capability: PciAdvancedErrorCapabilityFacts) {
    // Root error registers extend through capability offset + 0x37. The
    // endpoint-only discovery bound is looser, so the root machine proves
    // its own register block cannot run outside the 4 KiB configuration
    // space before publishing fixed offsets.
    guard capability.rootErrorRegisters, capability.offset <= 0xfc8 else { return nil }
    self.access = access
    self.capability = capability
    rootCommandOffset = capability.offset + 0x2c
    rootStatusOffset = capability.offset + 0x30
    errorSourceOffset = capability.offset + 0x34
  }

  public init?(
    access: consuming Access, facts: PciAdvancedErrorConfigurationFacts
  ) {
    guard let capability = facts.capability else { return nil }
    self.init(access: access, capability: capability)
  }

  /// Read the root-error command. Reserved bits reject the hardware state:
  /// Tarwin does not preserve unknown control bits through interrupt
  /// masking because doing so would make a later write device-defined.
  public mutating func readCommand()
    -> Result<PciAdvancedErrorRootCommand, PciAdvancedErrorSamplingFailure>
  {
    guard let rawValue = access.read32(rootCommandOffset) else {
      return .failure(.readFailed(offset: rootCommandOffset))
    }
    guard let command = PciAdvancedErrorRootCommand.validated(rawValue) else {
      return .failure(.malformedRegister(offset: rootCommandOffset, rawValue: rawValue))
    }
    return .success(command)
  }

  /// Replace the root-error command with an exact validated value. Reserved
  /// input bits are rejected before any write rather than silently masked;
  /// a completed synchronous mediated transaction is exact hardware ownership.
  /// Interrupt controller delivery remains the shell's wiring.
  @discardableResult
  public mutating func writeCommand(
    _ command: PciAdvancedErrorRootCommand
  ) -> PciAdvancedErrorRootCommandWrite {
    guard command.rawValue & ~PciAdvancedErrorRootCommand.validBits == 0 else {
      return .invalidCommand(rawValue: command.rawValue)
    }
    guard access.write32(rootCommandOffset, command.rawValue) else {
      return .transactionFault(offset: rootCommandOffset)
    }
    return .complete
  }

  /// Sample status first and source identification second, the order in
  /// which the capture must be taken before acknowledgement. No sample
  /// exists when no RW1C evidence bit is set; a spurious interrupt is
  /// therefore exact empty evidence rather than a guessed requester zero.
  public mutating func sample()
    -> Result<PciAdvancedErrorRootSample?, PciAdvancedErrorSamplingFailure>
  {
    guard let statusRawValue = access.read32(rootStatusOffset) else {
      return .failure(.readFailed(offset: rootStatusOffset))
    }
    guard PciAdvancedErrorRootStatus(rawValue: statusRawValue) != nil else {
      return .failure(
        .malformedRegister(offset: rootStatusOffset, rawValue: statusRawValue))
    }
    guard let sourceRawValue = access.read32(errorSourceOffset) else {
      return .failure(.readFailed(offset: errorSourceOffset))
    }
    return .success(
      PciAdvancedErrorRootSample(
        statusRawValue: statusRawValue, sourceRawValue: sourceRawValue))
  }

  /// Acknowledge exactly the RW1C bits captured in `sample`. The readback
  /// validates reserved bits and compares only those captured bits: newly
  /// latched uncaptured errors stay set for a later sample, while recurring
  /// captured evidence makes the acknowledgement uncertain rather than being
  /// folded into an event the shell never routed.
  public mutating func acknowledge(
    sample: PciAdvancedErrorRootSample
  ) -> PciAdvancedErrorRootAcknowledgement {
    let bits = sample.status.acknowledgementBits
    guard bits != 0 else { return .complete }
    guard access.write32(rootStatusOffset, bits) else {
      return .transactionFault(offset: rootStatusOffset)
    }
    guard let readback = access.read32(rootStatusOffset) else {
      return .transactionFault(offset: rootStatusOffset)
    }
    guard PciAdvancedErrorRootStatus(rawValue: readback) != nil else {
      return .malformedStatus(offset: rootStatusOffset, rawValue: readback)
    }
    return readback & bits == 0 ? .complete : .uncertain(offset: rootStatusOffset)
  }
}
