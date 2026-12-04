import Foundation
import KCore
import TarwinArchAarch64
import Testing

private struct Bytes: ByteSource {
  var bytes: [UInt8] = []
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }

  mutating func little(_ value: UInt64, _ count: Int) {
    for index in 0..<count { bytes.append(UInt8(truncatingIfNeeded: value >> (8 * UInt64(index)))) }
  }
  mutating func big(_ value: UInt64, cells: Int = 1) {
    for index in (0..<cells * 4).reversed() {
      bytes.append(UInt8(truncatingIfNeeded: value >> (8 * UInt64(index))))
    }
  }
}

// MARK: ACPI tables, written field by field from the ACPI 6.5 layouts.

private func table(_ signature: String, revision: UInt8, _ body: Bytes) -> Bytes {
  var out = Bytes()
  out.bytes += Array(signature.utf8)
  out.little(UInt64(36 + body.bytes.count), 4)
  out.bytes += [revision, 0]
  out.bytes += Array("TARWIN".utf8) + Array("TESTTABL".utf8)
  out.little(1, 4)
  out.bytes += Array("TEST".utf8)
  out.little(1, 4)
  out.bytes += body.bytes
  out.bytes[9] = 0 &- out.bytes.reduce(0, &+)
  return out
}

private struct Processor {
  var uid: UInt32
  var affinity: UInt64
  var flags: UInt32 = 1
  var performance: UInt32 = 23
  var maintenance: UInt32 = 25
  var redistributor: UInt64 = 0
  var efficiency: UInt8 = 0
  var profiling: UInt16 = 0
  var length = 80

  var structure: Bytes {
    var s = Bytes()
    s.bytes += [11, UInt8(length), 0, 0]
    s.little(UInt64(uid), 4)  // CPU interface number
    s.little(UInt64(uid), 4)
    s.little(UInt64(flags), 4)
    s.little(0, 4)  // parking protocol version
    s.little(UInt64(performance), 4)
    s.little(0, 8)  // parked address
    s.little(0, 8)  // GICv2 CPU interface
    s.little(0, 8)  // GICV
    s.little(0, 8)  // GICH
    s.little(UInt64(maintenance), 4)
    s.little(redistributor, 8)
    s.little(affinity, 8)
    if length >= 80 {
      s.bytes += [efficiency, 0]
      s.little(UInt64(profiling), 2)
    }
    if length >= 82 { s.little(0, 2) }
    return s
  }
}

private func distributor(_ base: UInt64, version: UInt8) -> Bytes {
  var s = Bytes()
  s.bytes += [12, 24, 0, 0]
  s.little(0, 4)
  s.little(base, 8)
  s.little(0, 4)
  s.bytes += [version, 0, 0, 0]
  return s
}

private func redistributors(_ base: UInt64, _ bytes: UInt32) -> Bytes {
  var s = Bytes()
  s.bytes += [14, 16, 0, 0]
  s.little(base, 8)
  s.little(UInt64(bytes), 4)
  return s
}

private func translationService(_ id: UInt32, _ base: UInt64) -> Bytes {
  var s = Bytes()
  s.bytes += [15, 20, 0, 0]
  s.little(UInt64(id), 4)
  s.little(base, 8)
  s.little(0, 4)
  return s
}

private func madt(_ structures: [Bytes]) -> Bytes {
  var body = Bytes()
  body.little(0, 4)
  body.little(0, 4)
  for structure in structures { body.bytes += structure.bytes }
  return table("APIC", revision: 6, body)
}

private struct Watchdog {
  var refresh: UInt64 = 0x5001_0000
  var control: UInt64 = 0x5000_0000
  var gsiv: UInt32 = 48
  var flags: UInt32 = 0
}

