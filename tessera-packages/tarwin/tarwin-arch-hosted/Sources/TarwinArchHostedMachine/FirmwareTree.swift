import KCore

// The hosted machine's firmware tables (Tarwin.md section 5.2, "Tables":
// "device tree (specification 0.4 or later) otherwise"; section 6.6: the
// boot information block carries "the firmware tables (RSDP or device
// tree)"; section 19.1: "the kernel enumerates the firmware-described
// devices"). The hosted machine is described the way a SoC boot chain
// describes a phone: one flattened device tree, written from what the
// machine was given (its CPUs, their idle states, the clusters' operating
// points, the thermal zones, the core topology and the counter firmware
// reports) and from what only a board knows (its memory, its reserved
// ranges and the devices at fixed addresses).
//
// The tree is what a kernel reads at boot, so it is the description and
// nothing else: reading it changes nothing in the machine, and it says
// nothing of what the kernel did since (a frequency in force, a line that
// was enabled).

/// A range of the machine's physical memory, or of something reserved in it.
public struct HostedFirmwareRange: Equatable, Sendable {
  public let base: UInt64
  public let byteCount: UInt64

  /// Nil for an empty range or one that runs past the address space.
  public init?(base: UInt64, byteCount: UInt64) {
    guard byteCount != 0, base.addingReportingOverflow(byteCount - 1).overflow == false else {
      return nil
    }
    self.base = base
    self.byteCount = byteCount
  }

  var last: UInt64 { base + (byteCount - 1) }
}

/// A device at a fixed address, as the board's firmware describes it: the
/// identity a driver is matched by, its registers and its interrupt.
public struct HostedFirmwareDevice: Equatable, Sendable {
  /// The node's name without the unit address (`serial`, `watchdog`).
  public let name: String
  /// Most specific first.
  public let compatible: [String]
  public let registers: HostedFirmwareRange
  /// The wired line the device drives and how; nil for a device that has
  /// none.
  public let line: Int?
  public let trigger: HostedLineTrigger
  /// Firmware says the device can wake the system (section 26.2).
  public let wakeSource: Bool
  /// A device firmware describes but leaves disabled is stated with
  /// `status = "disabled"`.
  public let enabled: Bool
  /// The domain of the board's power controller the device is in, whose
  /// reset line is the device's; nil for a device that is always there.
  public let powerDomain: Int?

  public init(
    name: String, compatible: [String], registers: HostedFirmwareRange, line: Int? = nil,
    trigger: HostedLineTrigger = .level, wakeSource: Bool = false, enabled: Bool = true,
    powerDomain: Int? = nil
  ) {
    self.name = name
    self.compatible = compatible
    self.registers = registers
    self.line = line
    self.trigger = trigger
    self.wakeSource = wakeSource
    self.enabled = enabled
    self.powerDomain = powerDomain
  }
}

/// What a board adds to the machine for its firmware tables.
public struct HostedFirmwareDescription: Sendable {
  public var model: String
  /// The `chassis-type` of the specification (`handset`, `laptop`, ...);
  /// nil for a board that does not say.
  public var chassis: String?
  public var memory: [HostedFirmwareRange]
  /// Memory firmware keeps for itself: the kernel never uses or maps it.
  public var reserved: [HostedFirmwareRange]
  public var devices: [HostedFirmwareDevice]
  /// The index in `devices` of the console, or nil for none.
  public var console: Int?
  /// The seed the boot chain passes on (`rng-seed`); empty for none.
  public var entropySeed: [UInt8]
  /// The CPU the kernel is entered on.
  public var bootCPU: Int
  /// The board's power and reset controller (`PlatformPower.swift`); nil
  /// for a board whose devices are always there.
  public var powerController: HostedFirmwarePowerController?

  public init(
    model: String = "Tessera hosted machine", chassis: String? = nil,
    memory: [HostedFirmwareRange], reserved: [HostedFirmwareRange] = [],
    devices: [HostedFirmwareDevice] = [], console: Int? = nil, entropySeed: [UInt8] = [],
    bootCPU: Int = 0, powerController: HostedFirmwarePowerController? = nil
  ) {
    self.model = model
    self.chassis = chassis
    self.memory = memory
    self.reserved = reserved
    self.devices = devices
    self.console = console
    self.entropySeed = entropySeed
    self.bootCPU = bootCPU
    self.powerController = powerController
  }
}

