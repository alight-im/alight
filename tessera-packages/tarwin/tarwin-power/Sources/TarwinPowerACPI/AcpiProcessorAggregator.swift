import TarwinFirmware

// The ACPI processor aggregator device (ACPI 6.5 §8.5) is firmware's control
// point for configuration that applies to all processors. Its one defined
// object, `_PUR`, is how the platform asks OSPM to idle a number of logical
// processors without ejection processing, and the generic `_OST` surface is
// how OSPM reports the outcome back. This file preserves those exact shapes:
// evaluation validates the revision-one vocabulary, the status invocation
// encodes ACPI's exact three arguments, and Notify arithmetic classifies the
// one device-specific value. Which processors are idled, the topology order
// ACPI leaves to OSPM knowledge, interrupt retargeting and scheduler
// exclusion remain machine composition.

/// One ACPI000C processor aggregator device in namespace order.
public struct AcpiProcessorAggregator: Equatable, Sendable {
  public let node: AcpiNodeID
  /// Whether the device carries `_PUR`. The object is optional even though
  /// it is the device's one defined object, so presence is exact firmware
  /// evidence rather than an admission condition.
  public let hasUtilizationRequest: Bool

  public init(node: AcpiNodeID, hasUtilizationRequest: Bool) {
    self.node = node
    self.hasUtilizationRequest = hasUtilizationRequest
  }
}

/// Why processor-aggregator evidence could not be decoded or an operation
/// could not run.
public enum AcpiProcessorAggregatorFailure: UInt8, Equatable, Sendable, Error {
  /// Firmware evaluation failed or exceeded the interpreter budget.
  case evaluation = 1
  /// Package shape, revision, method shape or return shape violates ACPI's
  /// processor-aggregator or `_OST` vocabulary.
  case malformedAggregator = 2
  /// Caller-pinned scan output is too small.
  case capacity = 3
  /// A runtime operation named a node that is not a device or lacks the
  /// object.
  case absent = 4
}

/// What one processor-aggregator Notify means.
public enum AcpiProcessorAggregatorNotify: Equatable, Sendable {
  /// Notify 0x80: OSPM is to evaluate `_PUR` for the number of logical
  /// processors the platform wants idled.
  case utilizationRequest
  /// Any other notification value is outside ACPI's aggregator contract.
  case unsupported(UInt64)
}

/// Classify one processor-aggregator Notify. The node binding, `_PUR`
/// evaluation and the idling response are machine composition; this
/// arithmetic preserves only the exact device-specific value ACPI defines.
@_semantics("tarwin.context.any")
public func acpiProcessorAggregatorNotify(value: UInt64) -> AcpiProcessorAggregatorNotify {
  switch value {
  case 0x80: return .utilizationRequest
  default: return .unsupported(value)
  }
}

/// Scan processor aggregator devices in namespace order. Capacity publishes
/// nothing.
public func acpiProcessorAggregators<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  aggregators: UnsafeMutableBufferPointer<AcpiProcessorAggregator>
) -> Result<Int, AcpiProcessorAggregatorFailure> {
  var pending: [AcpiProcessorAggregator] = []
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    guard acpi.hardwareIdentifier(of: node, is: Array("ACPI000C".utf8)) else { continue }
    pending.append(
      AcpiProcessorAggregator(
        node: node, hasUtilizationRequest: acpi.ownObject(node, acpiName("_PUR")) != nil))
  }
  guard pending.count <= aggregators.count else { return .failure(.capacity) }
  for (index, row) in pending.enumerated() {
    aggregators.initializeElement(at: index, to: row)
  }
  return .success(pending.count)
}

/// Evaluate one aggregator's `_PUR` object.
///
/// The answer is the exact absolute count of logical processors the platform
/// wants idled: zero returns every processor to the active state, and a count
/// above what the machine can idle is valid firmware input rather than an
/// error, because ACPI enumerates machine-dependent reasons the request can
/// exceed the possible. Which processors are chosen and in what topology
/// order is machine composition.
public func acpiProcessorUtilizationRequest<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, aggregator node: AcpiNodeID
) -> Result<UInt32, AcpiProcessorAggregatorFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  guard let method = acpi.ownObject(node, acpiName("_PUR")) else { return .failure(.absent) }
  guard acpi.argumentCount(of: method) == 0 else { return .failure(.malformedAggregator) }
  switch acpi.evaluate(method) {
  case .failure: return .failure(.evaluation)
  case .success(let value):
    guard case .package(let package) = value, package.elements.count == 2,
      let revisionPlain = acpi.plain(package.elements[0]),
      let revision = acpiUInt32(revisionPlain),
      let countPlain = acpi.plain(package.elements[1]),
      let count = acpiUInt32(countPlain)
    else { return .failure(.malformedAggregator) }
    guard revision == 1 else { return .failure(.malformedAggregator) }
    return .success(count)
  }
}

/// The completion evidence `_OST` carries for a `_PUR` evaluation.
public enum AcpiProcessorIdleStatus: UInt32, Equatable, Sendable {
  /// OSPM idled the number of logical processors the status buffer counts.
  case success = 0
  /// No action was performed.
  case noAction = 1
}

/// Whether firmware's `_OST` object existed and completed.
public enum AcpiProcessorIdleStatusInvocation: Equatable, Sendable {
  /// `_OST` existed, received the exact three arguments and completed
  /// without a return value.
  case invoked
  /// `_OST` is absent. ACPI makes it optional, so the machine simply has no
  /// status surface to report on.
  case absent
}

/// Report the outcome of one `_PUR` evaluation through the aggregator's
/// `_OST` object when firmware provides it.
///
/// The arguments are ACPI's exact three: source event 0x80, the status code
/// and a four-byte buffer whose little-endian DWORD is the number of logical
/// processors now idled. A successful invocation is evidence that firmware
/// completed the method, not that the platform accepted the count.
public func acpiInvokeProcessorIdleStatus<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, aggregator node: AcpiNodeID,
  status: AcpiProcessorIdleStatus, idledProcessors: UInt32
) -> Result<AcpiProcessorIdleStatusInvocation, AcpiProcessorAggregatorFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  guard let method = acpi.ownObject(node, acpiName("_OST")) else { return .success(.absent) }
  guard acpi.argumentCount(of: method) == 3 else { return .failure(.malformedAggregator) }
  let idledBytes: [UInt8] = (0..<4).map { UInt8(idledProcessors >> (8 * $0) & 0xff) }
  switch acpi.evaluate(
    method,
    [
      .integer(0x80), .integer(UInt64(status.rawValue)), .buffer(AcpiBytes(idledBytes)),
    ])
  {
  case .failure: return .failure(.evaluation)
  case .success(.uninitialized): return .success(.invoked)
  case .success: return .failure(.malformedAggregator)
  }
}
