/// Register apertures for a card that arrived in a hot-plug slot (Tarwin.md
/// section 19.1: enumeration records every device's MMIO resources, and the
/// registry changes on hot-plug). Firmware gives addresses to the cards that
/// are there when it runs; a card that arrives later has none, and its BARs
/// read as unassigned, so enumeration would publish it without a register
/// range. After `PciHotPlugSlot` reports `arrived` and before the inventory
/// is composed again, this gives each memory BAR on the port's secondary bus
/// an address inside the windows firmware left the port for that purpose.
///
/// Called with the hot-plug and configuration lock held, like enumeration.
/// It reads the port and the eight functions of device 0 below it, nothing
/// else of the machine.

import TarwinDevice

/// The address ranges a PCI-to-PCI bridge forwards to its secondary side.
public struct PciBridgeMemoryWindows: Equatable, Sendable {
  public let secondaryBus: UInt8
  /// The non-prefetchable window, always below 4 GiB.
  public let memory: DeviceRange?
  public let prefetchable: DeviceRange?

  public init(secondaryBus: UInt8, memory: DeviceRange?, prefetchable: DeviceRange?) {
    self.secondaryBus = secondaryBus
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
      secondaryBus: UInt8(secondary), memory: memory, prefetchable: prefetchable)
  }
}

/// One memory BAR of an arrived card and the address it was given.
public struct PciHotPlugBar: Equatable, Sendable {
  public let function: UInt8
  public let index: UInt8
  public let range: DeviceRange
  public let prefetchable: Bool
  public init(function: UInt8, index: UInt8, range: DeviceRange, prefetchable: Bool) {
    self.function = function
    self.index = index
    self.range = range
    self.prefetchable = prefetchable
  }
}

/// Why a BAR of an arrived card has no address.
public enum PciHotPlugUnplacedReason: Equatable, Sendable {
  /// An I/O port BAR: the port forwards no port range to a hot-plugged card.
  case ioPort
  /// The BAR's size or type is not one the PCI specification allows.
  case malformed
  /// The port's windows have no room left for it.
  case noRoom
  /// The BAR did not keep the address written to it.
  case refused
}

public struct PciHotPlugUnplacedBar: Equatable, Sendable {
  public let function: UInt8
  public let index: UInt8
  public let reason: PciHotPlugUnplacedReason
  public init(function: UInt8, index: UInt8, reason: PciHotPlugUnplacedReason) {
    self.function = function
    self.index = index
    self.reason = reason
  }
}

public struct PciHotPlugAssignment: Equatable, Sendable {
  /// The bus the card is on.
  public let bus: UInt8
  /// In function and BAR order.
  public let placed: [PciHotPlugBar]
  public let unplaced: [PciHotPlugUnplacedBar]
  /// Functions of the card that are bridges: the buses below them are given
  /// neither numbers nor windows, so nothing below them is enumerated.
  public let bridges: [UInt8]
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
  var function: UInt8
  var index: UInt8
  var size: UInt64
  var wide: Bool
  var prefetchable: Bool
  var base: UInt64?
}

