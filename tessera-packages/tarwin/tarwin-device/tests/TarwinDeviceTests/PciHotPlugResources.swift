import TarwinDevice
import TarwinFirmware
import XCTest

/// Configuration space as the registers address assignment touches behave:
/// a BAR keeps only its address bits and shows its type in the low ones, the
/// command register keeps what is written, and a bridge's windows are what
/// firmware left.
private struct Card {
  var identity: UInt32 = 0x1041_1af4
  var header: UInt32 = 0
  var command: UInt32 = 0x0007
  var bars = [UInt32](repeating: 0, count: 6)
  var masks = [UInt32](repeating: 0, count: 6)
  var flags = [UInt32](repeating: 0, count: 6)
  /// BARs that read back zero whatever address is written.
  var deaf: Set<Int> = []
  var buses: UInt32 = 0
  var memoryWindow: UInt32 = 0x0000_fff0
  var prefetchableWindow: UInt32 = 0x0000_fff0
  var prefetchableBaseHigh: UInt32 = 0, prefetchableLimitHigh: UInt32 = 0
  /// The dword at 0x1c: byte 0 the I/O base, byte 1 the I/O limit, the high
  /// half the secondary status the model never raises. Bit 0 of the base
  /// byte is the 32-bit decode type nibble.
  var ioWindow: UInt32 = 0
  /// The dword at 0x30: I/O base and limit upper words.
  var ioUpper: UInt32 = 0
  /// Additional aligned dwords: conventional capability-list entries,
  /// PCI Express device registers and extended capabilities.
  var registers: [UInt32: UInt32] = [:]

  func memory32(_ index: Int, size: UInt32, prefetchable: Bool = false) -> Card {
    var copy = self
    copy.masks[index] = ~(size - 1)
    copy.flags[index] = prefetchable ? 8 : 0
    return copy
  }
  func memory64(_ index: Int, size: UInt64, prefetchable: Bool = false) -> Card {
    var copy = self
    copy.masks[index] = UInt32(truncatingIfNeeded: ~(size - 1))
    copy.masks[index + 1] = UInt32(truncatingIfNeeded: ~(size - 1) >> 32)
    copy.flags[index] = 4 | (prefetchable ? 8 : 0)
    return copy
  }
  func io(_ index: Int, size: UInt32 = 0x100, wide: Bool = true) -> Card {
    var copy = self
    copy.masks[index] = wide ? ~(size - 1) : ~(size - 1) & 0xffff
    copy.flags[index] = 1
    return copy
  }
  func typed(_ index: Int, flags: UInt32, mask: UInt32) -> Card {
    var copy = self
    copy.masks[index] = mask
    copy.flags[index] = flags
    return copy
  }
  var multifunction: Card {
    var copy = self
    copy.header |= 0x80
    return copy
  }
  /// A conventional PCI Express capability at 0x40. The test machine needs
  /// only the capability-list link, Device Capabilities 2 and Device Control
  /// 2 words the forwarding logic reads.
  func pciExpress(ariForwarding: Bool = false, enabled: Bool = false) -> Card {
    var copy = self
    copy.command |= 0x0010_0000
    copy.registers[0x34] = 0x40
    copy.registers[0x40] = 0x10
    copy.registers[0x64] = ariForwarding ? 0x20 : 0
    copy.registers[0x68] = enabled ? 0x20 : 0
    return copy
  }
  /// An ARI extended capability at 0x100 whose next-function field is
  /// `next` (zero ends the chain).
  func ari(next: UInt8) -> Card {
    var copy = self
    copy.registers[0x100] = 0x000e
    copy.registers[0x104] = UInt32(next) << 8
    return copy
  }
  /// Malformed extended-capability evidence: a first header whose next
  /// pointer goes backwards, so the ARI capability is unreachable.
  var malformedExtendedCapabilities: Card {
    var copy = self
    copy.registers[0x100] = 0x1000_0001
    return copy
  }
  /// A PCI-to-PCI bridge whose prefetchable window can use 64-bit addresses.
  static func bridge() -> Card {
    var bridge = Card()
    bridge.identity = 0x0604_1b36
    bridge.header = 1
    bridge.prefetchableWindow = 0x0001_fff1
    return bridge
  }
  /// A port on bus `primary` forwarding `memory` and `prefetchable`.
  static func port(
    primary: UInt32 = 0, secondary: UInt32 = 1, subordinate: UInt32? = nil,
    memory: Range<UInt64>?, prefetchable: Range<UInt64>?, io: Range<UInt64>? = nil
  ) -> Card {
    var port = Card()
    port.identity = 0x000c_1b36
    port.header = 1
    port.buses = (subordinate ?? secondary) << 16 | secondary << 8 | primary
    if let memory {
      port.memoryWindow =
        UInt32((memory.upperBound - 1) >> 16 & 0xfff0) << 16 | UInt32(memory.lowerBound >> 16 & 0xfff0)
    }
    if let prefetchable {
      port.prefetchableWindow =
        (UInt32((prefetchable.upperBound - 1) >> 16 & 0xfff0) | 1) << 16
        | UInt32(prefetchable.lowerBound >> 16 & 0xfff0) | 1
      port.prefetchableBaseHigh = UInt32(prefetchable.lowerBound >> 32)
      port.prefetchableLimitHigh = UInt32((prefetchable.upperBound - 1) >> 32)
    }
    if let io {
      port.ioWindow =
        (UInt32((io.upperBound - 1) >> 12) & 0xf) << 12 | (UInt32(io.lowerBound >> 12) & 0xf) << 4
      port.ioUpper =
        UInt32(truncatingIfNeeded: (io.upperBound - 1) >> 16) << 16
        | UInt32(truncatingIfNeeded: io.lowerBound >> 16)
    }
    return port
  }
}

