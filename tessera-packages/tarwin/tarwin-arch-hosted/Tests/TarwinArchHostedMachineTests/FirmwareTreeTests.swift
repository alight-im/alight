import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// A flattened device tree read back by the format's rules alone (the
/// Devicetree Specification, chapter 5), independent of the writer: what a
/// kernel's own reader sees.
struct ReadTree {
  final class Node {
    let name: String
    var properties: [(name: String, value: [UInt8])] = []
    var children: [Node] = []
    init(name: String) { self.name = name }

    func bytes(_ name: String) -> [UInt8]? { properties.first { $0.name == name }?.value }
    func has(_ name: String) -> Bool { bytes(name) != nil }
    func cells(_ name: String) -> [UInt32]? {
      guard let value = bytes(name), value.count % 4 == 0 else { return nil }
      return stride(from: 0, to: value.count, by: 4).map { ReadTree.word(value, $0) }
    }
    func cell(_ name: String) -> UInt32? {
      guard let cells = cells(name), cells.count == 1 else { return nil }
      return cells[0]
    }
    func strings(_ name: String) -> [String]? {
      guard let value = bytes(name), value.last == 0 else { return nil }
      return value.dropLast().split(separator: 0, omittingEmptySubsequences: false).map {
        String(decoding: $0, as: UTF8.self)
      }
    }
    func string(_ name: String) -> String? {
      guard let strings = strings(name), strings.count == 1 else { return nil }
      return strings[0]
    }
    func child(_ name: String) -> Node? { children.first { $0.name == name } }
    /// A register or range pair of two cells each.
    func pairs(_ name: String) -> [UInt64]? {
      guard let cells = cells(name), cells.count % 2 == 0 else { return nil }
      return stride(from: 0, to: cells.count, by: 2).map {
        UInt64(cells[$0]) << 32 | UInt64(cells[$0 + 1])
      }
    }
  }

  let root: Node
  let bootCPU: UInt32
  let reservations: [(UInt64, UInt64)]
  var handles: [UInt32: Node] = [:]

  static func word(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16 | UInt32(bytes[at + 2]) << 8
      | UInt32(bytes[at + 3])
  }

  /// Nil for a blob that is not a well-formed tree.
  init?(_ blob: [UInt8]) {
    guard blob.count >= 40, Self.word(blob, 0) == 0xD00D_FEED else { return nil }
    let total = Int(Self.word(blob, 4))
    let structureAt = Int(Self.word(blob, 8))
    let stringsAt = Int(Self.word(blob, 12))
    let reservationAt = Int(Self.word(blob, 16))
    let version = Self.word(blob, 20)
    let compatibleVersion = Self.word(blob, 24)
    bootCPU = Self.word(blob, 28)
    let stringsBytes = Int(Self.word(blob, 32))
    let structureBytes = Int(Self.word(blob, 36))
    guard total == blob.count, version >= 17, compatibleVersion <= 17,
      structureAt % 4 == 0, reservationAt % 8 == 0, reservationAt >= 40,
      structureAt + structureBytes <= total, stringsAt + stringsBytes <= total,
      reservationAt < structureAt, structureAt + structureBytes <= stringsAt
    else { return nil }

    var entries: [(UInt64, UInt64)] = []
    var at = reservationAt
    while true {
      guard at + 16 <= structureAt else { return nil }
      let base = UInt64(Self.word(blob, at)) << 32 | UInt64(Self.word(blob, at + 4))
      let size = UInt64(Self.word(blob, at + 8)) << 32 | UInt64(Self.word(blob, at + 12))
      at += 16
      if base == 0, size == 0 { break }
      entries.append((base, size))
    }
    reservations = entries

    func text(_ from: Int, limit: Int) -> (String, Int)? {
      var end = from
      while end < limit, blob[end] != 0 { end += 1 }
      guard end < limit else { return nil }
      return (String(decoding: blob[from..<end], as: UTF8.self), end + 1)
    }

    var stack: [Node] = []
    var top: Node?
    var found: [UInt32: Node] = [:]
    at = structureAt
    let limit = structureAt + structureBytes
    var ended = false
    while at + 4 <= limit, !ended {
      let token = Self.word(blob, at)
      at += 4
      switch token {
      case 1:
        guard top == nil || !stack.isEmpty, let (name, next) = text(at, limit: limit) else { return nil }
        at = (next + 3) & ~3
        let node = Node(name: name)
        if let parent = stack.last {
          guard !parent.children.contains(where: { $0.name == name }) else { return nil }
          parent.children.append(node)
        } else {
          top = node
        }
        stack.append(node)
      case 2:
        guard stack.popLast() != nil else { return nil }
      case 3:
        guard let node = stack.last, at + 8 <= limit else { return nil }
        let length = Int(Self.word(blob, at))
        let nameAt = Int(Self.word(blob, at + 4))
        at += 8
        guard at + length <= limit, nameAt < stringsBytes,
          let (name, _) = text(stringsAt + nameAt, limit: stringsAt + stringsBytes),
          !node.properties.contains(where: { $0.name == name }),
          // Properties come before a node's children.
          node.children.isEmpty
        else { return nil }
        let value = Array(blob[at..<at + length])
        node.properties.append((name, value))
        if name == "phandle" {
          guard length == 4 else { return nil }
          let handle = Self.word(value, 0)
          guard handle != 0, handle != .max, found[handle] == nil else { return nil }
          found[handle] = node
        }
        at = (at + length + 3) & ~3
      case 4:
        break
      case 9:
        ended = true
      default:
        return nil
      }
    }
    guard ended, at == limit, stack.isEmpty, let top, top.name.isEmpty else { return nil }
    root = top
    handles = found
  }

