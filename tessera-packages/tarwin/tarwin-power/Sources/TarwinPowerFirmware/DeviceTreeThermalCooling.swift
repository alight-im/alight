import KCore
import TarwinBoot
import TarwinPower

// Devicetree thermal cooling evidence. Thermal zones and trips describe heat;
// this reader preserves the separate cooling-device topology that firmware
// uses to say which passive or active device may act at which trip. It
// validates the whole association surface before publishing map rows and keeps
// actuation policy outside the decoder.

/// One devicetree node that can be the target of a `cooling-device` reference.
///
/// The row is present for every node carrying `#cooling-cells`, whether or not
/// a thermal map references it. `specifierCells` is exactly two or three as the
/// thermal cooling-device binding requires. `handle` is zero when the provider
/// node has no phandle; such a provider is visible firmware evidence but cannot
/// be referenced. Disabled providers are retained for audit, while references
/// to them are malformed.
public struct DeviceTreeThermalCoolingProvider: Equatable, Sendable {
  /// Absolute byte offset of the provider node name in the immutable tree.
  public let nodeNameOffset: UInt64
  /// Byte length of the provider node name, excluding its NUL terminator.
  public let nodeNameLength: UInt64
  /// The provider's nonzero phandle, or zero when it has none.
  public let handle: UInt32
  /// The exact `#cooling-cells` width, two or three.
  public let specifierCells: UInt32
  /// Whether the node itself is enabled by `status`.
  public let enabled: Bool

  public init(
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32,
    specifierCells: UInt32, enabled: Bool
  ) {
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.specifierCells = specifierCells
    self.enabled = enabled
  }

  /// Whether the provider node is named `name` in `tree`.
  public func isNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }
}

/// One valid trip node inside a thermal zone's `trips` container.
///
/// Trip rows are sorted by phandle rather than tree order so cooling-map
/// validation is logarithmic in the number of trips. A trip without a phandle
/// has `handle == zero` and cannot be referenced by a cooling map. Zone node
/// identity is the immutable offset of the zone's node name; because node names
/// occur in the structure stream, that offset is unique even when two zones use
/// the same text.
public struct DeviceTreeThermalCoolingTrip: Equatable, Sendable {
  /// Absolute byte offset of the containing zone's node name in the immutable tree.
  public let zoneNameOffset: UInt64
  /// Byte length of the containing zone's node name.
  public let zoneNameLength: UInt64
  /// Absolute byte offset of the trip node name in the immutable tree.
  public let nodeNameOffset: UInt64
  /// Byte length of the trip node name.
  public let nodeNameLength: UInt64
  /// The trip's nonzero phandle, or zero when it has none.
  public let handle: UInt32
  /// The exact signed `temperature` property in millidegrees Celsius.
  public let temperatureMillidegrees: Int
  /// The exact unsigned `hysteresis` property in millidegrees Celsius.
  public let hysteresisMillidegrees: UInt32
  /// The validated active/passive/hot/critical trip kind.
  public let kind: ThermalTripKind

  public init(
    zoneNameOffset: UInt64, zoneNameLength: UInt64,
    nodeNameOffset: UInt64, nodeNameLength: UInt64, handle: UInt32,
    temperatureMillidegrees: Int, hysteresisMillidegrees: UInt32,
    kind: ThermalTripKind
  ) {
    self.zoneNameOffset = zoneNameOffset
    self.zoneNameLength = zoneNameLength
    self.nodeNameOffset = nodeNameOffset
    self.nodeNameLength = nodeNameLength
    self.handle = handle
    self.temperatureMillidegrees = temperatureMillidegrees
    self.hysteresisMillidegrees = hysteresisMillidegrees
    self.kind = kind
  }

  /// Whether the trip node is named `name` in `tree`.
  public func isNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: nodeNameOffset, length: nodeNameLength, name)
  }
}

