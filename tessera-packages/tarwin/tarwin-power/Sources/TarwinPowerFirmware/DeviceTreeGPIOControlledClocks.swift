import KCore
import TarwinBoot

// GPIO-controlled clock providers. The generic clock-link reader proves the
// shape of every `clocks` tuple; this reader adds the two simple bindings
// whose parent selection or gate control is itself firmware-described GPIO
// evidence. Rows are immutable evidence only: machine composition owns the
// GPIO controller, clock-controller registration, rate-cache lifetime and
// every actuation.

/// Which simple GPIO-controlled clock binding one provider node uses.
public enum DeviceTreeGPIOControlledClockKind: UInt8, Equatable, Sendable {
  /// A `gpio-gate-clock`: the GPIO enables or disables at most one parent.
  case gate = 1
  /// A `gpio-mux-clock`: the GPIO selects one of exactly two parents.
  case mux = 2
}

/// One parent endpoint of a GPIO-controlled clock.
///
/// The specifier remains in immutable tree memory because its leading cells
/// belong to the parent provider's own clock-binding vocabulary. `handle` is
/// the parent provider's nonzero phandle.
public struct DeviceTreeGPIOControlledClockParent: Equatable, Sendable {
  public let handle: UInt32
  public let specifierOffset: UInt64
  public let specifierCells: UInt32

  public init(handle: UInt32, specifierOffset: UInt64, specifierCells: UInt32) {
    self.handle = handle
    self.specifierOffset = specifierOffset
    self.specifierCells = specifierCells
  }

  /// Cell `index` of the exact clock specifier, or nil when out of range.
  public func specifierCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < specifierCells else { return nil }
    return treeCell(tree, at: specifierOffset + UInt64(index) * 4)
  }
}

/// The parent topology of one GPIO-controlled clock.
public enum DeviceTreeGPIOControlledClockControl: Equatable, Sendable {
  /// A gate with no parent or with its one optional parent. Firmware permits
  /// the parent property to be absent; absence is not a zero-frequency fact.
  case gate(parent: DeviceTreeGPIOControlledClockParent?)
  /// A multiplexer whose GPIO selects between its first and second parent.
  case mux(
    first: DeviceTreeGPIOControlledClockParent,
    second: DeviceTreeGPIOControlledClockParent)
}

/// One validated `gpio-gate-clock` or `gpio-mux-clock` provider node.
///
/// Node identity is immutable tree position rather than a nonunique name.
/// The GPIO specifier is likewise preserved by immutable-tree offset because
/// leading cells belong to the GPIO controller. The final cell is the standard
/// GPIO flag field; `gpioIsActiveLow` exposes its polarity bit without giving
/// meaning to controller-specific leading cells. A disabled clock row remains
/// inert evidence, but malformed references are still refused rather than
/// hidden by that status.
public struct DeviceTreeGPIOControlledClock: Equatable, Sendable {
  public let kind: DeviceTreeGPIOControlledClockKind
  public let nodeNameOffset: UInt64
  public let nodeNameLength: UInt64
  public let handle: UInt32
  public let enabled: Bool
  public let gpioProviderNameOffset: UInt64
  public let gpioProviderNameLength: UInt64
  public let gpioProviderHandle: UInt32
  public let gpioSpecifierOffset: UInt64
  public let gpioSpecifierCells: UInt32
  public let control: DeviceTreeGPIOControlledClockControl

  public init(
    kind: DeviceTreeGPIOControlledClockKind,
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32, enabled: Bool,
    gpioProviderNameOffset: UInt64, gpioProviderNameLength: UInt64,
    gpioProviderHandle: UInt32, gpioSpecifierOffset: UInt64, gpioSpecifierCells: UInt32,
    control: DeviceTreeGPIOControlledClockControl
  ) {
    self.kind = kind
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.enabled = enabled
    self.gpioProviderNameOffset = gpioProviderNameOffset
    self.gpioProviderNameLength = gpioProviderNameLength
    self.gpioProviderHandle = gpioProviderHandle
    self.gpioSpecifierOffset = gpioSpecifierOffset
    self.gpioSpecifierCells = gpioSpecifierCells
    self.control = control
  }

  /// Whether the clock node is named `name` in `tree`.
  public func nodeIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }

  /// Whether the GPIO controller node is named `name` in `tree`.
  public func gpioProviderIsNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: gpioProviderNameOffset, length: gpioProviderNameLength, name)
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

  /// Whether the standard GPIO polarity flag is active low.
  public func gpioIsActiveLow<Tree: ByteSource>(_ tree: Tree) -> Bool? {
    gpioFlags(tree).map { $0 & 1 != 0 }
  }
}

