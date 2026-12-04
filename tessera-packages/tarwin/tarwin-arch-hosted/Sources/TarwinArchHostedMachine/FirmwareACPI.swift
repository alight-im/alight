import KCore

// The hosted machine's firmware tables on a UEFI system (Tarwin.md section
// 5.2, "Tables": "ACPI 6.4 or later on UEFI systems"; section 6.6: the boot
// information block carries "the firmware tables (RSDP or device tree)").
// `firmwareTree` describes the machine the way a SoC boot chain does; this
// is the same machine as UEFI firmware describes it: a root pointer, the
// XSDT it names and the tables that names, laid out for the physical
// address the firmware keeps them at.
//
// What the tables state is what ACPI has a table for and the machine has
// something to say about: the processors and the interrupt controller
// (MADT), the per-CPU timer (GTDT), the topology (PPTT), the console
// (SPCR), the PCI Express configuration spaces (MCFG), the memory nodes
// (SRAT and SLIT), the event timer (HPET), the fixed
// description (FADT: hardware-reduced, PSCI) and a DSDT whose namespace
// holds a processor device a CPU, with its idle states as `_LPI`, and the
// board's devices. Operating points and thermal zones are not stated: ACPI
// states them through register interfaces and control methods (CPPC,
// `_TMP`) the hosted machine does not have, so a kernel that boots the
// hosted machine from these tables reads them from the machine.
//
// Like the tree, the tables are the description and nothing else: writing
// them changes nothing in the machine and they do not follow later changes.

/// One PCI Express configuration space of the board: the enhanced
/// configuration access mechanism of buses `firstBus` through `lastBus` of
/// `segment`, where bus zero's would be at `base`.
public struct HostedACPIConfigurationSpace: Equatable, Sendable {
  public let segment: UInt16
  public let firstBus: UInt8
  public let lastBus: UInt8
  public let base: UInt64

  /// Nil for buses out of order, a base that is not a multiple of a bus's
  /// megabyte or a space that runs past the address space.
  public init?(segment: UInt16 = 0, firstBus: UInt8 = 0, lastBus: UInt8 = 255, base: UInt64) {
    guard firstBus <= lastBus, base & 0xF_FFFF == 0,
      !base.addingReportingOverflow((UInt64(lastBus) + 1) << 20 - 1).overflow
    else { return nil }
    self.segment = segment
    self.firstBus = firstBus
    self.lastBus = lastBus
    self.base = base
  }

  /// The addresses the buses' functions are decoded at.
  var decoded: HostedFirmwareRange? {
    HostedFirmwareRange(
      base: base + UInt64(firstBus) << 20, byteCount: (UInt64(lastBus - firstBus) + 1) << 20)
  }
}

/// The tables as firmware leaves them in memory: `bytes` belong at
/// physical address `address`, where the root pointer (RSDP) is.
public struct HostedACPITables: Equatable, Sendable {
  public let address: UInt64
  public let bytes: [UInt8]
  /// What the boot information block carries.
  public var rootPointer: UInt64 { address }
}

/// AML, the encoding of the DSDT's namespace (ACPI 6.4 chapter 20).
enum HostedAML {
  /// The largest object a package length can state.
  static let maximumBytes = 1 << 28 - 1

  /// `opcode`, then the length of everything after the opcode, itself
  /// included, then `body`.
  static func package(_ opcode: [UInt8], _ body: [UInt8], into out: inout [UInt8]) {
    out.append(contentsOf: opcode)
    let count = body.count
    if count + 1 <= 0x3F {
      out.append(UInt8(count + 1))
    } else {
      let following = count + 2 <= 0xFFF ? 1 : count + 3 <= 0xF_FFFF ? 2 : 3
      let length = count + 1 + following
      out.append(UInt8(following << 6 | length & 0xF))
      var rest = length >> 4
      for _ in 0..<following {
        out.append(UInt8(rest & 0xFF))
        rest >>= 8
      }
    }
    out.append(contentsOf: body)
  }

  static func integer(_ value: UInt64, into out: inout [UInt8]) {
    switch value {
    case 0: out.append(0x00)
    case 1: out.append(0x01)
    case 2...0xFF: out.append(contentsOf: [0x0A, UInt8(value)])
    case 0x100...0xFFFF: out.append(0x0B); little(value, 2, into: &out)
    case 0x1_0000...0xFFFF_FFFF: out.append(0x0C); little(value, 4, into: &out)
    default: out.append(0x0E); little(value, 8, into: &out)
    }
  }

