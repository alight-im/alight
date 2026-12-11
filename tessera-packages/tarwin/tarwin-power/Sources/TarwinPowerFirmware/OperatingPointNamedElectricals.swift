import KCore
import TarwinBoot

// Named operating-point electrical properties. The OPP binding's
// `opp-microvolt-<name>`, `opp-microamp-<name>` and `opp-microwatt-<name>`
// forms let a platform select one electrical regime at runtime while keeping
// the unnamed properties as each point's fallback. The flattened tree does
// not preserve angular-bracket supply grouping, so these rows preserve exact
// immutable property-name and value positions rather than interpreting the
// cells before composition supplies the regulator count.

/// Which electrical measurement a named operating-point property carries.
public enum DeviceTreeOperatingPointElectricalKind: UInt8, Equatable, Sendable {
  /// `opp-microvolt-<name>`: target or target/minimum/maximum cells.
  case voltage = 1
  /// `opp-microamp-<name>`: one current cell per supply.
  case current = 2
  /// `opp-microwatt-<name>`: one power cell per supply.
  case power = 3

  var propertyPrefix: StaticString {
    switch self {
    case .voltage: return "opp-microvolt-"
    case .current: return "opp-microamp-"
    case .power: return "opp-microwatt-"
    }
  }

  var propertyPrefixLength: Int {
    propertyPrefix.utf8CodeUnitCount
  }
}

/// One named electrical property of one operating point.
///
/// `propertyNameOffset` and `propertyNameLength` identify the complete
/// immutable property name, including its `opp-…-` prefix. `valueOffset` is
/// the first 32-bit value cell and `valueCount` the flattened number of
/// cells. Rows belonging to one point are contiguous; the point row carries
/// that half-open range's start and count. The suffix is not copied because
/// it remains exact immutable tree bytes.
public struct DeviceTreeOperatingPointNamedElectrical: Equatable, Sendable {
  public let propertyNameOffset: UInt64
  public let propertyNameLength: UInt64
  public let valueOffset: UInt64
  public let valueCount: UInt32
  public let kind: DeviceTreeOperatingPointElectricalKind

  public init(
    propertyNameOffset: UInt64, propertyNameLength: UInt64,
    valueOffset: UInt64, valueCount: UInt32,
    kind: DeviceTreeOperatingPointElectricalKind
  ) {
    self.propertyNameOffset = propertyNameOffset
    self.propertyNameLength = propertyNameLength
    self.valueOffset = valueOffset
    self.valueCount = valueCount
    self.kind = kind
  }

  /// The immutable byte range of this property's suffix after its kind's
  /// `opp-…-` prefix, or nil for a manually formed row whose name range is
  /// inconsistent. Decoder-produced rows always have a nonempty suffix; the
  /// range does not include the prefix.
  public func variantNameRange() -> (offset: UInt64, length: UInt64)? {
    let prefixLength = UInt64(kind.propertyPrefixLength)
    guard propertyNameLength >= prefixLength,
      propertyNameOffset <= UInt64.max - prefixLength
    else { return nil }
    return (propertyNameOffset + prefixLength, propertyNameLength - prefixLength)
  }

  /// Whether this property's suffix after its kind's `opp-…-` prefix is
  /// exactly `name` in the immutable tree.
  public func variantIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    guard let range = variantNameRange() else { return false }
    return treeBytesEqual(tree, at: range.offset, length: range.length, name)
  }

  /// Value cell `index`, or nil when out of range.
  public func cell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < valueCount else { return nil }
    return treeCell(tree, at: valueOffset + UInt64(index) * 4)
  }
}

/// The effective electrical evidence of one operating point after the
/// binding's named-variant fallback rule.
public struct DeviceTreeOperatingPointElectricalEvidence: Equatable, Sendable {
  /// Absolute byte offset of the first 32-bit cell in the immutable tree.
  public let valueOffset: UInt64
  /// Number of flattened 32-bit cells.
  public let valueCount: UInt32
  /// True when the evidence came from `opp-…-<name>` rather than the point's
  /// unnamed fallback property.
  public let namedVariant: Bool

  public init(valueOffset: UInt64, valueCount: UInt32, namedVariant: Bool) {
    self.valueOffset = valueOffset
    self.valueCount = valueCount
    self.namedVariant = namedVariant
  }

  /// Value cell `index`, or nil when out of range.
  public func cell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < valueCount else { return nil }
    return treeCell(tree, at: valueOffset + UInt64(index) * 4)
  }
}

