import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// ACPI tables read back by the specification's rules alone (ACPI 6.4
/// chapters 5 and 20), independent of the writer: what a kernel's own
/// reader sees when it follows the root pointer through the memory the
/// tables were left in.
struct ReadACPI {
  indirect enum Value: Equatable {
    case integer(UInt64)
    case string(String)
    case buffer([UInt8])
    case package([Value])

    var integer: UInt64? { if case .integer(let value) = self { return value } else { return nil } }
    var string: String? { if case .string(let value) = self { return value } else { return nil } }
    var buffer: [UInt8]? { if case .buffer(let value) = self { return value } else { return nil } }
    var package: [Value]? { if case .package(let value) = self { return value } else { return nil } }
  }

  final class Node {
    let name: String
    var names: [String: Value] = [:]
    var children: [Node] = []
    /// Operation regions in system memory: where and how long.
    var regions: [String: (base: UInt64, bytes: UInt64)] = [:]
    /// Field units: the region, the bit they begin at and their width.
    var fields: [String: (region: String, bit: Int, bits: Int)] = [:]
    /// Methods without arguments: their terms.
    var methods: [String: [UInt8]] = [:]
    weak var parent: Node?
    init(name: String, parent: Node? = nil) {
      self.name = name
      self.parent = parent
    }

    /// The physical address and width in bytes of the field a method
    /// names, searched for upward as the namespace rules have it.
    func field(_ name: String) -> (address: UInt64, bytes: Int)? {
      var node: Node? = self
      while let current = node {
        if let field = current.fields[name] {
          guard let region = current.regions[field.region], field.bit % 8 == 0, field.bits % 8 == 0,
            UInt64(field.bit / 8 + field.bits / 8) <= region.bytes
          else { return nil }
          return (region.base + UInt64(field.bit / 8), field.bits / 8)
        }
        node = current.parent
      }
      return nil
    }
  }

  /// What a method does to memory: runs `Store (integer, field)` terms
  /// through `store` and answers what `Return (field)` loaded (nothing
  /// for a method that returns nothing), the only terms the tables here
  /// use. Nil for a method the node lacks or one with any other term.
  static func run(
    _ method: String, of node: Node, load: (UInt64, Int) -> UInt64,
    store: (UInt64, Int, UInt64) -> Void
  ) -> [UInt64]? {
    guard let bytes = node.methods[method] else { return nil }
    var at = 0
    var result: [UInt64] = []
    while at < bytes.count {
      let opcode = bytes[at]
      at += 1
      switch opcode {
      case 0x70:
        guard let value = value(bytes, &at, bytes.count)?.integer,
          let name = segment(bytes, &at, bytes.count), let field = node.field(name)
        else { return nil }
        store(field.address, field.bytes, value)
      case 0xA4:
        guard let name = segment(bytes, &at, bytes.count), let field = node.field(name),
          at == bytes.count
        else { return nil }
        result.append(load(field.address, field.bytes))
      default: return nil
      }
    }
    return result
  }

  /// A length that is not a package's own.
  private static func length(_ bytes: [UInt8], _ at: inout Int, _ limit: Int) -> Int? {
    guard at < limit else { return nil }
    let lead = Int(bytes[at])
    let following = lead >> 6
    guard at + following < limit else { return nil }
    var length = following == 0 ? lead & 0x3F : lead & 0x0F
    for index in 0..<following { length |= Int(bytes[at + 1 + index]) << (4 + 8 * index) }
    at += 1 + following
    return length
  }

  let memory: [UInt8]
  let base: UInt64
  /// By signature, each table whole.
  var tables: [String: [UInt8]] = [:]
  var order: [String] = []
  var namespace = Node(name: "\\")