  static func little(_ value: UInt64, _ bytes: Int, into out: inout [UInt8]) {
    for index in 0..<bytes { out.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8))) }
  }

  static func string(_ text: String, into out: inout [UInt8]) {
    out.append(0x0D)
    out.append(contentsOf: text.utf8)
    out.append(0)
  }

  /// `Name (name, ...)`: the caller appends the object.
  static func name(_ name: String, into out: inout [UInt8]) {
    out.append(0x08)
    out.append(contentsOf: name.utf8)
  }

  static func buffer(_ bytes: [UInt8], into out: inout [UInt8]) {
    var body: [UInt8] = []
    integer(UInt64(bytes.count), into: &body)
    body.append(contentsOf: bytes)
    package([0x11], body, into: &out)
  }

  /// A package of `count` elements already encoded in `elements`.
  static func elements(_ count: Int, _ elements: [UInt8], into out: inout [UInt8]) {
    package([0x12], [UInt8(count)] + elements, into: &out)
  }

  /// A length that is not a package's own: the bits of a field.
  static func length(_ value: Int, into out: inout [UInt8]) {
    if value <= 0x3F {
      out.append(UInt8(value))
      return
    }
    let following = value <= 0xFFF ? 1 : value <= 0xF_FFFF ? 2 : 3
    out.append(UInt8(following << 6 | value & 0xF))
    var rest = value >> 4
    for _ in 0..<following {
      out.append(UInt8(rest & 0xFF))
      rest >>= 8
    }
  }

  /// `Method (name, 0, NotSerialized) { body }`.
  static func method(_ name: String, _ body: [UInt8], into out: inout [UInt8]) {
    package([0x14], Array(name.utf8) + [0x00] + body, into: &out)
  }

  /// `Store (value, name)`.
  static func store(_ value: UInt64, to name: String, into out: inout [UInt8]) {
    out.append(0x70)
    integer(value, into: &out)
    out.append(contentsOf: name.utf8)
  }

  /// A four-character name: `letter`, then `index` in three digits of base
  /// 36. Nil past the last such name.
  static func indexedName(_ letter: UInt8, _ index: Int) -> String? {
    guard index >= 0, index < 36 * 36 * 36 else { return nil }
    func digit(_ value: Int) -> UInt8 { UInt8(value < 10 ? 0x30 + value : 0x41 + value - 10) }
    return String(
      decoding: [letter, digit(index / 1296), digit(index / 36 % 36), digit(index % 36)],
      as: UTF8.self)
  }
}

/// The tables being laid out: each one appended whole, eight-aligned, with
/// its header and checksum.
private struct HostedACPIWriter {
  let address: UInt64
  var bytes: [UInt8] = []

  /// Appends a table with the standard header and returns its address.
  mutating func table(_ signature: String, revision: UInt8, _ body: [UInt8]) -> UInt64 {
    while bytes.count & 7 != 0 { bytes.append(0) }
    let start = bytes.count
    bytes.append(contentsOf: signature.utf8)
    HostedAML.little(UInt64(36 + body.count), 4, into: &bytes)
    bytes.append(revision)
    bytes.append(0)
    bytes.append(contentsOf: "TESSRA".utf8)
    bytes.append(contentsOf: "HOSTED  ".utf8)
    HostedAML.little(1, 4, into: &bytes)
    bytes.append(contentsOf: "TRWN".utf8)
    HostedAML.little(1, 4, into: &bytes)
    bytes.append(contentsOf: body)
    bytes[start + 9] = checksum(start..<bytes.count)
    return address + UInt64(start)
  }

  /// The byte that makes the range sum to zero.
  func checksum(_ range: Range<Int>) -> UInt8 {
    var sum: UInt8 = 0
    for index in range { sum &+= bytes[index] }
    return 0 &- sum
  }
}