private struct Machine: PciEnumerationAccess {
  var functions: [UInt32: Card] = [:]
  var accesses = 0
  var barWritesWhileDecoding = 0
  /// Requesters read that are neither the port nor on its secondary bus.
  var strayReads = 0
  var port: UInt16 = 0x0008
  var visibleBuses: Set<UInt16> = [1]

  mutating func read32(segment: UInt16, requester: UInt16, offset: UInt32) -> UInt32 {
    accesses += 1
    if requester != port, !visibleBuses.contains(requester >> 8) { strayReads += 1 }
    guard let card = functions[UInt32(segment) << 16 | UInt32(requester)] else {
      return 0xffff_ffff
    }
    if let value = card.registers[offset] { return value }
    switch offset {
    case 0x00: return card.identity
    case 0x04: return card.command
    case 0x08: return card.header & 0x7f == 1 ? 0x0604_0000 : 0x0200_0000
    case 0x0c: return card.header << 16
    case 0x10...0x24 where card.header & 0x7f == 0, 0x10...0x14:
      let index = Int(offset - 0x10) / 4
      return card.bars[index] | card.flags[index]
    case 0x18 where card.header & 0x7f == 1: return card.buses
    case 0x1c where card.header & 0x7f == 1: return card.ioWindow
    case 0x20 where card.header & 0x7f == 1: return card.memoryWindow
    case 0x24 where card.header & 0x7f == 1: return card.prefetchableWindow
    case 0x28 where card.header & 0x7f == 1: return card.prefetchableBaseHigh
    case 0x2c where card.header & 0x7f == 1: return card.prefetchableLimitHigh
    case 0x30 where card.header & 0x7f == 1: return card.ioUpper
    default: return 0
    }
  }
  mutating func write32(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt32) {
    accesses += 1
    let key = UInt32(segment) << 16 | UInt32(requester)
    guard functions[key] != nil else { return }
    if functions[key]!.registers[offset] != nil {
      if offset == 0x68, (functions[key]!.registers[0x40] ?? 0) & 0xff == 0x10 {
        functions[key]!.registers[offset] =
          (functions[key]!.registers[offset]! & 0xffff_0000) | (value & 0xffff)
      } else {
        functions[key]!.registers[offset] = value
      }
      return
    }
    let type = functions[key]!.header & 0x7f
    switch offset {
    case 0x04:
      // The Capabilities List status bit is read-only hardware evidence;
      // the command write must not erase it in the model.
      functions[key]!.command =
        (functions[key]!.command & 0x0010_0000) | (value & 0xffff)
    case 0x18 where type == 1:
      functions[key]!.buses = value
      let secondary = UInt16((value >> 8) & 0xff)
      let subordinate = UInt16((value >> 16) & 0xff)
      if secondary <= subordinate { visibleBuses.formUnion(secondary...subordinate) }
    case 0x1c where type == 1:
      // The byte registers keep their type nibbles, which are hardware
      // evidence of the decode width rather than writable control.
      let typeNibble = functions[key]!.ioWindow & 0x1
      functions[key]!.ioWindow = (value & 0xffff) | typeNibble
    case 0x20 where type == 1: functions[key]!.memoryWindow = value
    case 0x24 where type == 1: functions[key]!.prefetchableWindow = value
    case 0x28 where type == 1: functions[key]!.prefetchableBaseHigh = value
    case 0x2c where type == 1: functions[key]!.prefetchableLimitHigh = value
    case 0x30 where type == 1: functions[key]!.ioUpper = value
    case 0x10...0x24 where type == 0, 0x10...0x14:
      let index = Int(offset - 0x10) / 4
      if functions[key]!.command & 3 != 0 { barWritesWhileDecoding += 1 }
      let kept = functions[key]!.deaf.contains(index) && value != 0xffff_ffff ? 0 : value
      functions[key]!.bars[index] = kept & functions[key]!.masks[index]
    default: break
    }
  }
  mutating func add(
    _ card: Card, bus: UInt32 = 1, device: UInt32 = 0, function: UInt32 = 0
  ) {
    functions[bus << 8 | device << 3 | function] = card
  }
  mutating func assign(granule: UInt64 = 4096) -> PciHotPlugAssignment? {
    try? assignHotPluggedBars(segment: 0, port: port, granule: granule, access: &self).get()
  }
}

private let gib4: UInt64 = 1 << 32

final class PciHotPlugResourceTests: XCTestCase {
  private func machine(
    memory: Range<UInt64>? = 0xe000_0000..<0xe020_0000,
    prefetchable: Range<UInt64>? = 0x80_0000_0000..<0x80_1000_0000,
    subordinate: UInt32? = nil, io: Range<UInt64>? = nil
  ) -> Machine {
    var machine = Machine()
    machine.functions[0x0008] = .port(
      subordinate: subordinate, memory: memory, prefetchable: prefetchable, io: io)
    return machine
  }