  static func little(_ bytes: [UInt8], _ at: Int, _ count: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<count { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
    return value
  }

  func field(_ table: String, _ at: Int, _ count: Int) -> UInt64? {
    guard let bytes = tables[table], at + count <= bytes.count else { return nil }
    return Self.little(bytes, at, count)
  }

  private static func sumsToZero(_ bytes: ArraySlice<UInt8>) -> Bool {
    bytes.reduce(UInt8(0)) { $0 &+ $1 } == 0
  }

  /// A table at a physical address: nil unless it lies whole in the
  /// memory, has the signature and sums to zero.
  private func table(at address: UInt64, signature: String? = nil) -> [UInt8]? {
    guard address >= base, address - base <= UInt64(memory.count) - 36 else { return nil }
    let start = Int(address - base)
    let length = Int(Self.little(memory, start + 4, 4))
    guard length >= 36, start + length <= memory.count,
      Self.sumsToZero(memory[start..<start + length])
    else { return nil }
    let bytes = Array(memory[start..<start + length])
    if let signature, String(decoding: bytes[0..<4], as: UTF8.self) != signature { return nil }
    return bytes
  }

  /// Nil for memory that does not hold well-formed tables at `base`.
  init?(_ tables: HostedACPITables) {
    memory = tables.bytes
    base = tables.address
    guard memory.count >= 36, String(decoding: memory[0..<8], as: UTF8.self) == "RSD PTR ",
      Self.sumsToZero(memory[0..<20]), memory[15] >= 2, Self.little(memory, 20, 4) == 36,
      Self.sumsToZero(memory[0..<36]),
      let xsdt = table(at: Self.little(memory, 24, 8), signature: "XSDT"),
      (xsdt.count - 36) % 8 == 0
    else { return nil }
    for at in stride(from: 36, to: xsdt.count, by: 8) {
      guard let child = table(at: Self.little(xsdt, at, 8)) else { return nil }
      let signature = String(decoding: child[0..<4], as: UTF8.self)
      guard self.tables[signature] == nil else { return nil }
      self.tables[signature] = child
      order.append(signature)
    }
    guard let fadt = self.tables["FACP"], fadt.count >= 276,
      let dsdt = table(at: Self.little(fadt, 140, 8), signature: "DSDT")
    else { return nil }
    self.tables["DSDT"] = dsdt
    var at = 36
    guard Self.terms(dsdt, &at, dsdt.count, into: namespace, scopeOf: namespace), at == dsdt.count
    else { return nil }
  }

  // MARK: AML

  private static func packageLength(_ bytes: [UInt8], _ at: inout Int, _ limit: Int) -> Int? {
    guard at < limit else { return nil }
    let start = at
    let lead = Int(bytes[at])
    let following = lead >> 6
    guard at + following < limit else { return nil }
    var length = following == 0 ? lead & 0x3F : lead & 0x0F
    for index in 0..<following { length |= Int(bytes[at + 1 + index]) << (4 + 8 * index) }
    at += 1 + following
    guard length >= at - start, start + length <= limit else { return nil }
    return start + length
  }

  private static func segment(_ bytes: [UInt8], _ at: inout Int, _ limit: Int) -> String? {
    guard at + 4 <= limit else { return nil }
    let name = bytes[at..<at + 4]
    guard name.allSatisfy({ $0 == 0x5F || ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) }),
      name.first! > 0x39
    else { return nil }
    at += 4
    return String(decoding: name, as: UTF8.self)
  }

  private static func value(_ bytes: [UInt8], _ at: inout Int, _ limit: Int) -> Value? {
    guard at < limit else { return nil }
    let opcode = bytes[at]
    at += 1
    func integer(_ count: Int) -> Value? {
      guard at + count <= limit else { return nil }
      defer { at += count }
      return .integer(little(bytes, at, count))
    }
    switch opcode {
    case 0x00: return .integer(0)
    case 0x01: return .integer(1)
    case 0x0A: return integer(1)
    case 0x0B: return integer(2)
    case 0x0C: return integer(4)
    case 0x0E: return integer(8)
    case 0x0D:
      var end = at
      while end < limit, bytes[end] != 0 {
        guard bytes[end] < 0x80 else { return nil }
        end += 1
      }
      guard end < limit else { return nil }
      defer { at = end + 1 }
      return .string(String(decoding: bytes[at..<end], as: UTF8.self))
    case 0x11:
      guard let end = packageLength(bytes, &at, limit), let size = value(bytes, &at, end)?.integer,
        Int(size) == end - at
      else { return nil }
      defer { at = end }
      return .buffer(Array(bytes[at..<end]))
    case 0x12:
      guard let end = packageLength(bytes, &at, limit), at < end else { return nil }
      let count = Int(bytes[at])
      at += 1
      var elements: [Value] = []
      while at < end {
        guard let element = value(bytes, &at, end) else { return nil }
        elements.append(element)
      }
      guard elements.count == count else { return nil }
      return .package(elements)
    default: return nil
    }
  }