/// How much caller-pinned storage a GPIO-controlled-clock read initialized.
public struct DeviceTreeGPIOControlledClockTables: Equatable, Sendable {
  /// Initialized leading elements of GPIO-provider validation scratch.
  public let gpioProviderCount: Int
  /// Initialized leading elements of the clock-row output.
  public let clockCount: Int

  public init(gpioProviderCount: Int, clockCount: Int) {
    self.gpioProviderCount = gpioProviderCount
    self.clockCount = clockCount
  }
}

/// Why GPIO-controlled clocks could not be decoded.
public enum DeviceTreeGPIOControlledClockFailure: UInt8, Equatable, Sendable, Error {
  /// The flattened tree or a universal `status`/`phandle`/`compatible`
  /// property is malformed.
  case malformedTree = 1
  /// A GPIO controller omits or misshapes `gpio-controller` or
  /// `#gpio-cells`, or two GPIO providers carry one nonzero phandle.
  case malformedProvider = 2
  /// A GPIO-controlled clock violates its binding: wrong or repeated
  /// required properties, nonzero `#clock-cells`, missing or excess parent
  /// tuples, unknown/disabled/self parents, a missing GPIO tuple, an
  /// unknown/disabled GPIO provider, wrong specifier width, a provider width
  /// without a final standard flag cell, or an additional property outside
  /// the binding's closed vocabulary.
  case malformedClock = 3
  /// The caller's row, GPIO-provider or node-depth storage is too small.
  case capacity = 4
}

/// Scratch state for one open node while GPIO-controlled clocks are scanned.
/// The decoder owns the contents; callers provide pinned storage only.
public struct DeviceTreeGPIOControlledClockScanFrame: Equatable, Sendable {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var handle: UInt32?
  var gate = false
  var mux = false
  var treeMalformed = false
  var compatibleMalformed = false
  var providerCells: UInt32?
  var clocksAt: UInt64 = 0
  var clocksLength: UInt64 = 0
  var enableGPIOAt: UInt64 = 0
  var enableGPIOLength: UInt64 = 0
  var selectGPIOAt: UInt64 = 0
  var selectGPIOLength: UInt64 = 0
  var gpioController = false
  var gpioCells: UInt32?
  var sawStatus = false
  var sawHandle = false
  var sawCompatible = false
  var sawProviderCells = false
  var sawClocks = false
  var sawEnableGPIO = false
  var sawSelectGPIO = false
  var sawGPIOController = false
  var sawGPIOCells = false
  var malformedProviderCells = false
  var malformedClocks = false
  var malformedEnableGPIO = false
  var malformedSelectGPIO = false
  var malformedGPIOController = false
  var malformedGPIOCells = false
  var unknownProperty = false

  public init() {}
}

private enum GPIOControlledClockScanFailure: Error {
  case malformedTree
  case malformedProvider
  case malformedClock
  case capacity
}

private enum GPIOControlledClockScanMode {
  case gpioProviders
  case clocks
}

private func gpioControlledClockProperty<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, _ name: StaticString
) -> Bool {
  treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, name)
}

