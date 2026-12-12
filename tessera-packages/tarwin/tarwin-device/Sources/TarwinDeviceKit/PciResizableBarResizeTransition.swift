import TarwinDevice

// PCI-family composition of one Resizable BAR resize decision
// (DeviceKit.md section 10.1). TarwinDevice owns the exact control-register
// transaction; this adapter supplies the trusted enumeration facts and
// platform aperture policy so a composition cannot restate a different BAR
// index, support vector or enumeration-only predicate at the write. The
// adapter still does not calculate upstream apertures, reprogram BAR bases
// or rescan buses: those are effects of the PCI resource owner around this
// serialized transition.

/// The answer of applying one resizable-BAR policy decision. Byte counts in
/// `complete` and `alreadyLargest` are the exact sizes selected by the policy
/// decision, not bytes decoded again after the write.
public enum PciResizableBarResizeTransitionAnswer: Equatable, Sendable {
  /// The selected size write completed and read back exactly.
  case complete(bytes: UInt64)
  /// The largest platform-admitted supported size already occupied the BAR
  /// in trusted enumeration evidence; no write was needed.
  case alreadyLargest(bytes: UInt64)
  /// No resize is policy-valid: the platform aperture admits no supported
  /// size, or enumeration ownership has already ended. No write was made.
  case unchanged
  /// The write completed but exact readback did not prove the target. The
  /// same operation is idempotently retryable.
  case uncertain(offset: UInt32)
  /// A configuration transaction did not complete.
  case transactionFault(offset: UInt32)
  /// Live control evidence no longer has the shape enumeration validated.
  case malformedControl(offset: UInt32, rawValue: UInt32)
  /// The register machine contradicted the decision it was constructed
  /// from. This is machinery fault evidence rather than a new policy choice.
  case fault
}

/// One serialized resize transition for one entry of one function. The
/// decision and the programmer share the same immutable capability facts;
/// the mutable control dword is reread only inside `PciResizableBarProgrammer`
/// immediately before mutation.
public struct PciResizableBarResizeTransition<Access: PciResizableBarConfigAccess & ~Copyable>: ~Copyable {
  public var programmer: PciResizableBarProgrammer<Access>
  public let decision: PciResizableBarDecision

  /// Construct the transition for `barIndex`, or nil when trusted facts do
  /// not contain that exact BAR. A missing BAR is caller error here rather
  /// than permission to choose another entry.
  public init?(
    access: consuming Access, facts: PciResizableBarCapabilityFacts,
    barIndex: UInt8, platformMaximumBytes: UInt64, duringEnumeration: Bool
  ) {
    guard facts.entries.entry(forBar: barIndex) != nil else { return nil }
    let configuration = facts.virtualFunctions
      ? PciResizableBarConfigurationFacts(capability: nil, vfCapability: facts)
      : PciResizableBarConfigurationFacts(capability: facts)
    decision = facts.virtualFunctions
      ? pciVfResizableBarDecision(
        facts: configuration, barIndex: barIndex,
        platformMaximumBytes: platformMaximumBytes,
        duringEnumeration: duringEnumeration)
      : pciResizableBarDecision(
        facts: configuration, barIndex: barIndex,
        platformMaximumBytes: platformMaximumBytes,
        duringEnumeration: duringEnumeration)
    programmer = PciResizableBarProgrammer(access: access, facts: facts)
  }

  /// Apply the constructor's decision once. A retry after an uncertain or
  /// faulted register result is the same idempotent operation because the
  /// programmer targets an exact size encoding rather than toggling state.
  @discardableResult
  public mutating func apply() -> PciResizableBarResizeTransitionAnswer {
    switch decision {
    case .alreadyLargest(let bytes):
      return .alreadyLargest(bytes: bytes)
    case .leaveUnchanged:
      return .unchanged
    case .resize(let barIndex, let encoding, let bytes):
      switch programmer.resize(barIndex: barIndex, encoding: encoding) {
      case .complete:
        return .complete(bytes: bytes)
      case .uncertain(let offset):
        return .uncertain(offset: offset)
      case .transactionFault(let offset):
        return .transactionFault(offset: offset)
      case .malformedControl(let offset, let rawValue):
        return .malformedControl(offset: offset, rawValue: rawValue)
      case .unsupportedEncoding, .unknownBar:
        return .fault
      }
    }
  }
}