private func gtdt(
  secure: (UInt32, UInt32) = (29, 0), physical: (UInt32, UInt32) = (30, 4),
  virtual: (UInt32, UInt32) = (27, 4), hypervisor: (UInt32, UInt32) = (26, 4),
  hypervisorVirtual: (UInt32, UInt32)? = (28, 4), watchdogs: [Watchdog] = [],
  leadingTimerBlock: Bool = false
) -> Bytes {
  var body = Bytes()
  body.little(.max, 8)
  body.little(0, 4)
  for timer in [secure, physical, virtual, hypervisor] {
    body.little(UInt64(timer.0), 4)
    body.little(UInt64(timer.1), 4)
  }
  body.little(.max, 8)
  let fixed = hypervisorVirtual == nil ? 96 : 104
  body.little(UInt64(watchdogs.count + (leadingTimerBlock ? 1 : 0)), 4)
  body.little(UInt64(fixed), 4)
  if let hypervisorVirtual {
    body.little(UInt64(hypervisorVirtual.0), 4)
    body.little(UInt64(hypervisorVirtual.1), 4)
  }
  if leadingTimerBlock {
    // A memory-mapped timer block with no frames: not a watchdog.
    body.bytes += [0, 20, 0, 0]
    body.little(0x6000_0000, 8)
    body.little(0, 4)
    body.little(20, 4)
  }
  for watchdog in watchdogs {
    body.bytes += [1, 28, 0, 0]
    body.little(watchdog.refresh, 8)
    body.little(watchdog.control, 8)
    body.little(UInt64(watchdog.gsiv), 4)
    body.little(UInt64(watchdog.flags), 4)
  }
  return table("GTDT", revision: hypervisorVirtual == nil ? 2 : 3, body)
}

private func refusal<T>(_ result: Result<T, ArmFirmwareInterruptRefusal>) -> ArmFirmwareInterruptRefusal? {
  if case .failure(let refusal) = result { return refusal }
  return nil
}

private let twoProcessors = [
  Processor(uid: 0, affinity: 0, efficiency: 1, profiling: 21).structure,
  Processor(uid: 1, affinity: 0x100, efficiency: 0).structure,
]

@Test func madtWithDiscoveryRangesDescribesTheController() throws {
  let tables = madt(
    twoProcessors + [
      distributor(0x0800_0000, version: 3),
      redistributors(0x080a_0000, 0x00f6_0000),
      redistributors(0x40_0000_0000, 0x0400_0000),
      translationService(7, 0x0808_0000),
    ])
  let found = try armFirmwareInterrupts(madt: tables, gtdt: gtdt()).get()
  let controller = found.controller
  #expect(controller.architectureVersion == 3)
  #expect(controller.distributor == 0x0800_0000)
  #expect(!controller.redistributorsPerProcessor)
  #expect(controller.redistributorRegionCount == 2)
  #expect(controller.redistributorRegion(0) == .init(base: 0x080a_0000, bytes: 0x00f6_0000))
  #expect(controller.redistributorRegion(1) == .init(base: 0x40_0000_0000, bytes: 0x0400_0000))
  #expect(controller.redistributorRegion(2) == nil)
  #expect(controller.translationServiceCount == 1)
  #expect(controller.translationService(0) == .init(identifier: 7, base: 0x0808_0000))
  #expect(
    controller.maintenance == .init(interruptID: 25, edgeTriggered: false, activeLow: false))
}

@Test func madtProcessorsAreWalkedInTableOrder() throws {
  var third = Processor(uid: 2, affinity: 0x1_0000_0200, flags: 8 | 2, performance: 23)
  third.length = 82
  let disabled = Processor(uid: 3, affinity: 0x300, flags: 0, performance: 900)
  let tables = madt(
    twoProcessors + [distributor(0x0800_0000, version: 4), third.structure, disabled.structure]
      + [redistributors(0x080a_0000, 0x00f6_0000)])
  _ = try armFirmwareInterrupts(madt: tables, gtdt: gtdt()).get()
  var walk = try #require(ArmMADTProcessors(tables))
  struct Ended: Error {}
  func take() throws -> ArmFirmwareProcessorInterrupts {
    guard let processor = walk.next(in: tables) else { throw Ended() }
    return processor
  }
  let first = try take()
  #expect(first.affinity == 0 && first.enabled && !first.onlineCapable)
  #expect(first.efficiencyClass == 1)
  #expect(
    first.statisticalProfiling == .init(interruptID: 21, edgeTriggered: false, activeLow: false))
  #expect(first.performance == .init(interruptID: 23, edgeTriggered: false, activeLow: false))
  let second = try take()
  #expect(second.affinity == 0x100 && second.acpiUID == 1 && second.statisticalProfiling == nil)
  let later = try take()
  #expect(later.affinity == 0x1_0000_0200 && later.enabled && later.onlineCapable)
  #expect(later.performance?.edgeTriggered == true)
  // A slot no processor fills is reported as such, and its interrupt
  // fields, which mean nothing, are not read.
  let empty = try take()
  #expect(!empty.enabled && empty.performance == nil)
  #expect(walk.next(in: tables) == nil)
  #expect(walk.next(in: tables) == nil)
}