private func scanGPIOControlledClockProperty<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem, frame: inout DeviceTreeGPIOControlledClockScanFrame
) {
  if gpioControlledClockProperty(tree, item, "status") {
    guard !frame.sawStatus else {
      frame.treeMalformed = true
      return
    }
    frame.sawStatus = true
    frame.enabled = treeStatusIsOkay(tree, item)
  } else if gpioControlledClockProperty(tree, item, "phandle") {
    guard !frame.sawHandle, let handle = treeOneCell(tree, item), handle != 0, handle != .max else {
      frame.treeMalformed = true
      return
    }
    frame.sawHandle = true
    frame.handle = handle
  } else if gpioControlledClockProperty(tree, item, "compatible") {
    guard !frame.sawCompatible else {
      frame.treeMalformed = true
      return
    }
    frame.sawCompatible = true
    guard
      let gate = treeStringList(tree, item, holds: "gpio-gate-clock"),
      let mux = treeStringList(tree, item, holds: "gpio-mux-clock")
    else {
      frame.treeMalformed = true
      return
    }
    frame.gate = gate
    frame.mux = mux
    if gate || mux {
      let exactGate = treeBytesEqual(
        tree, at: item.valueAt, length: item.valueLength, "gpio-gate-clock", terminated: true)
      let exactMux = treeBytesEqual(
        tree, at: item.valueAt, length: item.valueLength, "gpio-mux-clock", terminated: true)
      frame.compatibleMalformed = gate == mux || !(exactGate || exactMux)
    }
  } else if gpioControlledClockProperty(tree, item, "#clock-cells") {
    guard !frame.sawProviderCells else {
      frame.malformedProviderCells = true
      return
    }
    frame.sawProviderCells = true
    if let cells = treeOneCell(tree, item) {
      frame.providerCells = cells
    } else {
      frame.malformedProviderCells = true
    }
  } else if gpioControlledClockProperty(tree, item, "clocks") {
    guard !frame.sawClocks else {
      frame.malformedClocks = true
      return
    }
    frame.sawClocks = true
    frame.clocksAt = item.valueAt
    frame.clocksLength = item.valueLength
  } else if gpioControlledClockProperty(tree, item, "enable-gpios") {
    guard !frame.sawEnableGPIO else {
      frame.malformedEnableGPIO = true
      return
    }
    frame.sawEnableGPIO = true
    frame.enableGPIOAt = item.valueAt
    frame.enableGPIOLength = item.valueLength
  } else if gpioControlledClockProperty(tree, item, "select-gpios") {
    guard !frame.sawSelectGPIO else {
      frame.malformedSelectGPIO = true
      return
    }
    frame.sawSelectGPIO = true
    frame.selectGPIOAt = item.valueAt
    frame.selectGPIOLength = item.valueLength
  } else if gpioControlledClockProperty(tree, item, "gpio-controller") {
    guard !frame.sawGPIOController else {
      frame.malformedGPIOController = true
      return
    }
    frame.sawGPIOController = true
    frame.gpioController = item.valueLength == 0
    frame.malformedGPIOController = item.valueLength != 0
  } else if gpioControlledClockProperty(tree, item, "#gpio-cells") {
    guard !frame.sawGPIOCells else {
      frame.malformedGPIOCells = true
      return
    }
    frame.sawGPIOCells = true
    if let cells = treeOneCell(tree, item) {
      frame.gpioCells = cells
    } else {
      frame.malformedGPIOCells = true
    }
  } else {
    // Both clock bindings use additionalProperties:false. Record the fact
    // even before `compatible` is read; it is enforced only for these nodes.
    frame.unknownProperty = true
  }
}

private func gpioControlledClockParent<Tree: ByteSource>(
  _ tree: Tree, at offset: UInt64, end: UInt64,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>
) -> (parent: DeviceTreeGPIOControlledClockParent, next: UInt64)? {
  guard end >= offset, end - offset >= 4 else { return nil }
  let handle = treeCell(tree, at: offset)
  guard handle != 0, handle != .max,
    let provider = linkProvider(handle, providers: providers), provider.enabled
  else { return nil }
  let tupleLength = 4 + UInt64(provider.specifierCells) * 4
  guard end - offset >= tupleLength else { return nil }
  return (
    DeviceTreeGPIOControlledClockParent(
      handle: handle, specifierOffset: offset + 4,
      specifierCells: provider.specifierCells),
    offset + tupleLength
  )
}

private func validateGPIOControlledClockParents<Tree: ByteSource>(
  _ tree: Tree, frame: DeviceTreeGPIOControlledClockScanFrame,
  providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>
) -> DeviceTreeGPIOControlledClockControl? {
  func selfParent(_ parent: DeviceTreeGPIOControlledClockParent) -> Bool {
    guard let selfHandle = frame.handle else { return false }
    return parent.handle == selfHandle
  }

  if frame.gate {
    guard !frame.sawSelectGPIO, frame.sawEnableGPIO else { return nil }
    guard frame.sawClocks else { return .gate(parent: nil) }
    guard frame.clocksLength != 0,
      let first = gpioControlledClockParent(
        tree, at: frame.clocksAt, end: frame.clocksAt + frame.clocksLength,
        providers: providers),
      first.next == frame.clocksAt + frame.clocksLength,
      !selfParent(first.parent)
    else { return nil }
    return .gate(parent: first.parent)
  }

  guard frame.mux, !frame.sawEnableGPIO, frame.sawSelectGPIO, frame.sawClocks,
    frame.clocksLength != 0
  else { return nil }
  let end = frame.clocksAt + frame.clocksLength
  guard
    let first = gpioControlledClockParent(
      tree, at: frame.clocksAt, end: end, providers: providers),
    let second = gpioControlledClockParent(
      tree, at: first.next, end: end, providers: providers),
    second.next == end,
    !selfParent(first.parent), !selfParent(second.parent)
  else { return nil }
  return .mux(first: first.parent, second: second.parent)
}