/// One exact cooling-device tuple in a cooling map.
///
/// The first specifier cell of a three-cell provider is copied as
/// `thermalMitigationDevice`; it is nil for the two-cell form. `minimumState`
/// and `maximumState` are the requested cooling-state cells. The binding's
/// all-ones `THERMAL_NO_LIMIT` marker is preserved rather than rewritten to a
/// numeric limit. `specifierOffset` and `specifierCells` still identify the
/// immutable firmware bytes, so a composition can audit the exact tuple even
/// though the fixed fields above are also copied for bounded use.
public struct DeviceTreeThermalCoolingReference: Equatable, Sendable {
  /// Index in the initialized provider prefix returned by the same decode.
  public let providerIndex: Int
  /// The nonzero phandle of the cooling provider.
  public let providerHandle: UInt32
  /// Absolute byte offset of the first specifier cell in the immutable tree.
  public let specifierOffset: UInt64
  /// The provider's exact specifier width, two or three cells.
  public let specifierCells: UInt32
  /// Zero-based ordinal of this tuple in the map's `cooling-device` property.
  public let referenceIndex: UInt32
  /// First specifier cell when a three-cell provider names a mitigation device.
  public let thermalMitigationDevice: UInt32?
  /// Exact requested minimum cooling-state cell.
  public let minimumState: UInt32
  /// Exact requested maximum cooling-state cell.
  public let maximumState: UInt32

  public init(
    providerIndex: Int, providerHandle: UInt32, specifierOffset: UInt64,
    specifierCells: UInt32, referenceIndex: UInt32,
    thermalMitigationDevice: UInt32?, minimumState: UInt32, maximumState: UInt32
  ) {
    self.providerIndex = providerIndex
    self.providerHandle = providerHandle
    self.specifierOffset = specifierOffset
    self.specifierCells = specifierCells
    self.referenceIndex = referenceIndex
    self.thermalMitigationDevice = thermalMitigationDevice
    self.minimumState = minimumState
    self.maximumState = maximumState
  }

  /// Cell `index` of the immutable provider specifier, or nil when out of range.
  public func specifierCell<Tree: ByteSource>(_ tree: Tree, at index: UInt32) -> UInt32? {
    guard index < specifierCells else { return nil }
    return treeCell(tree, at: specifierOffset + UInt64(index) * 4)
  }
}

/// One association between a trip and the cooling devices that may act there.
///
/// Rows are written in tree order. `tripIndex` indexes the initialized trip
/// prefix returned by the same decode. `deviceStart` and `deviceCount` index
/// the initialized reference prefix. `contribution` is the exact optional ratio
/// cell firmware supplied; the decoder deliberately does not normalize ratios
/// or choose a cooling policy.
public struct DeviceTreeThermalCoolingMap: Equatable, Sendable {
  /// Absolute byte offset of the containing zone's node name in the immutable tree.
  public let zoneNameOffset: UInt64
  /// Byte length of the containing zone's node name.
  public let zoneNameLength: UInt64
  /// Absolute byte offset of the cooling-map node name in the immutable tree.
  public let mapNameOffset: UInt64
  /// Byte length of the cooling-map node name.
  public let mapNameLength: UInt64
  /// Index in the initialized trip prefix of the referenced same-zone trip.
  public let tripIndex: Int
  /// Exact optional cooling-contribution ratio cell.
  public let contribution: UInt32?
  /// Start of this map's rows in the initialized cooling-reference prefix.
  public let deviceStart: Int
  /// Number of this map's rows in the initialized cooling-reference prefix.
  public let deviceCount: Int

  public init(
    zoneNameOffset: UInt64, zoneNameLength: UInt64,
    mapNameOffset: UInt64, mapNameLength: UInt64, tripIndex: Int,
    contribution: UInt32?, deviceStart: Int, deviceCount: Int
  ) {
    self.zoneNameOffset = zoneNameOffset
    self.zoneNameLength = zoneNameLength
    self.mapNameOffset = mapNameOffset
    self.mapNameLength = mapNameLength
    self.tripIndex = tripIndex
    self.contribution = contribution
    self.deviceStart = deviceStart
    self.deviceCount = deviceCount
  }

  /// Whether the cooling-map node is named `name` in `tree`.
  public func isNamed<Tree: ByteSource>(_ name: StaticString, in tree: Tree) -> Bool {
    treeBytesEqual(tree, at: mapNameOffset, length: mapNameLength, name)
  }
}

/// How much caller-pinned output a thermal-cooling read filled.
public struct DeviceTreeThermalCoolingTables: Equatable, Sendable {
  /// Initialized leading provider rows, sorted by phandle.
  public let providerCount: Int
  /// Initialized leading trip rows, sorted by phandle.
  public let tripCount: Int
  /// Initialized leading cooling-map rows in tree order.
  public let mapCount: Int
  /// Initialized leading cooling-device tuple rows in map/tree order.
  public let referenceCount: Int