  private static func terms(
    _ bytes: [UInt8], _ at: inout Int, _ limit: Int, into node: Node, scopeOf root: Node
  ) -> Bool {
    while at < limit {
      let opcode = bytes[at]
      at += 1
      switch opcode {
      case 0x10:
        // Scope of a name from the root.
        guard let end = packageLength(bytes, &at, limit), at < end, bytes[at] == 0x5C else { return false }
        at += 1
        guard let name = segment(bytes, &at, end) else { return false }
        let scope: Node
        if let known = root.children.first(where: { $0.name == name }) {
          scope = known
        } else {
          scope = Node(name: name, parent: root)
          root.children.append(scope)
        }
        guard terms(bytes, &at, end, into: scope, scopeOf: root), at == end else { return false }
      case 0x5B where at < limit && bytes[at] == 0x80:
        // An operation region in system memory.
        at += 1
        guard let name = segment(bytes, &at, limit), node.regions[name] == nil, at < limit,
          bytes[at] == 0x00
        else { return false }
        at += 1
        guard let base = value(bytes, &at, limit)?.integer,
          let count = value(bytes, &at, limit)?.integer
        else { return false }
        node.regions[name] = (base, count)
      case 0x5B where at < limit && bytes[at] == 0x81:
        at += 1
        guard let end = packageLength(bytes, &at, limit), let region = segment(bytes, &at, end),
          at < end
        else { return false }
        // Access four bytes at a time, no lock, preserve.
        guard bytes[at] == 0x03 else { return false }
        at += 1
        var bit = 0
        while at < end {
          if bytes[at] == 0x00 {
            at += 1
            guard let skipped = length(bytes, &at, end) else { return false }
            bit += skipped
          } else {
            guard let name = segment(bytes, &at, end), node.fields[name] == nil,
              let bits = length(bytes, &at, end)
            else { return false }
            node.fields[name] = (region, bit, bits)
            bit += bits
          }
        }
      case 0x14:
        guard let end = packageLength(bytes, &at, limit), let name = segment(bytes, &at, end),
          node.methods[name] == nil, at < end, bytes[at] == 0x00
        else { return false }
        node.methods[name] = Array(bytes[at + 1..<end])
        at = end
      case 0x5B:
        guard at < limit, bytes[at] == 0x82 else { return false }
        at += 1
        guard let end = packageLength(bytes, &at, limit), let name = segment(bytes, &at, end),
          !node.children.contains(where: { $0.name == name })
        else { return false }
        let device = Node(name: name, parent: node)
        node.children.append(device)
        guard terms(bytes, &at, end, into: device, scopeOf: root), at == end else { return false }
      case 0x08:
        guard let name = segment(bytes, &at, limit), node.names[name] == nil,
          let object = value(bytes, &at, limit)
        else { return false }
        node.names[name] = object
      default: return false
      }
    }
    return true
  }

  /// The devices under `\_SB` with this `_HID`, in namespace order.
  func devices(_ identifier: String) -> [Node] {
    (namespace.children.first { $0.name == "_SB_" }?.children ?? []).filter {
      $0.names["_HID"] == .string(identifier)
    }
  }

  // MARK: Tables

  struct Processor: Equatable {
    var uid: UInt32
    var enabled: Bool
    var performanceInterrupt: UInt32
    var identifier: UInt64
    var efficiency: UInt8
  }

  /// The MADT's GICC structures in order, and its GICD versions.
  func interruptControllers() -> (processors: [Processor], distributors: [UInt8])? {
    guard let madt = tables["APIC"], madt.count >= 44 else { return nil }
    var processors: [Processor] = []
    var distributors: [UInt8] = []
    var at = 44
    while at < madt.count {
      guard at + 2 <= madt.count else { return nil }
      let length = Int(madt[at + 1])
      guard length >= 2, at + length <= madt.count else { return nil }
      switch madt[at] {
      case 0x0B:
        guard length == 80 else { return nil }
        processors.append(
          Processor(
            uid: UInt32(Self.little(madt, at + 8, 4)), enabled: Self.little(madt, at + 12, 4) & 1 != 0,
            performanceInterrupt: UInt32(Self.little(madt, at + 20, 4)),
            identifier: Self.little(madt, at + 68, 8), efficiency: madt[at + 76]))
      case 0x0C:
        guard length == 24 else { return nil }
        distributors.append(madt[at + 20])
      default: return nil
      }
      at += length
    }
    return (processors, distributors)
  }

  struct TopologyNode {
    var flags: UInt32
    var parent: Int
    var processor: UInt32
  }

  /// The PPTT's processor nodes by their offset in the table.
  func topology() -> [Int: TopologyNode]? {
    guard let pptt = tables["PPTT"] else { return nil }
    var nodes: [Int: TopologyNode] = [:]
    var at = 36
    while at < pptt.count {
      guard at + 20 <= pptt.count, pptt[at] == 0, Int(pptt[at + 1]) == 20 else { return nil }
      nodes[at] = TopologyNode(
        flags: UInt32(Self.little(pptt, at + 4, 4)), parent: Int(Self.little(pptt, at + 8, 4)),
        processor: UInt32(Self.little(pptt, at + 12, 4)))
      at += 20
    }
    for node in nodes.values where node.parent != 0 {
      guard nodes[node.parent] != nil else { return nil }
    }
    return nodes
  }

  struct Resources: Equatable {
    var memory: [ClosedRange<UInt64>] = []
    var interrupts: [UInt32] = []
    var edge = false
    var wake = false
  }

