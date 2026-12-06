import KCore
import TarwinBoot

// Devicetree regulator operating constraints. Supply links say which rail
// feeds which consumer; these facts say what a rail may safely be asked to
// do. Values are validated as firmware evidence, not turned into board policy.

/// The validated protection thresholds of one regulator node.
///
/// Every field preserves the cell exactly as firmware wrote it. Zero is the
/// binding's explicit disable value, one means the detection or protection is
/// enabled without programming a numeric limit, and any larger value is the
/// limit in the unit named by the property. An absent property is nil rather
/// than zero so a composition never mistakes no firmware evidence for a
/// request to disable protection. Voltage limits are offsets from the voltage
/// set on the regulator.
public struct DeviceTreeRegulatorProtectionLimits: Equatable, Sendable {
  public let overCurrentProtectionMicroamps: UInt32?
  public let overCurrentErrorMicroamps: UInt32?
  public let overCurrentWarningMicroamps: UInt32?
  public let overVoltageProtectionMicrovolts: UInt32?
  public let overVoltageErrorMicrovolts: UInt32?
  public let overVoltageWarningMicrovolts: UInt32?
  public let underVoltageProtectionMicrovolts: UInt32?
  public let underVoltageErrorMicrovolts: UInt32?
  public let underVoltageWarningMicrovolts: UInt32?
  public let underVoltageLessCriticalWindowMilliseconds: UInt32?
  public let temperatureProtectionKelvin: UInt32?
  public let temperatureErrorKelvin: UInt32?
  public let temperatureWarningKelvin: UInt32?

  public init(
    overCurrentProtectionMicroamps: UInt32? = nil,
    overCurrentErrorMicroamps: UInt32? = nil,
    overCurrentWarningMicroamps: UInt32? = nil,
    overVoltageProtectionMicrovolts: UInt32? = nil,
    overVoltageErrorMicrovolts: UInt32? = nil,
    overVoltageWarningMicrovolts: UInt32? = nil,
    underVoltageProtectionMicrovolts: UInt32? = nil,
    underVoltageErrorMicrovolts: UInt32? = nil,
    underVoltageWarningMicrovolts: UInt32? = nil,
    underVoltageLessCriticalWindowMilliseconds: UInt32? = nil,
    temperatureProtectionKelvin: UInt32? = nil,
    temperatureErrorKelvin: UInt32? = nil,
    temperatureWarningKelvin: UInt32? = nil
  ) {
    self.overCurrentProtectionMicroamps = overCurrentProtectionMicroamps
    self.overCurrentErrorMicroamps = overCurrentErrorMicroamps
    self.overCurrentWarningMicroamps = overCurrentWarningMicroamps
    self.overVoltageProtectionMicrovolts = overVoltageProtectionMicrovolts
    self.overVoltageErrorMicrovolts = overVoltageErrorMicrovolts
    self.overVoltageWarningMicrovolts = overVoltageWarningMicrovolts
    self.underVoltageProtectionMicrovolts = underVoltageProtectionMicrovolts
    self.underVoltageErrorMicrovolts = underVoltageErrorMicrovolts
    self.underVoltageWarningMicrovolts = underVoltageWarningMicrovolts
    self.underVoltageLessCriticalWindowMilliseconds = underVoltageLessCriticalWindowMilliseconds
    self.temperatureProtectionKelvin = temperatureProtectionKelvin
    self.temperatureErrorKelvin = temperatureErrorKelvin
    self.temperatureWarningKelvin = temperatureWarningKelvin
  }
}

/// The validated operating constraints of one regulator node.
///
/// Numeric values are microvolts, microamps, microseconds or milliwatts
/// exactly as the devicetree binding names them. Optional fields are nil
/// when firmware did not provide the property. Modes are not copied:
/// `allowedModesOffset` is the first cell in the immutable tree and
/// `allowedModesCount` is the number of 32-bit cells. The boot flags are
/// exact firmware facts; whether they may keep a rail enabled is platform
/// policy outside this decoder.
public struct DeviceTreeRegulatorConstraints: Equatable, Sendable {
  public static let alwaysOn: UInt32 = 1 << 0
  public static let bootOn: UInt32 = 1 << 1
  public static let allowBypass: UInt32 = 1 << 2
  public static let allowSetLoad: UInt32 = 1 << 3
  public static let softStart: UInt32 = 1 << 4
  public static let pullDown: UInt32 = 1 << 5
  public static let systemCritical: UInt32 = 1 << 6
  public static let overCurrentProtection: UInt32 = 1 << 7

