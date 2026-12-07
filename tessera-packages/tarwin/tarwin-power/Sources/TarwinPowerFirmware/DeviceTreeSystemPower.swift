import KCore
import TarwinBoot
import TarwinPower

// Devicetree system-power controller evidence (Tarwin §26.1's platform
// power-off/restart primitive). The generic syscon bindings describe the
// final register write and the GPIO bindings describe the terminal line
// pulse; none describes who owns the register aperture or GPIO controller,
// how accesses are serialized or whether the transition ever returns. These
// readers therefore validate and preserve exact firmware facts in fixed
// storage, while machine composition keeps ownership of the hardware,
// access synchronization and the point of no return.

/// Which terminal transition one `syscon` firmware row controls.
public enum DeviceTreeSystemPowerKind: UInt8, Equatable, Sendable {
  /// A `syscon-poweroff` row.
  case powerOff = 1
  /// A `syscon-reboot` row.
  case restart = 2
}

/// Which firmware property supplied a syscon method's effective register
/// offset.
public enum DeviceTreeSystemPowerOffsetSource: UInt8, Equatable, Sendable {
  /// The explicit byte `offset` property. It wins when both forms are present,
  /// matching the firmware driver's resolution order.
  case offset = 1
  /// The address portion of the method node's single `reg` tuple.
  case reg = 2
}

/// One validated `syscon-poweroff` or `syscon-reboot` node.
///
/// Node identity is the immutable node-name position in the flattened tree,
/// exact even when two nodes have the same text. The register-map target is
/// likewise preserved by immutable node identity and phandle; resolving that
/// node to a machine aperture is deliberately not done here because devicetree
/// address translation and syscon mapping belong to machine composition.
/// `write` is the exact little-endian 32-bit write shape the binding states.
public struct DeviceTreeSystemPowerMethod: Equatable, Sendable {
  public let kind: DeviceTreeSystemPowerKind
  /// Absolute byte offset of the method node name in the immutable tree.
  public let nodeNameOffset: UInt64
  /// Byte length of the method node name, excluding its NUL terminator.
  public let nodeNameLength: UInt64
  /// The method node's nonzero `phandle`, or zero when it has none.
  public let handle: UInt32
  /// Whether the method node has an `okay`/`ok` status or no status property.
  public let enabled: Bool
  /// Absolute byte offset of the syscon provider node name.
  public let mapNameOffset: UInt64
  /// Byte length of the syscon provider node name, excluding its NUL.
  public let mapNameLength: UInt64
  /// The syscon provider's nonzero phandle, or zero when the method is a
  /// child of an unphandled syscon node and names its register map only by
  /// structure.
  public let mapHandle: UInt32
  /// Which firmware property supplied `write.offset`.
  public let offsetSource: DeviceTreeSystemPowerOffsetSource
  /// The exact masked register write firmware describes.
  public let write: SystemPowerRegisterWrite
  /// The optional restart-handler priority firmware states. The generic
  /// poweroff binding has no priority property; for `syscon-reboot` use
  /// `restartPriority` to apply its binding default.
  public let priority: UInt32?

  public init(
    kind: DeviceTreeSystemPowerKind, nodeNameOffset: UInt64, nodeNameLength: UInt64,
    handle: UInt32, enabled: Bool, mapNameOffset: UInt64, mapNameLength: UInt64,
    mapHandle: UInt32, write: SystemPowerRegisterWrite,
    offsetSource: DeviceTreeSystemPowerOffsetSource = .offset, priority: UInt32? = nil
  ) {
    self.kind = kind
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.enabled = enabled
    self.mapNameOffset = mapNameOffset
    self.mapNameLength = mapNameLength
    self.mapHandle = mapHandle
    self.offsetSource = offsetSource
    self.write = write
    self.priority = priority
  }

  /// The restart-handler priority for a reboot row, including the binding's
  /// default; nil for a poweroff row because its binding has no priority.
  public var restartPriority: UInt32? {
    kind == .restart ? (priority ?? 192) : nil
  }

  /// Whether the method node is named `name` in `tree`.
  public func nodeIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }

  /// Whether the syscon provider node is named `name` in `tree`.
  public func mapIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: mapNameOffset, length: mapNameLength, name)
  }
}

/// How much caller-pinned storage a system-power read initialized.
public struct DeviceTreeSystemPowerTables: Equatable, Sendable {
  /// Initialized leading elements of the provider scratch.
  public let providerCount: Int
  /// Initialized leading elements of the method output.
  public let methodCount: Int

  public init(providerCount: Int, methodCount: Int) {
    self.providerCount = providerCount
    self.methodCount = methodCount
  }
}

/// Why devicetree system-power methods could not be read.
public enum DeviceTreeSystemPowerFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, or a relevant node
  /// repeats or misshapes `compatible`, `status` or `phandle`.
  case malformedTree = 1
  /// Two syscon or GPIO provider nodes carry one nonzero phandle, or a GPIO
  /// provider omits/misshapes `gpio-controller` or `#gpio-cells`.
  case malformedProvider = 2
  /// A method omits or repeats a required property, names an unknown,
  /// disabled or wrong-kind provider (whether by `regmap` or parent structure),
  /// carries incompatible power-method compatibles, states an
  /// unaligned/zero-mask/outside-mask register write,
  /// or states a GPIO tuple that is missing, multiple or the wrong width.
  case malformedMethod = 3
  /// The caller's method, provider or node-depth storage is too small.
  case capacity = 4
}

/// The binding-resolved timing of one GPIO power-off pulse sequence.
///
/// Delays are milliseconds. They describe how long machine composition waits
/// after driving active, after returning inactive, and before concluding that
/// the CPU remained alive; they do not themselves perform any sleeping.
public struct DeviceTreeGPIOPowerOffTiming: Equatable, Sendable {
  public let activeDelayMilliseconds: UInt32
  public let inactiveDelayMilliseconds: UInt32
  public let timeoutMilliseconds: UInt32

  public init(
    activeDelayMilliseconds: UInt32, inactiveDelayMilliseconds: UInt32,
    timeoutMilliseconds: UInt32
  ) {
    self.activeDelayMilliseconds = activeDelayMilliseconds
    self.inactiveDelayMilliseconds = inactiveDelayMilliseconds
    self.timeoutMilliseconds = timeoutMilliseconds
  }
}