/// A flattened device tree being written: the structure block and the
/// strings block of format version 17.
struct HostedTreeWriter {
  private(set) var structure: [UInt8] = []
  private var strings: [UInt8] = []
  private var names: [String: UInt32] = [:]
  private(set) var depth = 0

  private mutating func word(_ value: UInt32) {
    structure.append(UInt8(truncatingIfNeeded: value >> 24))
    structure.append(UInt8(truncatingIfNeeded: value >> 16))
    structure.append(UInt8(truncatingIfNeeded: value >> 8))
    structure.append(UInt8(truncatingIfNeeded: value))
  }

  private mutating func pad() {
    while structure.count & 3 != 0 { structure.append(0) }
  }

  mutating func begin(_ name: String) {
    word(1)
    structure.append(contentsOf: name.utf8)
    structure.append(0)
    pad()
    depth += 1
  }

  mutating func end() {
    word(2)
    depth -= 1
  }

  mutating func property(_ name: String, _ value: [UInt8] = []) {
    let offset: UInt32
    if let known = names[name] {
      offset = known
    } else {
      offset = UInt32(strings.count)
      names[name] = offset
      strings.append(contentsOf: name.utf8)
      strings.append(0)
    }
    word(3)
    word(UInt32(value.count))
    word(offset)
    structure.append(contentsOf: value)
    pad()
  }

  static func cells(_ values: [UInt32]) -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(values.count * 4)
    for value in values {
      bytes.append(UInt8(truncatingIfNeeded: value >> 24))
      bytes.append(UInt8(truncatingIfNeeded: value >> 16))
      bytes.append(UInt8(truncatingIfNeeded: value >> 8))
      bytes.append(UInt8(truncatingIfNeeded: value))
    }
    return bytes
  }

  static func pair(_ value: UInt64) -> [UInt32] {
    [UInt32(truncatingIfNeeded: value >> 32), UInt32(truncatingIfNeeded: value)]
  }

  mutating func property(_ name: String, cells values: [UInt32]) {
    property(name, Self.cells(values))
  }

  mutating func property(_ name: String, cell value: UInt32) { property(name, cells: [value]) }

  mutating func property(_ name: String, strings values: [String]) {
    var bytes: [UInt8] = []
    for value in values {
      bytes.append(contentsOf: value.utf8)
      bytes.append(0)
    }
    property(name, bytes)
  }

  mutating func property(_ name: String, string value: String) { property(name, strings: [value]) }

  /// The whole blob: header, an empty memory reservation block (what is
  /// reserved is stated in `/reserved-memory`), structure and strings.
  consuming func finish(bootCPU: UInt32) -> [UInt8] {
    word(9)
    let headerBytes = 40
    let reservationBytes = 16
    let structureAt = headerBytes + reservationBytes
    let stringsAt = structureAt + structure.count
    let total = stringsAt + strings.count
    var blob = Self.cells([
      0xD00D_FEED, UInt32(total), UInt32(structureAt), UInt32(stringsAt), UInt32(headerBytes), 17,
      16, bootCPU, UInt32(strings.count), UInt32(structure.count),
    ])
    blob.reserveCapacity(total)
    blob.append(contentsOf: [UInt8](repeating: 0, count: reservationBytes))
    blob.append(contentsOf: structure)
    blob.append(contentsOf: strings)
    return blob
  }
}

/// An idle state as the tree states it: one node a power state.
private struct HostedTreeIdleState {
  let powerState: UInt32
  let entry: UInt32
  let exit: UInt32
  let wake: UInt32
  let residency: UInt32
  let timerStops: Bool
  let losesContext: Bool
}

private func hexadecimal(_ value: UInt64) -> String { String(value, radix: 16) }

/// Microseconds that are never less than the ticks (nanoseconds) given.
func microseconds(_ ticks: UInt64) -> UInt32? {
  let (sum, overflow) = ticks.addingReportingOverflow(999)
  return UInt32(exactly: overflow ? UInt64.max / 1_000 + 1 : sum / 1_000)
}