/// Resolve one point's effective electrical evidence for a platform-selected
/// variant name.
///
/// A matching named property on the same point wins. When `variantName` is
/// nil, or no property of that point carries the suffix, the unnamed property
/// is the fallback exactly as the binding specifies. Nil means the point has
/// no effective evidence of `kind`, or the caller supplied a named row range
/// outside `namedElectricals`. Selection is per point: a matching property on
/// another point never suppresses this point's unnamed fallback.
public func deviceTreeOperatingPointElectricalEvidence<Tree: ByteSource>(
  _ tree: Tree,
  namedElectricals: UnsafeBufferPointer<DeviceTreeOperatingPointNamedElectrical>,
  pointNamedStart: Int, pointNamedCount: Int,
  kind: DeviceTreeOperatingPointElectricalKind,
  variantName: StaticString?,
  baseValueOffset: UInt64, baseValueCount: UInt32
) -> DeviceTreeOperatingPointElectricalEvidence? {
  guard pointNamedStart >= 0, pointNamedCount >= 0,
    pointNamedStart <= namedElectricals.count,
    pointNamedCount <= namedElectricals.count - pointNamedStart
  else { return nil }
  if let variantName {
    let end = pointNamedStart + pointNamedCount
    for index in pointNamedStart..<end {
      let candidate = namedElectricals[index]
      guard candidate.kind == kind,
        candidate.variantIsNamed(variantName, in: tree)
      else { continue }
      return DeviceTreeOperatingPointElectricalEvidence(
        valueOffset: candidate.valueOffset, valueCount: candidate.valueCount,
        namedVariant: true)
    }
  }
  guard baseValueCount != 0 else { return nil }
  return DeviceTreeOperatingPointElectricalEvidence(
    valueOffset: baseValueOffset, valueCount: baseValueCount, namedVariant: false)
}

extension DeviceTreeOperatingPoint {
  /// This CPU point's effective evidence of `kind` for the platform-selected
  /// variant name, falling back to its unnamed property per the binding.
  public func electricalEvidence<Tree: ByteSource>(
    _ tree: Tree,
    namedElectricals: UnsafeBufferPointer<DeviceTreeOperatingPointNamedElectrical>,
    kind: DeviceTreeOperatingPointElectricalKind,
    variantName: StaticString? = nil
  ) -> DeviceTreeOperatingPointElectricalEvidence? {
    let baseValueOffset: UInt64
    let baseValueCount: UInt32
    switch kind {
    case .voltage:
      baseValueOffset = voltageOffset
      baseValueCount = voltageCount
    case .current:
      baseValueOffset = currentOffset
      baseValueCount = currentCount
    case .power:
      baseValueOffset = powerOffset
      baseValueCount = powerCount
    }
    return deviceTreeOperatingPointElectricalEvidence(
      tree, namedElectricals: namedElectricals,
      pointNamedStart: namedElectricalStart, pointNamedCount: namedElectricalCount,
      kind: kind, variantName: variantName,
      baseValueOffset: baseValueOffset, baseValueCount: baseValueCount)
  }
}