  public let nodeNameOffset: UInt64
  public let nodeNameLength: UInt64
  public let handle: UInt32
  public let enabled: Bool
  public let nameOffset: UInt64
  public let nameLength: UInt64
  public let minimumMicrovolts: UInt32?
  public let maximumMicrovolts: UInt32?
  public let microvoltOffset: UInt32?
  public let minimumMicroamps: UInt32?
  public let maximumMicroamps: UInt32?
  public let inputCurrentLimitMicroamps: UInt32?
  public let systemLoadMicroamps: UInt32?
  public let powerBudgetMilliwatts: UInt32?
  public let maximumStepMicrovolts: UInt32?
  public let activeDischarge: Bool?
  public let rampMicrovoltsPerMicrosecond: UInt32?
  public let enableRampMicroseconds: UInt32?
  public let settlingMicroseconds: UInt32?
  public let settlingUpMicroseconds: UInt32?
  public let settlingDownMicroseconds: UInt32?
  public let initialMode: UInt32?
  public let allowedModesOffset: UInt64
  public let allowedModesCount: UInt32
  public let flags: UInt32
  /// Hardware protection and detection limits supplied for the rail.
  public let protection: DeviceTreeRegulatorProtectionLimits

  public init(
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32, enabled: Bool,
    nameOffset: UInt64, nameLength: UInt64,
    minimumMicrovolts: UInt32?, maximumMicrovolts: UInt32?, microvoltOffset: UInt32?,
    minimumMicroamps: UInt32?, maximumMicroamps: UInt32?,
    inputCurrentLimitMicroamps: UInt32?, systemLoadMicroamps: UInt32?,
    powerBudgetMilliwatts: UInt32?, maximumStepMicrovolts: UInt32?, activeDischarge: Bool?,
    rampMicrovoltsPerMicrosecond: UInt32?, enableRampMicroseconds: UInt32?,
    settlingMicroseconds: UInt32?, settlingUpMicroseconds: UInt32?,
    settlingDownMicroseconds: UInt32?, initialMode: UInt32?,
    allowedModesOffset: UInt64, allowedModesCount: UInt32, flags: UInt32,
    protection: DeviceTreeRegulatorProtectionLimits = DeviceTreeRegulatorProtectionLimits()
  ) {
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.enabled = enabled
    self.nameOffset = nameOffset
    self.nameLength = nameLength
    self.minimumMicrovolts = minimumMicrovolts
    self.maximumMicrovolts = maximumMicrovolts
    self.microvoltOffset = microvoltOffset
    self.minimumMicroamps = minimumMicroamps
    self.maximumMicroamps = maximumMicroamps
    self.inputCurrentLimitMicroamps = inputCurrentLimitMicroamps
    self.systemLoadMicroamps = systemLoadMicroamps
    self.powerBudgetMilliwatts = powerBudgetMilliwatts
    self.maximumStepMicrovolts = maximumStepMicrovolts
    self.activeDischarge = activeDischarge
    self.rampMicrovoltsPerMicrosecond = rampMicrovoltsPerMicrosecond
    self.enableRampMicroseconds = enableRampMicroseconds
    self.settlingMicroseconds = settlingMicroseconds
    self.settlingUpMicroseconds = settlingUpMicroseconds
    self.settlingDownMicroseconds = settlingDownMicroseconds
    self.initialMode = initialMode
    self.allowedModesOffset = allowedModesOffset
    self.allowedModesCount = allowedModesCount
    self.flags = flags
    self.protection = protection
  }