/// One validated `gpio-poweroff` node.
///
/// The GPIO specifier is not copied: `gpioSpecifierOffset` is the absolute
/// immutable-tree position of its first cell, after the provider phandle, and
/// `gpioSpecifierCells` is the provider's declared width. GPIO providers use
/// controller-specific leading cells and the standard flag bitfield in the
/// final cell. Exact optional delay properties remain optional in the row so
/// composition can distinguish firmware omission from an explicit zero;
/// `timing` applies the binding's default values.
public struct DeviceTreeGPIOPowerOffMethod: Equatable, Sendable {
  /// Absolute byte offset of the method node name in the immutable tree.
  public let nodeNameOffset: UInt64
  /// Byte length of the method node name, excluding its NUL terminator.
  public let nodeNameLength: UInt64
  /// The method node's nonzero `phandle`, or zero when it has none.
  public let handle: UInt32
  /// Whether the method node has an `okay`/`ok` status or no status property.
  public let enabled: Bool
  /// Absolute byte offset of the GPIO controller node name.
  public let providerNameOffset: UInt64
  /// Byte length of the GPIO controller node name, excluding its NUL.
  public let providerNameLength: UInt64
  /// The GPIO controller's nonzero phandle.
  public let providerHandle: UInt32
  /// Absolute immutable-tree byte offset of the first GPIO specifier cell.
  public let gpioSpecifierOffset: UInt64
  /// Number of 32-bit cells in the provider's GPIO specifier. A valid row has
  /// at least two cells so the final standard flag cell exists.
  public let gpioSpecifierCells: UInt32
  /// Whether firmware asks the line initially to be configured as an input.
  public let input: Bool
  public let activeDelayMilliseconds: UInt32?
  public let inactiveDelayMilliseconds: UInt32?
  public let timeoutMilliseconds: UInt32?
  /// The optional power-off handler priority firmware states.
  public let priority: UInt32?

  public init(
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32, enabled: Bool,
    providerNameOffset: UInt64, providerNameLength: UInt64, providerHandle: UInt32,
    gpioSpecifierOffset: UInt64, gpioSpecifierCells: UInt32, input: Bool,
    activeDelayMilliseconds: UInt32?, inactiveDelayMilliseconds: UInt32?,
    timeoutMilliseconds: UInt32?, priority: UInt32? = nil
  ) {
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.enabled = enabled
    self.providerNameOffset = providerNameOffset
    self.providerNameLength = providerNameLength
    self.providerHandle = providerHandle
    self.gpioSpecifierOffset = gpioSpecifierOffset
    self.gpioSpecifierCells = gpioSpecifierCells
    self.input = input
    self.activeDelayMilliseconds = activeDelayMilliseconds
    self.inactiveDelayMilliseconds = inactiveDelayMilliseconds
    self.timeoutMilliseconds = timeoutMilliseconds
    self.priority = priority
  }

  /// The power-off handler priority with the binding's default applied.
  public var resolvedPriority: UInt32 { priority ?? 0 }

  /// Whether the method node is named `name` in `tree`.
  public func nodeIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }

  /// Whether the GPIO controller node is named `name` in `tree`.
  public func providerIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: providerNameOffset, length: providerNameLength, name)
  }

  /// Cell `index` of the exact GPIO specifier, or nil when out of range.
  public func gpioSpecifierCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < gpioSpecifierCells else { return nil }
    return treeCell(tree, at: gpioSpecifierOffset + UInt64(index) * 4)
  }

  /// The standard GPIO flag bitfield in the specifier's final cell.
  public func gpioFlags<Tree: ByteSource>(_ tree: Tree) -> UInt32? {
    guard gpioSpecifierCells != 0 else { return nil }
    return gpioSpecifierCell(tree, at: gpioSpecifierCells - 1)
  }

  /// Whether the standard GPIO polarity flag is active low, or nil if the
  /// immutable specifier can no longer be read.
  public func gpioIsActiveLow<Tree: ByteSource>(_ tree: Tree) -> Bool? {
    gpioFlags(tree).map { $0 & 1 != 0 }
  }

  /// The binding's timing with omitted properties replaced by its defaults.
  public var timing: DeviceTreeGPIOPowerOffTiming {
    DeviceTreeGPIOPowerOffTiming(
      activeDelayMilliseconds: activeDelayMilliseconds ?? 100,
      inactiveDelayMilliseconds: inactiveDelayMilliseconds ?? 100,
      timeoutMilliseconds: timeoutMilliseconds ?? 3_000)
  }

  /// The pulse program firmware's resolved timing describes. The GPIO line,
  /// its physical polarity and the waits between steps remain composition
  /// owned.
  public func pulse() -> SystemPowerGPIOPulse {
    let resolved = timing
    return SystemPowerGPIOPulse(
      activeDelayMilliseconds: resolved.activeDelayMilliseconds,
      inactiveDelayMilliseconds: resolved.inactiveDelayMilliseconds,
      timeoutMilliseconds: resolved.timeoutMilliseconds)
  }
}

/// The binding-resolved timing of one GPIO restart pulse sequence.
///
/// Delays are milliseconds. `waitDelayMilliseconds` is the binding's final
/// wait after the second active edge, during which a working reset line is
/// expected to remove the machine; it is not an additional output level.
public struct DeviceTreeGPIORestartTiming: Equatable, Sendable {
  public let activeDelayMilliseconds: UInt32
  public let inactiveDelayMilliseconds: UInt32
  public let waitDelayMilliseconds: UInt32

  public init(
    activeDelayMilliseconds: UInt32, inactiveDelayMilliseconds: UInt32,
    waitDelayMilliseconds: UInt32
  ) {
    self.activeDelayMilliseconds = activeDelayMilliseconds
    self.inactiveDelayMilliseconds = inactiveDelayMilliseconds
    self.waitDelayMilliseconds = waitDelayMilliseconds
  }
}