  /// A `_CRS` buffer's descriptors; nil unless it ends with the end tag.
  static func resources(_ bytes: [UInt8]) -> Resources? {
    var result = Resources()
    var at = 0
    while at < bytes.count {
      if bytes[at] == 0x79 { return at + 2 == bytes.count ? result : nil }
      guard bytes[at] & 0x80 != 0, at + 3 <= bytes.count else { return nil }
      let length = Int(little(bytes, at + 1, 2))
      let body = at + 3
      guard body + length <= bytes.count else { return nil }
      switch bytes[at] {
      case 0x8A:
        guard length == 0x2B, bytes[body] == 0 else { return nil }
        let low = little(bytes, body + 11, 8)
        let high = little(bytes, body + 19, 8)
        guard low <= high, little(bytes, body + 35, 8) == high - low + 1 else { return nil }
        result.memory.append(low...high)
      case 0x89:
        let count = Int(bytes[body + 1])
        guard length == 2 + 4 * count else { return nil }
        result.edge = bytes[body] & 0x02 != 0
        result.wake = bytes[body] & 0x10 != 0
        for index in 0..<count { result.interrupts.append(UInt32(little(bytes, body + 2 + 4 * index, 4))) }
      default: return nil
      }
      at = body + length
    }
    return nil
  }

  /// A device's `_DSD` properties under the device-properties UUID.
  static func properties(_ node: Node) -> [String: Value]? {
    guard let data = node.names["_DSD"]?.package, data.count == 2,
      data[0].buffer == [
        0x14, 0xD8, 0xFF, 0xDA, 0xBA, 0x6E, 0x8C, 0x4D, 0x8A, 0x91, 0xBC, 0x9B, 0xBF, 0x4A, 0xA3, 0x01,
      ], let list = data[1].package
    else { return nil }
    var result: [String: Value] = [:]
    for entry in list {
      guard let pair = entry.package, pair.count == 2, let key = pair[0].string, result[key] == nil
      else { return nil }
      result[key] = pair[1]
    }
    return result
  }

  struct IdleEntry: Equatable {
    var residency: UInt64
    var wake: UInt64
    var enabled: Bool
    var contextLost: Bool
    /// The address of the functional fixed hardware register.
    var powerState: UInt64
  }

  /// A processor's `_LPI` entries.
  static func idleEntries(_ node: Node) -> [IdleEntry]? {
    guard let lpi = node.names["_LPI"]?.package, lpi.count >= 3, lpi[0] == .integer(0),
      let count = lpi[2].integer, Int(count) == lpi.count - 3
    else { return nil }
    var entries: [IdleEntry] = []
    for element in lpi.dropFirst(3) {
      guard let fields = element.package, fields.count == 10, let residency = fields[0].integer,
        let wake = fields[1].integer, let flags = fields[2].integer, let lost = fields[3].integer,
        let register = fields[6].buffer, register.count == 17, register[0] == 0x82,
        register[3] == 0x7F, register[15] == 0x79, fields[9].string != nil
      else { return nil }
      entries.append(
        IdleEntry(
          residency: residency, wake: wake, enabled: flags & 1 != 0, contextLost: lost & 1 != 0,
          powerState: little(register, 7, 8)))
    }
    return entries
  }
}

final class FirmwareACPITests: XCTestCase {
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
  private let tablesAt: UInt64 = 0x8_9000_0000

  /// Two efficiency cores of two threads each and four performance CPUs.
  private func laptop() throws -> HostedMachine {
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
    XCTAssertTrue(machine.installCores([0, 0, 1, 1, 2, 3, 4, 5]))
    XCTAssertTrue(
      machine.installClusters([
        HostedClusterDescription(
          cpus: 0..<4, points: try points([(600_000_000, 120, 40_000), (1_800_000_000, 360, 310_000)])),
        HostedClusterDescription(
          cpus: 4..<8, points: try points([(800_000_000, 300, 150_000), (3_200_000_000, 1_024, 2_600_000)])),
      ]))
    return machine
  }

  private func board() throws -> HostedFirmwareDescription {
    HostedFirmwareDescription(
      model: "Hosted laptop", chassis: "laptop",
      memory: [try range(0x8000_0000, 6 * gibibyte), try range(0x8_8000_0000, 2 * gibibyte)],
      reserved: [try range(tablesAt, 1 << 20), try range(0x8010_0000, 1 << 16)],
      devices: [
        HostedFirmwareDevice(
          name: "serial", compatible: ["ns16550a"], registers: try range(0x900_0000, 8), line: 3),
        HostedFirmwareDevice(
          name: "keys", compatible: ["vendor,keys-2", "gpio-keys"],
          registers: try range(0x901_0000, 0x1000), line: 9, trigger: .edge, wakeSource: true),
        HostedFirmwareDevice(
          name: "spare", compatible: ["vendor,spare"], registers: try range(0x902_0000, 0x100),
          enabled: false),
      ], console: 0, bootCPU: 4)
  }

  private func read(
    _ machine: HostedMachine, _ board: HostedFirmwareDescription, at address: UInt64? = nil,
    spaces: [HostedACPIConfigurationSpace] = []
  ) throws -> ReadACPI {
    let tables = try XCTUnwrap(
      machine.acpiTables(board, at: address ?? tablesAt, configurationSpaces: spaces))
    return try XCTUnwrap(ReadACPI(tables))
  }