/// Whether `text` can be a node name, a compatible string or other text of
/// the tree: printable ASCII, and for a node name only the specification's
/// characters and at most 31 of them.
func isTreeText(_ text: String, nodeName: Bool = false) -> Bool {
  let bytes = text.utf8
  guard !bytes.isEmpty else { return false }
  if nodeName {
    guard bytes.count <= 31 else { return false }
    return bytes.allSatisfy { byte in
      (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A) || byte == 0x2C || byte == 0x2E || byte == 0x5F
        || byte == 0x2B || byte == 0x2D
    }
  }
  return bytes.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
}

/// Sorted by base, or nil when two of the ranges share a byte.
func disjoint(_ ranges: [HostedFirmwareRange]) -> [HostedFirmwareRange]? {
  let sorted = ranges.sorted { $0.base < $1.base }
  for index in sorted.indices.dropFirst() where sorted[index].base <= sorted[index - 1].last {
    return nil
  }
  return sorted
}

/// Whether `range` lies whole inside one of `sorted` (disjoint, ascending).
func contains(_ sorted: [HostedFirmwareRange], _ range: HostedFirmwareRange) -> Bool {
  var low = 0
  var high = sorted.count
  while low < high {
    let middle = (low + high) / 2
    if sorted[middle].last < range.base { low = middle + 1 } else { high = middle }
  }
  return low < sorted.count && sorted[low].base <= range.base && range.last <= sorted[low].last
}

extension HostedMachine {
  /// The phandle of the interrupt controller in every tree the machine
  /// writes; a wired line `n` is its shared interrupt `n`.
  public static var firmwareInterruptControllerHandle: UInt32 { 1 }

  /// The machine's firmware tables: a flattened device tree (format
  /// version 17) of the machine as it is described now, with what `board`
  /// adds. Call it when the clusters, idle states, thermal zones and time
  /// hardware are installed, as a boot chain writes its tree before the
  /// kernel is entered; the tree does not follow later changes.
  ///
  /// The tree has `/chosen`, one `/memory` node a range, `/reserved-memory`,
  /// `/cpus` (each CPU with its `reg`, the index the machine knows it by,
  /// `cpu-idle-states`, `operating-points-v2` and `capacity-dmips-mhz`,
  /// then `idle-states` and `cpu-map`), an `operating-points-v2` table a
  /// cluster, `/psci`, the interrupt controller and the timer,
  /// `/thermal-zones` with their sensor, and the board's devices under
  /// `/soc`.
  ///
  /// On a machine given memory nodes, each CPU and each `/memory` node
  /// has its `numa-node-id`, and `/distance-map` has every pair's distance.
  ///
  /// Nil, when the board cannot be described: no memory; a memory range
  /// that does not lie whole in one memory node's; memory, reserved
  /// or register ranges that overlap among themselves; a reserved range
  /// outside memory or registers inside it; a device with a name or a
  /// compatible string the format cannot hold, or a line the machine does
  /// not have; a console or a boot CPU that is not there; a latency
  /// too long for its property; or a power controller of another machine,
  /// one whose registers overlap something, or a device in a domain the
  /// board's controller lacks.
  ///
  /// A board with a power controller has it under `/soc`
  /// (`tessera,hosted-power-controller`, one cell a domain and a reset
  /// line), and each device in a domain names it in `power-domains` and
  /// `resets`.
  public func firmwareTree(_ board: HostedFirmwareDescription) -> [UInt8]? {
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
        device.compatible.allSatisfy({ isTreeText($0) }),
        device.line.map({ $0 >= 0 && $0 < lineCount }) ?? true
      else { return nil }
    }
    guard let nodes = firmwareNodes(memory: memory) else { return nil }

    // Handles: the controller, then one a CPU, then the rest as they come.
    let controller = Self.firmwareInterruptControllerHandle
    let firstCPUHandle = controller + 1
    var nextHandle = firstCPUHandle + UInt32(cpuCount)

