/// Register apertures and bus numbers for a card that arrived in a hot-plug
/// slot (Tarwin.md section 19.1: enumeration records every device's MMIO
/// resources, and the registry changes on hot-plug). Firmware gives addresses
/// to the cards that are there when it runs; a card that arrives later has
/// none, and its BARs read as unassigned, so enumeration would publish it
/// without a register range. After `PciHotPlugSlot` reports `arrived` and
/// before the inventory is composed again, this configures the hierarchy below
/// the port inside the bus numbers and windows firmware left for that purpose.
///
/// Called with the hot-plug and configuration lock held, like enumeration.
/// The initial link is point-to-point and therefore probes only device 0;
/// buses below hot-plugged bridges are probed across their 32 device numbers,
/// which is where a switch publishes its downstream ports.

import TarwinDevice

/// The address ranges a PCI-to-PCI bridge forwards to its secondary side.
public struct PciBridgeMemoryWindows: Equatable, Sendable {
  public let primaryBus: UInt8
  public let secondaryBus: UInt8
  public let subordinateBus: UInt8
  /// The non-prefetchable window, always below 4 GiB.
  public let memory: DeviceRange?
  public let prefetchable: DeviceRange?

  public init(
    secondaryBus: UInt8, memory: DeviceRange?, prefetchable: DeviceRange?,
    primaryBus: UInt8 = 0, subordinateBus: UInt8? = nil
  ) {
    self.primaryBus = primaryBus
    self.secondaryBus = secondaryBus
    self.subordinateBus = subordinateBus ?? secondaryBus
    self.memory = memory
    self.prefetchable = prefetchable
  }

  /// Read a bridge's bus numbers and memory windows. Nil when the function
  /// does not answer, is not a bridge, or has no bus below it. A window
  /// whose base is above its limit is closed.
  public static func read<A: PciEnumerationAccess>(
    segment: UInt16, requester: UInt16, access: inout A
  ) -> PciBridgeMemoryWindows? {
    func read(_ access: inout A, _ offset: UInt32) -> UInt32 {
      access.read32(segment: segment, requester: requester, offset: offset)
    }
    let identity = read(&access, 0)
    guard identity & 0xffff != 0xffff, (read(&access, 0x0c) >> 16) & 0x7f == 1 else { return nil }
    let buses = read(&access, 0x18)
    let primary = buses & 0xff
    let secondary = (buses >> 8) & 0xff
    let subordinate = (buses >> 16) & 0xff
    guard primary == UInt32(requester >> 8), secondary > primary, subordinate >= secondary else {
      return nil
    }

    let low = read(&access, 0x20)
    let memoryBase = UInt64(low & 0xfff0) << 16
    let memoryLimit = UInt64((low >> 16) & 0xfff0) << 16 | 0xf_ffff
    let memory =
      memoryBase <= memoryLimit
      ? DeviceRange(base: memoryBase, length: memoryLimit - memoryBase + 1) : nil

    let high = read(&access, 0x24)
    var base = UInt64(high & 0xfff0) << 16
    var limit = UInt64((high >> 16) & 0xfff0) << 16 | 0xf_ffff
    // Bit 0 of each half: the window has upper dwords.
    if high & 0xf == 1, (high >> 16) & 0xf == 1 {
      base |= UInt64(read(&access, 0x28)) << 32
      limit |= UInt64(read(&access, 0x2c)) << 32
    }
    let prefetchable = base <= limit ? DeviceRange(base: base, length: limit - base + 1) : nil
    return PciBridgeMemoryWindows(
      secondaryBus: UInt8(secondary), memory: memory, prefetchable: prefetchable,
      primaryBus: UInt8(primary), subordinateBus: UInt8(subordinate))
  }
}

/// One memory BAR in an arrived hierarchy and the address it was given.
public struct PciHotPlugBar: Equatable, Sendable {
  public let bus: UInt8
  public let device: UInt8
  public let function: UInt8
  public let index: UInt8
  public let range: DeviceRange
  public let prefetchable: Bool
  public init(
    bus: UInt8 = 0, device: UInt8 = 0, function: UInt8, index: UInt8,
    range: DeviceRange, prefetchable: Bool
  ) {
    self.bus = bus
    self.device = device
    self.function = function
    self.index = index
    self.range = range
    self.prefetchable = prefetchable
  }
}