  /// Whether the immutable regulator node name is exactly `name`.
  public func nodeIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }

  /// Whether `regulator-name` is exactly `name`. An absent name never matches,
  /// including against an empty static string.
  public func isNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    nameLength != 0 && treeBytesEqual(tree, at: nameOffset, length: nameLength, name)
  }

  /// Whether `flag` is present in the firmware constraint flags.
  public func has(_ flag: UInt32) -> Bool { flags & flag != 0 }

  /// Mode `index` from the immutable `regulator-allowed-modes` cells, or nil
  /// when outside the validated count.
  public func allowedMode<Tree: ByteSource>(_ index: UInt32, in tree: Tree) -> UInt32? {
    guard index < allowedModesCount else { return nil }
    return treeCell(tree, at: allowedModesOffset + UInt64(index) * 4)
  }
}

/// Why devicetree regulator constraints could not be read.
public enum DeviceTreeRegulatorConstraintsFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, or a node repeats
  /// `status` or `phandle`.
  case malformedTree = 1
  /// A regulator constraint property has the wrong shape, is repeated,
  /// or contradicts its range.
  case malformedConstraints = 2
  /// The caller's output or node-depth storage is too small.
  case capacity = 3
}

/// Scratch for one open node in a regulator-constraint scan. Allocate one
/// element for every level of node nesting the input may have. The decoder
/// owns the contents while scanning.
public struct DeviceTreeRegulatorConstraintScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var handle: UInt32?
  var sawHandle = false
  var evidence = false
  var constraintNameOffset: UInt64 = 0
  var constraintNameLength: UInt64 = 0
  var sawConstraintName = false
  var minimumMicrovolts: UInt32?
  var maximumMicrovolts: UInt32?
  var microvoltOffset: UInt32?
  var minimumMicroamps: UInt32?
  var maximumMicroamps: UInt32?
  var inputCurrentLimitMicroamps: UInt32?
  var systemLoadMicroamps: UInt32?
  var powerBudgetMilliwatts: UInt32?
  var maximumStepMicrovolts: UInt32?
  var activeDischarge: Bool?
  var rampMicrovoltsPerMicrosecond: UInt32?
  var enableRampMicroseconds: UInt32?
  var settlingMicroseconds: UInt32?
  var settlingUpMicroseconds: UInt32?
  var settlingDownMicroseconds: UInt32?
  var initialMode: UInt32?
  var allowedModesOffset: UInt64 = 0
  var allowedModesCount: UInt32 = 0
  var sawAllowedModes = false
  var overCurrentProtectionMicroamps: UInt32?
  var overCurrentErrorMicroamps: UInt32?
  var overCurrentWarningMicroamps: UInt32?
  var overVoltageProtectionMicrovolts: UInt32?
  var overVoltageErrorMicrovolts: UInt32?
  var overVoltageWarningMicrovolts: UInt32?
  var underVoltageProtectionMicrovolts: UInt32?
  var underVoltageErrorMicrovolts: UInt32?
  var underVoltageWarningMicrovolts: UInt32?
  var underVoltageLessCriticalWindowMilliseconds: UInt32?
  var temperatureProtectionKelvin: UInt32?
  var temperatureErrorKelvin: UInt32?
  var temperatureWarningKelvin: UInt32?
  var flags: UInt32 = 0
  var seenFlags: UInt32 = 0

  public init() {}
}

private func regulatorConstraintName<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, _ name: StaticString
) -> Bool {
  treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
}

private func readRegulatorConstraintCell<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem
) -> UInt32? {
  guard item.valueLength == 4 else { return nil }
  return treeCell(tree, at: item.valueAt)
}

private func validRegulatorName<Tree: ByteSource>(_ tree: Tree, _ item: FdtItem) -> UInt64? {
  guard item.valueLength > 1, tree.byteAt(item.valueAt + item.valueLength - 1) == 0 else {
    return nil
  }
  var index: UInt64 = 0
  while index + 1 < item.valueLength {
    guard tree.byteAt(item.valueAt + index) != 0 else { return nil }
    index += 1
  }
  return item.valueLength - 1
}