/// Give the memory BARs of the card below a hot-plug port addresses inside
/// the port's windows.
///
/// Every function of the card has memory and I/O decode and bus mastering
/// switched off first and is left that way: decode is the driver's to enable
/// (section 19.2). Each BAR is sized, set to zero, and then given a range of
/// its own size, or of `granule` when it is smaller, so that no two
/// apertures share a page a driver could map. A prefetchable BAR goes into
/// the prefetchable window, the largest first. The other window serves the
/// BARs that are not prefetchable, which may use no other, the largest
/// first; a prefetchable BAR that found no room in its own window joins
/// them only where that costs none of them its place. A 32-bit BAR is only
/// ever placed below 4 GiB. A BAR that gets no address stays zero, which
/// enumeration reads as unassigned, and is listed with the reason; the rest
/// of the card is still served.
///
/// The cost is bounded by the eight functions and six BARs a device can
/// have, whatever else the machine holds.
public func assignHotPluggedBars<A: PciEnumerationAccess>(
  segment: UInt16, port: UInt16, granule: UInt64 = 4096, access: inout A
) -> Result<PciHotPlugAssignment, PciHotPlugAssignmentError> {
  guard granule >= 4096, granule & (granule - 1) == 0 else { return .failure(.granule) }
  guard
    let windows = PciBridgeMemoryWindows.read(segment: segment, requester: port, access: &access)
  else { return .failure(.notABridge) }
  let bus = windows.secondaryBus

  var requests: [PciHotPlugBarRequest] = []
  var unplaced: [PciHotPlugUnplacedBar] = []
  var bridges: [UInt8] = []

  var functions: UInt8 = 1
  var function: UInt8 = 0
  while function < functions {
    defer { function += 1 }
    let requester = UInt16(bus) << 8 | UInt16(function)
    func read(_ access: inout A, _ offset: UInt32) -> UInt32 {
      access.read32(segment: segment, requester: requester, offset: offset)
    }
    func write(_ access: inout A, _ offset: UInt32, _ value: UInt32) {
      access.write32(segment: segment, requester: requester, offset: offset, value: value)
    }
    let identity = read(&access, 0)
    guard identity & 0xffff != 0xffff else {
      if function == 0 { return .failure(.noCard) }
      continue
    }
    let headerByte = (read(&access, 0x0c) >> 16) & 0xff
    if function == 0, headerByte & 0x80 != 0 { functions = 8 }
    let header = headerByte & 0x7f
    let barCount: UInt32 = header == 0 ? 6 : header == 1 ? 2 : 0
    if header == 1 { bridges.append(function) }
    // The status half is write-one-to-clear: writing zeros there leaves it.
    write(&access, 0x04, read(&access, 0x04) & 0xffff & ~UInt32(7))

    var index: UInt32 = 0
    while index < barCount {
      let at = 0x10 + index * 4
      let original = read(&access, at)
      if original & 1 != 0 {
        // Sized to know whether it is there at all.
        write(&access, at, 0xffff_ffff)
        let mask = read(&access, at) & ~UInt32(3)
        write(&access, at, 0)
        if mask != 0 {
          unplaced.append(.init(function: function, index: UInt8(index), reason: .ioPort))
        }
        index += 1
        continue
      }
      let kind = (original >> 1) & 3
      let wide = kind == 2
      write(&access, at, 0xffff_ffff)
      let sizeLow = read(&access, at) & ~UInt32(0xf)
      write(&access, at, 0)
      var mask = UInt64(sizeLow) | 0xffff_ffff_0000_0000
      if wide {
        guard index + 1 < barCount else {
          unplaced.append(.init(function: function, index: UInt8(index), reason: .malformed))
          break
        }
        write(&access, at + 4, 0xffff_ffff)
        mask = UInt64(read(&access, at + 4)) << 32 | UInt64(sizeLow)
        write(&access, at + 4, 0)
      }
      let implemented = wide ? mask != 0 : sizeLow != 0
      if implemented {
        let size = ~mask &+ 1
        if kind == 1 || kind == 3 || size < 16 || size & (size - 1) != 0 {
          unplaced.append(.init(function: function, index: UInt8(index), reason: .malformed))
        } else {
          requests.append(
            PciHotPlugBarRequest(
              function: function, index: UInt8(index), size: size, wide: wide,
              prefetchable: original & 8 != 0))
        }
      }
      index += wide ? 2 : 1
    }
  }

  // Largest first, so that a window loses nothing to alignment between the
  // BARs in it; ties keep function and BAR order.
  var order = Array(requests.indices)
  order.sort { left, right in
    requests[left].size != requests[right].size
      ? requests[left].size > requests[right].size : left < right
  }
  var rank = [Int](repeating: 0, count: requests.count)
  for (position, at) in order.enumerated() { rank[at] = position }
  /// Lay `members` (in `order`) out in `window`, each on its own granules
  /// and a 32-bit BAR below 4 GiB. A member that does not fit is passed
  /// over. Bases are answered by request.
  func pack(_ members: [Int], _ window: DeviceRange?) -> [Int: UInt64] {
    var bases: [Int: UInt64] = [:]
    guard let window, window.valid() else { return bases }
    var next = window.base
    var full = false
    for at in members where !full {
      let extent = max(requests[at].size, granule)
      let (sum, overflow) = next.addingReportingOverflow(extent - 1)
      guard !overflow else { continue }
      let base = sum & ~(extent - 1)
      let last = base + (extent - 1)
      // Address zero is how a BAR says it has none.
      guard base != 0, window.contains(DeviceRange(base: base, length: extent)),
        requests[at].wide || last <= 0xffff_ffff
      else { continue }
      bases[at] = base
      if last == .max { full = true } else { next = last + 1 }
    }
    return bases
  }

  // The prefetchable window is for prefetchable BARs only.
  let inPrefetchable = pack(order.filter { requests[$0].prefetchable }, windows.prefetchable)
  // The other window serves the BARs that have no other first: a
  // prefetchable BAR left over joins them only where every BAR already
  // served there still is.
  var members = order.filter { !requests[$0].prefetchable }
  var inMemory = pack(members, windows.memory)
  members.removeAll { inMemory[$0] == nil }
  for at in order where requests[at].prefetchable && inPrefetchable[at] == nil {
    var widened = members
    widened.insert(at, at: widened.firstIndex { rank[$0] > rank[at] } ?? widened.count)
    let packed = pack(widened, windows.memory)
    if packed.count == widened.count {
      members = widened
      inMemory = packed
    }
  }
  for at in requests.indices { requests[at].base = inPrefetchable[at] ?? inMemory[at] }

  var placed: [PciHotPlugBar] = []
  for request in requests {
    guard let base = request.base else {
      unplaced.append(.init(function: request.function, index: request.index, reason: .noRoom))
      continue
    }
    let requester = UInt16(bus) << 8 | UInt16(request.function)
    let at = 0x10 + UInt32(request.index) * 4
    let low = UInt32(truncatingIfNeeded: base)
    let high = UInt32(truncatingIfNeeded: base >> 32)
    access.write32(segment: segment, requester: requester, offset: at, value: low)
    if request.wide {
      access.write32(segment: segment, requester: requester, offset: at + 4, value: high)
    }
    var kept =
      access.read32(segment: segment, requester: requester, offset: at) & ~UInt32(0xf) == low
    if request.wide, kept {
      kept = access.read32(segment: segment, requester: requester, offset: at + 4) == high
    }
    guard kept else {
      access.write32(segment: segment, requester: requester, offset: at, value: 0)
      if request.wide {
        access.write32(segment: segment, requester: requester, offset: at + 4, value: 0)
      }
      unplaced.append(.init(function: request.function, index: request.index, reason: .refused))
      continue
    }
    placed.append(
      PciHotPlugBar(
        function: request.function, index: request.index,
        range: DeviceRange(base: base, length: request.size), prefetchable: request.prefetchable))
  }
  unplaced.sort { ($0.function, $0.index) < ($1.function, $1.index) }
  return .success(
    PciHotPlugAssignment(bus: bus, placed: placed, unplaced: unplaced, bridges: bridges))
}