  public init(providerCount: Int, tripCount: Int, mapCount: Int, referenceCount: Int) {
    self.providerCount = providerCount
    self.tripCount = tripCount
    self.mapCount = mapCount
    self.referenceCount = referenceCount
  }
}

/// Why devicetree thermal-cooling evidence could not be read.
public enum DeviceTreeThermalCoolingFailure: UInt8, Equatable, Sendable, Error {
  /// The blob is not a well-formed flattened devicetree, repeats `status`, or
  /// repeats the root `thermal-zones` container or a zone's trips/cooling-map container.
  case malformedTree = 1
  /// A cooling provider repeats or misshapes `#cooling-cells`/phandle evidence,
  /// uses a width other than two or three, or duplicates a nonzero provider phandle.
  case malformedProvider = 2
  /// A thermal-zone trip repeats or omits required temperature, hysteresis,
  /// type or phandle evidence, or duplicates a nonzero trip phandle.
  case malformedTrip = 3
  /// A cooling map repeats or omits `trip`/`cooling-device`, has malformed
  /// contribution evidence, or references a trip outside its own thermal zone.
  case malformedMap = 4
  /// A cooling-device tuple is truncated or empty, names an unknown, disabled
  /// or invalid provider, or has an ordered state range whose minimum exceeds
  /// its maximum outside the all-ones no-limit marker.
  case malformedReference = 5
  /// The caller's provider, trip, map, reference or node-depth storage is too small.
  case capacity = 6
}

/// Scratch for one open devicetree node in a thermal-cooling scan.
///
/// Allocate and initialize one element for every level of node nesting the
/// input may have. The decoder owns the contents while scanning; callers must
/// not inspect or mutate them. Keeping this storage caller-pinned makes the
/// reader allocation-free without imposing a devicetree-depth limit.
public struct DeviceTreeThermalCoolingScanFrame {
  var nameOffset: UInt64 = 0
  var nameLength: UInt64 = 0
  var enabled = true
  var sawStatus = false
  var phandle: UInt32?
  var sawPhandle = false
  var coolingCells: UInt32?
  var sawCoolingCells = false
  var temperatureBits: UInt32?
  var sawTemperature = false
  var hysteresis: UInt32?
  var sawHysteresis = false
  var tripKind: ThermalTripKind?
  var sawTripKind = false
  var tripReferenceAt: UInt64 = 0
  var tripReferenceLength: UInt64 = 0
  var sawTripReference = false
  var coolingDeviceAt: UInt64 = 0
  var coolingDeviceLength: UInt64 = 0
  var sawCoolingDevice = false
  var contribution: UInt32?
  var sawContribution = false
  var sawTripsContainer = false
  var sawCoolingMapsContainer = false

  public init() {}
}

private struct DeviceTreeThermalCoolingMapCounts {
  var maps = 0
  var references = 0
}

private func thermalCoolingNamed<Tree: ByteSource>(
  _ tree: Tree, _ frame: DeviceTreeThermalCoolingScanFrame, _ name: StaticString
) -> Bool {
  treeBytesEqual(tree, at: frame.nameOffset, length: frame.nameLength, name)
}

private func thermalCoolingInRootZones<Tree: ByteSource>(
  _ tree: Tree, _ frames: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>, depth: Int
) -> Bool {
  depth >= 2 && thermalCoolingNamed(tree, frames[1], "thermal-zones")
}

private func thermalCoolingIsTripPosition<Tree: ByteSource>(
  _ tree: Tree, _ frames: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>, depth: Int
) -> Bool {
  depth == 5 && thermalCoolingInRootZones(tree, frames, depth: depth)
    && thermalCoolingNamed(tree, frames[3], "trips")
}

private func thermalCoolingIsMapPosition<Tree: ByteSource>(
  _ tree: Tree, _ frames: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>, depth: Int
) -> Bool {
  depth == 5 && thermalCoolingInRootZones(tree, frames, depth: depth)
    && thermalCoolingNamed(tree, frames[3], "cooling-maps")
}

private func thermalCoolingContainerAtBegin<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem,
  _ frames: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>, depth: Int,
  sawRootZones: inout Bool
) -> DeviceTreeThermalCoolingFailure? {
  if depth == 1, treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "thermal-zones") {
    guard !sawRootZones else { return .malformedTree }
    sawRootZones = true
  }
  guard depth == 3, thermalCoolingInRootZones(tree, frames, depth: depth) else { return nil }
  if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "trips") {
    guard !frames[2].sawTripsContainer else { return .malformedTree }
    frames[2].sawTripsContainer = true
  } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "cooling-maps") {
    guard !frames[2].sawCoolingMapsContainer else { return .malformedTree }
    frames[2].sawCoolingMapsContainer = true
  }
  return nil
}