/// Copy CPU operating points with one platform-selected electrical variant
/// resolved into their ordinary voltage, current and power fields.
///
/// The decoded rows remain the complete immutable firmware evidence. This
/// projection is the effective machine slice after composition chooses the
/// binding's `<name>`: each point independently uses its matching named
/// voltage/current/power property when present and its unnamed property
/// otherwise. Voltage/current/power are independent fallback decisions, as
/// the binding defines them. A composition that selects a variant projects
/// the complete decoded table once before hardware-variant frequency or
/// energy conversion; the boot decoder's energy output remains the unselected
/// fallback model. The legacy one-supply target used by the energy
/// model is recomputed only for target or target/minimum/maximum shapes with
/// a nonzero target; multi-supply or zero-target evidence remains exact in
/// the flattened cells but does not feed dynamic-power arithmetic. A power
/// projection whose per-supply sum overflows returns nil. The complete input
/// and output capacity are validated before the first write; nil means
/// inconsistent named-row ranges, overflowing stated power or insufficient
/// output storage. Output storage must be disjoint from the input or be
/// exactly the input's leading storage; the latter in-place projection is
/// safe because every row is copied before its own slot is written.
public func deviceTreeCopyOperatingPointsWithElectricalVariant<Tree: ByteSource>(
  _ tree: Tree,
  operating: UnsafeBufferPointer<DeviceTreeOperatingPoint>,
  namedElectricals: UnsafeBufferPointer<DeviceTreeOperatingPointNamedElectrical>,
  variantName: StaticString?,
  into selected: UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>
) -> Int? {
  guard selected.count >= operating.count else { return nil }

  func evidence(
    _ point: DeviceTreeOperatingPoint,
    _ kind: DeviceTreeOperatingPointElectricalKind
  ) -> DeviceTreeOperatingPointElectricalEvidence? {
    point.electricalEvidence(
      tree, namedElectricals: namedElectricals, kind: kind, variantName: variantName)
  }

  func validNamedRange(_ point: DeviceTreeOperatingPoint) -> Bool {
    point.namedElectricalStart >= 0 && point.namedElectricalCount >= 0
      && point.namedElectricalStart <= namedElectricals.count
      && point.namedElectricalCount <= namedElectricals.count - point.namedElectricalStart
  }

  func powerSum(_ evidence: DeviceTreeOperatingPointElectricalEvidence?) -> UInt32? {
    guard let evidence else { return 0 }
    var total: UInt32 = 0
    var index: UInt32 = 0
    while index < evidence.valueCount {
      guard let cell = evidence.cell(tree, at: index) else { return nil }
      let (sum, overflow) = total.addingReportingOverflow(cell)
      guard !overflow else { return nil }
      total = sum
      index += 1
    }
    return total
  }

  // Exact leading in-place projection is safe: each input row is copied to a
  // local before its own output slot is written, and later input rows are
  // never overwritten before they are read. Partial overlap is rejected
  // rather than relying on unspecified pointer-copy ordering.
  var writesInitialized = false
  if operating.count != 0,
    let inputBase = operating.baseAddress, let outputBase = selected.baseAddress
  {
    let inputStart = UInt(bitPattern: inputBase)
    let outputStart = UInt(bitPattern: outputBase)
    if inputStart == outputStart {
      writesInitialized = true
    } else {
      let stride = UInt(MemoryLayout<DeviceTreeOperatingPoint>.stride)
      let (inputBytes, inputMultiplyOverflow) = UInt(operating.count)
        .multipliedReportingOverflow(by: stride)
      let (selectedBytes, selectedMultiplyOverflow) = UInt(selected.count)
        .multipliedReportingOverflow(by: stride)
      guard !inputMultiplyOverflow, !selectedMultiplyOverflow else { return nil }
      let (inputEnd, inputAddOverflow) = inputStart.addingReportingOverflow(inputBytes)
      let (selectedEnd, selectedAddOverflow) = outputStart.addingReportingOverflow(selectedBytes)
      guard !inputAddOverflow, !selectedAddOverflow,
        inputStart >= selectedEnd || outputStart >= inputEnd
      else { return nil }
    }
  }

  // Validate the whole input before publication. Power summation is total
  // for decoder-validated rows, but repeating it here keeps manually formed
  // evidence fail-closed as well.
  for point in operating {
    guard validNamedRange(point) else { return nil }
    guard powerSum(evidence(point, .power)) != nil else { return nil }
  }
  for index in operating.indices {
    let point = operating[index]
    var copy = point
    if let voltage = evidence(point, .voltage) {
      copy.voltageOffset = voltage.valueOffset
      copy.voltageCount = voltage.valueCount
      copy.voltageMicrovolts = 0
      if voltage.valueCount == 1 || voltage.valueCount == 3,
        let target = voltage.cell(tree, at: 0), target != 0
      {
        copy.voltageMicrovolts = target
      }
    } else {
      copy.voltageOffset = 0
      copy.voltageCount = 0
      copy.voltageMicrovolts = 0
    }
    if let current = evidence(point, .current) {
      copy.currentOffset = current.valueOffset
      copy.currentCount = current.valueCount
    } else {
      copy.currentOffset = 0
      copy.currentCount = 0
    }
    if let power = evidence(point, .power), let total = powerSum(power) {
      copy.powerOffset = power.valueOffset
      copy.powerCount = power.valueCount
      copy.statedMicrowatts = total
    } else {
      copy.powerOffset = 0
      copy.powerCount = 0
      copy.statedMicrowatts = 0
    }
    if writesInitialized {
      selected[index] = copy
    } else {
      selected.initializeElement(at: index, to: copy)
    }
  }
  return operating.count
}

extension DeviceTreeOperatingPointNode {
  /// This dependency-namespace point's effective evidence of `kind` for the
  /// platform-selected variant name, falling back to its unnamed property.
  public func electricalEvidence<Tree: ByteSource>(
    _ tree: Tree,
    namedElectricals: UnsafeBufferPointer<DeviceTreeOperatingPointNamedElectrical>,
    kind: DeviceTreeOperatingPointElectricalKind,
    variantName: StaticString? = nil
  ) -> DeviceTreeOperatingPointElectricalEvidence? {
    let baseValueOffset: UInt64
    let baseValueCount: UInt32
    switch kind {
    case .voltage:
      baseValueOffset = voltageOffset
      baseValueCount = voltageCount
    case .current:
      baseValueOffset = currentOffset
      baseValueCount = currentCount
    case .power:
      baseValueOffset = powerOffset
      baseValueCount = powerCount
    }
    return deviceTreeOperatingPointElectricalEvidence(
      tree, namedElectricals: namedElectricals,
      pointNamedStart: namedElectricalStart, pointNamedCount: namedElectricalCount,
      kind: kind, variantName: variantName,
      baseValueOffset: baseValueOffset, baseValueCount: baseValueCount)
  }
}