  /// What the registers hold must be what the answer says, each aperture
  /// inside a window its kind may use, on its own granules, and apart from
  /// every other.
  private func check(
    _ assignment: PciHotPlugAssignment, _ machine: Machine, memory: Range<UInt64>?,
    prefetchable: Range<UInt64>?, granule: UInt64 = 4096, io: Range<UInt64>? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(machine.barWritesWhileDecoding, 0, file: file, line: line)
    XCTAssertEqual(machine.strayReads, 0, file: file, line: line)
    var spans: [Range<UInt64>] = []
    var ioSpans: [Range<UInt64>] = []
    for bar in assignment.placed {
      let key = UInt32(bar.bus) << 8 | UInt32(bar.device) << 3 | UInt32(bar.function)
      let card = machine.functions[key]!
      let index = Int(bar.index)
      var held = UInt64(card.bars[index])
      let wide = card.flags[index] & 4 != 0
      if wide { held |= UInt64(card.bars[index + 1]) << 32 }
      XCTAssertEqual(held, bar.range.base, file: file, line: line)
      let end = bar.range.base + bar.range.length
      if bar.ioPort {
        // A port aperture owes no page: its own size is its alignment, the
        // architected port space its ceiling, the forwarded window its home.
        XCTAssertEqual(bar.range.base & (bar.range.length - 1), 0, file: file, line: line)
        XCTAssertLessThanOrEqual(end, 0x1_0000, file: file, line: line)
        let inIo = io.map { $0.lowerBound <= bar.range.base && end <= $0.upperBound } ?? false
        XCTAssertTrue(inIo, file: file, line: line)
        ioSpans.append(bar.range.base..<end)
        continue
      }
      XCTAssertEqual(bar.range.base & (max(bar.range.length, granule) - 1), 0, file: file, line: line)
      let inMemory = memory.map { $0.lowerBound <= bar.range.base && end <= $0.upperBound } ?? false
      let inPrefetchable =
        prefetchable.map { $0.lowerBound <= bar.range.base && end <= $0.upperBound } ?? false
      XCTAssertTrue(inMemory || (bar.prefetchable && inPrefetchable), file: file, line: line)
      if !wide { XCTAssertLessThanOrEqual(end, gib4, file: file, line: line) }
      spans.append(bar.range.base..<bar.range.base + max(bar.range.length, granule))
    }
    spans.sort { $0.lowerBound < $1.lowerBound }
    for (before, after) in zip(spans, spans.dropFirst()) {
      XCTAssertLessThanOrEqual(before.upperBound, after.lowerBound, file: file, line: line)
    }
    ioSpans.sort { $0.lowerBound < $1.lowerBound }
    for (before, after) in zip(ioSpans, ioSpans.dropFirst()) {
      XCTAssertLessThanOrEqual(before.upperBound, after.lowerBound, file: file, line: line)
    }
    for bar in assignment.unplaced {
      let key = UInt32(bar.bus) << 8 | UInt32(bar.device) << 3 | UInt32(bar.function)
      let card = machine.functions[key]!
      XCTAssertEqual(card.bars[Int(bar.index)], 0, file: file, line: line)
    }
    for (key, card) in machine.functions
    where UInt16(truncatingIfNeeded: key) != machine.port && key >> 8 != 0
    {
      XCTAssertEqual(card.command & 7, 0, file: file, line: line)
    }
  }

  func testAnArrivedCardGetsAperturesThatEnumerationThenReads() throws {
    var machine = machine()
    machine.add(
      Card().memory32(0, size: 0x4000).memory64(2, size: 0x1_0000, prefetchable: true)
        .memory32(4, size: 0x100))
    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.map(\.index), [0, 2, 4])
    XCTAssertEqual(assignment.unplaced, [])
    check(
      assignment, machine, memory: 0xe000_0000..<0xe020_0000,
      prefetchable: 0x80_0000_0000..<0x80_1000_0000)
    XCTAssertGreaterThanOrEqual(assignment.placed[1].range.base, 0x80_0000_0000)