/// Record one boolean constraint property. Devicetree booleans are empty
/// properties: any value bytes are malformed, and a repeated property would
/// make the firmware fact ambiguous.
private func readRegulatorConstraintFlag(
  _ frame: inout DeviceTreeRegulatorConstraintScanFrame,
  _ item: FdtItem, bit: UInt32
) -> DeviceTreeRegulatorConstraintsFailure? {
  guard item.valueLength == 0, frame.seenFlags & bit == 0 else { return .malformedConstraints }
  frame.seenFlags |= bit
  frame.flags |= bit
  return nil
}

/// Record one protection-limit cell. Zero and one are meaningful binding
/// values and are preserved exactly like every larger threshold.
private func readRegulatorProtectionCell<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, into field: inout UInt32?
) -> DeviceTreeRegulatorConstraintsFailure? {
  guard field == nil, let value = readRegulatorConstraintCell(tree, item) else {
    return .malformedConstraints
  }
  field = value
  return nil
}

/// Parse every standardized regulator constraint property carried by the
/// current node. Unknown properties in the `regulator-` namespace are ignored
/// after marking the node as regulator evidence: they may belong to a newer
/// binding revision, while every constraint this kernel can act on is exact.
private func scanRegulatorConstraintProperty<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem,
  frame: inout DeviceTreeRegulatorConstraintScanFrame
) -> DeviceTreeRegulatorConstraintsFailure? {
  var isEvidence = false
  if treeBytesEqual(
    tree, at: item.nameAt, length: item.nameLength, "system-critical-regulator")
  {
    isEvidence = true
  } else if item.nameLength >= 10,
    treeBytesEqual(tree, at: item.nameAt, length: 10, "regulator-")
  {
    isEvidence = true
  }
  guard isEvidence,
    !treeIsRegulatorStateNode(
      tree, nameOffset: frame.nameOffset, nameLength: frame.nameLength)
  else { return nil }
  frame.evidence = true

  if regulatorConstraintName(tree, item, "regulator-name") {
    guard !frame.sawConstraintName, let length = validRegulatorName(tree, item) else {
      return .malformedConstraints
    }
    frame.sawConstraintName = true
    frame.constraintNameOffset = item.valueAt
    frame.constraintNameLength = length
    return nil
  }

  // This chain is deliberately straight-line rather than a table of key
  // paths: the decoder is Embedded Swift and must not materialize a heap
  // array merely to choose which firmware field a property fills.
  if regulatorConstraintName(tree, item, "regulator-min-microvolt") {
    guard frame.minimumMicrovolts == nil, let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.minimumMicrovolts = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-max-microvolt") {
    guard frame.maximumMicrovolts == nil, let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.maximumMicrovolts = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-microvolt-offset") {
    guard frame.microvoltOffset == nil, let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.microvoltOffset = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-min-microamp") {
    guard frame.minimumMicroamps == nil, let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.minimumMicroamps = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-max-microamp") {
    guard frame.maximumMicroamps == nil, let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.maximumMicroamps = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-input-current-limit-microamp") {
    guard frame.inputCurrentLimitMicroamps == nil,
      let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.inputCurrentLimitMicroamps = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-system-load") {
    guard frame.systemLoadMicroamps == nil, let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.systemLoadMicroamps = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-power-budget-milliwatt") {
    guard frame.powerBudgetMilliwatts == nil, let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.powerBudgetMilliwatts = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-max-step-microvolt") {
    guard frame.maximumStepMicrovolts == nil, let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.maximumStepMicrovolts = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-active-discharge") {
    guard frame.activeDischarge == nil, let value = readRegulatorConstraintCell(tree, item),
      value <= 1
    else { return .malformedConstraints }
    frame.activeDischarge = value == 1
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-ramp-delay") {
    guard frame.rampMicrovoltsPerMicrosecond == nil,
      let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.rampMicrovoltsPerMicrosecond = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-enable-ramp-delay") {
    guard frame.enableRampMicroseconds == nil,
      let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.enableRampMicroseconds = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-settling-time-us") {
    guard frame.settlingMicroseconds == nil, let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.settlingMicroseconds = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-settling-time-up-us") {
    guard frame.settlingUpMicroseconds == nil, let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.settlingUpMicroseconds = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-settling-time-down-us") {
    guard frame.settlingDownMicroseconds == nil,
      let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.settlingDownMicroseconds = value
    return nil
  }
  if regulatorConstraintName(tree, item, "regulator-initial-mode") {
    guard frame.initialMode == nil, let value = readRegulatorConstraintCell(tree, item)
    else { return .malformedConstraints }
    frame.initialMode = value
    return nil
  }

  if regulatorConstraintName(tree, item, "regulator-oc-protection-microamp") {
    return readRegulatorProtectionCell(
      tree, item, into: &frame.overCurrentProtectionMicroamps)
  }
  if regulatorConstraintName(tree, item, "regulator-oc-error-microamp") {
    return readRegulatorProtectionCell(tree, item, into: &frame.overCurrentErrorMicroamps)
  }
  if regulatorConstraintName(tree, item, "regulator-oc-warn-microamp") {
    return readRegulatorProtectionCell(tree, item, into: &frame.overCurrentWarningMicroamps)
  }
  if regulatorConstraintName(tree, item, "regulator-ov-protection-microvolt") {
    return readRegulatorProtectionCell(
      tree, item, into: &frame.overVoltageProtectionMicrovolts)
  }
  if regulatorConstraintName(tree, item, "regulator-ov-error-microvolt") {
    return readRegulatorProtectionCell(tree, item, into: &frame.overVoltageErrorMicrovolts)
  }
  if regulatorConstraintName(tree, item, "regulator-ov-warn-microvolt") {
    return readRegulatorProtectionCell(tree, item, into: &frame.overVoltageWarningMicrovolts)
  }
  if regulatorConstraintName(tree, item, "regulator-uv-protection-microvolt") {
    return readRegulatorProtectionCell(
      tree, item, into: &frame.underVoltageProtectionMicrovolts)
  }
  if regulatorConstraintName(tree, item, "regulator-uv-error-microvolt") {
    return readRegulatorProtectionCell(tree, item, into: &frame.underVoltageErrorMicrovolts)
  }
  if regulatorConstraintName(tree, item, "regulator-uv-warn-microvolt") {
    return readRegulatorProtectionCell(tree, item, into: &frame.underVoltageWarningMicrovolts)
  }
  if regulatorConstraintName(tree, item, "regulator-uv-less-critical-window-ms") {
    return readRegulatorProtectionCell(
      tree, item, into: &frame.underVoltageLessCriticalWindowMilliseconds)
  }
  if regulatorConstraintName(tree, item, "regulator-temp-protection-kelvin") {
    return readRegulatorProtectionCell(tree, item, into: &frame.temperatureProtectionKelvin)
  }
  if regulatorConstraintName(tree, item, "regulator-temp-error-kelvin") {
    return readRegulatorProtectionCell(tree, item, into: &frame.temperatureErrorKelvin)
  }
  if regulatorConstraintName(tree, item, "regulator-temp-warn-kelvin") {
    return readRegulatorProtectionCell(tree, item, into: &frame.temperatureWarningKelvin)
  }

  if regulatorConstraintName(tree, item, "regulator-always-on") {
    return readRegulatorConstraintFlag(
      &frame, item, bit: DeviceTreeRegulatorConstraints.alwaysOn)
  }
  if regulatorConstraintName(tree, item, "regulator-boot-on") {
    return readRegulatorConstraintFlag(
      &frame, item, bit: DeviceTreeRegulatorConstraints.bootOn)
  }
  if regulatorConstraintName(tree, item, "regulator-allow-bypass") {
    return readRegulatorConstraintFlag(
      &frame, item, bit: DeviceTreeRegulatorConstraints.allowBypass)
  }
  if regulatorConstraintName(tree, item, "regulator-allow-set-load") {
    return readRegulatorConstraintFlag(
      &frame, item, bit: DeviceTreeRegulatorConstraints.allowSetLoad)
  }
  if regulatorConstraintName(tree, item, "regulator-soft-start") {
    return readRegulatorConstraintFlag(
      &frame, item, bit: DeviceTreeRegulatorConstraints.softStart)
  }
  if regulatorConstraintName(tree, item, "regulator-pull-down") {
    return readRegulatorConstraintFlag(
      &frame, item, bit: DeviceTreeRegulatorConstraints.pullDown)
  }
  if regulatorConstraintName(tree, item, "system-critical-regulator") {
    return readRegulatorConstraintFlag(
      &frame, item, bit: DeviceTreeRegulatorConstraints.systemCritical)
  }
  if regulatorConstraintName(tree, item, "regulator-over-current-protection") {
    return readRegulatorConstraintFlag(
      &frame, item, bit: DeviceTreeRegulatorConstraints.overCurrentProtection)
  }

  if regulatorConstraintName(tree, item, "regulator-allowed-modes") {
    guard !frame.sawAllowedModes, item.valueLength != 0, item.valueLength % 4 == 0
    else { return .malformedConstraints }
    let count = item.valueLength / 4
    guard count <= UInt64(UInt32.max) else { return .malformedConstraints }
    frame.sawAllowedModes = true
    frame.allowedModesOffset = item.valueAt
    frame.allowedModesCount = UInt32(count)
  }
  return nil
}