  func testTheRootPointerLeadsToEveryTableWhereverTheTablesAreKept() throws {
    let machine = try laptop()
    let acpi = try read(machine, try board())
    XCTAssertEqual(Set(acpi.order), ["FACP", "APIC", "GTDT", "PPTT", "SPCR"])
    // The fixed description: hardware-reduced, ACPI 6.4 or later (section
    // 5.2), and the CPUs are started and suspended through PSCI.
    let major = try XCTUnwrap(acpi.tables["FACP"])[8]
    let minor = try XCTUnwrap(acpi.field("FACP", 131, 1)) & 0xF
    XCTAssertTrue(major > 6 || (major == 6 && minor >= 4))
    XCTAssertNotEqual(try XCTUnwrap(acpi.field("FACP", 112, 4)) & (1 << 20), 0)
    XCTAssertEqual(try XCTUnwrap(acpi.field("FACP", 129, 2)) & 1, 1)

    // The same machine kept elsewhere: every address in the tables moved
    // with them, and they say the same.
    var moved = try board()
    moved.reserved = [try range(0x8_A000_0000, 1 << 20)]
    let other = try read(machine, moved, at: 0x8_A000_0400)
    XCTAssertEqual(other.order, acpi.order)
    XCTAssertEqual(other.tables["DSDT"], acpi.tables["DSDT"])
    XCTAssertEqual(other.tables["APIC"], acpi.tables["APIC"])
    XCTAssertEqual(other.interruptControllers()?.processors, acpi.interruptControllers()?.processors)
  }

  func testEveryCPUIsAProcessorKnownByItsIndexWithTheBootCPUFirst() throws {
    let machine = try laptop()
    let acpi = try read(machine, try board())
    let controllers = try XCTUnwrap(acpi.interruptControllers())
    XCTAssertEqual(controllers.distributors.count, 1)
    XCTAssertEqual(controllers.processors.map(\.uid), [4, 0, 1, 2, 3, 5, 6, 7])
    for processor in controllers.processors {
      XCTAssertTrue(processor.enabled)
      XCTAssertEqual(processor.identifier, UInt64(processor.uid))
      XCTAssertEqual(processor.performanceInterrupt, HostedMachine.acpiPerformanceInterrupt)
    }
    // The cluster with the larger fastest point is the higher class.
    let classes = Dictionary(uniqueKeysWithValues: controllers.processors.map { ($0.uid, $0.efficiency) })
    for cpu in 0..<8 {
      XCTAssertEqual(classes[UInt32(cpu)]! < classes[7]!, machine.cluster(ofCPU: cpu) == 0)
    }
    // Each has one processor device, found by that index.
    let devices = acpi.devices("ACPI0007")
    XCTAssertEqual(devices.map { $0.names["_UID"]?.integer }, (0..<8).map { UInt64($0) })
    XCTAssertEqual(Set(devices.map(\.name)).count, 8)

    // The timer is every CPU's comparator, and no line shares its number.
    XCTAssertEqual(acpi.field("GTDT", 56, 4), UInt64(HostedMachine.acpiTimerInterrupt))
    XCTAssertEqual(try XCTUnwrap(acpi.field("GTDT", 60, 4)) & 1, 0)
    for line in 0..<machine.lineCount {
      XCTAssertNotEqual(HostedMachine.acpiInterrupt(ofLine: line), HostedMachine.acpiTimerInterrupt)
      XCTAssertNotEqual(HostedMachine.acpiInterrupt(ofLine: line), HostedMachine.acpiPerformanceInterrupt)
    }
  }

