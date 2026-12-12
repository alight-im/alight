import TarwinFirmware

// ACPI power-source evidence (Tarwin §26.5's supply input). A power source is
// not merely "AC present": `_PIF` carries redundancy and sharing topology plus
// rated power and identity strings, `_PCL` names the powered consumers and
// `_PRL` names peers in one redundancy group. `_PSR` is the separate mutable
// online state. This reader preserves those exact facts for policy rather
// than reducing them to one boolean.

/// Static and topology evidence for one ACPI power-source device.
///
/// Power values are exact milliwatt DWORDs; `0xffffffff` is ACPI's unavailable
/// marker. The three identifying strings are byte slices in the flat
/// caller-pinned string output without ASCIIZ terminators. Consumer and
/// redundancy references are in firmware order in the corresponding flat
/// reference output.
public struct AcpiPowerSource: Equatable, Sendable {
  public static let unavailablePower: UInt32 = 0xffff_ffff

  public let node: AcpiNodeID
  /// `_PIF` state bits when `_PIF` exists; zero when it does not.
  public let stateBits: UInt32
  public let maximumOutputMilliwatts: UInt32?
  public let maximumInputMilliwatts: UInt32?
  public let modelStart: Int
  public let modelCount: Int
  public let serialStart: Int
  public let serialCount: Int
  public let oemStart: Int
  public let oemCount: Int
  public let consumerStart: Int
  public let consumerCount: Int
  public let redundancyStart: Int
  public let redundancyCount: Int

  public init(
    node: AcpiNodeID, stateBits: UInt32, maximumOutputMilliwatts: UInt32?,
    maximumInputMilliwatts: UInt32?, modelStart: Int, modelCount: Int,
    serialStart: Int, serialCount: Int, oemStart: Int, oemCount: Int,
    consumerStart: Int, consumerCount: Int, redundancyStart: Int, redundancyCount: Int
  ) {
    self.node = node
    self.stateBits = stateBits
    self.maximumOutputMilliwatts = maximumOutputMilliwatts
    self.maximumInputMilliwatts = maximumInputMilliwatts
    self.modelStart = modelStart
    self.modelCount = modelCount
    self.serialStart = serialStart
    self.serialCount = serialCount
    self.oemStart = oemStart
    self.oemCount = oemCount
    self.consumerStart = consumerStart
    self.consumerCount = consumerCount
    self.redundancyStart = redundancyStart
    self.redundancyCount = redundancyCount
  }

  public var redundant: Bool { stateBits & 1 != 0 }
  public var sharedAcrossMachines: Bool { stateBits & 2 != 0 }
  public var outputIsUnavailable: Bool { maximumOutputMilliwatts == Self.unavailablePower }
  public var inputIsUnavailable: Bool { maximumInputMilliwatts == Self.unavailablePower }
}

/// How much caller-pinned output `acpiPowerSources` filled.
public struct AcpiPowerSourceTables: Equatable, Sendable {
  public let sourceCount: Int
  public let stringByteCount: Int
  public let consumerReferenceCount: Int
  public let redundancyReferenceCount: Int

  public init(
    sourceCount: Int, stringByteCount: Int, consumerReferenceCount: Int,
    redundancyReferenceCount: Int
  ) {
    self.sourceCount = sourceCount
    self.stringByteCount = stringByteCount
    self.consumerReferenceCount = consumerReferenceCount
    self.redundancyReferenceCount = redundancyReferenceCount
  }
}

/// Why ACPI power-source evidence could not be read.
public enum AcpiPowerSourceFailure: UInt8, Equatable, Sendable, Error {
  case evaluation = 1
  case malformedPowerSource = 2
  case capacity = 3
  case absent = 4
  /// The caller asked for a control input outside the range ACPI defines,
  /// so no firmware method was invoked.
  case invalidInput = 5
}

private struct PendingPowerSource {
  let node: AcpiNodeID
  var stateBits: UInt32 = 0
  var output: UInt32?
  var input: UInt32?
  var strings: [[UInt8]] = []
  var consumers: [AcpiNodeID] = []
  var redundancy: [AcpiNodeID] = []
}

private func acpiPowerSourceValue<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID, name: [UInt8]
) -> Result<AcpiValue?, AcpiPowerSourceFailure> {
  switch acpi.ownValue(node, name) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value): return .success(value)
  }
}