private func scanGPIOControlledClockNodes<Tree: ByteSource>(
  _ tree: Tree,
  mode: GPIOControlledClockScanMode,
  clockProviders: UnsafeBufferPointer<DeviceTreeFirmwareProvider>?,
  gpioProviders: UnsafeBufferPointer<DeviceTreeFirmwareProvider>?,
  writeGPIOProviders: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>?,
  writeClocks: UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClock>?,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClockScanFrame>
) -> Result<Int, GPIOControlledClockScanFailure> {
  var cursor = openTree(tree)
  var depth = 0
  var count = 0

  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreeGPIOControlledClockScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      scanGPIOControlledClockProperty(tree, item, frame: &scratchNodes[depth - 1])

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      depth -= 1
      if frame.treeMalformed { return .failure(.malformedTree) }

      switch mode {
      case .gpioProviders:
        // A node whose compatible makes it a GPIO-controlled clock is
        // never a GPIO-provider candidate here: the simple clock bindings
        // are a closed vocabulary in which `gpio-controller` and
        // `#gpio-cells` are additional properties, so the clock pass is
        // where such a node fails as a malformed clock. Treating it as a
        // provider candidate instead would report one malformed clock as
        // malformed provider evidence it never was.
        guard !frame.gate, !frame.mux else { continue }
        guard frame.sawGPIOController || frame.sawGPIOCells else { continue }
        guard frame.gpioController, let cells = frame.gpioCells,
          !frame.malformedGPIOController, !frame.malformedGPIOCells
        else { return .failure(.malformedProvider) }
        if let writeGPIOProviders {
          guard count < writeGPIOProviders.count else { return .failure(.capacity) }
          writeGPIOProviders.initializeElement(
            at: count,
            to: DeviceTreeFirmwareProvider(
              nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
              handle: frame.handle ?? 0, specifierCells: cells, enabled: frame.enabled))
        }
        count += 1

      case .clocks:
        guard frame.gate || frame.mux else { continue }
        guard frame.gate != frame.mux, !frame.compatibleMalformed, !frame.malformedProviderCells,
          !frame.malformedClocks, !frame.malformedEnableGPIO,
          !frame.malformedSelectGPIO, !frame.sawGPIOController, !frame.sawGPIOCells,
          !frame.unknownProperty,
          frame.providerCells == 0,
          let clockProviders, let gpioProviders,
          let control = validateGPIOControlledClockParents(
            tree, frame: frame, providers: clockProviders)
        else { return .failure(.malformedClock) }

        let gpioAt = frame.gate ? frame.enableGPIOAt : frame.selectGPIOAt
        let gpioLength = frame.gate ? frame.enableGPIOLength : frame.selectGPIOLength
        guard gpioLength >= 4, gpioLength & 3 == 0 else {
          return .failure(.malformedClock)
        }
        let gpioHandle = treeCell(tree, at: gpioAt)
        guard gpioHandle != 0, gpioHandle != .max,
          let gpioProvider = linkProvider(gpioHandle, providers: gpioProviders),
          gpioProvider.enabled, gpioProvider.specifierCells >= 2,
          gpioLength == (UInt64(gpioProvider.specifierCells) + 1) * 4
        else { return .failure(.malformedClock) }

        if let writeClocks {
          guard count < writeClocks.count else { return .failure(.capacity) }
          writeClocks.initializeElement(
            at: count,
            to: DeviceTreeGPIOControlledClock(
              kind: frame.gate ? .gate : .mux,
              nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
              handle: frame.handle ?? 0, enabled: frame.enabled,
              gpioProviderNameOffset: gpioProvider.nodeNameOffset,
              gpioProviderNameLength: gpioProvider.nodeNameLength,
              gpioProviderHandle: gpioProvider.handle,
              gpioSpecifierOffset: gpioAt + 4,
              gpioSpecifierCells: gpioProvider.specifierCells,
              control: control))
        }
        count += 1
      }

    default:
      break
    }
  }
  guard depth == 0 else { return .failure(.malformedTree) }
  return .success(count)
}

private func gpioControlledClockFailure(
  _ failure: GPIOControlledClockScanFailure
) -> DeviceTreeGPIOControlledClockFailure {
  switch failure {
  case .malformedTree: return .malformedTree
  case .malformedProvider: return .malformedProvider
  case .malformedClock: return .malformedClock
  case .capacity: return .capacity
  }
}