/// One validated `gpio-restart` node.
///
/// The exact immutable GPIO specifier and provider identity are preserved in
/// the same form as `DeviceTreeGPIOPowerOffMethod`. `openSource` records the
/// binding's initial-line ownership distinction: an open-source line is not
/// driven before restart begins, while other rows are initialized inactive by
/// machine composition when it claims the line. Optional delay and priority
/// properties remain distinct from omission; `timing` and
/// `resolvedPriority` apply the binding's defaults.
public struct DeviceTreeGPIORestartMethod: Equatable, Sendable {
  /// Absolute byte offset of the method node name in the immutable tree.
  public let nodeNameOffset: UInt64
  /// Byte length of the method node name, excluding its NUL terminator.
  public let nodeNameLength: UInt64
  /// The method node's nonzero `phandle`, or zero when it has none.
  public let handle: UInt32
  /// Whether the method node has an `okay`/`ok` status or no status property.
  public let enabled: Bool
  /// Absolute byte offset of the GPIO controller node name.
  public let providerNameOffset: UInt64
  /// Byte length of the GPIO controller node name, excluding its NUL.
  public let providerNameLength: UInt64
  /// The GPIO controller's nonzero phandle.
  public let providerHandle: UInt32
  /// Absolute immutable-tree byte offset of the first GPIO specifier cell.
  public let gpioSpecifierOffset: UInt64
  /// Number of 32-bit cells in the provider's GPIO specifier. A valid row has
  /// at least two cells so the final standard flag cell exists.
  public let gpioSpecifierCells: UInt32
  /// Whether firmware describes the line as open source. Such a line is not
  /// driven inactive when the restart handler is installed.
  public let openSource: Bool
  public let activeDelayMilliseconds: UInt32?
  public let inactiveDelayMilliseconds: UInt32?
  public let waitDelayMilliseconds: UInt32?
  /// The optional restart-handler priority firmware states.
  public let priority: UInt32?

  public init(
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32, enabled: Bool,
    providerNameOffset: UInt64, providerNameLength: UInt64, providerHandle: UInt32,
    gpioSpecifierOffset: UInt64, gpioSpecifierCells: UInt32, openSource: Bool,
    activeDelayMilliseconds: UInt32?, inactiveDelayMilliseconds: UInt32?,
    waitDelayMilliseconds: UInt32?, priority: UInt32? = nil
  ) {
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.enabled = enabled
    self.providerNameOffset = providerNameOffset
    self.providerNameLength = providerNameLength
    self.providerHandle = providerHandle
    self.gpioSpecifierOffset = gpioSpecifierOffset
    self.gpioSpecifierCells = gpioSpecifierCells
    self.openSource = openSource
    self.activeDelayMilliseconds = activeDelayMilliseconds
    self.inactiveDelayMilliseconds = inactiveDelayMilliseconds
    self.waitDelayMilliseconds = waitDelayMilliseconds
    self.priority = priority
  }

  /// The restart-handler priority with the binding's default of 129 applied.
  public var resolvedPriority: UInt32 { priority ?? 129 }

  /// Whether the method node is named `name` in `tree`.
  public func nodeIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }

  /// Whether the GPIO controller node is named `name` in `tree`.
  public func providerIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: providerNameOffset, length: providerNameLength, name)
  }

  /// Cell `index` of the exact GPIO specifier, or nil when out of range.
  public func gpioSpecifierCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < gpioSpecifierCells else { return nil }
    return treeCell(tree, at: gpioSpecifierOffset + UInt64(index) * 4)
  }

  /// The standard GPIO flag bitfield in the specifier's final cell.
  public func gpioFlags<Tree: ByteSource>(_ tree: Tree) -> UInt32? {
    guard gpioSpecifierCells != 0 else { return nil }
    return gpioSpecifierCell(tree, at: gpioSpecifierCells - 1)
  }

  /// Whether the standard GPIO polarity flag is active low, or nil if the
  /// immutable specifier can no longer be read.
  public func gpioIsActiveLow<Tree: ByteSource>(_ tree: Tree) -> Bool? {
    gpioFlags(tree).map { $0 & 1 != 0 }
  }

  /// The binding's timing with omitted properties replaced by its defaults.
  public var timing: DeviceTreeGPIORestartTiming {
    DeviceTreeGPIORestartTiming(
      activeDelayMilliseconds: activeDelayMilliseconds ?? 100,
      inactiveDelayMilliseconds: inactiveDelayMilliseconds ?? 100,
      waitDelayMilliseconds: waitDelayMilliseconds ?? 3_000)
  }

  /// The pulse program firmware's resolved timing describes. The final
  /// pulse timeout is the binding's wait delay: reaching it means the CPU
  /// remained alive and the composition may try lower-priority restart
  /// handlers rather than treating the sequence as still pending.
  public func pulse() -> SystemPowerGPIOPulse {
    let resolved = timing
    return SystemPowerGPIOPulse(
      activeDelayMilliseconds: resolved.activeDelayMilliseconds,
      inactiveDelayMilliseconds: resolved.inactiveDelayMilliseconds,
      timeoutMilliseconds: resolved.waitDelayMilliseconds)
  }
}

/// Scratch for one open devicetree node in a system-power scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them. Keeping this storage caller-pinned makes the
/// reader allocation-free without imposing a devicetree-depth limit.
public struct DeviceTreeSystemPowerScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var malformedStatus = false
  var handle: UInt32?
  var sawHandle = false
  var malformedHandle = false
  var sawCompatible = false
  var malformedCompatible = false
  var syscon = false
  var powerOff = false
  var reboot = false
  var gpioPowerOff = false
  var gpioRestart = false
  var sawGPIOController = false
  var malformedGPIOController = false
  var gpioCells: UInt32?
  var sawGPIOCells = false
  var malformedGPIOCells = false
  var gpiosAt: UInt64 = 0
  var gpiosLength: UInt64 = 0
  var sawGPIOs = false
  var malformedGPIOs = false
  var input = false
  var sawInput = false
  var malformedInput = false
  var openSource = false
  var sawOpenSource = false
  var malformedOpenSource = false
  var activeDelayMilliseconds: UInt32?
  var sawActiveDelay = false
  var malformedActiveDelay = false
  var inactiveDelayMilliseconds: UInt32?
  var sawInactiveDelay = false
  var malformedInactiveDelay = false
  var restartActiveDelayMilliseconds: UInt32?
  var sawRestartActiveDelay = false
  var malformedRestartActiveDelay = false
  var restartInactiveDelayMilliseconds: UInt32?
  var sawRestartInactiveDelay = false
  var malformedRestartInactiveDelay = false
  var timeoutMilliseconds: UInt32?
  var sawTimeout = false
  var malformedTimeout = false
  var waitDelayMilliseconds: UInt32?
  var sawWaitDelay = false
  var malformedWaitDelay = false
  var priority: UInt32?
  var sawPriority = false
  var malformedPriority = false
  var addressCells: UInt32?
  var sawAddressCells = false
  var malformedAddressCells = false
  var sizeCells: UInt32?
  var sawSizeCells = false
  var malformedSizeCells = false
  var regAt: UInt64 = 0
  var regLength: UInt64 = 0
  var sawReg = false
  var malformedReg = false
  var regmap: UInt32?
  var sawRegmap = false
  var malformedRegmap = false
  var offset: UInt32?
  var sawOffset = false
  var malformedOffset = false
  var value: UInt32?
  var sawValue = false
  var malformedValue = false
  var mask: UInt32?
  var sawMask = false
  var malformedMask = false

  public init() {}
}