@Test func madtWithoutRangesNamesEachRedistributor() throws {
  let tables = madt([
    Processor(uid: 0, affinity: 0, redistributor: 0x1000_0000).structure,
    Processor(uid: 1, affinity: 1, maintenance: 24, redistributor: 0x1002_0000).structure,
    distributor(0x0800_0000, version: 0),
  ])
  let controller = try armFirmwareInterrupts(madt: tables, gtdt: gtdt()).get().controller
  #expect(controller.redistributorsPerProcessor)
  #expect(controller.redistributorRegionCount == 0)
  #expect(controller.architectureVersion == 0)
  // The processors disagree, so there is no one maintenance interrupt.
  #expect(controller.maintenance == nil)
  var walk = try #require(ArmMADTProcessors(tables))
  #expect(walk.next(in: tables)?.redistributor == 0x1000_0000)
  #expect(walk.next(in: tables)?.redistributor == 0x1002_0000)
}

@Test func madtRefusals() {
  let good = twoProcessors + [
    distributor(0x0800_0000, version: 3), redistributors(0x080a_0000, 0x00f6_0000),
  ]
  func refused(_ tables: Bytes) -> ArmFirmwareInterruptRefusal? {
    refusal(armFirmwareInterrupts(madt: tables, gtdt: gtdt()))
  }
  #expect(refused(madt(good)) == nil)

  var corrupt = madt(good)
  corrupt.bytes[60] ^= 1
  #expect(refused(corrupt) == .malformed)
  #expect(ArmMADTProcessors(corrupt) == nil)
  var short = madt(good)
  short.bytes.removeLast(4)
  #expect(refused(short) == .malformed)
  #expect(refused(gtdt()) == .malformed)

  #expect(refused(madt(twoProcessors)) == .noController)
  // A GICv2, stated or implied by a processor without a redistributor.
  #expect(
    refused(madt(twoProcessors + [distributor(0x0800_0000, version: 2)]))
      == .unsupportedController)
  #expect(
    refused(madt(twoProcessors + [distributor(0x0800_0000, version: 0)]))
      == .unsupportedController)
  #expect(
    refused(madt(good + [distributor(0x0900_0000, version: 3)])) == .unsupportedController)
  #expect(refused(madt(twoProcessors + [distributor(0x0800_0000, version: 3)])) == .malformed)

  // A structure that runs past the table, and one shorter than its kind.
  var overrun = Bytes()
  overrun.bytes = [14, 40, 0, 0]
  #expect(refused(madt(good + [overrun])) == .malformed)
  var stub = Bytes()
  stub.bytes = [12, 4, 0, 0]
  #expect(refused(madt(twoProcessors + [stub])) == .malformed)

  #expect(refused(madt(good + [redistributors(0x0900_0000, 0x1_0000)])) == .malformed)
  #expect(
    refused(madt(good + [translationService(1, 0x10_0000), translationService(1, 0x20_0000)]))
      == .malformed)
  let many = (0..<17).map { translationService(UInt32($0), 0x1000_0000 + UInt64($0) << 20) }
  #expect(refused(madt(good + many)) == .tooManyRegions)
  #expect(refused(madt(good + Array(many.prefix(16)))) == nil)

  // A performance interrupt every processor would share is not one.
  #expect(
    refused(madt(good + [Processor(uid: 9, affinity: 9, performance: 40).structure])) == .malformed)
  #expect(
    refused(madt(good + [Processor(uid: 9, affinity: 1 << 24).structure])) == .malformed)
}