  func testTheTopologyFollowsClustersCoresAndHardwareThreads() throws {
    let machine = try laptop()
    let acpi = try read(machine, try board())
    let nodes = try XCTUnwrap(acpi.topology())
    let packages = nodes.filter { $0.value.parent == 0 }
    XCTAssertEqual(packages.count, 1)
    XCTAssertNotEqual(try XCTUnwrap(packages.first).value.flags & 1, 0)

    func ancestors(_ offset: Int) -> [Int] {
      var chain: [Int] = []
      var at = nodes[offset]!.parent
      while at != 0 {
        chain.append(at)
        at = nodes[at]!.parent
      }
      return chain
    }
    // A leaf is a CPU; what it hangs under says its core and cluster.
    var coreNodeOfCPU: [Int: Int] = [:]
    var clusterNodeOfCPU: [Int: Int] = [:]
    for (offset, node) in nodes where node.flags & 0x08 != 0 {
      XCTAssertNotEqual(node.flags & 0x02, 0)
      let cpu = Int(node.processor)
      let chain = ancestors(offset)
      let threaded = node.flags & 0x04 != 0
      XCTAssertEqual(threaded, machine.hardwareThreadCount(ofCore: try XCTUnwrap(machine.core(ofCPU: cpu))) > 1)
      XCTAssertEqual(chain.count, threaded ? 3 : 2)
      XCTAssertNil(coreNodeOfCPU.updateValue(threaded ? chain[0] : offset, forKey: cpu))
      clusterNodeOfCPU[cpu] = chain[chain.count - 2]
    }
    XCTAssertEqual(Set(coreNodeOfCPU.keys), Set(0..<8))
    for first in 0..<8 {
      for second in 0..<8 {
        XCTAssertEqual(
          coreNodeOfCPU[first] == coreNodeOfCPU[second], machine.core(ofCPU: first) == machine.core(ofCPU: second))
        XCTAssertEqual(
          clusterNodeOfCPU[first] == clusterNodeOfCPU[second],
          machine.cluster(ofCPU: first) == machine.cluster(ofCPU: second))
      }
    }

    // A machine with no clusters has its cores under the package.
    let plain = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let other = try XCTUnwrap(
      try read(plain, HostedFirmwareDescription(memory: [try range(0, gibibyte)], reserved: [try range(0x1000, 0x4000)]), at: 0x1000)
        .topology())
    let leaves = other.values.filter { $0.flags & 0x08 != 0 }
    XCTAssertEqual(Set(leaves.map(\.processor)), [0, 1, 2])
    for leaf in leaves { XCTAssertEqual(other[leaf.parent]?.parent, 0) }
  }

  func testACPUsIdleStatesAreTheWaitAndThenItsTable() throws {
    let machine = try laptop()
    let acpi = try read(machine, try board())
    let tree = try XCTUnwrap(ReadTree(try XCTUnwrap(machine.firmwareTree(try board()))))
    let treeCPUs = try XCTUnwrap(tree.node(path: "/cpus")).children.filter { $0.string("device_type") == "cpu" }
    var stateOfPower: [UInt64: HostedIdleState] = [:]
    for (cpu, device) in acpi.devices("ACPI0007").enumerated() {
      let entries = try XCTUnwrap(ReadACPI.idleEntries(device))
      XCTAssertEqual(entries.count, machine.idleStateCount(cpu: cpu))
      XCTAssertTrue(entries.allSatisfy(\.enabled))
      // The first is the architecture's own wait: nothing lost, no latency.
      XCTAssertEqual(entries[0].powerState, 0xFFFF_FFFF)
      XCTAssertEqual(entries[0].wake, 0)
      XCTAssertFalse(entries[0].contextLost)
      let handles = try XCTUnwrap(treeCPUs[cpu].cells("cpu-idle-states"))
      for position in 1..<entries.count {
        let entry = entries[position]
        let state = try XCTUnwrap(machine.idleState(cpu: cpu, index: position))
        // Microseconds never understate the machine's nanoseconds, and
        // overstate them by less than one.
        XCTAssertGreaterThanOrEqual(entry.wake * 1_000, state.wakeLatency)
        XCTAssertLessThan(entry.wake * 1_000, state.wakeLatency + 1_000)
        XCTAssertGreaterThanOrEqual(entry.residency * 1_000, state.minResidency)
        XCTAssertLessThan(entry.residency * 1_000, state.minResidency + 1_000)
        XCTAssertEqual(entry.contextLost, state.losesContext)
        // One power state names one state, on whatever CPU.
        if let known = stateOfPower.updateValue(state, forKey: entry.powerState) {
          XCTAssertEqual(known, state)
        }
        // Both descriptions of the machine give PSCI the same state.
        let node = try XCTUnwrap(tree.handles[handles[position - 1]])
        XCTAssertEqual(node.cell("arm,psci-suspend-param").map(UInt64.init), entry.powerState)
      }
    }
    XCTAssertEqual(stateOfPower.count, 3)

    // A table that does not begin with the wait still has it first.
    let odd = try XCTUnwrap(HostedMachine(cpuCount: 2))
    XCTAssertTrue(odd.installIdleStates([try idle(1_000, 3_000, 10_000)], cpus: 0..<1))
    let other = try read(
      odd, HostedFirmwareDescription(memory: [try range(0, gibibyte)], reserved: [try range(0x1000, 0x4000)]),
      at: 0x1000)
    let devices = other.devices("ACPI0007")
    XCTAssertEqual(try XCTUnwrap(ReadACPI.idleEntries(devices[0])).map(\.wake), [0, 3])
    XCTAssertEqual(try XCTUnwrap(ReadACPI.idleEntries(devices[1])).count, 1)
  }