private func thermalCoolingStatusAndPhandle<Tree: ByteSource>(
  _ tree: Tree, _ item: FdtItem,
  _ frame: inout DeviceTreeThermalCoolingScanFrame
) -> DeviceTreeThermalCoolingFailure? {
  if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "status") {
    guard !frame.sawStatus else { return .malformedTree }
    frame.sawStatus = true
    frame.enabled = treeStatusIsOkay(tree, item)
    return nil
  }
  guard treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "phandle") else { return nil }
  guard !frame.sawPhandle else { return .malformedTree }
  frame.sawPhandle = true
  guard let handle = treeOneCell(tree, item), handle != 0, handle != .max else {
    return .malformedTrip
  }
  frame.phandle = handle
  return nil
}

private func scanThermalCoolingProviders<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingProvider>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>
) -> Result<Int, DeviceTreeThermalCoolingFailure> {
  var c = openTree(tree)
  var depth = 0
  var count = 0

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      scratchNodes[depth] = DeviceTreeThermalCoolingScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "status") {
        guard !scratchNodes[depth - 1].sawStatus else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawStatus = true
        scratchNodes[depth - 1].enabled = treeStatusIsOkay(tree, item)
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "#cooling-cells") {
        guard !scratchNodes[depth - 1].sawCoolingCells else { return .failure(.malformedProvider) }
        scratchNodes[depth - 1].sawCoolingCells = true
        guard let cells = treeOneCell(tree, item), cells == 2 || cells == 3 else {
          return .failure(.malformedProvider)
        }
        scratchNodes[depth - 1].coolingCells = cells
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "phandle") {
        guard !scratchNodes[depth - 1].sawPhandle else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawPhandle = true
        guard let handle = treeOneCell(tree, item), handle != 0, handle != .max else {
          return .failure(.malformedProvider)
        }
        scratchNodes[depth - 1].phandle = handle
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      depth -= 1
      guard let cells = frame.coolingCells else { continue }
      guard count < providers.count else { return .failure(.capacity) }
      providers.initializeElement(
        at: count,
        to: DeviceTreeThermalCoolingProvider(
          nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
          handle: frame.phandle ?? 0, specifierCells: cells, enabled: frame.enabled))
      count += 1

    default:
      break
    }
  }
  return .success(count)
}

private func thermalCoolingTripKind<Tree: ByteSource>(_ tree: Tree, _ item: FdtItem) -> ThermalTripKind? {
  if treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "active", terminated: true) {
    return .active
  }
  if treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "passive", terminated: true) {
    return .passive
  }
  if treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "hot", terminated: true) {
    return .hot
  }
  if treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, "critical", terminated: true) {
    return .critical
  }
  return nil
}