  func node(path: String) -> Node? {
    var node = root
    for part in path.split(separator: "/") {
      guard let next = node.child(String(part)) else { return nil }
      node = next
    }
    return node
  }
}

final class FirmwareTreeTests: XCTestCase {
  private func range(_ base: UInt64, _ bytes: UInt64) throws -> HostedFirmwareRange {
    try XCTUnwrap(HostedFirmwareRange(base: base, byteCount: bytes))
  }

  private func idle(
    _ entry: UInt64, _ wake: UInt64, _ residency: UInt64, timer: Bool = false, context: Bool = false
  ) throws -> HostedIdleState {
    try XCTUnwrap(
      HostedIdleState(
        entryLatency: entry, wakeLatency: wake, minResidency: residency, localTimerStops: timer,
        losesContext: context))
  }

  private func points(_ values: [(UInt64, UInt32, UInt32)]) throws -> [HostedOperatingPoint] {
    try values.map { try XCTUnwrap(HostedOperatingPoint(hz: $0.0, capacity: $0.1, powerMicrowatts: $0.2)) }
  }

  private let gibibyte: UInt64 = 1 << 30

  /// Four efficiency and four performance CPUs, a phone's worth of tables.
  private func phone() throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 8, lineCount: 16, counter: .manual(start: 1_000)))
    let wait = HostedIdleState.architectural
    let retention = try idle(40_000, 100_000, 500_000)
    XCTAssertTrue(
      machine.installIdleStates(
        [wait, retention, try idle(300_000, 900_000, 5_000_000, timer: true, context: true)],
        cpus: 0..<4))
    XCTAssertTrue(
      machine.installIdleStates(
        [wait, retention, try idle(500_500, 1_500_001, 9_000_000, timer: true, context: true)],
        cpus: 4..<8))
    XCTAssertTrue(
      machine.installClusters([
        HostedClusterDescription(
          cpus: 0..<4,
          points: try points([(600_000_000, 120, 40_000), (1_800_000_000, 360, 310_000)]),
          transitionLatency: 50_000),
        HostedClusterDescription(
          cpus: 4..<8,
          points: try points([
            (800_000_000, 300, 150_000), (2_400_000_000, 800, 1_200_000),
            (3_200_000_000, 1_024, 2_600_000),
          ]), transitionLatency: 120_000, bootPoint: 1),
      ]))
    XCTAssertTrue(
      machine.installThermalZones([
        HostedThermalZoneDescription(
          ambientMillidegrees: 30_000,
          sources: [HostedHeatSource(cluster: 0, millidegreesPerWatt: 4_000), HostedHeatSource(cluster: 1, millidegreesPerWatt: 9_000)],
          timeConstant: 2_000_000_000,
          trips: [
            HostedThermalTrip(kind: .passive, millidegrees: 85_000),
            HostedThermalTrip(kind: .critical, millidegrees: 105_000),
          ], pollingMilliseconds: 250),
        HostedThermalZoneDescription(
          role: .skin, ambientMillidegrees: 25_000,
          sources: [HostedHeatSource(cluster: 1, millidegreesPerWatt: 2_000)], timeConstant: 0,
          trips: [HostedThermalTrip(kind: .hot, millidegrees: 43_000)], pollingMilliseconds: 1_000),
      ]))
    return machine
  }

  private func board() throws -> HostedFirmwareDescription {
    HostedFirmwareDescription(
      model: "Hosted phone", chassis: "handset",
      memory: [try range(0x8000_0000, 6 * gibibyte), try range(0x8_8000_0000, 2 * gibibyte)],
      reserved: [try range(0x8_9000_0000, 1 << 20), try range(0x8010_0000, 1 << 16)],
      devices: [
        HostedFirmwareDevice(
          name: "serial", compatible: ["ns16550a"], registers: try range(0x900_0000, 8), line: 3),
        HostedFirmwareDevice(
          name: "keys", compatible: ["vendor,keys-2", "gpio-keys"],
          registers: try range(0x901_0000, 0x1000), line: 9, trigger: .edge, wakeSource: true),
        HostedFirmwareDevice(
          name: "spare", compatible: ["vendor,spare"], registers: try range(0x902_0000, 0x100),
          enabled: false),
      ], console: 0, entropySeed: [UInt8](1...64), bootCPU: 4)
  }

  private func read(_ machine: HostedMachine, _ board: HostedFirmwareDescription) throws -> ReadTree {
    try XCTUnwrap(ReadTree(try XCTUnwrap(machine.firmwareTree(board))))
  }

  /// The CPU nodes, in tree order.
  private func cpuNodes(_ tree: ReadTree) throws -> [ReadTree.Node] {
    try XCTUnwrap(tree.node(path: "/cpus")).children.filter { $0.string("device_type") == "cpu" }
  }

  func testEveryCPUIsANodeKnownByItsIndex() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 5))
    let tree = try read(machine, HostedFirmwareDescription(memory: [try range(0, gibibyte)], bootCPU: 3))
    XCTAssertEqual(tree.bootCPU, 3)
    let cpus = try XCTUnwrap(tree.node(path: "/cpus"))
    XCTAssertEqual(cpus.cell("#address-cells"), 1)
    XCTAssertEqual(cpus.cell("#size-cells"), 0)
    let nodes = try cpuNodes(tree)
    XCTAssertEqual(nodes.map { $0.cell("reg") }, (0..<5).map { UInt32($0) })
    for node in nodes {
      // The unit address is the node's `reg`, as the specification has it.
      XCTAssertEqual(node.name, "cpu@" + String(try XCTUnwrap(node.cell("reg")), radix: 16))
      // A machine never given tables describes none.
      XCTAssertFalse(node.has("cpu-idle-states"))
      XCTAssertFalse(node.has("operating-points-v2"))
      XCTAssertFalse(node.has("capacity-dmips-mhz"))
    }
    XCTAssertNil(tree.node(path: "/cpus/idle-states"))
    XCTAssertNil(tree.node(path: "/cpus/cpu-map"))
    XCTAssertNil(tree.node(path: "/thermal-zones"))
    XCTAssertNil(tree.node(path: "/soc"))
    XCTAssertNil(tree.node(path: "/reserved-memory"))
  }

  func testACPUsIdleStatesAreItsTableAfterTheArchitecturalWait() throws {
    let machine = try phone()
    let tree = try read(machine, try board())
    let states = try XCTUnwrap(tree.node(path: "/cpus/idle-states"))
    XCTAssertEqual(states.string("entry-method"), "psci")
    var parameters = Set<UInt32>()
    for node in states.children {
      XCTAssertEqual(node.strings("compatible"), ["arm,idle-state"])
      XCTAssertTrue(parameters.insert(try XCTUnwrap(node.cell("arm,psci-suspend-param"))).inserted)
    }
    for (index, cpu) in try cpuNodes(tree).enumerated() {
      let handles = try XCTUnwrap(cpu.cells("cpu-idle-states"))
      XCTAssertEqual(handles.count, machine.idleStateCount(cpu: index) - 1)
      for (position, handle) in handles.enumerated() {
        let node = try XCTUnwrap(tree.handles[handle])
        XCTAssertTrue(states.children.contains { $0 === node })
        let state = try XCTUnwrap(machine.idleState(cpu: index, index: position + 1))
        // Microseconds never understate the machine's nanoseconds, and
        // overstate them by less than one.
        func covers(_ property: String, _ ticks: UInt64) throws {
          let stated = UInt64(try XCTUnwrap(node.cell(property))) * 1_000
          XCTAssertGreaterThanOrEqual(stated, ticks, property)
          XCTAssertLessThan(stated, ticks + 1_000, property)
        }
        try covers("entry-latency-us", state.entryLatency)
        try covers("exit-latency-us", state.wakeLatency - state.entryLatency)
        try covers("wakeup-latency-us", state.wakeLatency)
        try covers("min-residency-us", state.minResidency)
        XCTAssertEqual(node.has("local-timer-stop"), state.localTimerStops)
        // The power-down bit of the original PSCI state format.
        let parameter = try XCTUnwrap(node.cell("arm,psci-suspend-param"))
        XCTAssertEqual(parameter & (1 << 16) != 0, state.losesContext)
      }
    }
    // The state both clusters have is described once; the two deep ones
    // differ and are two nodes.
    let cpus = try cpuNodes(tree)
    XCTAssertEqual(cpus[0].cells("cpu-idle-states")?[0], cpus[7].cells("cpu-idle-states")?[0])
    XCTAssertNotEqual(cpus[0].cells("cpu-idle-states")?[1], cpus[7].cells("cpu-idle-states")?[1])
    XCTAssertEqual(states.children.count, 3)
  }

  func testAFirstStateThatIsNotTheArchitecturalWaitIsDescribed() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    XCTAssertTrue(machine.installIdleStates([try idle(1_000, 3_000, 10_000)], cpus: 0..<1))
    let tree = try read(machine, HostedFirmwareDescription(memory: [try range(0, gibibyte)]))
    let cpus = try cpuNodes(tree)
    let handle = try XCTUnwrap(cpus[0].cells("cpu-idle-states")).first
    XCTAssertEqual(tree.handles[try XCTUnwrap(handle)]?.cell("wakeup-latency-us"), 3)
    XCTAssertFalse(cpus[1].has("cpu-idle-states"))
  }

  func testAClustersCPUsShareOneTableOfItsOperatingPoints() throws {
    let machine = try phone()
    let tree = try read(machine, try board())
    let cpus = try cpuNodes(tree)
    var tables: [UInt32] = []
    for (index, cpu) in cpus.enumerated() {
      let cluster = try XCTUnwrap(machine.cluster(ofCPU: index))
      let handle = try XCTUnwrap(cpu.cell("operating-points-v2"))
      if cluster == tables.count { tables.append(handle) }
      XCTAssertEqual(handle, tables[cluster])
      let table = try XCTUnwrap(tree.handles[handle])
      XCTAssertEqual(table.strings("compatible"), ["operating-points-v2"])
      XCTAssertTrue(table.has("opp-shared"))
      let expected = try XCTUnwrap(machine.operatingPoints(cluster: cluster))
      XCTAssertEqual(table.children.map { $0.pairs("opp-hz") }, expected.map { [$0.hz] })
      XCTAssertEqual(table.children.map { $0.cell("opp-microwatt") }, expected.map { $0.powerMicrowatts })
      let latency = try XCTUnwrap(machine.frequencyTransitionLatency(cluster: cluster))
      XCTAssertEqual(table.children.map { $0.cell("clock-latency-ns") }, expected.map { _ in UInt32(latency) })
    }
    XCTAssertEqual(Set(tables).count, 2)

    // The binding's capacity is per megahertz: times the fastest
    // frequency, the clusters stand as their fastest points do.
    func capacity(_ cpu: Int) throws -> Double {
      let cluster = try XCTUnwrap(machine.cluster(ofCPU: cpu))
      let top = try XCTUnwrap(machine.operatingPoints(cluster: cluster)?.last)
      return Double(try XCTUnwrap(cpus[cpu].cell("capacity-dmips-mhz"))) * Double(top.hz)
    }
    XCTAssertEqual(try capacity(0) / capacity(7), 360.0 / 1_024.0, accuracy: 1e-5)
  }

  func testTheProcessorMapFollowsClustersCoresAndHardwareThreads() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 6))
    XCTAssertTrue(machine.installCores([0, 0, 1, 1, 2, 3]))
    XCTAssertTrue(
      machine.installClusters([
        HostedClusterDescription(cpus: 0..<4, points: try points([(1_000_000, 10, 1)])),
        HostedClusterDescription(cpus: 4..<6, points: try points([(2_000_000, 30, 2)])),
      ]))
    let tree = try read(machine, HostedFirmwareDescription(memory: [try range(0, gibibyte)]))
    let cpus = try cpuNodes(tree)
    let map = try XCTUnwrap(tree.node(path: "/cpus/cpu-map"))
    XCTAssertEqual(map.children.count, machine.clusterCount)
    var placed = Set<Int>()
    for (cluster, node) in map.children.enumerated() {
      for core in node.children {
        let leaves = core.children.isEmpty ? [core] : core.children
        var cores = Set<Int>()
        for leaf in leaves {
          let target = try XCTUnwrap(tree.handles[try XCTUnwrap(leaf.cell("cpu"))])
          let cpu = try XCTUnwrap(cpus.firstIndex { $0 === target })
          XCTAssertTrue(placed.insert(cpu).inserted)
          XCTAssertEqual(machine.cluster(ofCPU: cpu), cluster)
          cores.insert(try XCTUnwrap(machine.core(ofCPU: cpu)))
        }
        // The leaves of one core node are the hardware threads of one core.
        XCTAssertEqual(cores.count, 1)
        XCTAssertEqual(leaves.count, machine.hardwareThreadCount(ofCore: try XCTUnwrap(cores.first)))
      }
    }
    XCTAssertEqual(placed.count, 6)

    // A machine with a CPU in no cluster has no map to give.
    let partial = try XCTUnwrap(HostedMachine(cpuCount: 3))
    XCTAssertTrue(
      partial.installClusters([HostedClusterDescription(cpus: 0..<2, points: try points([(1_000, 1, 1)]))]))
    let other = try read(partial, HostedFirmwareDescription(memory: [try range(0, gibibyte)]))
    XCTAssertNil(other.node(path: "/cpus/cpu-map"))
    XCTAssertFalse(try cpuNodes(other)[2].has("operating-points-v2"))
  }

  func testThermalZonesStateTheirTripsAndSensor() throws {
    let machine = try phone()
    let tree = try read(machine, try board())
    let zones = try XCTUnwrap(tree.node(path: "/thermal-zones")).children
    XCTAssertEqual(zones.count, machine.thermalZoneCount)
    var sensors = Set<UInt32>()
    for (index, node) in zones.enumerated() {
      let zone = try XCTUnwrap(machine.thermalZone(index))
      XCTAssertEqual(node.cell("polling-delay"), zone.pollingMilliseconds)
      let sensor = try XCTUnwrap(node.cells("thermal-sensors"))
      let provider = try XCTUnwrap(tree.handles[sensor[0]])
      XCTAssertEqual(sensor.count, 1 + Int(try XCTUnwrap(provider.cell("#thermal-sensor-cells"))))
      XCTAssertTrue(sensors.insert(sensor[1]).inserted)
      let trips = try XCTUnwrap(node.child("trips")).children
      XCTAssertEqual(
        trips.map { Int(Int32(bitPattern: $0.cell("temperature") ?? 0)) }, zone.trips.map(\.millidegrees))
      let kinds: [HostedThermalTripKind: String] = [
        .active: "active", .passive: "passive", .hot: "hot", .critical: "critical",
      ]
      XCTAssertEqual(trips.map { $0.string("type") }, zone.trips.map { kinds[$0.kind] })
      XCTAssertTrue(trips.allSatisfy { $0.has("hysteresis") })
    }
    // The board can tell the skin zone from the others by name.
    XCTAssertEqual(zones.filter { $0.name.hasPrefix("skin") }.count, 1)
  }

  func testMemoryReservationsAndDevicesAreTheBoards() throws {
    let machine = try phone()
    let board = try board()
    let tree = try read(machine, board)
    XCTAssertEqual(tree.root.cell("#address-cells"), 2)
    XCTAssertEqual(tree.root.cell("#size-cells"), 2)
    XCTAssertEqual(tree.root.string("model"), "Hosted phone")
    XCTAssertEqual(tree.root.string("chassis-type"), "handset")

    let memory = tree.root.children.filter { $0.string("device_type") == "memory" }
    XCTAssertEqual(
      Set(memory.map { $0.pairs("reg") ?? [] }), Set(board.memory.map { [$0.base, $0.byteCount] }))
    let reserved = try XCTUnwrap(tree.node(path: "/reserved-memory"))
    XCTAssertEqual(reserved.cell("#address-cells"), 2)
    XCTAssertEqual(reserved.cell("#size-cells"), 2)
    XCTAssertEqual(reserved.bytes("ranges"), [])
    XCTAssertEqual(
      Set(reserved.children.map { $0.pairs("reg") ?? [] }),
      Set(board.reserved.map { [$0.base, $0.byteCount] }))
    XCTAssertTrue(reserved.children.allSatisfy { $0.has("no-map") })
    XCTAssertTrue(tree.reservations.isEmpty)

    let chosen = try XCTUnwrap(tree.node(path: "/chosen"))
    XCTAssertEqual(chosen.bytes("rng-seed"), board.entropySeed)
    let console = try XCTUnwrap(tree.node(path: try XCTUnwrap(chosen.string("stdout-path"))))
    XCTAssertEqual(console.strings("compatible"), ["ns16550a"])

    // Every device's interrupt is a specifier of the root's interrupt
    // parent, which says how many cells one has.
    let controller = try XCTUnwrap(tree.handles[try XCTUnwrap(tree.root.cell("interrupt-parent"))])
    XCTAssertEqual(tree.root.cell("interrupt-parent"), HostedMachine.firmwareInterruptControllerHandle)
    XCTAssertTrue(controller.has("interrupt-controller"))
    let width = Int(try XCTUnwrap(controller.cell("#interrupt-cells")))
    let bus = try XCTUnwrap(tree.node(path: "/soc"))
    XCTAssertEqual(bus.strings("compatible"), ["simple-bus"])
    XCTAssertEqual(bus.bytes("ranges"), [])
    XCTAssertEqual(bus.children.count, board.devices.count)
    for (device, node) in zip(board.devices, bus.children) {
      XCTAssertEqual(node.name, device.name + "@" + String(device.registers.base, radix: 16))
      XCTAssertEqual(node.strings("compatible"), device.compatible)
      XCTAssertEqual(node.pairs("reg"), [device.registers.base, device.registers.byteCount])
      XCTAssertEqual(node.has("wakeup-source"), device.wakeSource)
      XCTAssertEqual(node.string("status") == "okay", device.enabled)
      if let line = device.line {
        let specifier = try XCTUnwrap(node.cells("interrupts"))
        XCTAssertEqual(specifier.count, width)
        // A shared interrupt, the line, and its trigger.
        XCTAssertEqual(specifier[0], 0)
        XCTAssertEqual(Int(specifier[1]), line)
        XCTAssertEqual(specifier[2] == 1, device.trigger == .edge)
        XCTAssertEqual(specifier[2] == 4, device.trigger == .level)
      } else {
        XCTAssertFalse(node.has("interrupts"))
      }
    }
  }

  func testTheTimerStatesTheCounterFirmwareReports() throws {
    func frequency(_ hardware: HostedTimeHardware?) throws -> UInt32? {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      if let hardware { XCTAssertTrue(machine.installTimeHardware(hardware)) }
      let tree = try read(machine, HostedFirmwareDescription(memory: [try range(0, gibibyte)]))
      let timer = try XCTUnwrap(tree.node(path: "/timer"))
      XCTAssertTrue(timer.has("interrupts"))
      XCTAssertEqual(machine.advertisedCounterFrequency.map { UInt32($0) }, timer.cell("clock-frequency"))
      return timer.cell("clock-frequency")
    }
    XCTAssertEqual(try frequency(nil), 1_000_000_000)
    // What firmware says, right or wrong, and nothing when it says nothing.
    XCTAssertEqual(try frequency(HostedTimeHardware(advertisedCounterFrequency: 999_000_000)), 999_000_000)
    XCTAssertNil(try frequency(HostedTimeHardware(advertisedCounterFrequency: nil)))
  }

  func testWritingTheTreeChangesNothingAndIsRepeatable() throws {
    let machine = try phone()
    let board = try board()
    let first = try XCTUnwrap(machine.firmwareTree(board))
    machine.advanceCounter(by: 5_000_000)
    XCTAssertEqual(machine.firmwareTree(board), first)
    XCTAssertEqual(machine.clusterFrequency(1)?.deliveredHz, 2_400_000_000)
    XCTAssertEqual(machine.frequencyChangeCount(cluster: 0), 0)
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 1)?.entries, 0)
    XCTAssertFalse(machine.isWakeCapable(9))
    XCTAssertFalse(machine.isOnline(0))
  }

  func testABoardThatCannotBeDescribedHasNoTree() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, lineCount: 4))
    XCTAssertNil(HostedFirmwareRange(base: 0, byteCount: 0))
    XCTAssertNil(HostedFirmwareRange(base: .max, byteCount: 2))
    XCTAssertNotNil(HostedFirmwareRange(base: .max, byteCount: 1))

    let memory = [try range(0x1000_0000, 0x1000_0000)]
    func device(
      _ name: String = "uart", _ compatible: [String] = ["ns16550a"], at base: UInt64 = 0x900_0000,
      line: Int? = nil, enabled: Bool = true
    ) throws -> HostedFirmwareDevice {
      HostedFirmwareDevice(
        name: name, compatible: compatible, registers: try range(base, 0x100), line: line,
        enabled: enabled)
    }
    func refused(_ board: HostedFirmwareDescription, _ why: String) {
      XCTAssertNil(machine.firmwareTree(board), why)
    }
    XCTAssertNotNil(machine.firmwareTree(HostedFirmwareDescription(memory: memory, devices: [try device(line: 3)], console: 0, bootCPU: 1)))
    refused(HostedFirmwareDescription(memory: []), "no memory")
    refused(
      HostedFirmwareDescription(memory: memory + [try range(0x1FFF_FFFF, 2)]), "memory overlaps")
    refused(
      HostedFirmwareDescription(memory: memory, reserved: [try range(0x0FFF_F000, 0x2000)]),
      "reserved outside memory")
    refused(
      HostedFirmwareDescription(
        memory: memory, reserved: [try range(0x1000_0000, 0x2000), try range(0x1000_1000, 0x2000)]),
      "reserved ranges overlap")
    refused(HostedFirmwareDescription(memory: memory, bootCPU: 2), "no such boot CPU")
    refused(HostedFirmwareDescription(model: "two\nlines", memory: memory), "model is not text")
    refused(HostedFirmwareDescription(memory: memory, devices: [try device("a/b")]), "name")
    refused(HostedFirmwareDescription(memory: memory, devices: [try device("")]), "no name")
    refused(
      HostedFirmwareDescription(memory: memory, devices: [try device(String(repeating: "n", count: 32))]),
      "name too long")
    refused(HostedFirmwareDescription(memory: memory, devices: [try device("uart", [])]), "no compatible")
    refused(HostedFirmwareDescription(memory: memory, devices: [try device("uart", [""])]), "empty compatible")
    refused(HostedFirmwareDescription(memory: memory, devices: [try device(line: 4)]), "no such line")
    refused(
      HostedFirmwareDescription(memory: memory, devices: [try device(), try device("other", at: 0x900_00FF)]),
      "registers overlap")
    refused(
      HostedFirmwareDescription(memory: memory, devices: [try device(at: 0x1800_0000)]),
      "registers in memory")
    refused(HostedFirmwareDescription(memory: memory, devices: [try device()], console: 1), "no such console")
    refused(
      HostedFirmwareDescription(memory: memory, devices: [try device(enabled: false)], console: 0),
      "console is disabled")

    // A latency its property cannot hold.
    XCTAssertTrue(
      machine.installIdleStates(
        [.architectural, try idle(0, UInt64(UInt32.max) * 1_000 + 1, 0)], cpus: 0..<1))
    refused(HostedFirmwareDescription(memory: memory), "latency too long")
    XCTAssertTrue(
      machine.installIdleStates([.architectural, try idle(0, UInt64(UInt32.max) * 1_000, 0)], cpus: 0..<1))
    XCTAssertNotNil(machine.firmwareTree(HostedFirmwareDescription(memory: memory)))
  }
}