  func testTheBoardsDevicesStateTheirRegistersInterruptAndIdentity() throws {
    let machine = try laptop()
    let board = try board()
    let acpi = try read(machine, board)
    let devices = acpi.devices("PRP0001")
    XCTAssertEqual(devices.count, board.devices.count)
    for (index, node) in devices.enumerated() {
      let device = board.devices[index]
      XCTAssertEqual(node.names["_UID"], .integer(UInt64(index)))
      let properties = try XCTUnwrap(ReadACPI.properties(node))
      XCTAssertEqual(properties["compatible"]?.package, device.compatible.map { .string($0) })
      XCTAssertEqual(properties["name"], .string(device.name))
      let resources = try XCTUnwrap(ReadACPI.resources(try XCTUnwrap(node.names["_CRS"]?.buffer)))
      XCTAssertEqual(resources.memory, [device.registers.base...device.registers.last])
      XCTAssertEqual(resources.interrupts, device.line.map { [HostedMachine.acpiInterrupt(ofLine: $0)] } ?? [])
      if device.line != nil {
        XCTAssertEqual(resources.edge, device.trigger == .edge)
        XCTAssertEqual(resources.wake, device.wakeSource)
      }
      // Present and functioning, or not there at all.
      let status = try XCTUnwrap(node.names["_STA"]?.integer)
      XCTAssertEqual(status & 1 != 0, device.enabled)
      XCTAssertEqual(status & 8 != 0, device.enabled)
    }
    // Different lines are different interrupts.
    XCTAssertEqual(Set((0..<machine.lineCount).map { HostedMachine.acpiInterrupt(ofLine: $0) }).count, machine.lineCount)
  }

  func testTheConsoleIsTheBoardsWhenTheTableCanNameIt() throws {
    let machine = try laptop()
    var board = try board()
    let acpi = try read(machine, board)
    // A 16550 in memory, at the device's registers, on its interrupt.
    XCTAssertEqual(acpi.field("SPCR", 40, 1), 0)
    XCTAssertEqual(acpi.field("SPCR", 44, 8), board.devices[0].registers.base)
    XCTAssertEqual(acpi.field("SPCR", 54, 4), UInt64(HostedMachine.acpiInterrupt(ofLine: 3)))
    let sixteen = acpi.field("SPCR", 36, 1)

    board.devices[0] = HostedFirmwareDevice(
      name: "serial", compatible: ["arm,pl011", "arm,primecell"], registers: try range(0x900_0000, 0x1000))
    let other = try read(machine, board)
    XCTAssertNotEqual(other.field("SPCR", 36, 1), sixteen)
    // No interrupt: the table says the port has none.
    XCTAssertEqual(other.field("SPCR", 52, 1), 0)

    board.console = nil
    XCTAssertNil(try read(machine, board).tables["SPCR"])

    // The keys are no serial port the table has a name for.
    board.console = 1
    XCTAssertNil(machine.acpiTables(board, at: tablesAt))
  }

  func testConfigurationSpacesAreStatedBySegmentAndBus() throws {
    let machine = try laptop()
    let board = try board()
    let first = try XCTUnwrap(HostedACPIConfigurationSpace(segment: 0, firstBus: 0, lastBus: 127, base: 0x40_0000_0000))
    let second = try XCTUnwrap(
      HostedACPIConfigurationSpace(segment: 0, firstBus: 128, lastBus: 255, base: 0x50_0000_0000))
    let third = try XCTUnwrap(HostedACPIConfigurationSpace(segment: 7, firstBus: 0, lastBus: 0, base: 0x60_0000_0000))
    let acpi = try read(machine, board, spaces: [third, first, second])
    let mcfg = try XCTUnwrap(acpi.tables["MCFG"])
    XCTAssertEqual((mcfg.count - 44) % 16, 0)
    var stated: [HostedACPIConfigurationSpace] = []
    for at in stride(from: 44, to: mcfg.count, by: 16) {
      stated.append(
        try XCTUnwrap(
          HostedACPIConfigurationSpace(
            segment: UInt16(ReadACPI.little(mcfg, at + 8, 2)), firstBus: mcfg[at + 10],
            lastBus: mcfg[at + 11], base: ReadACPI.little(mcfg, at, 8))))
    }
    XCTAssertEqual(stated, [first, second, third])
    XCTAssertNil(try read(machine, board).tables["MCFG"])

    // A bus of a segment has one configuration space.
    let again = try XCTUnwrap(
      HostedACPIConfigurationSpace(segment: 0, firstBus: 100, lastBus: 130, base: 0x70_0000_0000))
    XCTAssertNil(machine.acpiTables(board, at: tablesAt, configurationSpaces: [first, again]))
    // Two spaces do not decode the same addresses, nor memory's, nor a
    // device's.
    let onFirst = try XCTUnwrap(
      HostedACPIConfigurationSpace(segment: 1, firstBus: 0, lastBus: 0, base: 0x40_0010_0000))
    XCTAssertNil(machine.acpiTables(board, at: tablesAt, configurationSpaces: [first, onFirst]))
    let onMemory = try XCTUnwrap(HostedACPIConfigurationSpace(firstBus: 0, lastBus: 0, base: 0x8000_0000))
    XCTAssertNil(machine.acpiTables(board, at: tablesAt, configurationSpaces: [onMemory]))
    let onDevice = try XCTUnwrap(HostedACPIConfigurationSpace(firstBus: 0, lastBus: 0, base: 0x900_0000))
    XCTAssertNil(machine.acpiTables(board, at: tablesAt, configurationSpaces: [onDevice]))
    // The space of buses that do not start at zero is where those buses are.
    // This one's bus zero would be on the serial port; it has no bus zero.
    let high = try XCTUnwrap(HostedACPIConfigurationSpace(firstBus: 16, lastBus: 16, base: 0x900_0000))
    XCTAssertNotNil(machine.acpiTables(board, at: tablesAt, configurationSpaces: [high]))

    XCTAssertNil(HostedACPIConfigurationSpace(firstBus: 2, lastBus: 1, base: 0))
    XCTAssertNil(HostedACPIConfigurationSpace(base: 0x1000))
    XCTAssertNil(HostedACPIConfigurationSpace(base: .max - 0xF_FFFF))
  }