private func scanThermalCoolingTrips<Tree: ByteSource>(
  _ tree: Tree,
  writeRows rows: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingTrip>?,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>
) -> Result<Int, DeviceTreeThermalCoolingFailure> {
  var c = openTree(tree)
  var depth = 0
  var count = 0
  var sawRootZones = false

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      if let failure = thermalCoolingContainerAtBegin(
        tree, item, scratchNodes, depth: depth, sawRootZones: &sawRootZones)
      {
        return .failure(failure)
      }
      scratchNodes[depth] = DeviceTreeThermalCoolingScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      if let failure = thermalCoolingStatusAndPhandle(tree, item, &scratchNodes[depth - 1]) {
        return .failure(failure)
      }
      guard thermalCoolingIsTripPosition(tree, scratchNodes, depth: depth), scratchNodes[2].enabled else { continue }
      if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "temperature") {
        guard !scratchNodes[depth - 1].sawTemperature, let value = treeOneCell(tree, item) else {
          return .failure(.malformedTrip)
        }
        scratchNodes[depth - 1].sawTemperature = true
        scratchNodes[depth - 1].temperatureBits = value
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "hysteresis") {
        guard !scratchNodes[depth - 1].sawHysteresis, let value = treeOneCell(tree, item) else {
          return .failure(.malformedTrip)
        }
        scratchNodes[depth - 1].sawHysteresis = true
        scratchNodes[depth - 1].hysteresis = value
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "type") {
        guard !scratchNodes[depth - 1].sawTripKind,
          let kind = thermalCoolingTripKind(tree, item)
        else { return .failure(.malformedTrip) }
        scratchNodes[depth - 1].sawTripKind = true
        scratchNodes[depth - 1].tripKind = kind
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      let isTrip = thermalCoolingIsTripPosition(tree, scratchNodes, depth: depth)
      depth -= 1
      guard isTrip else { continue }
      let zone = scratchNodes[2]
      guard zone.enabled && frame.enabled else { continue }
      guard let temperatureBits = frame.temperatureBits,
        let hysteresis = frame.hysteresis,
        let kind = frame.tripKind
      else { return .failure(.malformedTrip) }
      let temperature = Int(Int32(bitPattern: temperatureBits))
      guard ThermalTrip(kind: kind, millidegrees: temperature) != nil else {
        return .failure(.malformedTrip)
      }
      if let rows {
        guard count < rows.count else { return .failure(.capacity) }
        rows.initializeElement(
          at: count,
          to: DeviceTreeThermalCoolingTrip(
            zoneNameOffset: zone.nameOffset, zoneNameLength: zone.nameLength,
            nodeNameOffset: frame.nameOffset, nodeNameLength: frame.nameLength,
            handle: frame.phandle ?? 0, temperatureMillidegrees: temperature,
            hysteresisMillidegrees: hysteresis, kind: kind))
      }
      count += 1

    default:
      break
    }
  }
  return .success(count)
}

private func sortThermalCoolingTrips(
  _ trips: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingTrip>, count: Int
) {
  guard count > 1 else { return }
  func less(_ left: DeviceTreeThermalCoolingTrip, _ right: DeviceTreeThermalCoolingTrip) -> Bool {
    if left.handle != right.handle { return left.handle < right.handle }
    if left.zoneNameOffset != right.zoneNameOffset { return left.zoneNameOffset < right.zoneNameOffset }
    return left.nodeNameOffset < right.nodeNameOffset
  }
  func swap(_ first: Int, _ second: Int) {
    guard first != second else { return }
    let value = trips[first]
    trips[first] = trips[second]
    trips[second] = value
  }
  func siftDown(_ start: Int, _ end: Int) {
    var root = start
    while true {
      var child = root * 2 + 1
      guard child <= end else { return }
      if child + 1 <= end, less(trips[child], trips[child + 1]) { child += 1 }
      guard less(trips[root], trips[child]) else { return }
      swap(root, child)
      root = child
    }
  }
  var start = (count - 2) / 2
  while true {
    siftDown(start, count - 1)
    if start == 0 { break }
    start -= 1
  }
  var end = count - 1
  while end > 0 {
    swap(0, end)
    end -= 1
    siftDown(0, end)
  }
}

private func thermalCoolingProviderIndex(
  _ handle: UInt32, providers: UnsafeBufferPointer<DeviceTreeThermalCoolingProvider>
) -> Int? {
  var low = 0
  var high = providers.count
  while low < high {
    let middle = (low + high) / 2
    let candidate = providers[middle].handle
    if candidate < handle {
      low = middle + 1
    } else {
      high = middle
    }
  }
  guard low < providers.count, providers[low].handle == handle else { return nil }
  return low
}

private func thermalCoolingTripIndex(
  _ handle: UInt32, zoneNameOffset: UInt64,
  trips: UnsafeBufferPointer<DeviceTreeThermalCoolingTrip>
) -> Int? {
  var low = 0
  var high = trips.count
  while low < high {
    let middle = (low + high) / 2
    let candidate = trips[middle].handle
    if candidate < handle {
      low = middle + 1
    } else {
      high = middle
    }
  }
  guard low < trips.count, trips[low].handle == handle,
    trips[low].zoneNameOffset == zoneNameOffset
  else { return nil }
  return low
}

private func thermalCoolingStatesValid(minimum: UInt32, maximum: UInt32) -> Bool {
  minimum == .max || maximum == .max || minimum <= maximum
}