private func acpiPowerSourceInteger<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> UInt32? {
  guard let plain = acpi.plain(value) else { return nil }
  return acpiUInt32(plain)
}

private func acpiPowerSourceString<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> [UInt8]? {
  guard let plain = acpi.plain(value), case .string(let text) = plain, !text.bytes.contains(0)
  else { return nil }
  return text.bytes
}

private func acpiPowerSourceReference<Host: AcpiHost>(
  _ value: AcpiValue, in acpi: inout AcpiInterpreter<Host>
) -> AcpiNodeID? {
  guard case .reference(let reference) = value else { return nil }
  switch reference {
  case .node(let node): return acpi.path(of: node) == nil ? nil : node
  case .unresolved(let path, let scope): return acpi.acpiResolveEncodedName(path.bytes, from: scope)
  case .local(_, _), .argument(_, _), .element(_, _), .byte(_, _): return nil
  }
}

private func acpiPowerSourceInformation<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, into row: inout PendingPowerSource, value: AcpiValue
) -> Bool {
  guard case .package(let package) = value, package.elements.count == 6,
    let state = acpiPowerSourceInteger(&acpi, package.elements[0]), state & ~UInt32(3) == 0,
    let output = acpiPowerSourceInteger(&acpi, package.elements[1]),
    let input = acpiPowerSourceInteger(&acpi, package.elements[2])
  else { return false }
  row.stateBits = state
  row.output = output
  row.input = input
  for index in 3..<6 {
    guard let text = acpiPowerSourceString(&acpi, package.elements[index]) else { return false }
    row.strings.append(text)
  }
  return true
}

private func acpiPowerSourceReferences<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, value: AcpiValue, powerSourcesOnly: Bool
) -> [AcpiNodeID]? {
  guard case .package(let package) = value else { return nil }
  var references: [AcpiNodeID] = []
  references.reserveCapacity(package.elements.count)
  for element in package.elements {
    guard let node = acpiPowerSourceReference(element, in: &acpi),
      let kind = acpi.kind(of: node)
    else { return nil }
    if powerSourcesOnly {
      guard kind == .device, acpi.ownObject(node, acpiName("_PSR")) != nil else { return nil }
    } else {
      guard kind == .device || kind == .scope else { return nil }
    }
    references.append(node)
  }
  return references
}

private func acpiPendingPowerSource<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<PendingPowerSource?, AcpiPowerSourceFailure> {
  let information: AcpiValue?
  switch acpiPowerSourceValue(&acpi, device: node, name: acpiName("_PIF")) {
  case .success(let value): information = value
  case .failure(let failure): return .failure(failure)
  }
  let consumers: AcpiValue?
  switch acpiPowerSourceValue(&acpi, device: node, name: acpiName("_PCL")) {
  case .success(let value): consumers = value
  case .failure(let failure): return .failure(failure)
  }
  let redundancy: AcpiValue?
  switch acpiPowerSourceValue(&acpi, device: node, name: acpiName("_PRL")) {
  case .success(let value): redundancy = value
  case .failure(let failure): return .failure(failure)
  }
  let hasOnline = acpi.ownObject(node, acpiName("_PSR")) != nil
  guard hasOnline || information != nil || consumers != nil || redundancy != nil else {
    return .success(nil)
  }
  guard hasOnline else { return .failure(.malformedPowerSource) }
  var row = PendingPowerSource(node: node)
  if let information, !acpiPowerSourceInformation(&acpi, into: &row, value: information) {
    return .failure(.malformedPowerSource)
  }
  if let consumers {
    guard let references = acpiPowerSourceReferences(&acpi, value: consumers, powerSourcesOnly: false)
    else { return .failure(.malformedPowerSource) }
    row.consumers = references
  }
  if let redundancy {
    guard let references = acpiPowerSourceReferences(&acpi, value: redundancy, powerSourcesOnly: true),
      !references.contains(node)
    else { return .failure(.malformedPowerSource) }
    row.redundancy = references
  }
  return .success(row)
}