/// Validate cross-property facts once the node's property section is complete.
private func validRegulatorConstraintFrame<Tree: ByteSource>(
  _ tree: Tree, _ frame: DeviceTreeRegulatorConstraintScanFrame
) -> Bool {
  if let minimum = frame.minimumMicrovolts, let maximum = frame.maximumMicrovolts,
    minimum > maximum
  {
    return false
  }
  if let minimum = frame.minimumMicroamps, let maximum = frame.maximumMicroamps,
    minimum > maximum
  {
    return false
  }
  return true
}

// One scan of regulator constraint nodes. With `writeConstraints` nil this
// only validates and counts; with storage present it writes the same tree-order
// records after the public caller's successful whole-table validation pass.
private func scanRegulatorConstraintNodes<Tree: ByteSource>(
  _ tree: Tree,
  writeConstraints constraints: UnsafeMutableBufferPointer<DeviceTreeRegulatorConstraints>?,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeRegulatorConstraintScanFrame>
) -> Result<Int, DeviceTreeRegulatorConstraintsFailure> {
  var c = openTree(tree)
  var depth = 0
  var count = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreeRegulatorConstraintScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "status") {
        guard !scratchNodes[depth - 1].sawStatus else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawStatus = true
        scratchNodes[depth - 1].enabled = treeStatusIsOkay(tree, item)
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "phandle") {
        guard !scratchNodes[depth - 1].sawHandle else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawHandle = true
        guard let handle = treeOneCell(tree, item), handle != 0, handle != .max else {
          return .failure(.malformedTree)
        }
        scratchNodes[depth - 1].handle = handle
      }
      if let failure = scanRegulatorConstraintProperty(
        tree, item, frame: &scratchNodes[depth - 1])
      {
        return .failure(failure)
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      depth -= 1
      guard validRegulatorConstraintFrame(tree, frame) else {
        return .failure(.malformedConstraints)
      }
      if frame.evidence {
        if let constraints {
          guard count < constraints.count else { return .failure(.capacity) }
          constraints.initializeElement(
            at: count,
            to: DeviceTreeRegulatorConstraints(
              nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
              handle: frame.handle ?? 0, enabled: frame.enabled,
              nameOffset: frame.constraintNameOffset, nameLength: frame.constraintNameLength,
              minimumMicrovolts: frame.minimumMicrovolts,
              maximumMicrovolts: frame.maximumMicrovolts,
              microvoltOffset: frame.microvoltOffset,
              minimumMicroamps: frame.minimumMicroamps,
              maximumMicroamps: frame.maximumMicroamps,
              inputCurrentLimitMicroamps: frame.inputCurrentLimitMicroamps,
              systemLoadMicroamps: frame.systemLoadMicroamps,
              powerBudgetMilliwatts: frame.powerBudgetMilliwatts,
              maximumStepMicrovolts: frame.maximumStepMicrovolts,
              activeDischarge: frame.activeDischarge,
              rampMicrovoltsPerMicrosecond: frame.rampMicrovoltsPerMicrosecond,
              enableRampMicroseconds: frame.enableRampMicroseconds,
              settlingMicroseconds: frame.settlingMicroseconds,
              settlingUpMicroseconds: frame.settlingUpMicroseconds,
              settlingDownMicroseconds: frame.settlingDownMicroseconds,
              initialMode: frame.initialMode,
              allowedModesOffset: frame.allowedModesOffset,
              allowedModesCount: frame.allowedModesCount,
              flags: frame.flags,
              protection: DeviceTreeRegulatorProtectionLimits(
                overCurrentProtectionMicroamps: frame.overCurrentProtectionMicroamps,
                overCurrentErrorMicroamps: frame.overCurrentErrorMicroamps,
                overCurrentWarningMicroamps: frame.overCurrentWarningMicroamps,
                overVoltageProtectionMicrovolts: frame.overVoltageProtectionMicrovolts,
                overVoltageErrorMicrovolts: frame.overVoltageErrorMicrovolts,
                overVoltageWarningMicrovolts: frame.overVoltageWarningMicrovolts,
                underVoltageProtectionMicrovolts: frame.underVoltageProtectionMicrovolts,
                underVoltageErrorMicrovolts: frame.underVoltageErrorMicrovolts,
                underVoltageWarningMicrovolts: frame.underVoltageWarningMicrovolts,
                underVoltageLessCriticalWindowMilliseconds:
                  frame.underVoltageLessCriticalWindowMilliseconds,
                temperatureProtectionKelvin: frame.temperatureProtectionKelvin,
                temperatureErrorKelvin: frame.temperatureErrorKelvin,
                temperatureWarningKelvin: frame.temperatureWarningKelvin)))
        }
        count += 1
      }

    default:
      break
    }
  }
  return .success(count)
}