// DTSpec's exact status vocabulary. `fail-sss` carries a nonempty
// device-specific suffix after `fail-`; unknown strings are malformed
// firmware evidence, not another spelling of disabled.
private func systemPowerStatusIsValid<Tree: ByteSource>(_ tree: Tree, _ item: FdtItem) -> Bool {
  if treeStatusIsOkay(tree, item) { return true }
  if treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "disabled", terminated: true)
    || treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "reserved", terminated: true)
    || treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "fail", terminated: true)
  {
    return true
  }
  guard item.valueLength >= 7, tree.byteAt(item.valueAt + item.valueLength - 1) == 0 else {
    return false
  }
  let prefix: StaticString = "fail-"
  for index in 0..<prefix.utf8CodeUnitCount {
    guard tree.byteAt(item.valueAt + UInt64(index)) == prefix.utf8Start[index] else { return false }
  }
  return true
}

private func systemPowerProperty<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, _ name: StaticString
) -> Bool {
  treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
}

private func readSystemPowerCell<Tree: ByteSource>(_ tree: Tree, _ item: FdtItem) -> UInt32? {
  treeOneCell(tree, item)
}

private func scanSystemPowerCompatible<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, frame: inout DeviceTreeSystemPowerScanFrame
) {
  guard !frame.sawCompatible else {
    frame.malformedCompatible = true
    return
  }
  frame.sawCompatible = true
  guard
    let syscon = treeStringList(tree, item, holds: "syscon"),
    let powerOff = treeStringList(tree, item, holds: "syscon-poweroff"),
    let reboot = treeStringList(tree, item, holds: "syscon-reboot"),
    let gpioPowerOff = treeStringList(tree, item, holds: "gpio-poweroff"),
    let gpioRestart = treeStringList(tree, item, holds: "gpio-restart")
  else {
    frame.malformedCompatible = true
    return
  }
  frame.syscon = syscon
  frame.powerOff = powerOff
  frame.reboot = reboot
  frame.gpioPowerOff = gpioPowerOff
  frame.gpioRestart = gpioRestart
}

private func scanSystemPowerProperty<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, frame: inout DeviceTreeSystemPowerScanFrame
) {
  if systemPowerProperty(tree, item, "status") {
    guard !frame.sawStatus else {
      frame.malformedStatus = true
      return
    }
    frame.sawStatus = true
    frame.enabled = treeStatusIsOkay(tree, item)
    frame.malformedStatus = !systemPowerStatusIsValid(tree, item)
  } else if systemPowerProperty(tree, item, "phandle") {
    guard !frame.sawHandle else {
      frame.malformedHandle = true
      return
    }
    frame.sawHandle = true
    guard let handle = readSystemPowerCell(tree, item), handle != 0, handle != .max else {
      frame.malformedHandle = true
      return
    }
    frame.handle = handle
  } else if systemPowerProperty(tree, item, "compatible") {
    scanSystemPowerCompatible(tree, item, frame: &frame)
  } else if systemPowerProperty(tree, item, "gpio-controller") {
    guard !frame.sawGPIOController else {
      frame.malformedGPIOController = true
      return
    }
    frame.sawGPIOController = true
    frame.malformedGPIOController = item.valueLength != 0
  } else if systemPowerProperty(tree, item, "#gpio-cells") {
    guard !frame.sawGPIOCells else {
      frame.malformedGPIOCells = true
      return
    }
    frame.sawGPIOCells = true
    guard let cells = readSystemPowerCell(tree, item) else {
      frame.malformedGPIOCells = true
      return
    }
    frame.gpioCells = cells
  } else if systemPowerProperty(tree, item, "gpios") {
    guard !frame.sawGPIOs else {
      frame.malformedGPIOs = true
      return
    }
    frame.sawGPIOs = true
    frame.gpiosAt = item.valueAt
    frame.gpiosLength = item.valueLength
    frame.malformedGPIOs = item.valueLength < 4 || item.valueLength & 3 != 0
  } else if systemPowerProperty(tree, item, "input") {
    guard !frame.sawInput else {
      frame.malformedInput = true
      return
    }
    frame.sawInput = true
    frame.input = true
    frame.malformedInput = item.valueLength != 0
  } else if systemPowerProperty(tree, item, "open-source") {
    guard !frame.sawOpenSource else {
      frame.malformedOpenSource = true
      return
    }
    frame.sawOpenSource = true
    frame.openSource = true
    frame.malformedOpenSource = item.valueLength != 0
  } else if systemPowerProperty(tree, item, "active-delay-ms") {
    guard !frame.sawActiveDelay else {
      frame.malformedActiveDelay = true
      return
    }
    frame.sawActiveDelay = true
    guard let delay = readSystemPowerCell(tree, item) else {
      frame.malformedActiveDelay = true
      return
    }
    frame.activeDelayMilliseconds = delay
  } else if systemPowerProperty(tree, item, "inactive-delay-ms") {
    guard !frame.sawInactiveDelay else {
      frame.malformedInactiveDelay = true
      return
    }
    frame.sawInactiveDelay = true
    guard let delay = readSystemPowerCell(tree, item) else {
      frame.malformedInactiveDelay = true
      return
    }
    frame.inactiveDelayMilliseconds = delay
  } else if systemPowerProperty(tree, item, "active-delay") {
    guard !frame.sawRestartActiveDelay else {
      frame.malformedRestartActiveDelay = true
      return
    }
    frame.sawRestartActiveDelay = true
    guard let delay = readSystemPowerCell(tree, item) else {
      frame.malformedRestartActiveDelay = true
      return
    }
    frame.restartActiveDelayMilliseconds = delay
  } else if systemPowerProperty(tree, item, "inactive-delay") {
    guard !frame.sawRestartInactiveDelay else {
      frame.malformedRestartInactiveDelay = true
      return
    }
    frame.sawRestartInactiveDelay = true
    guard let delay = readSystemPowerCell(tree, item) else {
      frame.malformedRestartInactiveDelay = true
      return
    }
    frame.restartInactiveDelayMilliseconds = delay
  } else if systemPowerProperty(tree, item, "timeout-ms") {
    guard !frame.sawTimeout else {
      frame.malformedTimeout = true
      return
    }
    frame.sawTimeout = true
    guard let timeout = readSystemPowerCell(tree, item) else {
      frame.malformedTimeout = true
      return
    }
    frame.timeoutMilliseconds = timeout
  } else if systemPowerProperty(tree, item, "wait-delay") {
    guard !frame.sawWaitDelay else {
      frame.malformedWaitDelay = true
      return
    }
    frame.sawWaitDelay = true
    guard let delay = readSystemPowerCell(tree, item) else {
      frame.malformedWaitDelay = true
      return
    }
    frame.waitDelayMilliseconds = delay
  } else if systemPowerProperty(tree, item, "#address-cells") {
    guard !frame.sawAddressCells else {
      frame.malformedAddressCells = true
      return
    }
    frame.sawAddressCells = true
    guard let cells = readSystemPowerCell(tree, item) else {
      frame.malformedAddressCells = true
      return
    }
    frame.addressCells = cells
  } else if systemPowerProperty(tree, item, "#size-cells") {
    guard !frame.sawSizeCells else {
      frame.malformedSizeCells = true
      return
    }
    frame.sawSizeCells = true
    guard let cells = readSystemPowerCell(tree, item) else {
      frame.malformedSizeCells = true
      return
    }
    frame.sizeCells = cells
  } else if systemPowerProperty(tree, item, "reg") {
    guard !frame.sawReg else {
      frame.malformedReg = true
      return
    }
    frame.sawReg = true
    frame.regAt = item.valueAt
    frame.regLength = item.valueLength
  } else if systemPowerProperty(tree, item, "priority") {
    guard !frame.sawPriority else {
      frame.malformedPriority = true
      return
    }
    frame.sawPriority = true
    guard let priority = readSystemPowerCell(tree, item) else {
      frame.malformedPriority = true
      return
    }
    frame.priority = priority
  } else if systemPowerProperty(tree, item, "regmap") {
    guard !frame.sawRegmap else {
      frame.malformedRegmap = true
      return
    }
    frame.sawRegmap = true
    guard let map = readSystemPowerCell(tree, item), map != 0, map != .max else {
      frame.malformedRegmap = true
      return
    }
    frame.regmap = map
  } else if systemPowerProperty(tree, item, "offset") {
    guard !frame.sawOffset else {
      frame.malformedOffset = true
      return
    }
    frame.sawOffset = true
    guard let offset = readSystemPowerCell(tree, item) else {
      frame.malformedOffset = true
      return
    }
    frame.offset = offset
  } else if systemPowerProperty(tree, item, "value") {
    guard !frame.sawValue else {
      frame.malformedValue = true
      return
    }
    frame.sawValue = true
    guard let value = readSystemPowerCell(tree, item) else {
      frame.malformedValue = true
      return
    }
    frame.value = value
  } else if systemPowerProperty(tree, item, "mask") {
    guard !frame.sawMask else {
      frame.malformedMask = true
      return
    }
    frame.sawMask = true
    guard let mask = readSystemPowerCell(tree, item) else {
      frame.malformedMask = true
      return
    }
    frame.mask = mask
  }
}