/// Read every ACPI power-source device's static and topology evidence in
/// namespace order.
///
/// Any device carrying `_PIF`, `_PCL` or `_PRL` must also carry the mutable
/// `_PSR` object. `_PIF` is optional; when present it is exactly six elements,
/// reserved state bits must be zero and the strings are copied without ASCIIZ
/// terminators. `_PCL` elements may name devices or bus scopes. `_PRL`
/// elements must name other devices that themselves carry `_PSR`, preventing a
/// redundancy group from pointing at an arbitrary namespace node. Evaluation
/// is cold-boot work, the whole namespace validates before output publication,
/// and capacity or malformed firmware leaves every output buffer untouched.
public func acpiPowerSources<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  sources: UnsafeMutableBufferPointer<AcpiPowerSource>,
  stringBytes: UnsafeMutableBufferPointer<UInt8>,
  consumers: UnsafeMutableBufferPointer<AcpiNodeID>,
  redundancy: UnsafeMutableBufferPointer<AcpiNodeID>
) -> Result<AcpiPowerSourceTables, AcpiPowerSourceFailure> {
  var pending: [PendingPowerSource] = []
  var stringCount = 0
  var consumerCount = 0
  var redundancyCount = 0
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    switch acpiPendingPowerSource(&acpi, device: node) {
    case .success(.none): continue
    case .success(.some(let row)):
      for text in row.strings { stringCount += text.count }
      consumerCount += row.consumers.count
      redundancyCount += row.redundancy.count
      pending.append(row)
    case .failure(let failure): return .failure(failure)
    }
  }
  guard pending.count <= sources.count, stringCount <= stringBytes.count,
    consumerCount <= consumers.count, redundancyCount <= redundancy.count
  else { return .failure(.capacity) }

  var byteAt = 0
  var consumerAt = 0
  var redundancyAt = 0
  for (index, row) in pending.enumerated() {
    var starts: [Int] = []
    var counts: [Int] = []
    starts.reserveCapacity(3)
    counts.reserveCapacity(3)
    for text in row.strings {
      starts.append(byteAt)
      counts.append(text.count)
      for byte in text {
        stringBytes.initializeElement(at: byteAt, to: byte)
        byteAt += 1
      }
    }
    while starts.count < 3 {
      starts.append(byteAt)
      counts.append(0)
    }
    let firstConsumer = consumerAt
    for reference in row.consumers {
      consumers.initializeElement(at: consumerAt, to: reference)
      consumerAt += 1
    }
    let firstRedundancy = redundancyAt
    for reference in row.redundancy {
      redundancy.initializeElement(at: redundancyAt, to: reference)
      redundancyAt += 1
    }
    sources.initializeElement(
      at: index,
      to: AcpiPowerSource(
        node: row.node, stateBits: row.stateBits, maximumOutputMilliwatts: row.output,
        maximumInputMilliwatts: row.input, modelStart: starts[0], modelCount: counts[0],
        serialStart: starts[1], serialCount: counts[1], oemStart: starts[2],
        oemCount: counts[2], consumerStart: firstConsumer, consumerCount: row.consumers.count,
        redundancyStart: firstRedundancy, redundancyCount: row.redundancy.count))
  }
  return .success(
    AcpiPowerSourceTables(
      sourceCount: pending.count, stringByteCount: stringCount,
      consumerReferenceCount: consumerCount, redundancyReferenceCount: redundancyCount))
}

private func initializePowerSourceStrings(
  _ strings: [[UInt8]], byteAt: inout Int,
  stringBytes: UnsafeMutableBufferPointer<UInt8>
) -> (starts: [Int], counts: [Int]) {
  var starts: [Int] = []
  var counts: [Int] = []
  starts.reserveCapacity(3)
  counts.reserveCapacity(3)
  for text in strings {
    starts.append(byteAt)
    counts.append(text.count)
    for byte in text {
      stringBytes.initializeElement(at: byteAt, to: byte)
      byteAt += 1
    }
  }
  while starts.count < 3 {
    starts.append(byteAt)
    counts.append(0)
  }
  return (starts, counts)
}