private func nonzeroGPIOProviderHandlesAreUnique(
  _ providers: UnsafeBufferPointer<DeviceTreeFirmwareProvider>
) -> Bool {
  guard providers.count > 1 else { return true }
  for index in 1..<providers.count {
    let left = providers[index - 1].handle
    let right = providers[index].handle
    if left != 0, left == right { return false }
  }
  return true
}

/// Read every `gpio-gate-clock` and `gpio-mux-clock` provider of a flattened
/// devicetree in tree order.
///
/// `clockProviders` must be the initialized, handle-sorted provider prefix
/// produced by `deviceTreeClocks` for the same immutable tree. The generic
/// pass has already validated consumer tuple widths; this decoder adds the
/// exact closed GPIO-clock bindings. A gate requires `enable-gpios` and has
/// at most one parent; a mux requires `select-gpios` and exactly two parents.
/// Both require `#clock-cells` zero and a GPIO tuple whose width is exactly
/// the enabled controller's variable specifier width, which must leave the
/// standard flag cell as its final cell. Rows are validated and counted before
/// the first output byte is written, so failure leaves clock output untouched.
/// `gpioProviders` is caller-pinned validation scratch sorted by phandle on
/// success, and `scratchNodes` needs one element per level of node nesting.
///
/// The reader performs no clock or GPIO actuation. Selecting a mux input,
/// enabling a gate, joining parent rates and registering clock-provider
/// operations remain serialized machine-composition responsibilities.
public func deviceTreeGPIOControlledClocks<Tree: ByteSource>(
  _ tree: Tree,
  clockProviders: UnsafeBufferPointer<DeviceTreeFirmwareProvider>,
  into clocks: UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClock>,
  gpioProviders: UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClockScanFrame>
) -> Result<DeviceTreeGPIOControlledClockTables, DeviceTreeGPIOControlledClockFailure> {
  let providerCountScan = scanGPIOControlledClockNodes(
    tree, mode: .gpioProviders, clockProviders: nil, gpioProviders: nil,
    writeGPIOProviders: nil,
    writeClocks: nil as UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClock>?,
    scratchNodes: scratchNodes)
  let providerCount: Int
  switch providerCountScan {
  case .failure(let failure): return .failure(gpioControlledClockFailure(failure))
  case .success(let count): providerCount = count
  }
  guard providerCount <= gpioProviders.count else { return .failure(.capacity) }

  let providerWriteScan = scanGPIOControlledClockNodes(
    tree, mode: .gpioProviders, clockProviders: nil, gpioProviders: nil,
    writeGPIOProviders: gpioProviders,
    writeClocks: nil as UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClock>?,
    scratchNodes: scratchNodes)
  switch providerWriteScan {
  case .failure(let failure): return .failure(gpioControlledClockFailure(failure))
  case .success(let count):
    guard count == providerCount else { return .failure(.malformedTree) }
  }
  sortLinkProviders(gpioProviders, count: providerCount)
  let initializedGPIOProviders = UnsafeBufferPointer(
    start: gpioProviders.baseAddress, count: providerCount)
  guard nonzeroGPIOProviderHandlesAreUnique(initializedGPIOProviders) else {
    return .failure(.malformedProvider)
  }

  let clockCountScan = scanGPIOControlledClockNodes(
    tree, mode: .clocks, clockProviders: clockProviders,
    gpioProviders: initializedGPIOProviders,
    writeGPIOProviders: nil,
    writeClocks: nil as UnsafeMutableBufferPointer<DeviceTreeGPIOControlledClock>?,
    scratchNodes: scratchNodes)
  let clockCount: Int
  switch clockCountScan {
  case .failure(let failure): return .failure(gpioControlledClockFailure(failure))
  case .success(let count): clockCount = count
  }
  guard clockCount <= clocks.count else { return .failure(.capacity) }

  let clockWriteScan = scanGPIOControlledClockNodes(
    tree, mode: .clocks, clockProviders: clockProviders,
    gpioProviders: initializedGPIOProviders,
    writeGPIOProviders: nil, writeClocks: clocks,
    scratchNodes: scratchNodes)
  switch clockWriteScan {
  case .failure(let failure): return .failure(gpioControlledClockFailure(failure))
  case .success(let count):
    guard count == clockCount else { return .failure(.malformedTree) }
    return .success(
      DeviceTreeGPIOControlledClockTables(
        gpioProviderCount: providerCount, clockCount: clockCount))
  }
}