/// A devicetree big-endian cell number when it fits in 32 bits. Any nonzero
/// cell above the least-significant cell makes the number too large; leading
/// zero cells remain exact padding.
private func systemPowerRegNumber32<Tree: ByteSource>(
  _ tree: Tree, at offset: UInt64, cells: UInt32
) -> UInt32? {
  guard cells != 0 else { return nil }
  var index: UInt32 = 0
  while index + 1 < cells {
    guard treeCell(tree, at: offset + UInt64(index) * 4) == 0 else { return nil }
    index += 1
  }
  return treeCell(tree, at: offset + UInt64(cells - 1) * 4)
}

/// Whether a devicetree big-endian cell number is at least four, without
/// needing the whole number to fit in a machine integer.
private func systemPowerRegNumberAtLeast4<Tree: ByteSource>(
  _ tree: Tree, at offset: UInt64, cells: UInt32
) -> Bool {
  var index: UInt32 = 0
  while index < cells {
    let cell = treeCell(tree, at: offset + UInt64(index) * 4)
    if index + 1 < cells {
      if cell != 0 { return true }
    } else if cell >= 4 {
      return true
    }
    index += 1
  }
  return false
}

private struct SystemPowerBusCellWidths {
  var addressCells: UInt32
  var sizeCells: UInt32
  var valid: Bool

  init(addressCells: UInt32, sizeCells: UInt32, valid: Bool = true) {
    self.addressCells = addressCells
    self.sizeCells = sizeCells
    self.valid = valid
  }
}

/// The address/size widths governing a child node's `reg` tuple. Width
/// properties apply only to the children of the node carrying them and are
/// not inherited through ancestors. When the immediate parent omits them,
/// devicetree's client defaults are two address cells and one size cell.
private func systemPowerBusCellWidths(
  parent: DeviceTreeSystemPowerScanFrame?
) -> SystemPowerBusCellWidths {
  var widths = SystemPowerBusCellWidths(addressCells: 2, sizeCells: 1)
  guard let parent else { return widths }
  if parent.malformedAddressCells || parent.malformedSizeCells { widths.valid = false }
  if let cells = parent.addressCells { widths.addressCells = cells }
  if let cells = parent.sizeCells { widths.sizeCells = cells }
  return widths
}

/// The byte offset in a method's single `reg` tuple, using the exact
/// address/size cell widths of the bus that contains the method. Nil means
/// the tuple cannot be the one 32-bit register range the power binding
/// describes.
private func systemPowerRegOffset<Tree: ByteSource>(
  _ tree: Tree, frame: DeviceTreeSystemPowerScanFrame,
  widths: SystemPowerBusCellWidths
) -> UInt32? {
  guard frame.sawReg, !frame.malformedReg, widths.valid else { return nil }
  let addressCells = widths.addressCells
  let sizeCells = widths.sizeCells
  let tupleCells = UInt64(addressCells) + UInt64(sizeCells)
  guard addressCells != 0, frame.regLength == tupleCells * 4 else { return nil }
  guard let address = systemPowerRegNumber32(tree, at: frame.regAt, cells: addressCells),
    sizeCells == 0
      || systemPowerRegNumberAtLeast4(
        tree, at: frame.regAt + UInt64(addressCells) * 4, cells: sizeCells)
  else { return nil }
  return address
}