    // Idle states: equal states of different CPUs are one node. The wait
    // every CPU has is not a node; the kernel's table begins with it.
    // A node is a power state of the firmware (`idleFirmware`).
    var idleNodes: [HostedTreeIdleState] = []
    var idleIndex: [UInt32: Int] = [:]
    var idleOfCPU = [[UInt32]](repeating: [], count: cpuCount)
    let firstIdleHandle = nextHandle
    for index in 0..<cpuCount {
      let cpu = cpus[index]
      let (states, powerStates) = cpu.monitor.withLock { (cpu.idle.states, cpu.idle.powerStates) }
      for (position, state) in states.enumerated() {
        let powerState = powerStates[position]
        if powerState == 0 { continue }
        guard let entry = microseconds(state.entryLatency),
          let exit = microseconds(state.exitLatency), let wake = microseconds(state.wakeLatency),
          let residency = microseconds(state.minResidency)
        else { return nil }
        let found: Int
        if let known = idleIndex[powerState] {
          found = known
        } else {
          found = idleNodes.count
          idleIndex[powerState] = found
          idleNodes.append(
            HostedTreeIdleState(
              powerState: powerState, entry: entry, exit: exit, wake: wake, residency: residency,
              timerStops: state.localTimerStops, losesContext: state.losesContext))
        }
        idleOfCPU[index].append(firstIdleHandle + UInt32(found))
      }
    }
    nextHandle += UInt32(idleNodes.count)

    // Clusters: a table each. The tree states one capacity a CPU, for its
    // fastest point, as capacity per megahertz; the cluster whose fastest
    // point does most per hertz has 2^20, so the proportions between
    // clusters survive to a part in a million.
    let clusterCount = self.clusterCount
    let firstTableHandle = nextHandle
    nextHandle += UInt32(clusterCount)
    var points: [[HostedOperatingPoint]] = []
    var latencies: [UInt32] = []
    var clusterRanges: [Range<Int>] = []
    var perHertz: [Double] = []
    for cluster in 0..<clusterCount {
      guard let table = operatingPoints(cluster: cluster), let top = table.last,
        let range = clusterCPUs(cluster),
        let latency = UInt32(exactly: frequencyTransitionLatency(cluster: cluster) ?? 0)
      else { return nil }
      points.append(table)
      latencies.append(latency)
      clusterRanges.append(range)
      perHertz.append(Double(top.capacity) / Double(top.hz))
    }
    let densest = perHertz.max() ?? 1
    let everyCPUClustered = clusterCount != 0 && (0..<cpuCount).allSatisfy { cluster(ofCPU: $0) != nil }

    let zoneCount = thermalZoneCount
    let sensorHandle = nextHandle
    let powerHandle = sensorHandle + 1
    var zones: [HostedThermalZoneDescription] = []
    for zone in 0..<zoneCount {
      guard let description = thermalZone(zone),
        description.trips.allSatisfy({ Int32(exactly: $0.millidegrees) != nil })
      else { return nil }
      zones.append(description)
    }

    var tree = HostedTreeWriter()
    tree.begin("")
    tree.property("#address-cells", cell: 2)
    tree.property("#size-cells", cell: 2)
    tree.property("model", string: board.model)
    tree.property("compatible", string: "tessera,hosted")
    tree.property("interrupt-parent", cell: controller)
    if let chassis = board.chassis { tree.property("chassis-type", string: chassis) }

    tree.begin("chosen")
    if let console = board.console {
      let device = board.devices[console]
      tree.property("stdout-path", string: "/soc/\(device.name)@\(hexadecimal(device.registers.base))")
    }
    if !board.entropySeed.isEmpty { tree.property("rng-seed", board.entropySeed) }
    tree.end()

    for (index, range) in memory.enumerated() {
      tree.begin("memory@\(hexadecimal(range.base))")
      tree.property("device_type", string: "memory")
      tree.property("reg", cells: HostedTreeWriter.pair(range.base) + HostedTreeWriter.pair(range.byteCount))
      if let nodes { tree.property("numa-node-id", cell: nodes.nodeOfMemory[index]) }
      tree.end()
    }

    if let nodes {
      // Every pair, both ways: the distances need not be the same.
      let count = nodes.topology.nodes.count
      var matrix: [UInt32] = []
      matrix.reserveCapacity(count * count * 3)
      for from in 0..<count {
        for to in 0..<count {
          matrix.append(UInt32(from))
          matrix.append(UInt32(to))
          matrix.append(UInt32(nodes.topology.distances[from * count + to]))
        }
      }
      tree.begin("distance-map")
      tree.property("compatible", string: "numa-distance-map-v1")
      tree.property("distance-matrix", cells: matrix)
      tree.end()
    }

