import KCore
import TarwinPower
import TarwinPowerFirmware
import TarwinSched
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// What a decode produced, copied out of the pinned storage.
private struct Decoded {
  var tables: DeviceTreeIdleTables
  var states: [CPUIdleState]
  var ranges: [CPUIdleRange]

  func table(cpu: Int) -> [CPUIdleState] {
    Array(states[ranges[cpu].start..<ranges[cpu].start + ranges[cpu].count])
  }
}

private func decode(
  _ root: TreeNode, firmware: DeviceTreeIdleFirmware, hardwareIDs: [UInt64], nodeCapacity: Int = 16,
  stateCapacity: Int = 64
) -> Result<Decoded, DeviceTreeIdleFailure> {
  let blob = flatten(root)
  let nodes = UnsafeMutableBufferPointer<DeviceTreeIdleNode>.allocate(capacity: nodeCapacity)
  nodes.initialize(repeating: DeviceTreeIdleNode())
  let states = UnsafeMutableBufferPointer<CPUIdleState>.allocate(capacity: stateCapacity)
  let ranges = UnsafeMutableBufferPointer<CPUIdleRange>.allocate(capacity: hardwareIDs.count)
  defer {
    nodes.deallocate()
    states.deallocate()
    ranges.deallocate()
  }
  return hardwareIDs.withUnsafeBufferPointer { ids in
    deviceTreeIdleStates(
      blob, firmware: firmware, hardwareIDs: ids, nodes: nodes, states: states, ranges: ranges
    ).map {
      Decoded(
        tables: $0, states: Array(states[0..<$0.stateCount]),
        ranges: Array(ranges[0..<$0.cpuCount]))
    }
  }
}