/// Read every regulator node's operating constraints in tree order.
///
/// `nodeNameOffset` and `nodeNameLength` are the same immutable node identity
/// used by regulator supply-link provider records from this tree. A node is
/// reported when it carries any property in the standard regulator
/// namespace, including a property this kernel does not interpret. Unknown
/// properties never become constraints, but their presence keeps the node in
/// the regulator namespace. Coupling, protection-limit and suspend-state
/// properties are therefore unmodelled evidence, not silently decoded partial
/// facts. Known properties are validated exactly: numbers are one cell,
/// booleans are empty, `regulator-name` is one nonempty string and
/// ranges must be internally consistent. Duplicate facts,
/// malformed `phandle` properties and duplicate `status` properties fail the
/// whole read rather than producing a partially trusted power-control table.
///
/// `constraints` receives one initialized record per reported node, up to the
/// returned count. `scratchNodes` needs one element per level of node nesting.
/// The first pass validates and counts the whole immutable tree before any
/// output byte is written; the second pass writes the already validated table.
/// Both passes are linear, no heap storage is allocated, and failure leaves
/// every output byte untouched.
public func deviceTreeRegulatorConstraints<Tree: ByteSource>(
  _ tree: Tree,
  into constraints: UnsafeMutableBufferPointer<DeviceTreeRegulatorConstraints>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeRegulatorConstraintScanFrame>
) -> Result<Int, DeviceTreeRegulatorConstraintsFailure> {
  let countScan = scanRegulatorConstraintNodes(
    tree,
    writeConstraints: nil as UnsafeMutableBufferPointer<DeviceTreeRegulatorConstraints>?,
    scratchNodes: scratchNodes)
  let required: Int
  switch countScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count): required = count
  }
  guard required <= constraints.count else { return .failure(.capacity) }

  let writeScan = scanRegulatorConstraintNodes(
    tree, writeConstraints: constraints, scratchNodes: scratchNodes)
  switch writeScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count):
    guard count == required else { return .failure(.malformedTree) }
    return .success(count)
  }
}