    // Before: no aperture. After: the ones that were assigned.
    let function = PciFunction(
      bus: 1, device: 0, functionNumber: 0, identity: 0x1041_1af4, classRevision: 0x0200_0000,
      parent: 0)
    let evidence = probePciFunction(function, segment: 0, access: &machine)
    XCTAssertEqual(
      evidence.bars,
      assignment.placed.map {
        PciMemoryBar(index: $0.index, range: $0.range, prefetchable: $0.prefetchable)
      })
    var bare = self.machine()
    bare.add(Card().memory32(0, size: 0x4000))
    XCTAssertEqual(probePciFunction(function, segment: 0, access: &bare).bars, [])
  }

  func testEachKindOfBarOnlyUsesAWindowItMay() throws {
    // No prefetchable window: prefetchable BARs share the other one.
    var machine = machine(prefetchable: nil)
    machine.add(Card().memory64(0, size: 0x8000, prefetchable: true).memory32(2, size: 0x1000))
    var assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.count, 2)
    check(assignment, machine, memory: 0xe000_0000..<0xe020_0000, prefetchable: nil)

    // No memory window: a BAR that is not prefetchable has nowhere to go.
    machine = self.machine(memory: nil)
    machine.add(Card().memory64(0, size: 0x8000, prefetchable: true).memory32(2, size: 0x1000))
    assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.map(\.index), [0])
    XCTAssertEqual(assignment.unplaced, [.init(bus: 1, function: 0, index: 2, reason: .noRoom)])
    check(assignment, machine, memory: nil, prefetchable: 0x80_0000_0000..<0x80_1000_0000)

    // A prefetchable window above 4 GiB cannot hold a 32-bit BAR.
    machine = self.machine()
    machine.add(Card().memory32(0, size: 0x2000, prefetchable: true))
    assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.count, 1)
    check(
      assignment, machine, memory: 0xe000_0000..<0xe020_0000,
      prefetchable: 0x80_0000_0000..<0x80_1000_0000)
  }

  func testABarWithoutRoomIsLeftUnassignedAndTheRestServed() throws {
    // One megabyte of memory window; the prefetchable one holds 1 MiB too.
    var machine = machine(
      memory: 0xe000_0000..<0xe010_0000, prefetchable: 0xe800_0000..<0xe810_0000)
    machine.add(
      Card().memory32(0, size: 0x20_0000).memory32(1, size: 0x8_0000)
        .memory32(2, size: 0x10_0000, prefetchable: true)
        .memory32(3, size: 0x8_0000, prefetchable: true).memory32(4, size: 0x8_0000))
    let assignment = try XCTUnwrap(machine.assign())
    // BAR 0 is larger than its window. BARs 1 and 4 fill the memory window;
    // BAR 2 fills the prefetchable one, and BAR 3 finds neither free.
    XCTAssertEqual(assignment.placed.map(\.index), [1, 2, 4])
    XCTAssertEqual(
      assignment.unplaced,
      [
        .init(bus: 1, function: 0, index: 0, reason: .noRoom),
        .init(bus: 1, function: 0, index: 3, reason: .noRoom),
      ])
    check(
      assignment, machine, memory: 0xe000_0000..<0xe010_0000,
      prefetchable: 0xe800_0000..<0xe810_0000)
  }

  func testBarsThatCannotBeGivenAnAddressAreNamed() throws {
    var machine = machine()
    var card = Card().io(0).memory32(1, size: 0x1000)
      .typed(2, flags: 2, mask: 0xffff_f000)  // below 1 MiB: not a type since PCI 3.0
      .memory32(3, size: 0x1000)
      .typed(5, flags: 4, mask: 0xffff_f000)  // 64-bit with no second dword
    card.deaf = [3]
    machine.add(card)
    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.map(\.index), [1])
    XCTAssertEqual(
      assignment.unplaced,
      [
        .init(bus: 1, function: 0, index: 0, reason: .ioPort),
        .init(bus: 1, function: 0, index: 2, reason: .malformed),
        .init(bus: 1, function: 0, index: 3, reason: .refused),
        .init(bus: 1, function: 0, index: 5, reason: .malformed),
      ])
    check(
      assignment, machine, memory: 0xe000_0000..<0xe020_0000,
      prefetchable: 0x80_0000_0000..<0x80_1000_0000)
  }

  func testEveryFunctionOfAMultiFunctionCardIsServedAndOnlyThose() throws {
    var machine = machine()
    machine.add(Card().memory32(0, size: 0x1000).multifunction)
    machine.add(Card().memory32(0, size: 0x100), function: 3)
    machine.add(Card().memory64(0, size: 0x4000, prefetchable: true), function: 7)
    var assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.map(\.function), [0, 3, 7])
    check(
      assignment, machine, memory: 0xe000_0000..<0xe020_0000,
      prefetchable: 0x80_0000_0000..<0x80_1000_0000)

    // A single-function card answers at every function number on some
    // buses: the others are not other functions.
    machine = self.machine()
    machine.add(Card().memory32(0, size: 0x1000))
    machine.add(Card().memory32(0, size: 0x1000), function: 1)
    assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.map(\.function), [0])
    XCTAssertEqual(machine.functions[0x0101]!.command, 7)
  }

  func testAriChainDiscoversOnlyItsExactFunctionsAndEnablesForwarding() throws {
    var machine = machine()
    var port = machine.functions[0x0008]!.pciExpress(ariForwarding: true)
    port.registers[0x68] = 0xbeef_0000
    machine.functions[0x0008] = port
    machine.add(Card().memory32(0, size: 0x1000).multifunction.ari(next: 128))
    machine.add(Card().memory32(0, size: 0x1000).ari(next: 255), function: 128)
    machine.add(Card().memory32(0, size: 0x1000).ari(next: 0), function: 255)
    // These requesters exist in the model but are not in the ARI chain. The
    // chain is authoritative: they must neither be probed nor written.
    machine.add(Card().memory32(0, size: 0x1000), function: 1)
    machine.add(Card().memory32(0, size: 0x1000), function: 9)

    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.map(\.function), [0, 128, 255])
    XCTAssertEqual(assignment.unplaced, [])
    XCTAssertEqual(machine.functions[0x0008]?.registers[0x68], 0xbeef_0020)
    for function: UInt32 in [0, 128, 255] {
      XCTAssertEqual((machine.functions[0x100 | function]?.command ?? 0xff) & 7, 0)
    }
    for function: UInt32 in [1, 9] {
      XCTAssertEqual((machine.functions[0x100 | function]?.command ?? 0) & 7, 7)
      XCTAssertEqual(machine.functions[0x100 | function]?.bars[0], 0)
    }
  }

  func testAriForwardingIsConfiguredOnEachRecursiveDownstreamBridge() throws {
    var machine = machine(subordinate: 3)
    machine.add(Card.bridge().pciExpress(ariForwarding: true), bus: 1)
    machine.add(Card().memory32(0, size: 0x1000).ari(next: 128), bus: 2)
    machine.add(Card().memory32(0, size: 0x1000).ari(next: 0), bus: 2, function: 128)
    machine.add(Card().memory32(0, size: 0x1000), bus: 2, function: 1)

    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(
      assignment.placed.filter { $0.bus == 2 }.map(\.function), [0, 128])
    XCTAssertEqual(machine.functions[0x0100]?.registers[0x68], 0x20)
    XCTAssertEqual((machine.functions[0x0201]?.command ?? 0) & 7, 7)
    XCTAssertTrue(assignment.placed.allSatisfy { $0.function != 1 })
  }

  func testAriCapabilityIsIgnoredWithoutForwardingSupport() throws {
    var machine = machine()
    machine.add(Card().memory32(0, size: 0x1000).multifunction.ari(next: 128))
    machine.add(Card().memory32(0, size: 0x1000), function: 1)
    machine.add(Card().memory32(0, size: 0x1000), function: 128)

    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.map(\.function), [0, 1])
    XCTAssertEqual((machine.functions[0x100 | 128]?.command ?? 0) & 7, 7)
  }

  func testConventionalMultifunctionCardClearsStaleAriForwarding() throws {
    var machine = machine()
    var port = machine.functions[0x0008]!.pciExpress(ariForwarding: true, enabled: true)
    port.registers[0x68] = 0x5a00_0020
    machine.functions[0x0008] = port
    machine.add(Card().memory32(0, size: 0x1000).multifunction)
    machine.add(Card().memory32(0, size: 0x1000), function: 1)

    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.map(\.function), [0, 1])
    XCTAssertEqual(machine.functions[0x0008]?.registers[0x68], 0x5a00_0000)
  }

  func testNonMonotonicAriChainEndsWithoutRepetitionOrConventionalFanout() throws {
    var machine = machine()
    machine.functions[0x0008] = machine.functions[0x0008]!.pciExpress(ariForwarding: true)
    machine.add(Card().memory32(0, size: 0x1000).multifunction.ari(next: 4))
    machine.add(Card().memory32(0, size: 0x1000).ari(next: 4), function: 4)
    machine.add(Card().memory32(0, size: 0x1000), function: 1)
    machine.add(Card().memory32(0, size: 0x1000), function: 8)

    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.map(\.function), [0, 4])
    XCTAssertEqual((machine.functions[0x100 | 1]?.command ?? 0) & 7, 7)
    XCTAssertEqual((machine.functions[0x100 | 8]?.command ?? 0) & 7, 7)
  }

  func testMalformedExtendedCapabilityListFallsBackToConventionalFunctions() throws {
    var machine = machine()
    machine.functions[0x0008] = machine.functions[0x0008]!.pciExpress(ariForwarding: true)
    machine.add(
      Card().memory32(0, size: 0x1000).multifunction.malformedExtendedCapabilities)
    machine.add(Card().memory32(0, size: 0x1000), function: 1)
    machine.add(Card().memory32(0, size: 0x1000), function: 128)

    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.map(\.function), [0, 1])
    XCTAssertEqual((machine.functions[0x100 | 128]?.command ?? 0) & 7, 7)
  }

  func testSmallAperturesNeverShareAGranule() throws {
    for granule: UInt64 in [4096, 16384, 65536] {
      var machine = machine()
      machine.add(Card().memory32(0, size: 0x10).memory32(1, size: 0x100).multifunction)
      machine.add(Card().memory32(0, size: 0x80).memory32(5, size: 0x1000), function: 1)
      let assignment = try XCTUnwrap(machine.assign(granule: granule))
      XCTAssertEqual(assignment.placed.count, 4)
      check(
        assignment, machine, memory: 0xe000_0000..<0xe020_0000,
        prefetchable: 0x80_0000_0000..<0x80_1000_0000, granule: granule)
    }
  }

  func testABridgeWithoutReservedBusNumbersIsNamedExactly() throws {
    var machine = machine()
    machine.add(Card.bridge().memory32(0, size: 0x1000).multifunction)
    machine.add(Card().memory32(0, size: 0x1000), function: 1)
    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.bridges, [0])
    XCTAssertEqual(assignment.placed.map(\.function), [0, 1])
    XCTAssertEqual(machine.functions[0x0100]!.buses, 0)
    XCTAssertEqual(assignment.bridgeTopology.count, 1)
    XCTAssertEqual(assignment.bridgeTopology[0].failure, .noBusNumbers)
    XCTAssertNil(assignment.bridgeTopology[0].secondaryBus)
  }

  func testASwitchHierarchyIsNumberedWindowedAndAssigned() throws {
    var machine = machine(
      memory: 0xe000_0000..<0xe080_0000,
      prefetchable: 0x80_0000_0000..<0x80_0800_0000, subordinate: 4)
    machine.add(Card.bridge(), bus: 1)
    machine.add(Card.bridge(), bus: 2, device: 0)
    machine.add(Card.bridge(), bus: 2, device: 1)
    machine.add(Card().memory32(0, size: 0x4000), bus: 3)
    machine.add(Card().memory64(0, size: 0x8000, prefetchable: true), bus: 4)

    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.bridges, [0])
    XCTAssertEqual(assignment.unplaced, [])
    XCTAssertEqual(assignment.bridgeTopology.count, 3)
    XCTAssertEqual(assignment.bridgeTopology.map(\.failure), [nil, nil, nil])
    XCTAssertEqual(assignment.bridgeTopology.map(\.bus), [1, 2, 2])
    XCTAssertEqual(assignment.bridgeTopology.map(\.device), [0, 0, 1])
    XCTAssertEqual(assignment.bridgeTopology.map(\.secondaryBus), [2, 3, 4])
    XCTAssertEqual(assignment.bridgeTopology.map(\.subordinateBus), [4, 3, 4])
    XCTAssertEqual(Set(assignment.placed.map(\.bus)), [3, 4])

    let upstream = assignment.bridgeTopology[0]
    let firstDownstream = assignment.bridgeTopology[1]
    let secondDownstream = assignment.bridgeTopology[2]
    XCTAssertNotNil(upstream.memory)
    XCTAssertNotNil(upstream.prefetchable)
    XCTAssertNotNil(firstDownstream.memory)
    XCTAssertNil(firstDownstream.prefetchable)
    XCTAssertNil(secondDownstream.memory)
    XCTAssertNotNil(secondDownstream.prefetchable)
    for bar in assignment.placed where bar.bus == 3 {
      XCTAssertTrue(firstDownstream.memory!.contains(bar.range))
    }
    for bar in assignment.placed where bar.bus == 4 {
      XCTAssertTrue(secondDownstream.prefetchable!.contains(bar.range))
    }
    for bridge in assignment.bridgeTopology {
      if let memory = bridge.memory {
        XCTAssertTrue(memory.base & 0xf_ffff == 0)
        XCTAssertTrue(memory.length & 0xf_ffff == 0)
      }
      if let prefetchable = bridge.prefetchable {
        XCTAssertTrue(prefetchable.base & 0xf_ffff == 0)
        XCTAssertTrue(prefetchable.length & 0xf_ffff == 0)
      }
    }
    check(
      assignment, machine, memory: 0xe000_0000..<0xe080_0000,
      prefetchable: 0x80_0000_0000..<0x80_0800_0000)
  }

  func testAPrefetchableHierarchyFallsBackIntoMemoryWindows() throws {
    var machine = machine(
      memory: 0xe000_0000..<0xe040_0000, prefetchable: nil, subordinate: 3)
    machine.add(Card.bridge(), bus: 1)
    machine.add(Card.bridge(), bus: 2, device: 0)
    machine.add(Card().memory64(0, size: 0x8000, prefetchable: true), bus: 3)

    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.unplaced, [])
    XCTAssertEqual(assignment.bridgeTopology.count, 2)
    XCTAssertEqual(assignment.bridgeTopology.map(\.failure), [nil, nil])
    XCTAssertEqual(assignment.bridgeTopology.map(\.prefetchable), [nil, nil])
    XCTAssertNotNil(assignment.bridgeTopology[0].memory)
    XCTAssertNotNil(assignment.bridgeTopology[1].memory)
    XCTAssertEqual(assignment.placed.map(\.bus), [3])
    XCTAssertTrue(assignment.bridgeTopology[1].memory!.contains(assignment.placed[0].range))
    XCTAssertLessThan(assignment.placed[0].range.base + assignment.placed[0].range.length, gib4)
    check(
      assignment, machine, memory: 0xe000_0000..<0xe040_0000, prefetchable: nil)
  }

  func testWhatIsNotAPortWithACardIsRefused() {
    var machine = machine()
    XCTAssertEqual(
      assignHotPluggedBars(segment: 0, port: 0x0008, access: &machine), .failure(.noCard))
    machine.add(Card().memory32(0, size: 0x1000))
    for granule: UInt64 in [0, 1024, 12288] {
      XCTAssertEqual(
        assignHotPluggedBars(segment: 0, port: 0x0008, granule: granule, access: &machine),
        .failure(.granule))
    }
    // An endpoint, an absent function and a bridge with no bus below.
    machine.functions[0x0010] = Card()
    var unnumbered = Card.port(memory: 0xe000_0000..<0xe010_0000, prefetchable: nil)
    unnumbered.buses = 0
    machine.functions[0x0020] = unnumbered
    for port: UInt16 in [0x0010, 0x0018, 0x0020] {
      machine.port = port
      XCTAssertEqual(
        assignHotPluggedBars(segment: 0, port: port, access: &machine), .failure(.notABridge))
    }
    XCTAssertEqual(machine.functions[0x0100]!.bars[0], 0)
  }

  func testIoBarsAreAssignedInsideThePortWindow() throws {
    var machine = machine(io: 0x4000..<0x8000)
    machine.add(Card().io(0).io(1, size: 0x400).memory32(2, size: 0x1000).multifunction)
    machine.add(Card().io(0, size: 0x40, wide: false), function: 1)
    let assignment = try XCTUnwrap(machine.assign())
    let ioBars = assignment.placed.filter(\.ioPort)
    XCTAssertEqual(ioBars.count, 3)
    XCTAssertEqual(assignment.unplaced, [])
    // Largest first inside the window, each at its own natural alignment.
    XCTAssertEqual(ioBars.map(\.range.length).sorted(), [0x40, 0x100, 0x400])
    for bar in ioBars {
      XCTAssertGreaterThanOrEqual(bar.range.base, 0x4000)
      XCTAssertLessThanOrEqual(bar.range.base + bar.range.length, 0x8000)
    }
    check(
      assignment, machine, memory: 0xe000_0000..<0xe020_0000,
      prefetchable: 0x80_0000_0000..<0x80_1000_0000, io: 0x4000..<0x8000)
  }

  func testIoBarWithoutAnyWindowIsUnroutableEvidenceRatherThanShortage() throws {
    var machine = machine()
    machine.add(Card().io(0).memory32(1, size: 0x1000))
    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.map(\.index), [1])
    XCTAssertEqual(
      assignment.unplaced,
      [.init(bus: 1, function: 0, index: 0, reason: .ioPort)])
  }

  func testIoWindowThatCannotHoldEveryApertureIsAnExactShortage() throws {
    // One 4 KiB window, two apertures that together exceed it: the larger
    // is served, the smaller is named noRoom rather than ioPort because the
    // machine does forward ports.
    var machine = machine(io: 0x4000..<0x5000)
    machine.add(Card().io(0, size: 0x1000).io(1, size: 0x100))
    let assignment = try XCTUnwrap(machine.assign())
    let ioBars = assignment.placed.filter(\.ioPort)
    XCTAssertEqual(ioBars.count, 1)
    XCTAssertEqual(ioBars.first?.index, 0)
    XCTAssertEqual(
      assignment.unplaced,
      [.init(bus: 1, function: 0, index: 1, reason: .noRoom)])
    check(
      assignment, machine, memory: 0xe000_0000..<0xe020_0000,
      prefetchable: 0x80_0000_0000..<0x80_1000_0000, io: 0x4000..<0x5000)
  }

  func testIoRoutingReachesAcrossASwitchHierarchy() throws {
    var machine = machine(subordinate: 8, io: 0x4000..<0x8000)
    machine.add(Card.bridge().multifunction)
    machine.add(Card().io(0).memory32(1, size: 0x1000), bus: 2)
    machine.add(Card().io(0, size: 0x1000), bus: 2, device: 4)
    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.placed.filter(\.ioPort).count, 2)
    XCTAssertEqual(assignment.unplaced, [])
    let bridge = try XCTUnwrap(assignment.bridgeTopology.first)
    let ioWindow = try XCTUnwrap(bridge.io)
    // The window is whole 4 KiB granules inside the port's own window.
    XCTAssertEqual(ioWindow.base & 0xfff, 0)
    XCTAssertEqual(ioWindow.length & 0xfff, 0)
    XCTAssertGreaterThanOrEqual(ioWindow.base, 0x4000)
    XCTAssertLessThanOrEqual(ioWindow.base + ioWindow.length, 0x8000)
    // What the answer says is what the bridge registers hold, with the
    // secondary status half untouched.
    let bridgeCard = machine.functions[0x100]!
    let baseByte = bridgeCard.ioWindow & 0xff
    let limitByte = (bridgeCard.ioWindow >> 8) & 0xff
    XCTAssertEqual(UInt64(baseByte & 0xf0) << 8, ioWindow.base)
    XCTAssertEqual(UInt64(limitByte & 0xf0) << 8 | 0xfff, ioWindow.base + ioWindow.length - 1)
    XCTAssertEqual(bridgeCard.ioWindow & 0xffff_0000, 0)
    // Every port aperture below the bridge is inside its window.
    for bar in assignment.placed where bar.ioPort {
      XCTAssertGreaterThanOrEqual(bar.range.base, ioWindow.base)
      XCTAssertLessThanOrEqual(bar.range.base + bar.range.length, ioWindow.base + ioWindow.length)
    }
    check(
      assignment, machine, memory: 0xe000_0000..<0xe020_0000,
      prefetchable: 0x80_0000_0000..<0x80_1000_0000, io: 0x4000..<0x8000)
  }

  func testABridgeWithoutIoNeedHasItsWindowClosed() throws {
    var machine = machine(subordinate: 8, io: 0x4000..<0x8000)
    machine.add(Card.bridge().multifunction)
    machine.add(Card().memory32(0, size: 0x1000), bus: 2)
    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(assignment.unplaced, [])
    let bridgeCard = machine.functions[0x100]!
    // Base above limit is the exact closed encoding, so a card exchange
    // leaves no stale port routing behind.
    let baseByte = bridgeCard.ioWindow & 0xff
    let limitByte = (bridgeCard.ioWindow >> 8) & 0xff
    XCTAssertGreaterThan(baseByte & 0xf0, limitByte & 0xf0)
    XCTAssertNil(assignment.bridgeTopology.first?.io)
  }

  func testIoWindowDecodeIsExact() throws {
    struct Access: PciEnumerationAccess {
      var dword1c: UInt32 = 0
      var dword30: UInt32 = 0
      mutating func read32(segment: UInt16, requester: UInt16, offset: UInt32) -> UInt32 {
        switch offset {
        case 0x00: return 0x000c_1b36
        case 0x0c: return 1 << 16
        case 0x18: return 8 << 16 | 1 << 8
        case 0x1c: return dword1c
        case 0x30: return dword30
        default: return 0
        }
      }
      mutating func write32(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt32) {}
    }
    var access = Access()
    // Hardwired zero is no window at all.
    var windows = PciBridgeMemoryWindows.read(segment: 0, requester: 0x0008, access: &access)
    XCTAssertEqual(windows?.io, nil)
    // 16-bit window 0x4000...0x4fff: base byte 0x40, limit byte 0x40.
    access.dword1c = 0x4000 | 0x40
    windows = PciBridgeMemoryWindows.read(segment: 0, requester: 0x0008, access: &access)
    XCTAssertEqual(windows?.io, DeviceRange(base: 0x4000, length: 0x1000))
    // Base above limit is closed.
    access.dword1c = 0x0000 | 0x40 << 8 | 0x50
    windows = PciBridgeMemoryWindows.read(segment: 0, requester: 0x0008, access: &access)
    XCTAssertEqual(windows?.io, nil)
    // Both type nibbles decode 32-bit: the upper words join the range.
    access.dword1c = 0x41 << 8 | 0x41
    access.dword30 = 0x1 << 16 | 0x1
    windows = PciBridgeMemoryWindows.read(segment: 0, requester: 0x0008, access: &access)
    XCTAssertEqual(windows?.io, DeviceRange(base: 0x1_4000, length: 0x1000))
  }

  func testAMalformedIoBarIsNamedAndTheRestServed() throws {
    var machine = machine(io: 0x4000..<0x8000)
    // A 256 KiB aperture is beyond the architected port space any machine
    // can route; its implemented bits are not a size the specification
    // allows here. Index 5's implemented bits leave holes in the decode,
    // which is not a power-of-two aperture.
    machine.add(
      Card().typed(0, flags: 1, mask: 0xfffc_0000).io(1).memory32(2, size: 0x1000)
        .typed(5, flags: 1, mask: 0xffff_f0f0))
    let assignment = try XCTUnwrap(machine.assign())
    XCTAssertEqual(
      assignment.unplaced,
      [
        .init(bus: 1, function: 0, index: 0, reason: .malformed),
        .init(bus: 1, function: 0, index: 5, reason: .malformed),
      ])
    XCTAssertEqual(assignment.placed.count, 2)
    check(
      assignment, machine, memory: 0xe000_0000..<0xe020_0000,
      prefetchable: 0x80_0000_0000..<0x80_1000_0000, io: 0x4000..<0x8000)
  }

  func testRandomCardsKeepEveryApertureApartAndInItsWindow() throws {
    var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
    func next(_ bound: UInt64) -> UInt64 {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return (seed >> 33) % bound
    }
    for _ in 0..<400 {
      let memory: Range<UInt64>? =
        next(8) == 0 ? nil : 0xe000_0000..<0xe000_0000 + (1 + next(8)) << 20
      let high = next(2) == 0
      let prefetchableBase: UInt64 = high ? 0x80_0000_0000 : 0xf000_0000
      let prefetchable: Range<UInt64>? =
        next(4) == 0 ? nil : prefetchableBase..<prefetchableBase + (1 + next(16)) << 20
      // The window, when there is one, always holds the most a machine of
      // this shape can ask for: at most six small apertures a function, so
      // alignment loses nothing and a shortage is never the io half of what
      // the memory assertions below mean by noRoom.
      let io: Range<UInt64>? =
        next(2) == 0 ? nil : 0x4000..<0x4000 + (4 + next(9)) << 12
      var machine = machine(memory: memory, prefetchable: prefetchable, io: io)
      let functions = 1 + next(4)
      var demand: UInt64 = 0
      for function in 0..<functions {
        var card = Card()
        if functions > 1 { card = card.multifunction }
        var index = 0
        while index < 6 {
          let size = UInt64(1) << (4 + next(18))
          let fetch = next(2) == 0
          switch next(5) {
          case 0: index += 1
          case 1 where index < 5:
            card = card.memory64(index, size: size, prefetchable: fetch)
            demand += max(size, 4096)
            index += 2
          case 2:
            card = card.io(index, size: UInt32(1) << (2 + next(7)), wide: next(2) == 0)
            index += 1
          default:
            card = card.memory32(index, size: UInt32(size), prefetchable: fetch)
            demand += max(size, 4096)
            index += 1
          }
        }
        machine.add(card, function: UInt32(function))
      }
      let assignment = try XCTUnwrap(machine.assign())
      check(assignment, machine, memory: memory, prefetchable: prefetchable, io: io)
      // Everything a card asks for fits a memory window that is larger than
      // the sum: largest first loses nothing to alignment.
      if let memory, demand <= UInt64(memory.count) {
        XCTAssertFalse(assignment.unplaced.contains { $0.reason == .noRoom })
      }
      // Without a forwarded window every I/O BAR is unroutable evidence and
      // none is placed; with one none is unroutable, because the window
      // always holds them.
      if io == nil {
        XCTAssertFalse(assignment.placed.contains { $0.ioPort })
      } else {
        XCTAssertFalse(assignment.unplaced.contains { $0.reason == .ioPort })
      }
    }
  }

  /// The work is that of one card, whatever else the machine holds.
  func testAssignmentBenchmarkDoesNotGrowWithTheMachine() throws {
    func full(others: UInt32) -> Machine {
      var machine = machine(memory: 0xe000_0000..<0xe400_0000)
      for function in 0..<8 as Range<UInt32> {
        var card = Card().multifunction
        for index in 0..<6 { card = card.memory32(index, size: 0x1000) }
        machine.add(card, function: function)
      }
      for other in 0..<others {
        machine.functions[0x1_0000 + other] = Card().memory32(0, size: 0x1000)
      }
      return machine
    }
    var small = full(others: 10)
    var large = full(others: 200_000)
    let cards = (0..<8 as Range<UInt32>).map { small.functions[0x100 + $0]! }
    let clock = ContinuousClock()
    var smallTime = Duration.zero
    var largeTime = Duration.zero
    var smallAccesses = 0
    var largeAccesses = 0
    for _ in 0..<200 {
      // A fresh card in each machine, the machines themselves in place.
      for (function, card) in cards.enumerated() {
        small.functions[0x100 + UInt32(function)] = card
        large.functions[0x100 + UInt32(function)] = card
      }
      small.accesses = 0
      large.accesses = 0
      var placed = 0
      smallTime += clock.measure { placed = small.assign()?.placed.count ?? 0 }
      XCTAssertEqual(placed, 48)
      largeTime += clock.measure { placed = large.assign()?.placed.count ?? 0 }
      XCTAssertEqual(placed, 48)
      smallAccesses = small.accesses
      largeAccesses = large.accesses
    }
    XCTAssertEqual(smallAccesses, largeAccesses)
    print(
      "pci hot-plug assignment benchmark: 200 full cards \(smallTime) beside 10 functions,",
      "\(largeTime) beside 200000; \(smallAccesses) configuration accesses a card")
    XCTAssertLessThan(largeTime, smallTime * 4 + .milliseconds(50))
  }
}