/// One power source's replacement `_PIF` evidence.
///
/// Power values are exact milliwatt DWORDs with ACPI's all-ones unavailable
/// marker preserved. The identifying strings are byte slices in the scratch
/// flat string storage supplied to the evaluation, without terminators.
public struct AcpiPowerSourceInformation: Equatable, Sendable {
  public let node: AcpiNodeID
  public let stateBits: UInt32
  public let maximumOutputMilliwatts: UInt32
  public let maximumInputMilliwatts: UInt32
  public let modelStart: Int
  public let modelCount: Int
  public let serialStart: Int
  public let serialCount: Int
  public let oemStart: Int
  public let oemCount: Int

  public init(
    node: AcpiNodeID, stateBits: UInt32, maximumOutputMilliwatts: UInt32,
    maximumInputMilliwatts: UInt32, modelStart: Int, modelCount: Int,
    serialStart: Int, serialCount: Int, oemStart: Int, oemCount: Int
  ) {
    self.node = node
    self.stateBits = stateBits
    self.maximumOutputMilliwatts = maximumOutputMilliwatts
    self.maximumInputMilliwatts = maximumInputMilliwatts
    self.modelStart = modelStart
    self.modelCount = modelCount
    self.serialStart = serialStart
    self.serialCount = serialCount
    self.oemStart = oemStart
    self.oemCount = oemCount
  }

  public var redundant: Bool { stateBits & 1 != 0 }
  public var sharedAcrossMachines: Bool { stateBits & 2 != 0 }
  public var outputIsUnavailable: Bool {
    maximumOutputMilliwatts == AcpiPowerSource.unavailablePower
  }
  public var inputIsUnavailable: Bool {
    maximumInputMilliwatts == AcpiPowerSource.unavailablePower
  }
}

/// The outcome of one `_PIF` replacement evaluation. Nil information means
/// the power source currently has no `_PIF` object, not that the power source
/// itself disappeared; topology and source lifetime remain composition.
public struct AcpiPowerSourceInformationReplacement: Equatable, Sendable {
  public let information: AcpiPowerSourceInformation?
  public let stringByteCount: Int

  public init(information: AcpiPowerSourceInformation?, stringByteCount: Int) {
    self.information = information
    self.stringByteCount = stringByteCount
  }
}

/// Re-evaluate one power source's `_PIF` object after firmware reports the
/// power source changed.
///
/// The replacement uses the boot decoder's six-element shape, reserved state
/// bits, DWORD and unterminated-string validation. `_PSR` must still exist so
/// arbitrary device input cannot become power-source evidence. `_PCL` and
/// `_PRL` are not re-read: ACPI's notification names `_PIF` replacement, not
/// powered-consumer or redundancy topology replacement. The caller supplies
/// one uninitialized row and flat scratch bytes; nothing is written when the
/// object is absent, malformed or too large. AML evaluation may allocate, so
/// composition serializes this with its immutable publication replacement
/// before committing event-table validity.
public func acpiEvaluatePowerSourceInformation<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, powerSource node: AcpiNodeID,
  row: UnsafeMutableBufferPointer<AcpiPowerSourceInformation>,
  stringBytes: UnsafeMutableBufferPointer<UInt8>
) -> Result<AcpiPowerSourceInformationReplacement, AcpiPowerSourceFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  guard acpi.ownObject(node, acpiName("_PSR")) != nil else {
    return .failure(.malformedPowerSource)
  }
  let value: AcpiValue?
  switch acpiPowerSourceValue(&acpi, device: node, name: acpiName("_PIF")) {
  case .success(let found): value = found
  case .failure(let failure): return .failure(failure)
  }
  guard let value else {
    return .success(AcpiPowerSourceInformationReplacement(information: nil, stringByteCount: 0))
  }
  var pending = PendingPowerSource(node: node)
  guard acpiPowerSourceInformation(&acpi, into: &pending, value: value) else {
    return .failure(.malformedPowerSource)
  }
  var byteCount = 0
  for text in pending.strings { byteCount += text.count }
  guard !row.isEmpty, byteCount <= stringBytes.count else { return .failure(.capacity) }
  var byteAt = 0
  let strings = initializePowerSourceStrings(
    pending.strings, byteAt: &byteAt, stringBytes: stringBytes)
  row.initializeElement(
    at: 0,
    to: AcpiPowerSourceInformation(
      node: node, stateBits: pending.stateBits,
      maximumOutputMilliwatts: pending.output ?? 0,
      maximumInputMilliwatts: pending.input ?? 0,
      modelStart: strings.starts[0], modelCount: strings.counts[0],
      serialStart: strings.starts[1], serialCount: strings.counts[1],
      oemStart: strings.starts[2], oemCount: strings.counts[2]))
  return .success(
    AcpiPowerSourceInformationReplacement(information: row[0], stringByteCount: byteAt))
}