@Test func gtdtDescribesTimersAndTheWatchdog() throws {
  let controller = madt(
    twoProcessors + [distributor(0x0800_0000, version: 3), redistributors(0x080a_0000, 0x20_0000)])
  let secureWatchdog = Watchdog(refresh: 0x7001_0000, control: 0x7000_0000, gsiv: 60, flags: 4)
  let found = try armFirmwareInterrupts(
    madt: controller,
    gtdt: gtdt(
      secure: (0, 0), physical: (30, 4 | 2), virtual: (27, 4 | 1),
      watchdogs: [secureWatchdog, Watchdog(flags: 1), Watchdog(control: 0x9000_0000)],
      leadingTimerBlock: true)
  ).get()
  let timers = try #require(found.timers)
  #expect(timers.secureEL1 == nil)
  #expect(timers.nonSecureEL1 == .init(interruptID: 30, edgeTriggered: false, activeLow: true))
  #expect(timers.virtualEL1 == .init(interruptID: 27, edgeTriggered: true, activeLow: false))
  #expect(timers.el2Physical?.interruptID == 26)
  #expect(timers.el2Virtual?.interruptID == 28)
  #expect(timers.alwaysOn)
  // The secure watchdog is firmware's; the first of the others is taken.
  #expect(
    found.watchdog
      == .init(
        controlFrame: 0x5000_0000, refreshFrame: 0x5001_0000,
        interrupt: .init(interruptID: 48, edgeTriggered: true, activeLow: false)))

  // The revision 2 table has no EL2 virtual timer, and a timer that stops
  // in idle makes the set not always on.
  let older = try armFirmwareInterrupts(
    madt: controller, gtdt: gtdt(virtual: (27, 0), hypervisorVirtual: nil, watchdogs: [Watchdog()])
  ).get()
  #expect(older.timers?.el2Virtual == nil)
  #expect(older.timers?.alwaysOn == false)
  #expect(older.watchdog?.interrupt.interruptID == 48)
  #expect(try armFirmwareInterrupts(madt: controller, gtdt: gtdt()).get().watchdog == nil)
}

@Test func gtdtRefusals() {
  let controller = madt(
    twoProcessors + [distributor(0x0800_0000, version: 3), redistributors(0x080a_0000, 0x20_0000)])
  func refused(_ table: Bytes) -> ArmFirmwareInterruptRefusal? {
    refusal(armFirmwareInterrupts(madt: controller, gtdt: table))
  }
  #expect(refused(gtdt()) == nil)
  #expect(refused(controller) == .malformed)
  var corrupt = gtdt()
  corrupt.bytes[50] ^= 1
  #expect(refused(corrupt) == .malformed)
  // A timer interrupt is private to its processor; the EL1 timers exist.
  #expect(refused(gtdt(virtual: (40, 4))) == .invalidInterrupt)
  #expect(refused(gtdt(hypervisor: (5, 4))) == .invalidInterrupt)
  #expect(refused(gtdt(physical: (0, 0))) == .invalidInterrupt)
  // A watchdog's interrupt is shared, and its frames are two.
  #expect(refused(gtdt(watchdogs: [Watchdog(gsiv: 20)])) == .invalidInterrupt)
  #expect(refused(gtdt(watchdogs: [Watchdog(refresh: 0x5000_0000)])) == .malformed)
  // More platform timers stated than the table holds.
  var counted = gtdt(watchdogs: [Watchdog()])
  counted.bytes[88] = 2
  counted.bytes[9] = 0
  counted.bytes[9] = 0 &- counted.bytes.reduce(0, &+)
  #expect(refused(counted) == .malformed)
}

// MARK: Flattened device trees.

private indirect enum Item {
  case property(String, [UInt8])
  case node(String, [Item])
}

private func cells(_ values: UInt64...) -> [UInt8] {
  var out = Bytes()
  for value in values { out.big(value) }
  return out.bytes
}
private func strings(_ values: String...) -> [UInt8] { values.flatMap { Array($0.utf8) + [0] } }