private func checkedThermalCoolingReferenceCount<Tree: ByteSource>(
  _ tree: Tree, at valueAt: UInt64, length valueLength: UInt64,
  providers: UnsafeBufferPointer<DeviceTreeThermalCoolingProvider>
) -> Int? {
  guard valueLength != 0, valueLength % 4 == 0 else { return nil }
  var at = valueAt
  let end = valueAt + valueLength
  var count = 0
  while at < end {
    guard end - at >= 4 else { return nil }
    let handle = treeCell(tree, at: at)
    at += 4
    guard handle != 0, handle != .max,
      let providerIndex = thermalCoolingProviderIndex(handle, providers: providers)
    else { return nil }
    let provider = providers[providerIndex]
    guard provider.enabled else { return nil }
    let cells = UInt64(provider.specifierCells)
    guard cells <= (end - at) / 4 else { return nil }
    let minimumAt = at + (provider.specifierCells == 2 ? 0 : 4)
    let maximumAt = minimumAt + 4
    guard thermalCoolingStatesValid(
      minimum: treeCell(tree, at: minimumAt), maximum: treeCell(tree, at: maximumAt))
    else { return nil }
    at += cells * 4
    let (next, overflow) = count.addingReportingOverflow(1)
    guard !overflow else { return nil }
    count = next
  }
  return count
}

private func writeThermalCoolingReferences<Tree: ByteSource>(
  _ tree: Tree, at valueAt: UInt64, length valueLength: UInt64,
  providers: UnsafeBufferPointer<DeviceTreeThermalCoolingProvider>,
  into references: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingReference>, first: Int
) -> Int {
  var at = valueAt
  let end = valueAt + valueLength
  var index = 0
  while at < end {
    let handle = treeCell(tree, at: at)
    at += 4
    // Validation has already proved this lookup on immutable input.
    guard let providerIndex = thermalCoolingProviderIndex(handle, providers: providers) else { return index }
    let provider = providers[providerIndex]
    let specifierAt = at
    let firstCell = treeCell(tree, at: specifierAt)
    let secondCell = treeCell(tree, at: specifierAt + 4)
    let mitigationDevice: UInt32?
    let minimum: UInt32
    let maximum: UInt32
    if provider.specifierCells == 2 {
      mitigationDevice = nil
      minimum = firstCell
      maximum = secondCell
    } else {
      mitigationDevice = firstCell
      minimum = secondCell
      maximum = treeCell(tree, at: specifierAt + 8)
    }
    at += UInt64(provider.specifierCells) * 4
    references.initializeElement(
      at: first + index,
      to: DeviceTreeThermalCoolingReference(
        providerIndex: providerIndex, providerHandle: handle,
        specifierOffset: specifierAt, specifierCells: provider.specifierCells,
        referenceIndex: UInt32(index), thermalMitigationDevice: mitigationDevice,
        minimumState: minimum, maximumState: maximum))
    index += 1
  }
  return index
}