/// Evaluate a power source's mutable `_PSR` online state.
///
/// This is the runtime read used after ACPI notifies a power-source change.
/// Only ACPI's exact zero offline and one online values are valid; no cache,
/// battery combination or system-power policy is inferred here.
public func acpiPowerSourceOnline<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, powerSource node: AcpiNodeID
) -> Result<Bool, AcpiPowerSourceFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  switch acpi.ownValue(node, acpiName("_PSR")) {
  case .absent: return .failure(.absent)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard let online = acpiPowerSourceInteger(&acpi, value), online <= 1 else {
      return .failure(.malformedPowerSource)
    }
    return .success(online == 1)
  }
}

/// `_PCS`: the current rated output of one power source.
///
/// The output power is milliwatts and `0xffffffff` is ACPI's unavailable
/// marker. Revision and the three reserved bytes are validated exactly; the
/// interpreter represents both integer fields as values, so no width
/// coercion is invented here.
public struct AcpiPowerSourceCurrentStatus: Equatable, Sendable {
  public static let unavailableOutput: UInt32 = 0xffff_ffff

  public let currentOutputMilliwatts: UInt32

  public init(currentOutputMilliwatts: UInt32) {
    self.currentOutputMilliwatts = currentOutputMilliwatts
  }

  public var outputIsUnavailable: Bool { currentOutputMilliwatts == Self.unavailableOutput }
}

/// Evaluate revision-one `_PCS` for a power-source device.
public func acpiPowerSourceCurrentStatus<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, powerSource node: AcpiNodeID
) -> Result<AcpiPowerSourceCurrentStatus, AcpiPowerSourceFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  switch acpi.ownValue(node, acpiName("_PCS")) {
  case .absent: return .failure(.absent)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard case .package(let package) = value, package.elements.count == 3,
      acpiPowerSourceInteger(&acpi, package.elements[0]) == 1,
      acpiPowerSourceInteger(&acpi, package.elements[1]) == 0,
      let output = acpiPowerSourceInteger(&acpi, package.elements[2])
    else { return .failure(.malformedPowerSource) }
    return .success(AcpiPowerSourceCurrentStatus(currentOutputMilliwatts: output))
  }
}

/// The trip point `_PST` can program.
public enum AcpiPowerSourceThreshold: UInt32, Equatable, Sendable {
  /// Clear all power-source threshold trip points. The value must be zero.
  case clearAll = 0
  case currentOutputPower = 1
}

/// Program `_PST` at revision one and return ACPI's exact status DWORD.
///
/// Zero is success, one an invalid threshold value, two hardware timeout,
/// three unknown hardware error, four unsupported threshold type, five
/// unsupported revision and six or above reserved. When the static `_PIF`
/// maximum is supplied, a nonzero current-output threshold above it is
/// rejected before firmware is invoked; zero disables the selected
/// threshold. Clearing every threshold requires value zero.
public func acpiPowerSourceSetStatusThreshold<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, powerSource node: AcpiNodeID,
  threshold: AcpiPowerSourceThreshold, value: UInt32, maximumOutputMilliwatts: UInt32?
) -> Result<UInt32, AcpiPowerSourceFailure> {
  if threshold == .clearAll {
    guard value == 0 else { return .failure(.invalidInput) }
  } else if let maximumOutputMilliwatts, value > maximumOutputMilliwatts {
    return .failure(.invalidInput)
  }
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  guard let method = acpi.ownObject(node, acpiName("_PST")) else { return .failure(.absent) }
  guard
    case .success(let answer) = acpi.evaluate(method, [
      .integer(1), .integer(UInt64(threshold.rawValue)), .integer(UInt64(value)),
    ])
  else { return .failure(.evaluation) }
  guard let plain = acpi.plain(answer), let status = acpiPowerSourceInteger(&acpi, plain)
  else { return .failure(.malformedPowerSource) }
  return .success(status)
}