/// Whether `length` bytes at `offset` begin with `prefix`.
func treeBytesHavePrefix<S: ByteSource>(
  _ tree: S, at offset: UInt64, length: UInt64, _ prefix: StaticString
) -> Bool {
  let count = prefix.utf8CodeUnitCount
  guard length >= UInt64(count) else { return false }
  for index in 0..<count where tree.byteAt(offset + UInt64(index)) != prefix.utf8Start[index] {
    return false
  }
  return true
}

/// Whether two byte ranges of one immutable tree are exactly equal.
func treeBytesEqualBytes<S: ByteSource>(
  _ tree: S, at firstOffset: UInt64, length firstLength: UInt64,
  equalTo secondOffset: UInt64, length secondLength: UInt64
) -> Bool {
  guard firstLength == secondLength else { return false }
  var index: UInt64 = 0
  while index < firstLength {
    if tree.byteAt(firstOffset + index) != tree.byteAt(secondOffset + index) { return false }
    index += 1
  }
  return true
}

/// The kind of a property when it is one of the binding's named electrical
/// forms, or nil for every other property name.
func operatingPointNamedElectricalKind<S: ByteSource>(
  _ tree: S, _ item: FdtItem
) -> DeviceTreeOperatingPointElectricalKind? {
  if treeBytesHavePrefix(
    tree, at: item.nameAt, length: item.nameLength, "opp-microvolt-")
  {
    return .voltage
  }
  if treeBytesHavePrefix(
    tree, at: item.nameAt, length: item.nameLength, "opp-microamp-")
  {
    return .current
  }
  if treeBytesHavePrefix(
    tree, at: item.nameAt, length: item.nameLength, "opp-microwatt-")
  {
    return .power
  }
  return nil
}

/// Whether a named or unnamed electrical property has a shape the OPP
/// binding can represent. Voltage accepts either one target per supply or
/// uniform target/minimum/maximum triplets for at most eight supplies;
/// current and power accept one cell for each of at most eight supplies.
func operatingPointElectricalShapeValid(
  _ kind: DeviceTreeOperatingPointElectricalKind, valueLength: UInt64
) -> Bool {
  guard valueLength != 0, valueLength % 4 == 0 else { return false }
  let cells = valueLength / 4
  switch kind {
  case .voltage:
    return cells <= 8 || (cells % 3 == 0 && cells <= 24)
  case .current, .power:
    return cells <= 8
  }
}

enum OperatingPointNamedElectricalAppend {
  case written
  case malformed
  case capacity
}

/// Validate and append one named electrical property. The scan's rows in
/// `first..<used` are the properties already seen on this point, so exact
/// property-name repetition is malformed without storing names outside the
/// immutable tree. `overwrite` is true only for a deterministic second scan
/// rewriting rows the count scan already initialized in the same positions.
func appendOperatingPointNamedElectrical<S: ByteSource>(
  _ tree: S, _ item: FdtItem, kind: DeviceTreeOperatingPointElectricalKind,
  into rows: UnsafeMutableBufferPointer<DeviceTreeOperatingPointNamedElectrical>,
  first: Int, used: inout Int, overwrite: Bool = false
) -> OperatingPointNamedElectricalAppend {
  // `<name>` is a nonempty suffix after the kind's trailing hyphen.
  guard item.nameLength > UInt64(kind.propertyPrefixLength),
    operatingPointElectricalShapeValid(kind, valueLength: item.valueLength)
  else { return .malformed }
  guard first >= 0, first <= used, used <= rows.count else { return .capacity }
  for index in first..<used {
    let existing = rows[index]
    guard existing.kind != kind
      || !treeBytesEqualBytes(
        tree, at: existing.propertyNameOffset, length: existing.propertyNameLength,
        equalTo: item.nameAt, length: item.nameLength)
    else { return .malformed }
  }
  guard used < rows.count else { return .capacity }
  let row = DeviceTreeOperatingPointNamedElectrical(
    propertyNameOffset: item.nameAt, propertyNameLength: item.nameLength,
    valueOffset: item.valueAt, valueCount: UInt32(item.valueLength / 4), kind: kind)
  if overwrite {
    rows[used] = row
  } else {
    rows.initializeElement(at: used, to: row)
  }
  used += 1
  return .written
}