    if !reserved.isEmpty {
      tree.begin("reserved-memory")
      tree.property("#address-cells", cell: 2)
      tree.property("#size-cells", cell: 2)
      tree.property("ranges")
      for range in reserved {
        tree.begin("firmware@\(hexadecimal(range.base))")
        tree.property("reg", cells: HostedTreeWriter.pair(range.base) + HostedTreeWriter.pair(range.byteCount))
        tree.property("no-map")
        tree.end()
      }
      tree.end()
    }

    tree.begin("cpus")
    tree.property("#address-cells", cell: 1)
    tree.property("#size-cells", cell: 0)
    for index in 0..<cpuCount {
      tree.begin("cpu@\(hexadecimal(UInt64(index)))")
      tree.property("device_type", string: "cpu")
      tree.property("compatible", string: "tessera,hosted-cpu")
      tree.property("reg", cell: UInt32(index))
      tree.property("enable-method", string: "psci")
      tree.property("phandle", cell: firstCPUHandle + UInt32(index))
      if let nodes { tree.property("numa-node-id", cell: UInt32(nodes.nodeOfCPU[index])) }
      if !idleOfCPU[index].isEmpty { tree.property("cpu-idle-states", cells: idleOfCPU[index]) }
      if let cluster = cluster(ofCPU: index) {
        tree.property("operating-points-v2", cell: firstTableHandle + UInt32(cluster))
        let share = (perHertz[cluster] / densest * 1_048_576).rounded()
        tree.property("capacity-dmips-mhz", cell: UInt32(max(1, share)))
      }
      tree.end()
    }
    if !idleNodes.isEmpty {
      tree.begin("idle-states")
      tree.property("entry-method", string: "psci")
      for (index, state) in idleNodes.enumerated() {
        tree.begin("cpu-sleep-\(index)")
        tree.property("compatible", string: "arm,idle-state")
        tree.property("phandle", cell: firstIdleHandle + UInt32(index))
        // The original PSCI format: a state identifier, and bit 16 for a
        // state that powers the CPU down.
        tree.property("arm,psci-suspend-param", cell: state.powerState)
        tree.property("entry-latency-us", cell: state.entry)
        tree.property("exit-latency-us", cell: state.exit)
        tree.property("wakeup-latency-us", cell: state.wake)
        tree.property("min-residency-us", cell: state.residency)
        if state.timerStops { tree.property("local-timer-stop") }
        tree.end()
      }
      tree.end()
    }
    if everyCPUClustered {
      tree.begin("cpu-map")
      for (cluster, range) in clusterRanges.enumerated() {
        tree.begin("cluster\(cluster)")
        var position = 0
        var seen = Set<Int>()
        for cpu in range {
          guard let core = core(ofCPU: cpu), seen.insert(core).inserted else { continue }
          let threads = (0..<hardwareThreadCount(ofCore: core)).compactMap {
            self.cpu(ofCore: core, thread: $0)
          }.filter { range.contains($0) }
          tree.begin("core\(position)")
          position += 1
          if threads.count == 1 {
            tree.property("cpu", cell: firstCPUHandle + UInt32(threads[0]))
          } else {
            for (thread, sibling) in threads.enumerated() {
              tree.begin("thread\(thread)")
              tree.property("cpu", cell: firstCPUHandle + UInt32(sibling))
              tree.end()
            }
          }
          tree.end()
        }
        tree.end()
      }
      tree.end()
    }
    tree.end()

    for cluster in 0..<clusterCount {
      tree.begin("opp-table-\(cluster)")
      tree.property("compatible", string: "operating-points-v2")
      tree.property("opp-shared")
      tree.property("phandle", cell: firstTableHandle + UInt32(cluster))
      for point in points[cluster] {
        tree.begin("opp-\(point.hz)")
        tree.property("opp-hz", cells: HostedTreeWriter.pair(point.hz))
        tree.property("opp-microwatt", cell: point.powerMicrowatts)
        tree.property("clock-latency-ns", cell: latencies[cluster])
        tree.end()
      }
      tree.end()
    }