private func scanThermalCoolingMaps<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeBufferPointer<DeviceTreeThermalCoolingProvider>,
  trips: UnsafeBufferPointer<DeviceTreeThermalCoolingTrip>,
  writeMaps maps: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingMap>?,
  writeReferences references: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingReference>?,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>
) -> Result<DeviceTreeThermalCoolingMapCounts, DeviceTreeThermalCoolingFailure> {
  var c = openTree(tree)
  var depth = 0
  var counts = DeviceTreeThermalCoolingMapCounts()
  var sawRootZones = false

  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTree) }
    switch item.token {
    case 1:
      guard depth < scratchNodes.count else { return .failure(.capacity) }
      if let failure = thermalCoolingContainerAtBegin(
        tree, item, scratchNodes, depth: depth, sawRootZones: &sawRootZones)
      {
        return .failure(failure)
      }
      scratchNodes[depth] = DeviceTreeThermalCoolingScanFrame()
      scratchNodes[depth].nameOffset = item.nameAt
      scratchNodes[depth].nameLength = item.nameLength
      depth += 1

    case 3:
      guard depth != 0 else { return .failure(.malformedTree) }
      if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "status") {
        guard !scratchNodes[depth - 1].sawStatus else { return .failure(.malformedTree) }
        scratchNodes[depth - 1].sawStatus = true
        scratchNodes[depth - 1].enabled = treeStatusIsOkay(tree, item)
      }
      guard thermalCoolingIsMapPosition(tree, scratchNodes, depth: depth), scratchNodes[2].enabled else { continue }
      if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "trip") {
        guard !scratchNodes[depth - 1].sawTripReference else { return .failure(.malformedMap) }
        scratchNodes[depth - 1].sawTripReference = true
        scratchNodes[depth - 1].tripReferenceAt = item.valueAt
        scratchNodes[depth - 1].tripReferenceLength = item.valueLength
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "cooling-device") {
        guard !scratchNodes[depth - 1].sawCoolingDevice else { return .failure(.malformedMap) }
        scratchNodes[depth - 1].sawCoolingDevice = true
        scratchNodes[depth - 1].coolingDeviceAt = item.valueAt
        scratchNodes[depth - 1].coolingDeviceLength = item.valueLength
      } else if treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "contribution") {
        guard !scratchNodes[depth - 1].sawContribution, let value = treeOneCell(tree, item) else {
          return .failure(.malformedMap)
        }
        scratchNodes[depth - 1].sawContribution = true
        scratchNodes[depth - 1].contribution = value
      }

    case 2:
      guard depth != 0 else { return .failure(.malformedTree) }
      let frame = scratchNodes[depth - 1]
      let isMap = thermalCoolingIsMapPosition(tree, scratchNodes, depth: depth)
      depth -= 1
      guard isMap else { continue }
      let zone = scratchNodes[2]
      guard zone.enabled && frame.enabled else { continue }
      guard frame.sawTripReference, frame.sawCoolingDevice,
        frame.tripReferenceLength == 4
      else { return .failure(.malformedMap) }
      let tripHandle = treeCell(tree, at: frame.tripReferenceAt)
      guard tripHandle != 0, tripHandle != .max,
        let tripIndex = thermalCoolingTripIndex(
          tripHandle, zoneNameOffset: zone.nameOffset, trips: trips)
      else { return .failure(.malformedMap) }
      guard let referenceCount = checkedThermalCoolingReferenceCount(
        tree, at: frame.coolingDeviceAt, length: frame.coolingDeviceLength,
        providers: providers)
      else { return .failure(.malformedReference) }

      if let maps, let references {
        guard counts.maps < maps.count,
          referenceCount <= references.count - counts.references
        else { return .failure(.capacity) }
        let written = writeThermalCoolingReferences(
          tree, at: frame.coolingDeviceAt, length: frame.coolingDeviceLength,
          providers: providers, into: references, first: counts.references)
        guard written == referenceCount else { return .failure(.malformedReference) }
        maps.initializeElement(
          at: counts.maps,
          to: DeviceTreeThermalCoolingMap(
            zoneNameOffset: zone.nameOffset, zoneNameLength: zone.nameLength,
            mapNameOffset: frame.nameOffset, mapNameLength: frame.nameLength,
            tripIndex: tripIndex, contribution: frame.sawContribution ? frame.contribution : nil,
            deviceStart: counts.references, deviceCount: referenceCount))
      }
      let (nextReferences, referenceOverflow) = counts.references.addingReportingOverflow(referenceCount)
      let (nextMaps, mapOverflow) = counts.maps.addingReportingOverflow(1)
      guard !referenceOverflow, !mapOverflow else { return .failure(.capacity) }
      counts.references = nextReferences
      counts.maps = nextMaps

    default:
      break
    }
  }
  return .success(counts)
}