private enum SystemPowerScanMode {
  case providers
  case methods
  case gpioProviders
  case gpioPowerOff
  case gpioRestart
}

private enum SystemPowerScanFailure: Error {
  case malformedTree
  case malformedProvider
  case malformedMethod
  case capacity
}

private func sortedProviderHandlesAreUnique(
  _ providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>
) -> Bool {
  guard providers.count > 1 else { return true }
  var index = 1
  while index < providers.count {
    let left = providers[index - 1].handle
    let right = providers[index].handle
    guard right == 0 || left != right else { return false }
    index += 1
  }
  return true
}

// One linear scan of the immutable tree. Provider scans collect only rows;
// method scans validate references against the already sorted provider rows.
// With a nil output the scan validates and counts only. The public entry
// repeats it after complete validation, so failure never publishes a partial
// method table.
private func scanSystemPowerNodes<Tree: ByteSource>(
  _ tree: Tree, mode: SystemPowerScanMode,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>?,
  writeProviders: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>?,
  writeMethods: UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeSystemPowerScanFrame>,
  writeGPIOMethods: UnsafeMutableBufferPointer<DeviceTreeGPIOPowerOffMethod>? = nil,
  writeRestartMethods: UnsafeMutableBufferPointer<DeviceTreeGPIORestartMethod>? = nil
) -> Result<Int, SystemPowerScanFailure> {
  var c = openTree(tree)
  var depth = 0
  var count = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreeSystemPowerScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      scanSystemPowerProperty(tree, item, frame: &scratchNodes[depth - 1])

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      depth -= 1
      if frame.malformedStatus || frame.malformedHandle || frame.malformedCompatible {
        return .failure(.malformedTree)
      }

      switch mode {
      case .providers:
        guard frame.syscon, let handle = frame.handle else { continue }
        if let writeProviders {
          guard count < writeProviders.count else { return .failure(.capacity) }
          writeProviders.initializeElement(
            at: count,
            to: DeviceTreeFirmwareProvider(
              nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
              handle: handle, specifierCells: 0, enabled: frame.enabled))
        }
        count += 1

      case .methods:
        guard frame.powerOff || frame.reboot else { continue }
        guard frame.powerOff != frame.reboot, !frame.gpioPowerOff, !frame.gpioRestart,
          !frame.malformedRegmap,
          !frame.malformedOffset, !frame.malformedValue, !frame.malformedMask,
          !frame.malformedPriority,
          frame.sawValue || frame.sawMask, let providers
        else { return .failure(.malformedMethod) }
        if frame.powerOff {
          guard !frame.sawPriority else { return .failure(.malformedMethod) }
        } else {
          guard (frame.priority ?? 0) <= 255 else { return .failure(.malformedMethod) }
        }
        let parent = depth != 0 ? scratchNodes[depth - 1] : nil
        var regOffset: UInt32?
        if frame.sawReg {
          let widths = systemPowerBusCellWidths(parent: parent)
          guard let parsed = systemPowerRegOffset(tree, frame: frame, widths: widths)
          else { return .failure(.malformedMethod) }
          regOffset = parsed
        }
        let offset: UInt32
        let offsetSource: DeviceTreeSystemPowerOffsetSource
        if let explicitOffset = frame.offset {
          offset = explicitOffset
          offsetSource = .offset
        } else if let regOffset {
          offset = regOffset
          offsetSource = .reg
        } else {
          return .failure(.malformedMethod)
        }
        let provider: DeviceTreeFirmwareProvider
        if let mapHandle = frame.regmap {
          guard let referenced = linkProvider(mapHandle, providers: providers), referenced.enabled,
            referenced.specifierCells == 0
          else { return .failure(.malformedMethod) }
          provider = referenced
        } else {
          guard let parent, parent.syscon, parent.enabled else {
            return .failure(.malformedMethod)
          }
          provider = DeviceTreeFirmwareProvider(
            nodeNameOffset: parent.nameOffset, nodeNameLength: parent.nameLength,
            handle: parent.handle ?? 0, specifierCells: 0, enabled: parent.enabled)
        }
        let mask = frame.sawValue ? (frame.mask ?? .max) : .max
        let value = frame.value ?? frame.mask ?? 0
        guard let write = SystemPowerRegisterWrite(offset: offset, value: value, mask: mask)
        else { return .failure(.malformedMethod) }
        if let writeMethods {
          guard count < writeMethods.count else { return .failure(.capacity) }
          writeMethods.initializeElement(
            at: count,
            to: DeviceTreeSystemPowerMethod(
              kind: frame.powerOff ? .powerOff : .restart,
              nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
              handle: frame.handle ?? 0, enabled: frame.enabled,
              mapNameOffset: provider.nodeNameOffset, mapNameLength: provider.nodeNameLength,
              mapHandle: provider.handle, write: write, offsetSource: offsetSource,
              priority: frame.priority))
        }
        count += 1

      case .gpioProviders:
        guard frame.sawGPIOController || frame.sawGPIOCells else { continue }
        guard !frame.malformedGPIOController, !frame.malformedGPIOCells,
          frame.sawGPIOController, let cells = frame.gpioCells
        else { return .failure(.malformedProvider) }
        if let writeProviders {
          guard count < writeProviders.count else { return .failure(.capacity) }
          writeProviders.initializeElement(
            at: count,
            to: DeviceTreeFirmwareProvider(
              nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
              handle: frame.handle ?? 0, specifierCells: cells, enabled: frame.enabled))
        }
        count += 1

      case .gpioPowerOff:
        guard frame.gpioPowerOff else { continue }
        guard !frame.powerOff, !frame.reboot, !frame.gpioRestart, !frame.malformedGPIOs,
          !frame.malformedInput, !frame.malformedActiveDelay,
          !frame.malformedInactiveDelay, !frame.malformedTimeout, !frame.malformedPriority,
          frame.sawGPIOs, let providers
        else { return .failure(.malformedMethod) }
        guard (frame.priority ?? 0) <= 255 else { return .failure(.malformedMethod) }
        let providerHandle = treeCell(tree, at: frame.gpiosAt)
        guard providerHandle != 0, providerHandle != .max,
          let provider = linkProvider(providerHandle, providers: providers), provider.enabled,
          provider.specifierCells >= 2,
          frame.gpiosLength == (UInt64(provider.specifierCells) + 1) * 4
        else { return .failure(.malformedMethod) }
        if let writeGPIOMethods {
          guard count < writeGPIOMethods.count else { return .failure(.capacity) }
          writeGPIOMethods.initializeElement(
            at: count,
            to: DeviceTreeGPIOPowerOffMethod(
              nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
              handle: frame.handle ?? 0, enabled: frame.enabled,
              providerNameOffset: provider.nodeNameOffset,
              providerNameLength: provider.nodeNameLength,
              providerHandle: provider.handle,
              gpioSpecifierOffset: frame.gpiosAt + 4,
              gpioSpecifierCells: provider.specifierCells,
              input: frame.input,
              activeDelayMilliseconds: frame.activeDelayMilliseconds,
              inactiveDelayMilliseconds: frame.inactiveDelayMilliseconds,
              timeoutMilliseconds: frame.timeoutMilliseconds, priority: frame.priority))
        }
        count += 1

      case .gpioRestart:
        guard frame.gpioRestart else { continue }
        guard !frame.powerOff, !frame.reboot, !frame.gpioPowerOff, !frame.malformedGPIOs,
          !frame.malformedOpenSource, !frame.malformedRestartActiveDelay,
          !frame.malformedRestartInactiveDelay, !frame.malformedWaitDelay,
          !frame.malformedPriority, frame.sawGPIOs, let providers
        else { return .failure(.malformedMethod) }
        guard (frame.priority ?? 0) <= 255 else { return .failure(.malformedMethod) }
        let providerHandle = treeCell(tree, at: frame.gpiosAt)
        guard providerHandle != 0, providerHandle != .max,
          let provider = linkProvider(providerHandle, providers: providers), provider.enabled,
          provider.specifierCells >= 2,
          frame.gpiosLength == (UInt64(provider.specifierCells) + 1) * 4
        else { return .failure(.malformedMethod) }
        if let writeRestartMethods {
          guard count < writeRestartMethods.count else { return .failure(.capacity) }
          writeRestartMethods.initializeElement(
            at: count,
            to: DeviceTreeGPIORestartMethod(
              nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
              handle: frame.handle ?? 0, enabled: frame.enabled,
              providerNameOffset: provider.nodeNameOffset,
              providerNameLength: provider.nodeNameLength,
              providerHandle: provider.handle,
              gpioSpecifierOffset: frame.gpiosAt + 4,
              gpioSpecifierCells: provider.specifierCells,
              openSource: frame.openSource,
              activeDelayMilliseconds: frame.restartActiveDelayMilliseconds,
              inactiveDelayMilliseconds: frame.restartInactiveDelayMilliseconds,
              waitDelayMilliseconds: frame.waitDelayMilliseconds,
              priority: frame.priority))
        }
        count += 1
      }

    default:
      break
    }
  }
  return .success(count)
}