    tree.begin("psci")
    tree.property("compatible", strings: ["arm,psci-1.0", "arm,psci-0.2"])
    tree.property("method", string: "hvc")
    tree.end()

    // The hosted controller has no register window (the kernel reaches it
    // through the port); what the tree states of it is how its interrupts
    // are named, which is the GICv3 binding's three cells.
    tree.begin("interrupt-controller")
    tree.property("compatible", strings: ["tessera,hosted-interrupt-controller", "arm,gic-v3"])
    tree.property("interrupt-controller")
    tree.property("#interrupt-cells", cell: 3)
    tree.property("phandle", cell: controller)
    tree.end()

    // The per-CPU deadline comparator: private interrupt 0, a level.
    tree.begin("timer")
    tree.property("compatible", string: "arm,armv8-timer")
    tree.property("interrupts", cells: [1, UInt32(Self.timerVector - 16), 4])
    if let frequency = advertisedCounterFrequency, let stated = UInt32(exactly: frequency) {
      tree.property("clock-frequency", cell: stated)
    }
    tree.end()

    if !zones.isEmpty {
      tree.begin("thermal-sensor")
      tree.property("compatible", string: "tessera,hosted-thermal")
      tree.property("#thermal-sensor-cells", cell: 1)
      tree.property("phandle", cell: sensorHandle)
      tree.end()

      tree.begin("thermal-zones")
      for (index, zone) in zones.enumerated() {
        tree.begin(zone.role == .skin ? "skin\(index)-thermal" : "platform\(index)-thermal")
        tree.property("polling-delay", cell: zone.pollingMilliseconds)
        tree.property("polling-delay-passive", cell: zone.pollingMilliseconds)
        tree.property("thermal-sensors", cells: [sensorHandle, UInt32(index)])
        tree.begin("trips")
        for (position, trip) in zone.trips.enumerated() {
          tree.begin("trip\(position)")
          tree.property("temperature", cell: UInt32(bitPattern: Int32(trip.millidegrees)))
          tree.property("hysteresis", cell: 0)
          let kind: String
          switch trip.kind {
          case .active: kind = "active"
          case .passive: kind = "passive"
          case .hot: kind = "hot"
          case .critical: kind = "critical"
          }
          tree.property("type", string: kind)
          tree.end()
        }
        tree.end()
        tree.end()
      }
      tree.end()
    }

    if !board.devices.isEmpty || board.powerController != nil {
      tree.begin("soc")
      tree.property("compatible", string: "simple-bus")
      tree.property("#address-cells", cell: 2)
      tree.property("#size-cells", cell: 2)
      tree.property("ranges")
      for device in board.devices {
        tree.begin("\(device.name)@\(hexadecimal(device.registers.base))")
        tree.property("compatible", strings: device.compatible)
        tree.property(
          "reg",
          cells: HostedTreeWriter.pair(device.registers.base)
            + HostedTreeWriter.pair(device.registers.byteCount))
        if let line = device.line {
          tree.property("interrupts", cells: [0, UInt32(line), device.trigger == .edge ? 1 : 4])
        }
        if device.wakeSource { tree.property("wakeup-source") }
        if let domain = device.powerDomain {
          tree.property("power-domains", cells: [powerHandle, UInt32(domain)])
          tree.property("resets", cells: [powerHandle, UInt32(domain)])
        }
        tree.property("status", string: device.enabled ? "okay" : "disabled")
        tree.end()
      }
      if let power = board.powerController {
        tree.begin("power-controller@\(hexadecimal(power.base))")
        tree.property("compatible", string: "tessera,hosted-power-controller")
        tree.property(
          "reg",
          cells: HostedTreeWriter.pair(power.base)
            + HostedTreeWriter.pair(power.controller.registerBytes))
        tree.property("#power-domain-cells", cell: 1)
        tree.property("#reset-cells", cell: 1)
        tree.property("phandle", cell: powerHandle)
        tree.end()
      }
      tree.end()
    }
    tree.end()
    return tree.finish(bootCPU: UInt32(board.bootCPU))
  }
}