/// Appends little-endian fields to a table body.
private struct HostedACPIBody {
  var bytes: [UInt8] = []
  mutating func u8(_ value: UInt8) { bytes.append(value) }
  mutating func u16(_ value: UInt16) { HostedAML.little(UInt64(value), 2, into: &bytes) }
  mutating func u32(_ value: UInt32) { HostedAML.little(UInt64(value), 4, into: &bytes) }
  mutating func u64(_ value: UInt64) { HostedAML.little(value, 8, into: &bytes) }
  mutating func zeros(_ count: Int) { bytes.append(contentsOf: [UInt8](repeating: 0, count: count)) }
  /// Zeros up to `offset` of the table, whose header is not in the body.
  mutating func skip(toTableOffset offset: Int) { zeros(offset - 36 - bytes.count) }
}

extension HostedMachine {
  /// The interrupt number (GSIV) the tables give wired line `line`.
  public static func acpiInterrupt(ofLine line: Int) -> UInt32 { UInt32(firstLineVector + line) }

  /// The interrupt number the tables give every CPU's deadline comparator.
  public static var acpiTimerInterrupt: UInt32 { UInt32(timerVector) }

  /// The interrupt number the tables give every CPU's performance counter
  /// overflow.
  public static var acpiPerformanceInterrupt: UInt32 { UInt32(performanceVector) }

  /// The power state the tables (and the tree) give a CPU's idle state at
  /// `position` of its table, as PSCI's `CPU_SUSPEND` takes it: nil for the
  /// architectural wait and for a position the CPU has no state at. Equal
  /// states of different CPUs have one power state.
  func firmwarePowerStates() -> [[UInt32?]] {
    cpus.map { cpu in
      cpu.monitor.withLock { cpu.idle.powerStates.map { $0 == 0 ? nil : $0 } }
    }
  }