/// Read every `syscon-poweroff` and `syscon-reboot` method of a flattened
/// devicetree, in devicetree order.
///
/// `methods` receives one initialized row per method, up to the returned
/// method count. `providers` is caller-pinned validation scratch whose
/// initialized leading prefix is filled with the syscon nodes used for exact
/// phandle resolution; it is sorted by phandle when the read succeeds.
/// `scratchNodes` needs one element per level of node nesting.
///
/// Validation follows the binding exactly: `regmap` must name an enabled node
/// whose compatible strings include `syscon`, or in the modern structural
/// form the method's parent node itself must be an enabled syscon; either
/// `offset` or the address of one exact-width `reg` tuple is required, with
/// `offset` winning when both are present; `value`
/// is required except for the binding's legacy mask-only form, where the mask
/// is the value of a whole-register write; an absent mask means a
/// whole-register write; a zero
/// mask, an unaligned offset or bits outside the mask are malformed. Disabled
/// method nodes remain visible with `enabled` false, but their references and
/// write shapes are still validated so firmware cannot hide contradictory
/// evidence in an inactive row. Validation and counting finish before the
/// first method output byte is written; the reader allocates nothing and a
/// failure leaves method output untouched.
public func deviceTreeSystemPowerMethods<Tree: ByteSource>(
  _ tree: Tree,
  into methods: UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>,
  providers: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeSystemPowerScanFrame>
) -> Result<DeviceTreeSystemPowerTables, DeviceTreeSystemPowerFailure> {
  func map(_ failure: SystemPowerScanFailure) -> DeviceTreeSystemPowerFailure {
    switch failure {
    case .malformedTree: return .malformedTree
    case .malformedProvider: return .malformedProvider
    case .malformedMethod: return .malformedMethod
    case .capacity: return .capacity
    }
  }

  let providerCountScan = scanSystemPowerNodes(
    tree, mode: .providers, providers: nil, writeProviders: nil,
    writeMethods: nil as UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
    scratchNodes: scratchNodes)
  let providerCount: Int
  switch providerCountScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count): providerCount = count
  }
  guard providerCount <= providers.count else { return .failure(.capacity) }

  let providerWriteScan = scanSystemPowerNodes(
    tree, mode: .providers, providers: nil, writeProviders: providers,
    writeMethods: nil as UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
    scratchNodes: scratchNodes)
  switch providerWriteScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count): guard count == providerCount else { return .failure(.malformedTree) }
  }
  sortLinkProviders(providers, count: providerCount)
  let initializedProviders = UnsafeBufferPointer(
    start: providers.baseAddress, count: providerCount)
  guard sortedProviderHandlesAreUnique(initializedProviders) else {
    return .failure(.malformedProvider)
  }

  let methodCountScan = scanSystemPowerNodes(
    tree, mode: .methods, providers: initializedProviders, writeProviders: nil,
    writeMethods: nil as UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
    scratchNodes: scratchNodes)
  let methodCount: Int
  switch methodCountScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count): methodCount = count
  }
  guard methodCount <= methods.count else { return .failure(.capacity) }

  let methodWriteScan = scanSystemPowerNodes(
    tree, mode: .methods, providers: initializedProviders, writeProviders: nil,
    writeMethods: methods, scratchNodes: scratchNodes)
  switch methodWriteScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count):
    guard count == methodCount else { return .failure(.malformedTree) }
    return .success(
      DeviceTreeSystemPowerTables(providerCount: providerCount, methodCount: methodCount))
  }
}