/// Why a BAR of an arrived hierarchy has no address.
public enum PciHotPlugUnplacedReason: Equatable, Sendable {
  /// An I/O port BAR: the port forwards no port range to a hot-plugged card.
  case ioPort
  /// The BAR's size or type is not one the PCI specification allows.
  case malformed
  /// The containing bridge window has no room for it.
  case noRoom
  /// The BAR did not keep the address written to it.
  case refused
  /// A bridge above the BAR has no bus numbers or memory windows, so the
  /// hierarchy below it is not configured.
  case bridgeNotConfigured
}

public struct PciHotPlugUnplacedBar: Equatable, Sendable {
  public let bus: UInt8
  public let device: UInt8
  public let function: UInt8
  public let index: UInt8
  public let reason: PciHotPlugUnplacedReason
  public init(
    bus: UInt8 = 0, device: UInt8 = 0, function: UInt8, index: UInt8,
    reason: PciHotPlugUnplacedReason
  ) {
    self.bus = bus
    self.device = device
    self.function = function
    self.index = index
    self.reason = reason
  }
}

/// Why one discovered bridge could not be configured completely.
public enum PciHotPlugBridgeFailure: Equatable, Sendable {
  /// Firmware left no unused bus number below the hot-plug port.
  case noBusNumbers
  /// Firmware's memory windows cannot hold the bridge windows the hierarchy
  /// below requires.
  case noRoom
}

/// The configured routing state of one hot-plugged PCI-to-PCI bridge.
public struct PciHotPlugBridge: Equatable, Sendable {
  public let bus: UInt8
  public let device: UInt8
  public let function: UInt8
  public let secondaryBus: UInt8?
  public let subordinateBus: UInt8?
  public let memory: DeviceRange?
  public let prefetchable: DeviceRange?
  public let failure: PciHotPlugBridgeFailure?

  public init(
    bus: UInt8, device: UInt8, function: UInt8, secondaryBus: UInt8?,
    subordinateBus: UInt8?, memory: DeviceRange?, prefetchable: DeviceRange?,
    failure: PciHotPlugBridgeFailure?
  ) {
    self.bus = bus
    self.device = device
    self.function = function
    self.secondaryBus = secondaryBus
    self.subordinateBus = subordinateBus
    self.memory = memory
    self.prefetchable = prefetchable
    self.failure = failure
  }
}

public struct PciHotPlugAssignment: Equatable, Sendable {
  /// The bus the card is on.
  public let bus: UInt8
  /// In bus, device, function and BAR order.
  public let placed: [PciHotPlugBar]
  public let unplaced: [PciHotPlugUnplacedBar]
  /// Functions of the initially arrived card that are bridges. Kept in this
  /// legacy form for the point-to-point card; `bridgeTopology` is the exact
  /// hierarchical record.
  public let bridges: [UInt8]
  /// Every bridge found below the hot-plug port, in discovery order.
  public let bridgeTopology: [PciHotPlugBridge]
}

public enum PciHotPlugAssignmentError: Error, Equatable, Sendable {
  /// The port is not a bridge with a bus below it.
  case notABridge
  /// Function 0 below the port does not answer.
  case noCard
  /// The granule is not a power of two of at least 4 KiB.
  case granule
}

private struct PciHotPlugBarRequest {
  var bus: UInt8
  var device: UInt8
  var function: UInt8
  var index: UInt8
  var parentBridge: Int?
  var size: UInt64
  var wide: Bool
  var prefetchable: Bool
  var base: UInt64?
}

private struct PciHotPlugBridgeScan {
  var bus: UInt8
  var device: UInt8
  var function: UInt8
  var parentBridge: Int?
  var children: [Int] = []
  var secondaryBus: UInt8?
  var subordinateBus: UInt8?
  var memoryNeed: UInt64 = 0
  var prefetchableNeed: UInt64 = 0
  var memoryAlignment: UInt64 = 1 << 20
  var prefetchableAlignment: UInt64 = 1 << 20
  var memory: DeviceRange?
  var prefetchable: DeviceRange?
  var prefetchable64: Bool
  var failure: PciHotPlugBridgeFailure?
}

private struct PciHotPlugAllocationObject {
  var key: Int
  var size: UInt64
  var alignment: UInt64
  /// True when the object must end below 4 GiB: a 32-bit BAR, or a child
  /// prefetchable window whose bridge has no 64-bit prefetchable decode.
  var constrainedTo32: Bool
}