  /// The machine's firmware tables as UEFI firmware gives them: the root
  /// pointer at `address`, then the XSDT, FADT, DSDT, MADT, GTDT and PPTT,
  /// an SPCR when the board has a console and an MCFG when it has
  /// configuration spaces. Call it when the clusters, cores, idle states
  /// and time hardware are installed.
  ///
  /// - MADT: a GICC structure a CPU, the boot CPU first, whose processor
  ///   UID and MPIDR are the index the machine knows the CPU by, and one
  ///   GICD. The hosted controller has no register window, so every base
  ///   address is zero. A CPU's efficiency class ranks its cluster by the
  ///   capacity of its fastest point.
  /// - GTDT: the deadline comparator as the EL1 timer, a level interrupt.
  /// - PPTT: one package, under it the clusters when every CPU is in one,
  ///   the cores, and the hardware threads of a core that has several.
  /// - DSDT: under `\_SB`, an `ACPI0007` device a CPU (`_UID` its index,
  ///   `_LPI` its idle states: the wait, then each state with the power
  ///   state PSCI takes and, in microseconds, its residency and wake
  ///   latency; whether a state stops the timer is not something `_LPI`
  ///   states), and a `PRP0001` device a board device, in the board's
  ///   order (`_UID` its position, `compatible` in `_DSD`, registers and
  ///   interrupt in `_CRS`, `_STA`).
  /// - For a board with a power controller, the DSDT has its registers as
  ///   an operation region (`PWRC`) with a request, a state and a reset
  ///   field a domain, and each device in a domain has `_PS0` (which asks
  ///   for the domains above it, top first, then its own), `_PS3` (which
  ///   lets its own go), `_PSC` (0 once the domain is up, 3 until then)
  ///   and `_RST` (which pulls its reset line). The methods return at
  ///   once: the kernel reads `_PSC` until the state it asked for is there.
  ///
  /// - SRAT and SLIT, on a machine given memory nodes: the node of each
  ///   CPU and of each range of the board's memory, and the distances.
  ///
  /// - HPET, for a board given an event timer: where its registers are.
  ///
  /// Nil, when the board cannot be described: whatever `firmwareTree`
  /// refuses; tables that do not lie whole inside one of the board's
  /// reserved ranges; a console that is not a 16550 or a PL011, which are
  /// what the SPCR here can name; configuration spaces or an event timer
  /// that overlap one another, memory or a device's registers; configuration
  /// spaces that give a bus of a segment twice; an event timer of another
  /// machine; a power domain with a device in it that another device is
  /// in or below, which `_PS3` could not let go without taking the other
  /// device's power; more than 255 compatible strings or idle states; or a
  /// namespace too large for AML.
  public func acpiTables(
    _ board: HostedFirmwareDescription, at address: UInt64,
    configurationSpaces: [HostedACPIConfigurationSpace] = [],
    eventTimer: HostedACPIEventTimer? = nil
  ) -> HostedACPITables? {
    guard !board.memory.isEmpty, let memory = disjoint(board.memory),
      let reserved = disjoint(board.reserved), reserved.allSatisfy({ contains(memory, $0) }),
      let registers = disjoint(board.devices.map(\.registers)),
      let power = firmwarePower(board), disjoint(memory + registers + power) != nil,
      board.bootCPU >= 0, board.bootCPU < cpuCount, isTreeText(board.model),
      board.chassis.map({ isTreeText($0) }) ?? true,
      board.console.map({ $0 >= 0 && $0 < board.devices.count && board.devices[$0].enabled }) ?? true
    else { return nil }
    for device in board.devices {
      guard isTreeText(device.name, nodeName: true), !device.compatible.isEmpty,
        device.compatible.count <= 255, device.compatible.allSatisfy({ isTreeText($0) }),
        device.line.map({ $0 >= 0 && $0 < lineCount }) ?? true
      else { return nil }
    }
    guard let nodes = firmwareNodes(memory: memory) else { return nil }
    var decoded: [HostedFirmwareRange] = []
    for space in configurationSpaces {
      guard let range = space.decoded else { return nil }
      decoded.append(range)
    }
    if let eventTimer {
      guard eventTimer.timer.machine === self, let range = eventTimer.decoded else { return nil }
      decoded.append(range)
    }
    guard disjoint(memory + registers + power + decoded) != nil else { return nil }
    // A bus of a segment has one configuration space.
    let ordered = configurationSpaces.sorted {
      ($0.segment, $0.firstBus) < ($1.segment, $1.firstBus)
    }
    for index in ordered.indices.dropFirst()
    where ordered[index].segment == ordered[index - 1].segment
      && ordered[index].firstBus <= ordered[index - 1].lastBus
    {
      return nil
    }

    var console: (type: UInt8, width: UInt8, access: UInt8)?
    if let index = board.console {
      let names = board.devices[index].compatible
      if names.contains(where: { $0.hasSuffix("ns16550a") || $0.hasSuffix("ns16550") }) {
        console = (0x12, 8, 1)
      } else if names.contains("arm,pl011") {
        console = (0x03, 32, 3)
      } else {
        return nil
      }
    }

    // Clusters, for the efficiency classes and the topology.
    let clusterCount = self.clusterCount
    var clusterRanges: [Range<Int>] = []
    var topCapacity: [UInt32] = []
    for cluster in 0..<clusterCount {
      guard let range = clusterCPUs(cluster), let top = operatingPoints(cluster: cluster)?.last
      else { return nil }
      clusterRanges.append(range)
      topCapacity.append(top.capacity)
    }
    let ranks = Set(topCapacity).sorted()
    guard ranks.count <= 256 else { return nil }
    var classOfCapacity: [UInt32: UInt8] = [:]
    for (rank, capacity) in ranks.enumerated() { classOfCapacity[capacity] = UInt8(rank) }
    let clusterOfCPU = (0..<cpuCount).map { cluster(ofCPU: $0) }
    let everyCPUClustered = clusterCount != 0 && clusterOfCPU.allSatisfy { $0 != nil }

    // DSDT.
    let powerStates = firmwarePowerStates()
    var scope: [UInt8] = Array("\\_SB_".utf8)
    for index in 0..<cpuCount {
      guard let name = HostedAML.indexedName(0x43, index) else { return nil }
      var body: [UInt8] = Array(name.utf8)
      HostedAML.name("_HID", into: &body)
      HostedAML.string("ACPI0007", into: &body)
      HostedAML.name("_UID", into: &body)
      HostedAML.integer(UInt64(index), into: &body)

      let cpu = cpus[index]
      let states = cpu.monitor.withLock { cpu.idle.states }
      guard states.count <= 252 else { return nil }
      var entries: [UInt8] = []
      var count = 0
      func entry(residency: UInt32, wake: UInt32, contextLost: Bool, powerState: UInt32, _ label: String) {
        var fields: [UInt8] = []
        HostedAML.integer(UInt64(residency), into: &fields)
        HostedAML.integer(UInt64(wake), into: &fields)
        HostedAML.integer(1, into: &fields)  // enabled
        HostedAML.integer(contextLost ? 1 : 0, into: &fields)
        HostedAML.integer(0, into: &fields)  // residency counter frequency
        HostedAML.integer(0, into: &fields)  // enabled parent state
        // The entry method: a functional fixed hardware register whose
        // address is the power state.
        var register: [UInt8] = [0x82, 0x0C, 0x00, 0x7F, 0x20, 0x00, 0x03]
        HostedAML.little(UInt64(powerState), 8, into: &register)
        register.append(contentsOf: [0x79, 0x00])
        HostedAML.buffer(register, into: &fields)
        // No residency or usage counter: null registers.
        for _ in 0..<2 {
          HostedAML.buffer(
            [0x82, 0x0C, 0x00, 0x00, 0x00, 0x00, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0x79, 0x00],
            into: &fields)
        }
        HostedAML.string(label, into: &fields)
        HostedAML.elements(10, fields, into: &entries)
        count += 1
      }
      // The wait every CPU has is the first state of `_LPI`, entered by the
      // architecture's own instruction, which the address 0xFFFFFFFF says.
      entry(residency: 0, wake: 0, contextLost: false, powerState: 0xFFFF_FFFF, "wait")
      for (position, state) in states.enumerated() {
        guard let powerState = powerStates[index][position] else { continue }
        guard let residency = microseconds(state.minResidency),
          let wake = microseconds(state.wakeLatency), microseconds(state.entryLatency) != nil,
          microseconds(state.exitLatency) != nil
        else { return nil }
        entry(
          residency: residency, wake: wake, contextLost: state.losesContext,
          powerState: powerState, "idle\(position)")
      }
      var lpi: [UInt8] = []
      HostedAML.integer(0, into: &lpi)  // revision
      HostedAML.integer(0, into: &lpi)  // level identifier
      HostedAML.integer(UInt64(count), into: &lpi)
      lpi.append(contentsOf: entries)
      HostedAML.name("_LPI", into: &body)
      HostedAML.elements(3 + count, lpi, into: &body)
      HostedAML.package([0x5B, 0x82], body, into: &scope)
    }
    if let power = board.powerController {
      let domains = power.controller.domains
      // A domain a device's `_PS3` lets go feeds that device alone.
      var owned = Set<Int>()
      for device in board.devices {
        if let domain = device.powerDomain {
          guard owned.insert(domain).inserted else { return nil }
        }
      }
      for domain in owned {
        var above = domains[domain].parent
        while let current = above {
          guard !owned.contains(current) else { return nil }
          above = domains[current].parent
        }
      }
      // OperationRegion (PWRC, SystemMemory, base, bytes).
      scope.append(contentsOf: [0x5B, 0x80])
      scope.append(contentsOf: "PWRC".utf8)
      scope.append(0x00)
      HostedAML.integer(power.base, into: &scope)
      HostedAML.integer(power.controller.registerBytes, into: &scope)
      // Field (PWRC, DWordAcc, NoLock, Preserve): the registers a domain.
      var fields: [UInt8] = Array("PWRC".utf8) + [0x03]
      fields.append(0x00)
      HostedAML.length(Int(HostedPowerController.firstDomainOffset) * 8, into: &fields)
      for index in domains.indices {
        for letter: UInt8 in [0x50, 0x53, 0x52] {
          guard let name = HostedAML.indexedName(letter, index) else { return nil }
          fields.append(contentsOf: name.utf8)
          HostedAML.length(32, into: &fields)
        }
        fields.append(0x00)
        HostedAML.length(Int(HostedPowerController.domainBytes) * 8 - 96, into: &fields)
      }
      guard fields.count <= HostedAML.maximumBytes - 4 else { return nil }
      HostedAML.package([0x5B, 0x81], fields, into: &scope)
    }
    for (index, device) in board.devices.enumerated() {
      guard let name = HostedAML.indexedName(0x44, index) else { return nil }
      var body: [UInt8] = Array(name.utf8)
      if let domain = device.powerDomain, let power = board.powerController,
        let request = HostedAML.indexedName(0x50, domain),
        let state = HostedAML.indexedName(0x53, domain),
        let reset = HostedAML.indexedName(0x52, domain)
      {
        var chain: [Int] = []
        var above: Int? = domain
        while let current = above {
          chain.append(current)
          above = power.controller.domains[current].parent
        }
        var on: [UInt8] = []
        for current in chain.reversed() {
          guard let name = HostedAML.indexedName(0x50, current) else { return nil }
          HostedAML.store(1, to: name, into: &on)
        }
        HostedAML.method("_PS0", on, into: &body)
        var off: [UInt8] = []
        HostedAML.store(0, to: request, into: &off)
        HostedAML.method("_PS3", off, into: &body)
        HostedAML.method("_PSC", [0xA4] + Array(state.utf8), into: &body)
        var pull: [UInt8] = []
        HostedAML.store(2, to: reset, into: &pull)
        HostedAML.method("_RST", pull, into: &body)
      }
      HostedAML.name("_HID", into: &body)
      HostedAML.string("PRP0001", into: &body)
      HostedAML.name("_UID", into: &body)
      HostedAML.integer(UInt64(index), into: &body)
      HostedAML.name("_STA", into: &body)
      HostedAML.integer(device.enabled ? 0x0F : 0, into: &body)

      // QWord memory, read and write, fixed at both ends; then the
      // extended interrupt; then the end tag.
      var resources: [UInt8] = [0x8A, 0x2B, 0x00, 0x00, 0x0C, 0x01]
      HostedAML.little(0, 8, into: &resources)
      HostedAML.little(device.registers.base, 8, into: &resources)
      HostedAML.little(device.registers.last, 8, into: &resources)
      HostedAML.little(0, 8, into: &resources)
      HostedAML.little(device.registers.byteCount, 8, into: &resources)
      if let line = device.line {
        let flags: UInt8 = 0x01 | (device.trigger == .edge ? 0x02 : 0) | (device.wakeSource ? 0x10 : 0)
        resources.append(contentsOf: [0x89, 0x06, 0x00, flags, 0x01])
        HostedAML.little(UInt64(Self.acpiInterrupt(ofLine: line)), 4, into: &resources)
      }
      resources.append(contentsOf: [0x79, 0x00])
      HostedAML.name("_CRS", into: &body)
      HostedAML.buffer(resources, into: &body)

      // Device properties: `compatible`, most specific first, and the
      // node name the tree gives the device.
      var compatible: [UInt8] = []
      for text in device.compatible { HostedAML.string(text, into: &compatible) }
      var compatibleProperty: [UInt8] = []
      HostedAML.string("compatible", into: &compatibleProperty)
      HostedAML.elements(device.compatible.count, compatible, into: &compatibleProperty)
      var nameProperty: [UInt8] = []
      HostedAML.string("name", into: &nameProperty)
      HostedAML.string(device.name, into: &nameProperty)
      var properties: [UInt8] = []
      HostedAML.elements(2, compatibleProperty, into: &properties)
      HostedAML.elements(2, nameProperty, into: &properties)
      var data: [UInt8] = []
      HostedAML.buffer(
        [
          0x14, 0xD8, 0xFF, 0xDA, 0xBA, 0x6E, 0x8C, 0x4D, 0x8A, 0x91, 0xBC, 0x9B, 0xBF, 0x4A, 0xA3,
          0x01,
        ], into: &data)
      HostedAML.elements(2, properties, into: &data)
      HostedAML.name("_DSD", into: &body)
      HostedAML.elements(2, data, into: &body)
      HostedAML.package([0x5B, 0x82], body, into: &scope)
    }
    guard scope.count <= HostedAML.maximumBytes - 4 else { return nil }
    var definition: [UInt8] = []
    HostedAML.package([0x10], scope, into: &definition)

    var writer = HostedACPIWriter(address: address)
    // The root pointer is filled in when the XSDT's address is known.
    writer.bytes = [UInt8](repeating: 0, count: 36)
    let dsdt = writer.table("DSDT", revision: 2, definition)

    // FADT, revision 6.4: hardware-reduced, PSCI through the hypervisor
    // call, as the tree's `/psci` says.
    var fadt = HostedACPIBody()
    fadt.skip(toTableOffset: 45)
    let profile: UInt8
    switch board.chassis {
    case "desktop": profile = 1
    case "laptop", "convertible": profile = 2
    case "server", "blade": profile = 4
    case "tablet", "handset": profile = 8
    default: profile = 0
    }
    fadt.u8(profile)
    fadt.skip(toTableOffset: 112)
    fadt.u32(1 << 20)
    fadt.skip(toTableOffset: 129)
    fadt.u16(0x3)
    fadt.u8(4)
    fadt.skip(toTableOffset: 140)
    fadt.u64(dsdt)
    fadt.skip(toTableOffset: 276)
    let fadtAt = writer.table("FACP", revision: 6, fadt.bytes)

    // MADT.
    var madt = HostedACPIBody()
    madt.u32(0)
    madt.u32(0)
    let bootFirst = [board.bootCPU] + (0..<cpuCount).filter { $0 != board.bootCPU }
    for index in bootFirst {
      madt.u8(0x0B)
      madt.u8(80)
      madt.u16(0)
      madt.u32(UInt32(index))  // CPU interface number
      madt.u32(UInt32(index))  // processor UID
      madt.u32(1)  // enabled
      madt.u32(0)
      madt.u32(Self.acpiPerformanceInterrupt)
      madt.u64(0)
      madt.u64(0)
      madt.u64(0)
      madt.u64(0)
      madt.u32(0)
      madt.u64(0)
      madt.u64(UInt64(index))  // MPIDR
      madt.u8(clusterOfCPU[index].map { classOfCapacity[topCapacity[$0]] ?? 0 } ?? 0)
      madt.u8(0)
      madt.u16(0)
    }
    madt.u8(0x0C)
    madt.u8(24)
    madt.u16(0)
    madt.u32(0)
    madt.u64(0)
    madt.u32(0)
    madt.u8(3)
    madt.zeros(3)
    let madtAt = writer.table("APIC", revision: 5, madt.bytes)

    // GTDT, revision 3: no memory-mapped frames, the one comparator.
    var gtdt = HostedACPIBody()
    gtdt.u64(.max)
    gtdt.u32(0)
    gtdt.u32(0)
    gtdt.u32(0)
    gtdt.u32(Self.acpiTimerInterrupt)
    gtdt.u32(0)  // level, active high
    gtdt.zeros(16)
    gtdt.u64(.max)
    gtdt.u32(0)
    gtdt.u32(0)
    gtdt.u32(0)
    gtdt.u32(0)
    let gtdtAt = writer.table("GTDT", revision: 3, gtdt.bytes)

    // PPTT: a node's parent is its offset in the table.
    var pptt = HostedACPIBody()
    func node(flags: UInt32, parent: UInt32, processor: UInt32) -> UInt32 {
      let offset = UInt32(36 + pptt.bytes.count)
      pptt.u8(0)
      pptt.u8(20)
      pptt.u16(0)
      pptt.u32(flags)
      pptt.u32(parent)
      pptt.u32(processor)
      pptt.u32(0)
      return offset
    }
    let package = node(flags: 0x01, parent: 0, processor: 0)
    func cores(of range: Range<Int>, under parent: UInt32) {
      var seen = Set<Int>()
      for cpu in range {
        guard let core = core(ofCPU: cpu), seen.insert(core).inserted else { continue }
        let threads = (0..<hardwareThreadCount(ofCore: core)).compactMap {
          self.cpu(ofCore: core, thread: $0)
        }.filter { range.contains($0) }
        if threads.count == 1 {
          _ = node(flags: 0x0A, parent: parent, processor: UInt32(threads[0]))
        } else {
          let coreNode = node(flags: 0x10, parent: parent, processor: 0)
          for thread in threads {
            _ = node(flags: 0x0E, parent: coreNode, processor: UInt32(thread))
          }
        }
      }
    }
    if everyCPUClustered {
      for range in clusterRanges {
        cores(of: range, under: node(flags: 0x10, parent: package, processor: 0))
      }
    } else {
      cores(of: 0..<cpuCount, under: package)
    }
    let ppttAt = writer.table("PPTT", revision: 3, pptt.bytes)

    var children = [fadtAt, madtAt, gtdtAt, ppttAt]

    if let index = board.console, let console {
      let device = board.devices[index]
      var spcr = HostedACPIBody()
      spcr.u8(console.type)
      spcr.zeros(3)
      spcr.u8(0)  // system memory
      spcr.u8(console.width)
      spcr.u8(0)
      spcr.u8(console.access)
      spcr.u64(device.registers.base)
      spcr.u8(device.line == nil ? 0 : 0x08)
      spcr.u8(0)
      spcr.u32(device.line.map { Self.acpiInterrupt(ofLine: $0) } ?? 0)
      spcr.u8(0)  // the rate firmware left
      spcr.u8(0)
      spcr.u8(1)
      spcr.u8(0)
      spcr.u8(2)  // VT-UTF8
      spcr.u8(0)
      spcr.u16(0xFFFF)
      spcr.u16(0xFFFF)
      spcr.zeros(3)
      spcr.u32(0)
      spcr.u8(0)
      spcr.u32(0)
      children.append(writer.table("SPCR", revision: 2, spcr.bytes))
    }

    if !ordered.isEmpty {
      var mcfg = HostedACPIBody()
      mcfg.zeros(8)
      for space in ordered {
        mcfg.u64(space.base)
        mcfg.u16(space.segment)
        mcfg.u8(space.firstBus)
        mcfg.u8(space.lastBus)
        mcfg.u32(0)
      }
      children.append(writer.table("MCFG", revision: 1, mcfg.bytes))
    }

    if let eventTimer {
      // HPET: the block's identity (the low half of its capabilities), its
      // registers in memory, and a 4 KiB page that holds nothing else. No
      // comparator is periodic, so no minimum tick is stated.
      var hpet = HostedACPIBody()
      hpet.u32(UInt32(truncatingIfNeeded: eventTimer.timer.hardware.capabilities))
      hpet.u8(0)  // system memory
      hpet.u8(64)
      hpet.u8(0)
      hpet.u8(0)
      hpet.u64(eventTimer.base)
      hpet.u8(0)
      hpet.u16(0)
      hpet.u8(1)
      children.append(writer.table("HPET", revision: 1, hpet.bytes))
    }

    if let nodes {
      // SRAT, revision 3: a GICC affinity structure a CPU, by its
      // processor UID, and a memory affinity structure a range.
      var srat = HostedACPIBody()
      srat.u32(1)
      srat.u64(0)
      for index in 0..<cpuCount {
        srat.u8(3)
        srat.u8(18)
        srat.u32(UInt32(nodes.nodeOfCPU[index]))
        srat.u32(UInt32(index))
        srat.u32(1)  // enabled
        srat.u32(0)
      }
      for (index, range) in memory.enumerated() {
        srat.u8(1)
        srat.u8(40)
        srat.u32(nodes.nodeOfMemory[index])
        srat.u16(0)
        srat.u64(range.base)
        srat.u64(range.byteCount)
        srat.u32(0)
        srat.u32(1)  // enabled
        srat.u64(0)
      }
      children.append(writer.table("SRAT", revision: 3, srat.bytes))

      // SLIT: the matrix, a row a node.
      var slit = HostedACPIBody()
      slit.u64(UInt64(nodes.topology.nodes.count))
      slit.bytes.append(contentsOf: nodes.topology.distances)
      children.append(writer.table("SLIT", revision: 1, slit.bytes))
    }

    var xsdt = HostedACPIBody()
    for child in children { xsdt.u64(child) }
    let xsdtAt = writer.table("XSDT", revision: 1, xsdt.bytes)

    // The root pointer, revision 2: the first twenty bytes sum to zero, and
    // so do all thirty-six.
    var root: [UInt8] = Array("RSD PTR ".utf8) + [0] + Array("TESSRA".utf8) + [2]
    HostedAML.little(0, 4, into: &root)
    HostedAML.little(36, 4, into: &root)
    HostedAML.little(xsdtAt, 8, into: &root)
    root.append(contentsOf: [0, 0, 0, 0])
    writer.bytes.replaceSubrange(0..<36, with: root)
    writer.bytes[8] = writer.checksum(0..<20)
    writer.bytes[32] = writer.checksum(0..<36)

    guard let extent = HostedFirmwareRange(base: address, byteCount: UInt64(writer.bytes.count)),
      contains(reserved, extent)
    else { return nil }
    return HostedACPITables(address: address, bytes: writer.bytes)
  }
}