private func flatten(_ root: [Item], version: UInt64 = 17) -> Bytes {
  var names: [UInt8] = []
  var offsets: [String: Int] = [:]
  var structure = Bytes()
  func emit(_ item: Item) {
    switch item {
    case .property(let name, let value):
      if offsets[name] == nil {
        offsets[name] = names.count
        names += Array(name.utf8) + [0]
      }
      structure.big(3)
      structure.big(UInt64(value.count))
      structure.big(UInt64(offsets[name]!))
      structure.bytes += value
    case .node(let name, let items):
      structure.big(1)
      structure.bytes += Array(name.utf8) + [0]
      while structure.bytes.count % 4 != 0 { structure.bytes.append(0) }
      // A no-operation token, which a reader passes over.
      structure.big(4)
      for item in items { emit(item) }
      structure.big(2)
    }
    while structure.bytes.count % 4 != 0 { structure.bytes.append(0) }
  }
  emit(.node("", root))
  structure.big(9)
  var out = Bytes()
  let structureAt = 40 + 16
  let total = structureAt + structure.bytes.count + names.count
  for word in [
    0xd00d_feed, UInt64(total), UInt64(structureAt), UInt64(structureAt + structure.bytes.count),
    40, version, 16, 0, UInt64(names.count), UInt64(structure.bytes.count),
  ] { out.big(word) }
  out.bytes += [UInt8](repeating: 0, count: 16)
  out.bytes += structure.bytes + names
  return out
}

/// A machine laid out like QEMU's `virt`, with its devices under a bus
/// that sits at `busBase` of the root's address space.
private func machine(
  busBase: UInt64 = 0, controller extra: [Item] = [],
  registers: [UInt8] = cells(0, 0x0800_0000, 0, 0x1_0000, 0, 0x080a_0000, 0, 0x00f6_0000),
  timer: [Item]? = nil, more: [Item] = [], busRanges: Bool = true
) -> Bytes {
  let controller: [Item] =
    [
      .property("compatible", strings("arm,gic-v3")),
      .property("#interrupt-cells", cells(3)),
      .property("#address-cells", cells(2)),
      .property("#size-cells", cells(2)),
      .property("ranges", []),
      .property("reg", registers),
      .property("interrupts", cells(1, 9, 4)),
    ] + extra + [
      .node(
        "its@8080000",
        [
          .property("compatible", strings("arm,gic-v3-its")),
          .property("reg", cells(0, 0x0808_0000, 0, 0x2_0000)),
        ])
    ]
  let bus: [Item] =
    [
      .property("#address-cells", cells(2)),
      .property("#size-cells", cells(2)),
    ]
    + (busRanges
      ? [.property("ranges", cells(0, 0, busBase >> 32, busBase & 0xffff_ffff, 1, 0))] : [])
    + [
      .node("intc@8000000", controller),
      .node(
        "watchdog@50000000",
        [
          .property("compatible", strings("arm,sbsa-gwdt")),
          .property("reg", cells(0, 0x5000_0000, 0, 0x1000, 0, 0x5001_0000, 0, 0x1000)),
          .property("interrupts", cells(0, 16, 4)),
        ]),
    ]
  return flatten(
    [
      .property("#address-cells", cells(2)),
      .property("#size-cells", cells(2)),
      .node(
        "timer",
        timer ?? [
          .property("compatible", strings("arm,armv8-timer", "arm,armv7-timer")),
          .property("interrupts", cells(1, 13, 4, 1, 14, 8, 1, 11, 4, 1, 10, 4)),
          .property("always-on", []),
        ]),
      .node("soc", bus),
    ] + more)
}