/// Read devicetree thermal cooling-device providers, trips and cooling maps.
///
/// Providers are the nodes carrying `#cooling-cells`; only widths two and three
/// are valid. Trips are valid children of a zone's `trips` container and carry
/// the exact temperature and hysteresis the zone decoder's coarser `ThermalTrip`
/// projection does not retain. Cooling maps are valid children of the same
/// zone's `cooling-maps` container. A map's `trip` must be one phandle naming a
/// valid enabled trip in the same zone, and every `cooling-device` tuple must
/// name an enabled provider using that provider's exact two/three-cell width.
/// Ordered concrete cooling states must satisfy minimum <= maximum; all-ones
/// cells remain the binding's no-limit marker.
///
/// Provider and trip prefixes are sorted by phandle so references are resolved
/// logarithmically. Maps and references are written in tree order. Disabled
/// zones, trips and maps produce no rows and their payload shape is not trusted
/// or used, while malformed container structure and malformed enabled evidence
/// fail the whole read. The immutable tree is scanned a constant number of
/// times. Trip and map/reference output is not written until complete counting
/// passes have proved representation capacity; provider rows can be initialized
/// before a later failure because they are needed to validate forward
/// references, so on any failure the caller must discard every output byte.
/// `scratchNodes` needs one element per level of node nesting.
public func deviceTreeThermalCooling<Tree: ByteSource>(
  _ tree: Tree,
  providers: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingProvider>,
  trips: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingTrip>,
  maps: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingMap>,
  references: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingReference>,
  scratchNodes: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>
) -> Result<DeviceTreeThermalCoolingTables, DeviceTreeThermalCoolingFailure> {
  let providerScan = scanThermalCoolingProviders(
    tree, providers: providers, scratchNodes: scratchNodes)
  let providerCount: Int
  switch providerScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count): providerCount = count
  }
  sortThermalCoolingProviders(providers, count: providerCount)
  if providerCount > 1 {
    for index in 1..<providerCount {
      let handle = providers[index].handle
      if handle != 0, handle == providers[index - 1].handle {
        return .failure(.malformedProvider)
      }
    }
  }

  let tripCountScan = scanThermalCoolingTrips(
    tree, writeRows: nil as UnsafeMutableBufferPointer<DeviceTreeThermalCoolingTrip>?,
    scratchNodes: scratchNodes)
  let requiredTrips: Int
  switch tripCountScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count): requiredTrips = count
  }
  guard requiredTrips <= trips.count else { return .failure(.capacity) }

  let tripWriteScan = scanThermalCoolingTrips(
    tree, writeRows: trips, scratchNodes: scratchNodes)
  let tripCount: Int
  switch tripWriteScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count):
    guard count == requiredTrips else { return .failure(.malformedTree) }
    tripCount = count
  }
  sortThermalCoolingTrips(trips, count: tripCount)
  if tripCount > 1 {
    for index in 1..<tripCount {
      let handle = trips[index].handle
      if handle != 0, handle == trips[index - 1].handle {
        return .failure(.malformedTrip)
      }
    }
  }

  let initializedProviders = UnsafeBufferPointer(
    start: providers.baseAddress, count: providerCount)
  let initializedTrips = UnsafeBufferPointer(
    start: trips.baseAddress, count: tripCount)
  let mapCountScan = scanThermalCoolingMaps(
    tree, providers: initializedProviders, trips: initializedTrips,
    writeMaps: nil as UnsafeMutableBufferPointer<DeviceTreeThermalCoolingMap>?,
    writeReferences: nil as UnsafeMutableBufferPointer<DeviceTreeThermalCoolingReference>?,
    scratchNodes: scratchNodes)
  let requiredMaps: DeviceTreeThermalCoolingMapCounts
  switch mapCountScan {
  case .failure(let failure): return .failure(failure)
  case .success(let count): requiredMaps = count
  }
  guard requiredMaps.maps <= maps.count, requiredMaps.references <= references.count
  else { return .failure(.capacity) }

  let mapWriteScan = scanThermalCoolingMaps(
    tree, providers: initializedProviders, trips: initializedTrips,
    writeMaps: maps, writeReferences: references, scratchNodes: scratchNodes)
  switch mapWriteScan {
  case .failure(let failure): return .failure(failure)
  case .success(let written):
    guard written.maps == requiredMaps.maps, written.references == requiredMaps.references
    else { return .failure(.malformedTree) }
    return .success(
      DeviceTreeThermalCoolingTables(
        providerCount: providerCount, tripCount: tripCount,
        mapCount: written.maps, referenceCount: written.references))
  }
}

private func sortThermalCoolingProviders(
  _ providers: UnsafeMutableBufferPointer<DeviceTreeThermalCoolingProvider>, count: Int
) {
  guard count > 1 else { return }
  func less(_ left: DeviceTreeThermalCoolingProvider, _ right: DeviceTreeThermalCoolingProvider) -> Bool {
    if left.handle != right.handle { return left.handle < right.handle }
    return left.nodeNameOffset < right.nodeNameOffset
  }
  func swap(_ first: Int, _ second: Int) {
    guard first != second else { return }
    let value = providers[first]
    providers[first] = providers[second]
    providers[second] = value
  }
  func siftDown(_ start: Int, _ end: Int) {
    var root = start
    while true {
      var child = root * 2 + 1
      guard child <= end else { return }
      if child + 1 <= end, less(providers[child], providers[child + 1]) { child += 1 }
      guard less(providers[root], providers[child]) else { return }
      swap(root, child)
      root = child
    }
  }
  var start = (count - 2) / 2
  while true {
    siftDown(start, count - 1)
    if start == 0 { break }
    start -= 1
  }
  var end = count - 1
  while end > 0 {
    swap(0, end)
    end -= 1
    siftDown(0, end)
  }
}