  func testTheTablesLieWholeInMemoryFirmwareReserved() throws {
    let machine = try laptop()
    let board = try board()
    let tables = try XCTUnwrap(machine.acpiTables(board, at: tablesAt))
    let size = UInt64(tables.bytes.count)
    XCTAssertEqual(tables.rootPointer, tablesAt)
    // Up against the end of the reserved megabyte they still fit; a byte
    // further, or in memory the kernel would use, they do not.
    let end = tablesAt + 1 << 20
    XCTAssertNotNil(machine.acpiTables(board, at: end - size))
    XCTAssertNil(machine.acpiTables(board, at: end - size + 1))
    XCTAssertNil(machine.acpiTables(board, at: tablesAt - 1))
    XCTAssertNil(machine.acpiTables(board, at: 0x8000_0000))
    XCTAssertNil(machine.acpiTables(board, at: 0))
    // The smaller reserved range cannot hold them unless they are small.
    XCTAssertEqual(machine.acpiTables(board, at: 0x8010_0000) != nil, size <= 1 << 16)
  }

  func testWritingTheTablesChangesNothingAndIsRepeatable() throws {
    let machine = try laptop()
    let board = try board()
    let first = try XCTUnwrap(machine.acpiTables(board, at: tablesAt))
    let tree = machine.firmwareTree(board)
    XCTAssertEqual(machine.acpiTables(board, at: tablesAt), first)
    XCTAssertEqual(machine.firmwareTree(board), tree)
    XCTAssertEqual(machine.counter(), 1_000)
    XCTAssertFalse(machine.isOnline(0))
  }

  func testABoardTheTreeRefusesHasNoTablesEither() throws {
    let machine = try laptop()
    let good = try board()
    func refused(_ change: (inout HostedFirmwareDescription) throws -> Void) rethrows {
      var board = good
      try change(&board)
      XCTAssertNil(machine.firmwareTree(board))
      XCTAssertNil(machine.acpiTables(board, at: tablesAt))
    }
    try refused { $0.bootCPU = 8 }
    try refused { $0.memory.append(try range(0x8000_0000, 4096)) }
    try refused { $0.reserved.append(try range(0x10_0000_0000, 4096)) }
    try refused { $0.console = 2 }
    try refused {
      $0.devices.append(
        HostedFirmwareDevice(name: "late", compatible: ["x"], registers: try range(0xA00_0000, 16), line: 16))
    }
    try refused {
      $0.devices.append(HostedFirmwareDevice(name: "bare", compatible: [], registers: try range(0xA00_0000, 16)))
    }
  }

  /// A namespace of many devices takes the longer package lengths of AML,
  /// and every device is still found where it was put.
  func testALargeBoardIsStillReadDeviceByDevice() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, lineCount: 8))
    for count in [1, 40, 700, 3_000] {
      let board = HostedFirmwareDescription(
        memory: [try range(0x1_0000_0000, gibibyte)], reserved: [try range(0x1_0000_0000, 64 << 20)],
        devices: try (0..<count).map { index in
          HostedFirmwareDevice(
            name: "device", compatible: ["vendor,device-\(index)"],
            registers: try range(0x1000_0000 + UInt64(index) << 12, 0x1000), line: index % 8)
        })
      let acpi = try read(machine, board, at: 0x1_0000_0000)
      let devices = acpi.devices("PRP0001")
      XCTAssertEqual(devices.count, count)
      XCTAssertEqual(Set(devices.map(\.name)).count, count)
      for index in [0, count / 2, count - 1] {
        XCTAssertEqual(
          ReadACPI.properties(devices[index])?["compatible"]?.package, [.string("vendor,device-\(index)")])
      }
    }
  }
}