/// Give the memory BARs of the hierarchy below a hot-plug port addresses
/// inside the port's windows.
///
/// Every function has memory and I/O decode and bus mastering switched off
/// first and is left that way: decode is the driver's to enable (section
/// 19.2). Each BAR is sized, set to zero, and then given a range of its own
/// size, or of `granule` when it is smaller, so that no two apertures share a
/// page a driver could map. A prefetchable BAR goes into the containing
/// bridge's prefetchable window, the largest first. The other window serves
/// the BARs that are not prefetchable, which may use no other, the largest
/// first; a prefetchable BAR that found no room in its own window joins them
/// only where that costs none of them its place. A 32-bit BAR is only ever
/// placed below 4 GiB. A BAR that gets no address stays zero, which
/// enumeration reads as unassigned, and is listed with the reason; the rest
/// of the hierarchy is still served.
///
/// A discovered bridge receives the next bus number firmware reserved below
/// the hot-plug port, depth first, and its subordinate number is written back
/// to the exact end of the hierarchy found below it. Bridge window demand is
/// the exact sum of the aligned apertures below it, rounded only to whole
/// megabytes because bridge windows are megabyte-granular. The window's base
/// carries the strictest alignment of what it contains, so that rounding
/// costs no aperture its place. When firmware leaves too little room the
/// bridge is named `noRoom` and nothing below it is half-configured. Empty downstream ports
/// still receive bus numbers and closed windows, so later enumeration has an
/// exact topology. The bus range is never extended past the hot-plug port's
/// firmware-programmed subordinate number.
///
/// The work is bounded by the eight functions of device 0 on the first bus,
/// the 256 bus numbers and 32 device numbers PCI can express, and six BARs a
/// function can have; it does not inspect unrelated devices.
public func assignHotPluggedBars<A: PciEnumerationAccess>(
  segment: UInt16, port: UInt16, granule: UInt64 = 4096, access: inout A
) -> Result<PciHotPlugAssignment, PciHotPlugAssignmentError> {
  guard granule >= 4096, granule & (granule - 1) == 0 else { return .failure(.granule) }
  guard
    let portWindows = PciBridgeMemoryWindows.read(segment: segment, requester: port, access: &access)
  else { return .failure(.notABridge) }
  let rootBus = portWindows.secondaryBus

  var requests: [PciHotPlugBarRequest] = []
  var requestIndexes: [Int: [Int]] = [:]
  var unplaced: [PciHotPlugUnplacedBar] = []
  var rootBridges: [UInt8] = []
  var bridges: [PciHotPlugBridgeScan] = []
  var nextBus = UInt16(rootBus) + 1
  let lastBus = UInt16(portWindows.subordinateBus)

  func requester(_ bus: UInt8, _ device: UInt8, _ function: UInt8) -> UInt16 {
    UInt16(bus) << 8 | UInt16(device) << 3 | UInt16(function)
  }
  func read(_ bus: UInt8, _ device: UInt8, _ function: UInt8, _ offset: UInt32) -> UInt32 {
    access.read32(
      segment: segment, requester: requester(bus, device, function), offset: offset)
  }
  func write(
    _ bus: UInt8, _ device: UInt8, _ function: UInt8, _ offset: UInt32, _ value: UInt32
  ) {
    access.write32(
      segment: segment, requester: requester(bus, device, function), offset: offset, value: value)
  }
  func writeBuses(_ bridge: Int) {
    let scan = bridges[bridge]
    guard let secondary = scan.secondaryBus, let subordinate = scan.subordinateBus else { return }
    let old = read(scan.bus, scan.device, scan.function, 0x18)
    write(
      scan.bus, scan.device, scan.function, 0x18,
      old & 0xff00_0000 | UInt32(scan.bus) | UInt32(secondary) << 8 | UInt32(subordinate) << 16)
  }
  func parentKey(_ bridge: Int?) -> Int { bridge.map { $0 + 1 } ?? 0 }

  func scanBus(_ bus: UInt8, firstDeviceOnly: Bool, parentBridge: Int?) {
    let lastDevice = firstDeviceOnly ? 0 : 31
    for device in 0...lastDevice {
      var function = 0
      var functionCount = 1
      while function < functionCount {
        defer { function += 1 }
        let identity = read(bus, UInt8(device), UInt8(function), 0)
        guard identity & 0xffff != 0xffff else { continue }
        let headerByte = (read(bus, UInt8(device), UInt8(function), 0x0c) >> 16) & 0xff
        if function == 0, headerByte & 0x80 != 0 { functionCount = 8 }
        let header = headerByte & 0x7f
        let barCount: UInt32 = header == 0 ? 6 : header == 1 ? 2 : 0

        // The status half is write-one-to-clear: writing zeros there leaves it.
        write(
          bus, UInt8(device), UInt8(function), 0x04,
          read(bus, UInt8(device), UInt8(function), 0x04) & 0xffff & ~UInt32(7))

        var index: UInt32 = 0
        while index < barCount {
          let at = 0x10 + index * 4
          let original = read(bus, UInt8(device), UInt8(function), at)
          if original & 1 != 0 {
            // Sized to know whether it is there at all.
            write(bus, UInt8(device), UInt8(function), at, 0xffff_ffff)
            let mask = read(bus, UInt8(device), UInt8(function), at) & ~UInt32(3)
            write(bus, UInt8(device), UInt8(function), at, 0)
            if mask != 0 {
              unplaced.append(
                .init(
                  bus: bus, device: UInt8(device), function: UInt8(function),
                  index: UInt8(index), reason: .ioPort))
            }
            index += 1
            continue
          }
          let kind = (original >> 1) & 3
          let wide = kind == 2
          write(bus, UInt8(device), UInt8(function), at, 0xffff_ffff)
          let sizeLow = read(bus, UInt8(device), UInt8(function), at) & ~UInt32(0xf)
          write(bus, UInt8(device), UInt8(function), at, 0)
          var mask = UInt64(sizeLow) | 0xffff_ffff_0000_0000
          if wide {
            guard index + 1 < barCount else {
              unplaced.append(
                .init(
                  bus: bus, device: UInt8(device), function: UInt8(function),
                  index: UInt8(index), reason: .malformed))
              break
            }
            write(bus, UInt8(device), UInt8(function), at + 4, 0xffff_ffff)
            mask = UInt64(read(bus, UInt8(device), UInt8(function), at + 4)) << 32
              | UInt64(sizeLow)
            write(bus, UInt8(device), UInt8(function), at + 4, 0)
          }
          let implemented = wide ? mask != 0 : sizeLow != 0
          if implemented {
            let size = ~mask &+ 1
            if kind == 1 || kind == 3 || size < 16 || size & (size - 1) != 0 {
              unplaced.append(
                .init(
                  bus: bus, device: UInt8(device), function: UInt8(function),
                  index: UInt8(index), reason: .malformed))
            } else {
              let requestIndex = requests.count
              requests.append(
                PciHotPlugBarRequest(
                  bus: bus, device: UInt8(device), function: UInt8(function),
                  index: UInt8(index), parentBridge: parentBridge, size: size, wide: wide,
                  prefetchable: original & 8 != 0))
              requestIndexes[parentKey(parentBridge), default: []].append(requestIndex)
            }
          }
          index += wide ? 2 : 1
        }

        guard header == 1 else { continue }
        if parentBridge == nil { rootBridges.append(UInt8(function)) }
        let bridgeIndex = bridges.count
        let prefetchWindow = read(bus, UInt8(device), UInt8(function), 0x24)
        bridges.append(
          PciHotPlugBridgeScan(
            bus: bus, device: UInt8(device), function: UInt8(function),
            parentBridge: parentBridge,
            prefetchable64: (prefetchWindow & 0x0001_0001) == 0x0001_0001))
        if let parentBridge { bridges[parentBridge].children.append(bridgeIndex) }
        guard nextBus <= lastBus else {
          bridges[bridgeIndex].failure = .noBusNumbers
          continue
        }
        let childBus = UInt8(nextBus)
        nextBus += 1
        bridges[bridgeIndex].secondaryBus = childBus
        bridges[bridgeIndex].subordinateBus = childBus
        writeBuses(bridgeIndex)
        scanBus(childBus, firstDeviceOnly: false, parentBridge: bridgeIndex)
        bridges[bridgeIndex].subordinateBus = UInt8(nextBus - 1)
        writeBuses(bridgeIndex)
      }
    }
  }

  scanBus(rootBus, firstDeviceOnly: true, parentBridge: nil)
  guard requests.contains(where: { $0.bus == rootBus && $0.device == 0 && $0.function == 0 })
    || rootBridges.contains(0)
    || read(rootBus, 0, 0, 0) & 0xffff != 0xffff
  else { return .failure(.noCard) }

  func extent(_ size: UInt64) -> UInt64 { max(size, granule) }
  func saturatingAdd(_ left: UInt64, _ right: UInt64) -> UInt64 {
    let (sum, overflow) = left.addingReportingOverflow(right)
    return overflow ? UInt64.max : sum
  }
  func roundedWindow(_ bytes: UInt64) -> UInt64 {
    guard bytes != 0 else { return 0 }
    let granularity: UInt64 = 1 << 20
    let (sum, overflow) = bytes.addingReportingOverflow(granularity - 1)
    guard !overflow else { return UInt64.max & ~(granularity - 1) }
    return sum & ~(granularity - 1)
  }

  func computeRequirements(_ bridge: Int) {
    var memory: UInt64 = 0
    var prefetchable: UInt64 = 0
    var memoryAlignment: UInt64 = 1 << 20
    var prefetchableAlignment: UInt64 = 1 << 20
    for requestIndex in requestIndexes[parentKey(bridge)] ?? [] {
      let request = requests[requestIndex]
      let size = extent(request.size)
      if request.prefetchable {
        prefetchable = saturatingAdd(prefetchable, size)
        prefetchableAlignment = max(prefetchableAlignment, size)
      } else {
        memory = saturatingAdd(memory, size)
        memoryAlignment = max(memoryAlignment, size)
      }
    }
    for child in bridges[bridge].children {
      computeRequirements(child)
      memory = saturatingAdd(memory, bridges[child].memoryNeed)
      memoryAlignment = max(memoryAlignment, bridges[child].memoryAlignment)
      prefetchable = saturatingAdd(prefetchable, bridges[child].prefetchableNeed)
      prefetchableAlignment = max(prefetchableAlignment, bridges[child].prefetchableAlignment)
    }
    bridges[bridge].memoryNeed = roundedWindow(memory)
    bridges[bridge].prefetchableNeed = roundedWindow(prefetchable)
    bridges[bridge].memoryAlignment = memoryAlignment
    bridges[bridge].prefetchableAlignment = prefetchableAlignment
  }
  for bridge in bridges.indices where bridges[bridge].parentBridge == nil {
    computeRequirements(bridge)
  }

  func objectKey(request: Int) -> Int { request + 1 }
  func objectKey(bridge: Int) -> Int { -bridge - 1 }

  /// Largest first, with the containing window already aligned to the
  /// strictest member alignment; ties keep discovery order. Bases are
  /// answered by object key.
  func pack(_ objects: [PciHotPlugAllocationObject], _ window: DeviceRange?) -> [Int: UInt64] {
    var bases: [Int: UInt64] = [:]
    guard let window, window.valid() else { return bases }
    let ordered = objects.enumerated().sorted { left, right in
      left.element.size != right.element.size
        ? left.element.size > right.element.size : left.offset < right.offset
    }
    var next = window.base
    var full = false
    for entry in ordered where !full {
      let object = entry.element
      let extent = object.size
      let (sum, overflow) = next.addingReportingOverflow(object.alignment - 1)
      guard !overflow else { continue }
      let base = sum & ~(object.alignment - 1)
      let (last, lastOverflow) = base.addingReportingOverflow(extent - 1)
      guard !lastOverflow, base != 0,
        window.contains(DeviceRange(base: base, length: extent)),
        !object.constrainedTo32 || last <= 0xffff_ffff
      else { continue }
      bases[object.key] = base
      if last == .max { full = true } else { next = last + 1 }
    }
    return bases
  }

  func writeClosedWindow(
    _ scan: PciHotPlugBridgeScan, prefetchable: Bool
  ) {
    let offset: UInt32 = prefetchable ? 0x24 : 0x20
    if prefetchable {
      let old = read(scan.bus, scan.device, scan.function, offset)
      write(
        scan.bus, scan.device, scan.function, offset,
        old & 0x0001_0001 | 0x0000_fff0)
      write(scan.bus, scan.device, scan.function, 0x28, 0)
      write(scan.bus, scan.device, scan.function, 0x2c, 0)
    } else {
      write(scan.bus, scan.device, scan.function, offset, 0x0000_fff0)
    }
  }

  func writeOpenWindow(
    _ scan: PciHotPlugBridgeScan, range: DeviceRange, prefetchable: Bool
  ) {
    let last = range.base + range.length - 1
    let baseField = UInt32((range.base >> 16) & 0xfff0)
    let limitField = UInt32((last >> 16) & 0xfff0)
    if prefetchable {
      let offset: UInt32 = 0x24
      let old = read(scan.bus, scan.device, scan.function, offset)
      write(
        scan.bus, scan.device, scan.function, offset,
        old & 0x0001_0001 | limitField << 16 | baseField)
      write(scan.bus, scan.device, scan.function, 0x28, UInt32(truncatingIfNeeded: range.base >> 32))
      write(scan.bus, scan.device, scan.function, 0x2c, UInt32(truncatingIfNeeded: last >> 32))
    } else {
      write(scan.bus, scan.device, scan.function, 0x20, limitField << 16 | baseField)
    }
  }

  func allocateContext(
    _ parentBridge: Int?, memoryWindow: DeviceRange?, prefetchableWindow: DeviceRange?
  ) {
    var prefetchObjects: [PciHotPlugAllocationObject] = []
    var memoryObjects: [PciHotPlugAllocationObject] = []
    var directPrefetchKeys: [Int] = []

    for requestIndex in requestIndexes[parentKey(parentBridge)] ?? [] {
      let request = requests[requestIndex]
      let object = PciHotPlugAllocationObject(
        key: objectKey(request: requestIndex), size: extent(request.size),
        alignment: extent(request.size), constrainedTo32: !request.wide)
      if request.prefetchable {
        prefetchObjects.append(object)
        directPrefetchKeys.append(object.key)
      } else {
        memoryObjects.append(object)
      }
    }

    let children: [Int]
    if let parentBridge {
      children = bridges[parentBridge].children
    } else {
      children = bridges.indices.filter { bridges[$0].parentBridge == nil }
    }
    for child in children {
      guard bridges[child].failure != .noBusNumbers else { continue }
      if bridges[child].prefetchableNeed != 0 {
        prefetchObjects.append(
          PciHotPlugAllocationObject(
            key: objectKey(bridge: child), size: bridges[child].prefetchableNeed,
            alignment: bridges[child].prefetchableAlignment,
            constrainedTo32: !bridges[child].prefetchable64))
      }
      if bridges[child].memoryNeed != 0 {
        memoryObjects.append(
          PciHotPlugAllocationObject(
            key: objectKey(bridge: child), size: bridges[child].memoryNeed,
            alignment: bridges[child].memoryAlignment, constrainedTo32: false))
      }
    }

    let prefetchBases = pack(prefetchObjects, prefetchableWindow)
    var memoryBases = pack(memoryObjects, memoryWindow)
    // Fallbacks may cost an object that is already served its place, but an
    // object the window could not serve anyway remains unserved either way.
    memoryObjects.removeAll { memoryBases[$0.key] == nil }

    func combinedMemoryNeed(_ child: Int) -> UInt64 {
      saturatingAdd(bridges[child].memoryNeed, bridges[child].prefetchableNeed)
    }
    func combinedMemoryAlignment(_ child: Int) -> UInt64 {
      max(bridges[child].memoryAlignment, bridges[child].prefetchableAlignment)
    }

    // When a child prefetchable routing window cannot be served, the whole
    // child hierarchy can still use the non-prefetchable window exactly as
    // one of its BARs would. Replacing the child's memory object is accepted
    // only when every object already served there keeps its place.
    var collapsedPrefetchBridges = Set<Int>()
    for child in children
    where bridges[child].prefetchableNeed != 0
      && prefetchBases[objectKey(bridge: child)] == nil
    {
      let key = objectKey(bridge: child)
      let combined = PciHotPlugAllocationObject(
        key: key, size: combinedMemoryNeed(child), alignment: combinedMemoryAlignment(child),
        constrainedTo32: false)
      var widened = memoryObjects
      if let at = widened.firstIndex(where: { $0.key == key }) {
        widened[at] = combined
      } else {
        widened.append(combined)
      }
      let packed = pack(widened, memoryWindow)
      if packed.count == widened.count {
        memoryObjects = widened
        memoryBases = packed
        collapsedPrefetchBridges.insert(child)
      }
    }

    // A direct prefetchable BAR left over joins the non-prefetchable window
    // only where every object already served there still is.
    for object in prefetchObjects where directPrefetchKeys.contains(object.key)
      && prefetchBases[object.key] == nil
    {
      var widened = memoryObjects
      widened.append(object)
      let packed = pack(widened, memoryWindow)
      if packed.count == widened.count {
        memoryObjects = widened
        memoryBases = packed
      }
    }

    for object in prefetchObjects + memoryObjects {
      guard object.key > 0 else { continue }
      requests[object.key - 1].base = prefetchBases[object.key] ?? memoryBases[object.key]
    }

    for child in children {
      guard bridges[child].failure == nil else { continue }
      let memoryKey = objectKey(bridge: child)
      let collapsed = collapsedPrefetchBridges.contains(child)
      let memoryNeed = collapsed ? combinedMemoryNeed(child) : bridges[child].memoryNeed
      if memoryNeed != 0, let base = memoryBases[memoryKey] {
        bridges[child].memory = DeviceRange(base: base, length: memoryNeed)
      }
      if !collapsed, bridges[child].prefetchableNeed != 0, let base = prefetchBases[memoryKey] {
        bridges[child].prefetchable = DeviceRange(
          base: base, length: bridges[child].prefetchableNeed)
      }
      let scan = bridges[child]
      if let memory = scan.memory {
        writeOpenWindow(scan, range: memory, prefetchable: false)
      } else {
        writeClosedWindow(scan, prefetchable: false)
      }
      if let prefetchable = scan.prefetchable {
        writeOpenWindow(scan, range: prefetchable, prefetchable: true)
      } else {
        writeClosedWindow(scan, prefetchable: true)
      }
      let prefetchableNeed = collapsed ? 0 : scan.prefetchableNeed
      if (memoryNeed == 0 || scan.memory != nil)
        && (prefetchableNeed == 0 || scan.prefetchable != nil)
      {
        allocateContext(
          child, memoryWindow: scan.memory, prefetchableWindow: scan.prefetchable)
      } else {
        bridges[child].failure = .noRoom
      }
    }
  }

  allocateContext(nil, memoryWindow: portWindows.memory, prefetchableWindow: portWindows.prefetchable)

  func bridgeFailure(above request: PciHotPlugBarRequest) -> Bool {
    var bridge = request.parentBridge
    while let at = bridge {
      if bridges[at].failure != nil { return true }
      bridge = bridges[at].parentBridge
    }
    return false
  }

  var placed: [PciHotPlugBar] = []
  for index in requests.indices {
    let request = requests[index]
    guard let base = request.base else {
      unplaced.append(
        .init(
          bus: request.bus, device: request.device, function: request.function,
          index: request.index,
          reason: bridgeFailure(above: request) ? .bridgeNotConfigured : .noRoom))
      continue
    }
    let at = 0x10 + UInt32(request.index) * 4
    let low = UInt32(truncatingIfNeeded: base)
    let high = UInt32(truncatingIfNeeded: base >> 32)
    write(request.bus, request.device, request.function, at, low)
    if request.wide {
      write(request.bus, request.device, request.function, at + 4, high)
    }
    var kept =
      read(request.bus, request.device, request.function, at) & ~UInt32(0xf) == low
    if request.wide, kept {
      kept = read(request.bus, request.device, request.function, at + 4) == high
    }
    guard kept else {
      write(request.bus, request.device, request.function, at, 0)
      if request.wide {
        write(request.bus, request.device, request.function, at + 4, 0)
      }
      unplaced.append(
        .init(
          bus: request.bus, device: request.device, function: request.function,
          index: request.index, reason: .refused))
      continue
    }
    placed.append(
      PciHotPlugBar(
        bus: request.bus, device: request.device, function: request.function,
        index: request.index, range: DeviceRange(base: base, length: request.size),
        prefetchable: request.prefetchable))
  }
  placed.sort {
    ($0.bus, $0.device, $0.function, $0.index) < ($1.bus, $1.device, $1.function, $1.index)
  }
  unplaced.sort {
    ($0.bus, $0.device, $0.function, $0.index) < ($1.bus, $1.device, $1.function, $1.index)
  }
  return .success(
    PciHotPlugAssignment(
      bus: rootBus, placed: placed, unplaced: unplaced, bridges: rootBridges,
      bridgeTopology: bridges.map {
        PciHotPlugBridge(
          bus: $0.bus, device: $0.device, function: $0.function,
          secondaryBus: $0.secondaryBus, subordinateBus: $0.subordinateBus,
          memory: $0.memory, prefetchable: $0.prefetchable, failure: $0.failure)
      }))
}