private func idleNode(
  _ name: String, handle: UInt32, parameter: UInt32, entry: UInt32, exit: UInt32,
  residency: UInt32, timerStops: Bool = false, wakeup: UInt32? = nil,
  compatible: String = "arm,idle-state", parameterName: String = "arm,psci-suspend-param",
  status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("compatible", .text(compatible)),
    (parameterName, .cells([parameter])),
    ("entry-latency-us", .cells([entry])),
    ("exit-latency-us", .cells([exit])),
    ("min-residency-us", .cells([residency])),
    ("phandle", .cells([handle])),
  ]
  if timerStops { properties.append(("local-timer-stop", .empty)) }
  if let wakeup { properties.append(("wakeup-latency-us", .cells([wakeup]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func cpuNode(
  _ id: UInt64, cells: Int = 2, idle: [UInt32]? = nil, status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("device_type", .text("cpu")),
    ("reg", .cells(cells == 2 ? [UInt32(id >> 32), UInt32(id & 0xffff_ffff)] : [UInt32(id)])),
  ]
  if let idle { properties.append(("cpu-idle-states", .cells(idle))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode("cpu@\(String(id, radix: 16))", properties)
}

private func machine(
  cpus: [TreeNode], idle: [TreeNode], method: String? = "psci", cells: UInt32 = 2
) -> TreeNode {
  var idleProperties: [(String, TreeNode.Value)] = []
  if let method { idleProperties.append(("entry-method", .text(method))) }
  return TreeNode(
    "",
    [("#address-cells", .cells([2])), ("#size-cells", .cells([2]))],
    [
      TreeNode("memory@80000000", [("device_type", .text("memory"))]),
      TreeNode(
        "cpus", [("#address-cells", .cells([cells])), ("#size-cells", .cells([0]))],
        cpus + [
          TreeNode("cpu-map", [], [TreeNode("cluster0", [], [TreeNode("core0")])]),
          TreeNode("idle-states", idleProperties, idle),
        ]),
      TreeNode("psci", [("compatible", .text("arm,psci-1.0")), ("method", .text("smc"))]),
    ])
}

final class DeviceTreeIdleStateTests: XCTestCase {
  // A phone: four efficiency cores with a retention and a power-down state,
  // four performance cores with their own power-down state.
  private let littleSleep: UInt32 = 0x0000_0002
  private let littleOff: UInt32 = 0x4000_0003
  private let bigOff: UInt32 = 0x4000_0004

  private func phone() -> TreeNode {
    machine(
      cpus: (0..<4).map { cpuNode(UInt64($0), idle: [1, 2]) }
        + (0..<4).map { cpuNode(0x100 + UInt64($0), idle: [3]) },
      idle: [
        idleNode("little-sleep", handle: 1, parameter: littleSleep, entry: 40, exit: 60,
          residency: 500),
        idleNode("little-off", handle: 2, parameter: littleOff, entry: 300, exit: 700,
          residency: 5_000, timerStops: true),
        idleNode("big-off", handle: 3, parameter: bigOff, entry: 200, exit: 400,
          residency: 3_000, timerStops: true, wakeup: 450),
      ])
  }

  private let phoneIDs: [UInt64] = [0, 1, 2, 3, 0x100, 0x101, 0x102, 0x103]

  func testEveryCPUGetsTheWaitThenItsStatesInFirmwareOrder() throws {
    let decoded = try decode(phone(), firmware: .psci(extendedStateID: true), hardwareIDs: phoneIDs)
      .get()
    XCTAssertEqual(decoded.tables.cpuCount, 8)
    XCTAssertEqual(decoded.tables.nodeCount, 3)
    for cpu in 0..<4 {
      XCTAssertEqual(
        decoded.table(cpu: cpu).map(\.entry),
        [.architectural, .firmwareCall(littleSleep), .firmwareCall(littleOff)])
    }
    for cpu in 4..<8 {
      XCTAssertEqual(
        decoded.table(cpu: cpu).map(\.entry), [.architectural, .firmwareCall(bigOff)])
    }
  }

  func testAStateCarriesWhatItsNodeSays() throws {
    let decoded = try decode(phone(), firmware: .psci(extendedStateID: true), hardwareIDs: phoneIDs)
      .get()
    let sleep = decoded.table(cpu: 0)[1]
    // The node's values are the same ones the direct initializer takes.
    XCTAssertEqual(
      sleep,
      CPUIdleState(
        deviceTree: .firmwareCall(littleSleep), entryLatencyUS: 40, exitLatencyUS: 60,
        minResidencyUS: 500, localTimerStops: false,
        losesContext: psciSuspendLosesContext(powerState: littleSleep, extendedFormat: true)))
    XCTAssertFalse(sleep.losesContext)
    let off = decoded.table(cpu: 0)[2]
    XCTAssertTrue(off.losesContext)
    XCTAssertTrue(off.localTimerStops)
    // `wakeup-latency-us` replaces entry plus exit.
    let big = decoded.table(cpu: 4)[1]
    XCTAssertEqual(
      big,
      CPUIdleState(
        deviceTree: .firmwareCall(bigOff), entryLatencyUS: 200, exitLatencyUS: 400,
        minResidencyUS: 3_000, wakeupLatencyUS: 450, localTimerStops: true, losesContext: true))
  }

  func testCPUsWithTheSameStatesShareOneSlice() throws {
    let decoded = try decode(phone(), firmware: .psci(extendedStateID: true), hardwareIDs: phoneIDs)
      .get()
    XCTAssertEqual(Set(decoded.ranges[0..<4].map(\.start)).count, 1)
    XCTAssertEqual(Set(decoded.ranges[4..<8].map(\.start)).count, 1)
    XCTAssertNotEqual(decoded.ranges[0].start, decoded.ranges[4].start)
    XCTAssertEqual(decoded.tables.stateCount, 3 + 2)
  }

  func testTheOriginalStateFormatPutsThePowerDownBitElsewhere() throws {
    // 0x0001_0000 is power-down in the original format and retention in the
    // extended one; bit 30 the other way round.
    let tree = machine(
      cpus: [cpuNode(0, idle: [1, 2])],
      idle: [
        idleNode("a", handle: 1, parameter: 0x0001_0000, entry: 1, exit: 1, residency: 1),
        idleNode("b", handle: 2, parameter: 0x4000_0000, entry: 1, exit: 1, residency: 1),
      ])
    let original = try decode(tree, firmware: .psci(extendedStateID: false), hardwareIDs: [0]).get()
    XCTAssertEqual(original.table(cpu: 0).map(\.losesContext), [false, true, false])
    let extended = try decode(tree, firmware: .psci(extendedStateID: true), hardwareIDs: [0]).get()
    XCTAssertEqual(extended.table(cpu: 0).map(\.losesContext), [false, false, true])
  }

  func testRISCVStatesUseTheSBISuspendType() throws {
    let tree = machine(
      cpus: [cpuNode(0, cells: 1, idle: [7, 8]), cpuNode(1, cells: 1, idle: [7, 8])],
      idle: [
        idleNode("ret", handle: 7, parameter: 0x1000_0000, entry: 10, exit: 20, residency: 100,
          compatible: "riscv,idle-state", parameterName: "riscv,sbi-suspend-param"),
        idleNode("nonret", handle: 8, parameter: 0x9000_0000, entry: 250, exit: 500,
          residency: 950, timerStops: true, compatible: "riscv,idle-state",
          parameterName: "riscv,sbi-suspend-param"),
      ], method: nil, cells: 1)
    let decoded = try decode(tree, firmware: .sbi, hardwareIDs: [0, 1]).get()
    XCTAssertEqual(
      decoded.table(cpu: 1).map(\.entry),
      [.architectural, .firmwareCall(0x1000_0000), .firmwareCall(0x9000_0000)])
    XCTAssertEqual(decoded.table(cpu: 1).map(\.losesContext), [false, false, true])
    // The Arm reading of the same tree finds no Arm states and no parameter.
    XCTAssertEqual(
      decode(tree, firmware: .psci(extendedStateID: true), hardwareIDs: [0, 1]).failure,
      .unknownState)
  }

  func testACPUWithoutIdleStatesHasOnlyTheWait() throws {
    let tree = machine(
      cpus: [cpuNode(0, idle: [1]), cpuNode(1)],
      idle: [idleNode("s", handle: 1, parameter: 1, entry: 1, exit: 1, residency: 1)])
    let decoded = try decode(tree, firmware: .psci(extendedStateID: true), hardwareIDs: [0, 1])
      .get()
    XCTAssertEqual(decoded.table(cpu: 1), [.architectural])
    XCTAssertEqual(decoded.table(cpu: 0).count, 2)
  }

  func testATreeWithoutIdleStatesGivesEveryCPUTheWait() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "cpus", [("#address-cells", .cells([1])), ("#size-cells", .cells([0]))],
          [cpuNode(0, cells: 1), cpuNode(1, cells: 1)])
      ])
    let decoded = try decode(tree, firmware: .sbi, hardwareIDs: [0, 1]).get()
    XCTAssertEqual(decoded.tables.stateCount, 1)
    XCTAssertEqual(decoded.tables.nodeCount, 0)
    XCTAssertEqual(decoded.table(cpu: 0), [.architectural])
    XCTAssertEqual(decoded.ranges[0], decoded.ranges[1])
  }

  func testADisabledStateIsNoState() throws {
    let tree = machine(
      cpus: [cpuNode(0, idle: [1, 2])],
      idle: [
        idleNode("a", handle: 1, parameter: 1, entry: 1, exit: 1, residency: 1,
          status: "disabled"),
        idleNode("b", handle: 2, parameter: 2, entry: 1, exit: 1, residency: 1),
      ])
    let decoded = try decode(tree, firmware: .psci(extendedStateID: true), hardwareIDs: [0]).get()
    XCTAssertEqual(decoded.table(cpu: 0).map(\.entry), [.architectural, .firmwareCall(2)])
    XCTAssertEqual(decoded.tables.nodeCount, 2)
  }

  func testCPUsTheKernelDoesNotRunArePassedOver() throws {
    // The kernel runs the second and fourth enabled CPUs; one node is
    // disabled in the tree.
    let tree = machine(
      cpus: [
        cpuNode(0, idle: [1]), cpuNode(1, idle: [2]), cpuNode(2, idle: [1], status: "disabled"),
        cpuNode(3, idle: [1]), cpuNode(4, idle: [1, 2]),
      ],
      idle: [
        idleNode("a", handle: 1, parameter: 1, entry: 1, exit: 1, residency: 1),
        idleNode("b", handle: 2, parameter: 2, entry: 1, exit: 1, residency: 1),
      ])
    let decoded = try decode(tree, firmware: .psci(extendedStateID: true), hardwareIDs: [1, 4])
      .get()
    XCTAssertEqual(decoded.table(cpu: 0).map(\.entry), [.architectural, .firmwareCall(2)])
    XCTAssertEqual(
      decoded.table(cpu: 1).map(\.entry),
      [.architectural, .firmwareCall(1), .firmwareCall(2)])
  }

  func testAKernelCPUWithoutANodeOrOutOfOrderIsRefused() {
    let idle = [idleNode("a", handle: 1, parameter: 1, entry: 1, exit: 1, residency: 1)]
    let tree = machine(cpus: [cpuNode(0, idle: [1]), cpuNode(1, idle: [1])], idle: idle)
    let firmware = DeviceTreeIdleFirmware.psci(extendedStateID: true)
    XCTAssertEqual(decode(tree, firmware: firmware, hardwareIDs: [0, 1, 2]).failure, .processors)
    XCTAssertEqual(decode(tree, firmware: firmware, hardwareIDs: [1, 0]).failure, .processors)
    let disabled = machine(
      cpus: [cpuNode(0, idle: [1]), cpuNode(1, idle: [1], status: "disabled")], idle: idle)
    XCTAssertEqual(decode(disabled, firmware: firmware, hardwareIDs: [0, 1]).failure, .processors)
  }

  func testMalformedFirmwareIsRefusedNotGuessed() {
    let firmware = DeviceTreeIdleFirmware.psci(extendedStateID: true)
    let good = idleNode("a", handle: 1, parameter: 1, entry: 1, exit: 1, residency: 1)

    // A handle that names no idle state.
    XCTAssertEqual(
      decode(machine(cpus: [cpuNode(0, idle: [9])], idle: [good]), firmware: firmware,
        hardwareIDs: [0]).failure, .unknownState)
    // A state without one of its required times.
    var incomplete = good
    incomplete.properties.removeAll { $0.0 == "min-residency-us" }
    XCTAssertEqual(
      decode(machine(cpus: [cpuNode(0, idle: [1])], idle: [incomplete]), firmware: firmware,
        hardwareIDs: [0]).failure, .malformedState)
    // A time that is not one cell.
    var wide = good
    wide.properties.removeAll { $0.0 == "exit-latency-us" }
    wide.properties.append(("exit-latency-us", .cells([0, 1])))
    XCTAssertEqual(
      decode(machine(cpus: [cpuNode(0, idle: [1])], idle: [wide]), firmware: firmware,
        hardwareIDs: [0]).failure, .malformedState)
    // Two nodes with one handle.
    XCTAssertEqual(
      decode(
        machine(
          cpus: [cpuNode(0, idle: [1])],
          idle: [good, idleNode("b", handle: 1, parameter: 2, entry: 1, exit: 1, residency: 1)]),
        firmware: firmware, hardwareIDs: [0]
      ).failure, .malformedState)
    // An entry method that is not PSCI, or none.
    XCTAssertEqual(
      decode(machine(cpus: [cpuNode(0, idle: [1])], idle: [good], method: "vendor,smc"),
        firmware: firmware, hardwareIDs: [0]).failure, .entryMethod)
    XCTAssertEqual(
      decode(machine(cpus: [cpuNode(0, idle: [1])], idle: [good], method: nil),
        firmware: firmware, hardwareIDs: [0]).failure, .entryMethod)
    // The same state listed twice for one CPU cannot be told apart at entry.
    XCTAssertEqual(
      decode(machine(cpus: [cpuNode(0, idle: [1, 1])], idle: [good]), firmware: firmware,
        hardwareIDs: [0]).failure, .invalidTable)
    // A first state that stops the timer leaves nothing a CPU can always enter
    // only if it replaces the wait; behind the wait it is accepted.
    XCTAssertNotNil(
      try? decode(
        machine(
          cpus: [cpuNode(0, idle: [1])],
          idle: [
            idleNode("a", handle: 1, parameter: 1, entry: 1, exit: 1, residency: 1,
              timerStops: true)
          ]), firmware: firmware, hardwareIDs: [0]
      ).get())
  }

  func testATruncatedOrForeignBlobIsRefused() {
    let firmware = DeviceTreeIdleFirmware.psci(extendedStateID: true)
    var blob = flatten(phone())
    let nodes = UnsafeMutableBufferPointer<DeviceTreeIdleNode>.allocate(capacity: 8)
    nodes.initialize(repeating: DeviceTreeIdleNode())
    let states = UnsafeMutableBufferPointer<CPUIdleState>.allocate(capacity: 32)
    let ranges = UnsafeMutableBufferPointer<CPUIdleRange>.allocate(capacity: 8)
    defer {
      nodes.deallocate()
      states.deallocate()
      ranges.deallocate()
    }
    func run(_ blob: TreeBlob) -> DeviceTreeIdleFailure? {
      phoneIDs.withUnsafeBufferPointer {
        deviceTreeIdleStates(
          blob, firmware: firmware, hardwareIDs: $0, nodes: nodes, states: states, ranges: ranges
        ).failure
      }
    }
    XCTAssertNil(run(blob))
    // Every truncation of the blob is refused, never read past.
    for length in stride(from: 0, to: blob.bytes.count, by: 7) {
      XCTAssertEqual(run(TreeBlob(bytes: Array(blob.bytes[0..<length]))), .malformedTree)
    }
    blob.bytes[0] ^= 0xff
    XCTAssertEqual(run(blob), .malformedTree)
    // A tree with no /cpus.
    XCTAssertEqual(run(flatten(TreeNode("", [], [TreeNode("soc")]))), .malformedTree)
  }

  func testStorageTooSmallIsRefused() {
    let firmware = DeviceTreeIdleFirmware.psci(extendedStateID: true)
    XCTAssertEqual(
      decode(phone(), firmware: firmware, hardwareIDs: phoneIDs, nodeCapacity: 2).failure,
      .capacity)
    XCTAssertEqual(
      decode(phone(), firmware: firmware, hardwareIDs: phoneIDs, stateCapacity: 4).failure,
      .capacity)
    XCTAssertNotNil(
      try? decode(phone(), firmware: firmware, hardwareIDs: phoneIDs, nodeCapacity: 3,
        stateCapacity: 5).get())
  }

  /// The decoded tables are what the rest of the kernel takes: a valid
  /// `CPUIdleStateSet`, the suspend state, and the scheduler's own governor.
  func testTheDecodedTablesDriveSuspendAndTheIdleGovernor() throws {
    let decoded = try decode(phone(), firmware: .psci(extendedStateID: true), hardwareIDs: phoneIDs)
      .get()
    decoded.states.withUnsafeBufferPointer { states in
      decoded.ranges.withUnsafeBufferPointer { ranges in
        guard let set = CPUIdleStateSet(states: states, ranges: ranges) else {
          return XCTFail("decoded tables refused")
        }
        XCTAssertEqual(set.cpuCount, 8)
        XCTAssertEqual(set.widestCount, 3)
        let everything = IdleCapabilities(wakesWithoutLocalTimer: true, restoresContext: true)
        let nothing = IdleCapabilities(wakesWithoutLocalTimer: false, restoresContext: false)
        // With save/restore and an outside timer a suspended CPU is powered
        // down; without them it stays in the deepest state it returns from.
        XCTAssertEqual(set.suspendState(cpu: 0, capabilities: everything), 2)
        XCTAssertEqual(set.suspendState(cpu: 0, capabilities: nothing), 1)
        XCTAssertEqual(set.suspendState(cpu: 4, capabilities: everything), 1)
        XCTAssertEqual(set.suspendState(cpu: 4, capabilities: nothing), 0)

        var scratch = [IdleState](
          repeating: IdleState(power: 0, entryLatency: 0, exitLatency: 0, targetResidency: 0),
          count: 3)
        scratch.withUnsafeMutableBufferPointer { scratch in
          let count = set.schedulerStates(cpu: 0, capabilities: everything, into: scratch)
          XCTAssertEqual(count, 3)
          let offered = UnsafeBufferPointer(rebasing: scratch[0..<count])
          // A long idle with no latency limit reaches the power-down node; a
          // short one stays in the wait.
          let long = selectIdleState(
            offered, predictedIdleNS: 50_000_000, wakeLatencyToleranceNS: .max)
          let short = selectIdleState(
            offered, predictedIdleNS: 1_000, wakeLatencyToleranceNS: .max)
          XCTAssertEqual(
            long.flatMap { set.state(cpu: 0, index: $0) }?.entry, .firmwareCall(littleOff))
          XCTAssertEqual(short.flatMap { set.state(cpu: 0, index: $0) }?.entry, .architectural)
        }
      }
    }
  }

  /// Decoding reads the tree twice whatever the number of CPUs, and a CPU
  /// costs its own table: 4,096 CPUs take about 256 times as long as 16.
  func testDecodeScalesWithTheTreeNotWithCPUsSquared() throws {
    func tree(cpus: Int) -> (TreeNode, [UInt64]) {
      let ids = (0..<cpus).map(UInt64.init)
      return (
        machine(
          cpus: ids.map { cpuNode($0, idle: $0 % 2 == 0 ? [1, 2] : [3]) },
          idle: [
            idleNode("a", handle: 1, parameter: 1, entry: 1, exit: 1, residency: 1),
            idleNode("b", handle: 2, parameter: 0x4000_0002, entry: 9, exit: 9, residency: 90),
            idleNode("c", handle: 3, parameter: 0x4000_0003, entry: 9, exit: 9, residency: 90),
          ]), ids
      )
    }
    func nanosecondsPerCPU(_ cpus: Int) throws -> Double {
      let (root, ids) = tree(cpus: cpus)
      let blob = flatten(root)
      let nodes = UnsafeMutableBufferPointer<DeviceTreeIdleNode>.allocate(capacity: 8)
      nodes.initialize(repeating: DeviceTreeIdleNode())
      let states = UnsafeMutableBufferPointer<CPUIdleState>.allocate(capacity: 16)
      let ranges = UnsafeMutableBufferPointer<CPUIdleRange>.allocate(capacity: cpus)
      defer {
        nodes.deallocate()
        states.deallocate()
        ranges.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = ids.withUnsafeBufferPointer {
          deviceTreeIdleStates(
            blob, firmware: .psci(extendedStateID: true), hardwareIDs: $0, nodes: nodes,
            states: states, ranges: ranges)
        }
        clock_gettime(CLOCK_MONOTONIC, &end)
        let tables = try result.get()
        XCTAssertEqual(tables.cpuCount, cpus)
        // Two distinct tables however many CPUs share them.
        XCTAssertEqual(tables.stateCount, 3 + 2)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(cpus))
      }
      return best
    }
    let small = try nanosecondsPerCPU(16)
    let large = try nanosecondsPerCPU(4_096)
    print("devicetree idle states: \(small) ns/CPU at 16, \(large) ns/CPU at 4,096")
    // Per-CPU cost does not grow with the number of CPUs (a wide margin for
    // a shared machine; a quadratic decode would be 256 times slower).
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}

extension Result {
  var failure: Failure? {
    if case .failure(let failure) = self { return failure }
    return nil
  }
}