@Test func deviceTreeDescribesTheSameMachineAsItsTables() throws {
  let tree = try armFirmwareInterrupts(deviceTree: machine()).get()
  let tables = try armFirmwareInterrupts(
    madt: madt(
      twoProcessors + [
        distributor(0x0800_0000, version: 3), redistributors(0x080a_0000, 0x00f6_0000),
        translationService(0, 0x0808_0000),
      ]),
    gtdt: gtdt(
      secure: (29, 4), physical: (30, 4 | 2), hypervisorVirtual: nil, watchdogs: [Watchdog()])
  ).get()
  #expect(tree.controller.architectureVersion == 3)
  #expect(tree.controller.distributor == tables.controller.distributor)
  #expect(tree.controller.redistributorRegionCount == 1)
  #expect(tree.controller.redistributorRegion(0) == tables.controller.redistributorRegion(0))
  #expect(tree.controller.translationServiceCount == 1)
  #expect(tree.controller.translationService(0) == tables.controller.translationService(0))
  #expect(tree.controller.maintenance == tables.controller.maintenance)
  #expect(!tree.controller.redistributorsPerProcessor)
  #expect(tree.timers == tables.timers)
  #expect(tree.watchdog == tables.watchdog)
}

@Test func deviceTreeAddressesAreTranslatedThroughTheirBuses() throws {
  let found = try armFirmwareInterrupts(deviceTree: machine(busBase: 0x40_0000_0000)).get()
  #expect(found.controller.distributor == 0x40_0800_0000)
  #expect(
    found.controller.redistributorRegion(0) == .init(base: 0x40_080a_0000, bytes: 0x00f6_0000))
  #expect(found.controller.translationService(0)?.base == 0x40_0808_0000)
  #expect(found.watchdog?.controlFrame == 0x40_5000_0000)
  #expect(found.watchdog?.refreshFrame == 0x40_5001_0000)
  // A bus without `ranges` gives its children no address a processor can
  // use.
  #expect(refusal(armFirmwareInterrupts(deviceTree: machine(busRanges: false))) == .malformed)
}

@Test func deviceTreeTimerNamesAndRegionCount() throws {
  let named: [Item] = [
    .property("compatible", strings("arm,armv8-timer")),
    .property("interrupts", cells(1, 11, 1, 1, 14, 4, 1, 12, 4)),
    .property("interrupt-names", strings("virt", "phys", "hyp-virt")),
  ]
  let found = try armFirmwareInterrupts(
    deviceTree: machine(
      controller: [.property("#redistributor-regions", cells(2))],
      registers: cells(
        0, 0x0800_0000, 0, 0x1_0000, 0, 0x080a_0000, 0, 0x00f6_0000, 0, 0xc000_0000, 0, 0x0400_0000),
      timer: named)
  ).get()
  let timers = try #require(found.timers)
  #expect(timers.virtualEL1 == .init(interruptID: 27, edgeTriggered: true, activeLow: false))
  #expect(timers.nonSecureEL1?.interruptID == 30)
  #expect(timers.el2Virtual?.interruptID == 28)
  #expect(timers.secureEL1 == nil && timers.el2Physical == nil)
  #expect(!timers.alwaysOn)
  #expect(found.controller.redistributorRegionCount == 2)
  #expect(
    found.controller.redistributorRegion(1) == .init(base: 0xc000_0000, bytes: 0x0400_0000))
}

@Test func deviceTreeRefusalsAndAbsentNodes() throws {
  func refused(_ tree: Bytes) -> ArmFirmwareInterruptRefusal? {
    refusal(armFirmwareInterrupts(deviceTree: tree))
  }
  #expect(refused(machine()) == nil)
  #expect(refused(flatten([.node("cpus", [])])) == .noController)
  #expect(refused(madt(twoProcessors)) == .malformed)
  var cut = machine()
  cut.bytes.removeLast(64)
  #expect(refused(cut) == .malformed)
  #expect(refused(flatten([.node("cpus", [])], version: 16)) == .malformed)

  // A disabled controller is no controller; a disabled watchdog or
  // service is left out; a second controller is refused.
  let off = Item.property("status", strings("disabled"))
  #expect(refused(machine(controller: [off])) == .noController)
  let second = Item.node(
    "intc@9000000",
    [
      .property("compatible", strings("arm,gic-v3")),
      .property("reg", cells(0, 0x0900_0000, 0, 0x1_0000, 0, 0x0902_0000, 0, 0x20_0000)),
    ])
  #expect(refused(machine(more: [second])) == .unsupportedController)

  // No timer node: the controller is still described.
  let bare = try armFirmwareInterrupts(deviceTree: machine(timer: [])).get()
  #expect(bare.timers == nil && bare.watchdog != nil)

  // A timer raising a shared interrupt, an undefined trigger, a missing
  // EL1 timer.
  func timer(_ interrupts: [UInt8]) -> [Item] {
    [.property("compatible", strings("arm,armv8-timer")), .property("interrupts", interrupts)]
  }
  #expect(refused(machine(timer: timer(cells(1, 13, 4, 0, 14, 4, 1, 11, 4)))) == .invalidInterrupt)
  #expect(refused(machine(timer: timer(cells(1, 13, 4, 1, 14, 3, 1, 11, 4)))) == .invalidInterrupt)
  #expect(refused(machine(timer: timer(cells(1, 13, 4, 1, 14, 4)))) == .invalidInterrupt)
  #expect(refused(machine(timer: timer(cells(1, 13, 4, 1, 16, 4, 1, 11, 4)))) == .invalidInterrupt)
  // Fewer redistributor regions in `reg` than the node says it has.
  #expect(
    refused(machine(controller: [.property("#redistributor-regions", cells(3))])) == .malformed)
}