/// Read every `gpio-poweroff` method of a flattened devicetree, in devicetree
/// order.
///
/// `methods` receives one initialized row per method, up to the returned
/// method count. `providers` is caller-pinned validation scratch whose
/// initialized leading prefix is filled with valid GPIO controller nodes used
/// for exact phandle resolution; it is sorted by phandle when the read
/// succeeds. `scratchNodes` needs one element per level of node nesting.
///
/// Validation follows the GPIO and power-off bindings exactly: a provider
/// must carry an empty `gpio-controller` property and a one-cell
/// `#gpio-cells`; the method's singular `gpios` tuple must contain exactly
/// one reference of that provider's width; the width must be at least two so
/// the standard final flag cell can state active-high or active-low polarity;
/// `input` is valid only as an empty boolean property; and delay properties
/// are single cells. Unknown or disabled providers, extra GPIO tuples,
/// missing specifiers, contradictory power-method compatibles and malformed
/// delays fail closed. Disabled method rows remain visible with `enabled`
/// false but are still validated. Validation and counting finish before the
/// first method output byte is written; the reader allocates nothing and a
/// failure leaves method output untouched.
public func deviceTreeGPIOPowerOffMethods<Tree: ByteSource>(
  _ tree: Tree,
  into methods: UnsafeMutableBufferPointer<DeviceTreeGPIOPowerOffMethod>,
  providers: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeSystemPowerScanFrame>
) -> Result<DeviceTreeSystemPowerTables, DeviceTreeSystemPowerFailure> {
  func map(_ failure: SystemPowerScanFailure) -> DeviceTreeSystemPowerFailure {
    switch failure {
    case .malformedTree: return .malformedTree
    case .malformedProvider: return .malformedProvider
    case .malformedMethod: return .malformedMethod
    case .capacity: return .capacity
    }
  }

  let providerCountScan = scanSystemPowerNodes(
    tree, mode: .gpioProviders, providers: nil, writeProviders: nil,
    writeMethods: nil as UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
    scratchNodes: scratchNodes)
  let providerCount: Int
  switch providerCountScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count): providerCount = count
  }
  guard providerCount <= providers.count else { return .failure(.capacity) }

  let providerWriteScan = scanSystemPowerNodes(
    tree, mode: .gpioProviders, providers: nil, writeProviders: providers,
    writeMethods: nil as UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
    scratchNodes: scratchNodes)
  switch providerWriteScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count): guard count == providerCount else { return .failure(.malformedTree) }
  }
  sortLinkProviders(providers, count: providerCount)
  let initializedProviders = UnsafeBufferPointer(
    start: providers.baseAddress, count: providerCount)
  guard sortedProviderHandlesAreUnique(initializedProviders) else {
    return .failure(.malformedProvider)
  }

  let methodCountScan = scanSystemPowerNodes(
    tree, mode: .gpioPowerOff, providers: initializedProviders, writeProviders: nil,
    writeMethods: nil as UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
    scratchNodes: scratchNodes)
  let methodCount: Int
  switch methodCountScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count): methodCount = count
  }
  guard methodCount <= methods.count else { return .failure(.capacity) }

  let methodWriteScan = scanSystemPowerNodes(
    tree, mode: .gpioPowerOff, providers: initializedProviders, writeProviders: nil,
    writeMethods: nil as UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
    scratchNodes: scratchNodes, writeGPIOMethods: methods)
  switch methodWriteScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count):
    guard count == methodCount else { return .failure(.malformedTree) }
    return .success(
      DeviceTreeSystemPowerTables(providerCount: providerCount, methodCount: methodCount))
  }
}

/// Read every `gpio-restart` method of a flattened devicetree, in devicetree
/// order.
///
/// The output and scratch ownership match `deviceTreeGPIOPowerOffMethods`.
/// Validation follows the restart binding exactly: `gpios` is one tuple whose
/// provider is an enabled GPIO controller with at least the standard pin and
/// flag cells; `open-source` is empty; `active-delay`, `inactive-delay` and
/// `wait-delay` are single millisecond cells; and `priority` is in the
/// restart-handler range 0...255. Contradictory power-method compatibles,
/// missing or extra GPIO tuples, unknown or disabled providers and malformed
/// optional properties fail closed. Disabled rows remain visible but are
/// still validated. Validation and counting complete before output is
/// written; a failure leaves method storage untouched.
public func deviceTreeGPIORestartMethods<Tree: ByteSource>(
  _ tree: Tree,
  into methods: UnsafeMutableBufferPointer<DeviceTreeGPIORestartMethod>,
  providers: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeSystemPowerScanFrame>
) -> Result<DeviceTreeSystemPowerTables, DeviceTreeSystemPowerFailure> {
  func map(_ failure: SystemPowerScanFailure) -> DeviceTreeSystemPowerFailure {
    switch failure {
    case .malformedTree: return .malformedTree
    case .malformedProvider: return .malformedProvider
    case .malformedMethod: return .malformedMethod
    case .capacity: return .capacity
    }
  }

  let providerCountScan = scanSystemPowerNodes(
    tree, mode: .gpioProviders, providers: nil, writeProviders: nil,
    writeMethods: nil as UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
    scratchNodes: scratchNodes)
  let providerCount: Int
  switch providerCountScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count): providerCount = count
  }
  guard providerCount <= providers.count else { return .failure(.capacity) }

  let providerWriteScan = scanSystemPowerNodes(
    tree, mode: .gpioProviders, providers: nil, writeProviders: providers,
    writeMethods: nil as UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
    scratchNodes: scratchNodes)
  switch providerWriteScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count): guard count == providerCount else { return .failure(.malformedTree) }
  }
  sortLinkProviders(providers, count: providerCount)
  let initializedProviders = UnsafeBufferPointer(
    start: providers.baseAddress, count: providerCount)
  guard sortedProviderHandlesAreUnique(initializedProviders) else {
    return .failure(.malformedProvider)
  }

  let methodCountScan = scanSystemPowerNodes(
    tree, mode: .gpioRestart, providers: initializedProviders, writeProviders: nil,
    writeMethods: nil as UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
    scratchNodes: scratchNodes)
  let methodCount: Int
  switch methodCountScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count): methodCount = count
  }
  guard methodCount <= methods.count else { return .failure(.capacity) }

  let methodWriteScan = scanSystemPowerNodes(
    tree, mode: .gpioRestart, providers: initializedProviders, writeProviders: nil,
    writeMethods: nil as UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>?,
    scratchNodes: scratchNodes, writeRestartMethods: methods)
  switch methodWriteScan {
  case .failure(let failure): return .failure(map(failure))
  case .success(let count):
    guard count == methodCount else { return .failure(.malformedTree) }
    return .success(
      DeviceTreeSystemPowerTables(providerCount: providerCount, methodCount: methodCount))
  }
}