/// Parity with a reference: the tree QEMU itself generates for its `virt`
/// machine with a GICv3 and an ITS, whose layout is QEMU's memory map
/// (`hw/arm/virt.c`).
@Test func emulatorGeneratedTreeIsRead() throws {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-fdt-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let blob = directory.appendingPathComponent("virt.dtb")
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = [
    "qemu-system-aarch64", "-machine",
    "virt,gic-version=3,its=on,virtualization=on,dumpdtb=\(blob.path)", "-cpu", "cortex-a57",
    "-smp", "2", "-display", "none",
  ]
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  do { try process.run() } catch { return }
  process.waitUntilExit()
  guard process.terminationStatus == 0, let data = try? Data(contentsOf: blob) else {
    // No emulator on this machine: nothing to compare with.
    return
  }
  let found = try armFirmwareInterrupts(deviceTree: Bytes(bytes: Array(data))).get()
  #expect(found.controller.distributor == 0x0800_0000)
  #expect(found.controller.redistributorRegionCount == 1)
  #expect(found.controller.redistributorRegion(0)?.base == 0x080a_0000)
  #expect(found.controller.translationServiceCount == 1)
  #expect(found.controller.translationService(0)?.base == 0x0808_0000)
  #expect(found.controller.maintenance?.interruptID == 25)
  let timers = try #require(found.timers)
  #expect(timers.secureEL1?.interruptID == 29)
  #expect(timers.nonSecureEL1?.interruptID == 30)
  #expect(timers.virtualEL1?.interruptID == 27)
  #expect(timers.el2Physical?.interruptID == 26)
}

private final class CountedBytes: ByteSource {
  let bytes: [UInt8]
  var reads = 0
  init(_ bytes: Bytes) { self.bytes = bytes.bytes }
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 {
    reads += 1
    return bytes[Int(offset)]
  }
}

/// Scale: a table of the most processors a machine may have (section 32) is
/// admitted, and every processor's record filled, by reading the table a
/// fixed number of times, whatever the processor count.
@Test func madtReadsDoNotGrowFasterThanTheTable() throws {
  func readsPerByte(processors: Int) throws -> Double {
    let structures =
      (0..<processors).map {
        Processor(uid: UInt32($0), affinity: UInt64($0 & 0xff) | UInt64($0 >> 8) << 8).structure
      } + [distributor(0x0800_0000, version: 3), redistributors(0x080a_0000, 0x1000_0000)]
    let source = CountedBytes(madt(structures))
    _ = try armFirmwareInterrupts(madt: source, gtdt: gtdt()).get()
    var walk = try #require(ArmMADTProcessors(source))
    var seen = 0
    while walk.next(in: source) != nil { seen += 1 }
    #expect(seen == processors)
    return Double(source.reads) / Double(source.bytes.count)
  }
  let small = try readsPerByte(processors: 64)
  let large = try readsPerByte(processors: 4096)
  #expect(large <= small * 1.05)
}
