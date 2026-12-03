import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Memory nodes (section 32, "NUMA nodes"; section 5.2, the firmware
/// tables): which node a CPU and an address are in, what an access costs,
/// and what the tree and the ACPI tables say of it.
final class MemoryNodeTests: XCTestCase {
  private let gibibyte: UInt64 = 1 << 30
  private let tablesAt: UInt64 = 0x8000_0000

  private func range(_ base: UInt64, _ bytes: UInt64) throws -> HostedFirmwareRange {
    try XCTUnwrap(HostedFirmwareRange(base: base, byteCount: bytes))
  }

  /// Two nodes of two CPUs with memory, and a third of memory alone that
  /// the second cannot reach. The distances differ by direction.
  private func topology() throws -> HostedMemoryNodeTopology {
    let unreachable = HostedMemoryNodeTopology.unreachable
    return try XCTUnwrap(
      HostedMemoryNodeTopology(
        nodes: [
          HostedMemoryNode(
            cpus: [0, 3],
            memory: [try range(0x8000_0000, 2 * gibibyte), try range(0x2_0000_0000, gibibyte)]),
          HostedMemoryNode(cpus: [1, 2], memory: [try range(0x1_0000_0000, 4 * gibibyte)]),
          HostedMemoryNode(cpus: [], memory: [try range(0x10_0000_0000, gibibyte)]),
        ],
        distances: [[10, 20, 40], [21, 10, unreachable], [40, 17, 10]]))
  }

  private func machine() throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4, lineCount: 16))
    XCTAssertTrue(machine.installMemoryNodes(try topology()))
    return machine
  }

  private func board(_ memory: [HostedFirmwareRange]) throws -> HostedFirmwareDescription {
    HostedFirmwareDescription(
      model: "Hosted server", chassis: "server", memory: memory,
      reserved: [try range(tablesAt, 1 << 20)], devices: [], bootCPU: 0)
  }

  func testATopologyThatCannotBeAMachinesIsRefused() throws {
    let one = HostedMemoryNode(cpus: [0], memory: [try range(0x1000, 0x1000)])
    let two = HostedMemoryNode(cpus: [1], memory: [try range(0x2000, 0x1000)])
    XCTAssertNotNil(HostedMemoryNodeTopology(nodes: [one, two], distances: [[10, 20], [20, 10]]))
    XCTAssertNil(HostedMemoryNodeTopology(nodes: [], distances: []))
    // A matrix of the wrong shape.
    XCTAssertNil(HostedMemoryNodeTopology(nodes: [one, two], distances: [[10, 20]]))
    XCTAssertNil(HostedMemoryNodeTopology(nodes: [one, two], distances: [[10, 20], [20]]))
    // A node is at the local distance from itself and no other is.
    XCTAssertNil(HostedMemoryNodeTopology(nodes: [one, two], distances: [[11, 20], [20, 10]]))
    XCTAssertNil(HostedMemoryNodeTopology(nodes: [one, two], distances: [[10, 10], [20, 10]]))
    XCTAssertNil(HostedMemoryNodeTopology(nodes: [one, two], distances: [[10, 20], [9, 10]]))
    // A CPU is in one node; memory is in one node.
    let alsoZero = HostedMemoryNode(cpus: [0], memory: [])
    XCTAssertNil(HostedMemoryNodeTopology(nodes: [one, alsoZero]))
    XCTAssertNil(HostedMemoryNodeTopology(nodes: [HostedMemoryNode(cpus: [-1], memory: [])]))
    let overlapping = HostedMemoryNode(cpus: [1], memory: [try range(0x1800, 0x1000)])
    XCTAssertNil(HostedMemoryNodeTopology(nodes: [one, overlapping]))
    let twice = HostedMemoryNode(cpus: [], memory: [try range(0x1000, 0x800), try range(0x17FF, 1)])
    XCTAssertNil(HostedMemoryNodeTopology(nodes: [twice]))
  }

  func testAMachineHasAsManyNodesAsTheLimitAndNoMore() throws {
    func nodes(_ count: Int) throws -> [HostedMemoryNode] {
      try (0..<count).map {
        HostedMemoryNode(cpus: [$0], memory: [try range(UInt64($0 + 1) << 32, 1 << 32)])
      }
    }
    let limit = HostedMemoryNodeTopology.maximumNodeCount
    let most = try XCTUnwrap(HostedMemoryNodeTopology(nodes: try nodes(limit)))
    XCTAssertNil(HostedMemoryNodeTopology(nodes: try nodes(limit + 1)))
    let machine = try XCTUnwrap(HostedMachine(cpuCount: limit, lineCount: 0))
    XCTAssertTrue(machine.installMemoryNodes(most))
    XCTAssertEqual(machine.memoryNodeCount, limit)
    for node in 0..<limit {
      XCTAssertEqual(machine.memoryNode(ofCPU: node), node)
      XCTAssertEqual(machine.memoryNode(ofAddress: UInt64(node + 1) << 32 + 0xFFF), node)
    }
  }

  func testTheNodesHoldEveryCPUOfTheMachineAndAreSaidOnce() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4, lineCount: 0))
    let memory = [try range(0x1000, 0x1000)]
    // CPU 3 is in no node; CPU 4 is not the machine's.
    let short = try XCTUnwrap(
      HostedMemoryNodeTopology(nodes: [HostedMemoryNode(cpus: [0, 1, 2], memory: memory)]))
    let long = try XCTUnwrap(
      HostedMemoryNodeTopology(nodes: [HostedMemoryNode(cpus: [0, 1, 2, 3, 4], memory: memory)]))
    XCTAssertFalse(machine.installMemoryNodes(short))
    XCTAssertFalse(machine.installMemoryNodes(long))
    XCTAssertNil(machine.memoryNodeTopology)

    let given = try topology()
    XCTAssertTrue(machine.installMemoryNodes(given))
    let other = try XCTUnwrap(
      HostedMemoryNodeTopology(nodes: [HostedMemoryNode(cpus: [0, 1, 2, 3], memory: memory)]))
    XCTAssertFalse(machine.installMemoryNodes(other))
    XCTAssertEqual(machine.memoryNodeTopology, given)
  }

  func testAMachineNeverGivenNodesIsOneNodeHoldingEverything() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, lineCount: 0))
    XCTAssertEqual(machine.memoryNodeCount, 1)
    XCTAssertEqual(machine.memoryNode(ofCPU: 1), 0)
    XCTAssertNil(machine.memoryNode(ofCPU: 2))
    XCTAssertEqual(machine.memoryNode(ofAddress: 0xDEAD_0000), 0)
    XCTAssertEqual(machine.memoryNodeDistance(from: 0, to: 0), HostedMemoryNodeTopology.localDistance)
    XCTAssertNil(machine.memoryNodeDistance(from: 0, to: 1))
    let distance = machine.run(cpu: 1) { machine.touchMemory(at: 0xDEAD_0000) }
    XCTAssertEqual(distance, HostedMemoryNodeTopology.localDistance)
    XCTAssertEqual(machine.memoryAccessCounts(cpu: 1)?.local, 1)
    XCTAssertEqual(machine.memoryAccessCounts(cpu: 1)?.remote, 0)
  }

  func testACPUAndAnAddressAreEachInOneNode() throws {
    let machine = try machine()
    XCTAssertEqual(machine.memoryNodeCount, 3)
    XCTAssertEqual((0..<4).map { machine.memoryNode(ofCPU: $0) }, [0, 1, 1, 0])
    XCTAssertNil(machine.memoryNode(ofCPU: 4))
    XCTAssertNil(machine.memoryNode(ofCPU: -1))

    // The ends of each range, and the addresses beside them.
    XCTAssertNil(machine.memoryNode(ofAddress: 0x7FFF_FFFF))
    XCTAssertEqual(machine.memoryNode(ofAddress: 0x8000_0000), 0)
    XCTAssertEqual(machine.memoryNode(ofAddress: 0xFFFF_FFFF), 0)
    XCTAssertEqual(machine.memoryNode(ofAddress: 0x1_0000_0000), 1)
    XCTAssertEqual(machine.memoryNode(ofAddress: 0x1_FFFF_FFFF), 1)
    XCTAssertEqual(machine.memoryNode(ofAddress: 0x2_0000_0000), 0)
    XCTAssertEqual(machine.memoryNode(ofAddress: 0x2_3FFF_FFFF), 0)
    XCTAssertNil(machine.memoryNode(ofAddress: 0x2_4000_0000))
    XCTAssertEqual(machine.memoryNode(ofAddress: 0x10_0000_0000), 2)
    XCTAssertNil(machine.memoryNode(ofAddress: 0))
    XCTAssertNil(machine.memoryNode(ofAddress: .max))

    XCTAssertEqual(machine.memoryNodeDistance(from: 0, to: 1), 20)
    XCTAssertEqual(machine.memoryNodeDistance(from: 1, to: 0), 21)
    XCTAssertEqual(machine.memoryNodeDistance(from: 2, to: 1), 17)
    XCTAssertNil(machine.memoryNodeDistance(from: 0, to: 3))
    XCTAssertNil(machine.memoryNodeDistance(from: -1, to: 0))
  }

  func testAnAccessCostsTheDistanceFromTheCPUsNodeToTheMemorys() throws {
    let machine = try machine()
    let local = HostedMemoryNodeTopology.localDistance
    // Off the machine there is no CPU to charge.
    XCTAssertNil(machine.touchMemory(at: 0x8000_0000))

    let onZero = machine.run(cpu: 0) {
      [
        machine.touchMemory(at: 0x8000_1000), machine.touchMemory(at: 0x2_0000_0000),
        machine.touchMemory(at: 0x1_0000_0000), machine.touchMemory(at: 0x10_0000_0000),
        machine.touchMemory(at: 0x40),
      ]
    }
    XCTAssertEqual(onZero, [local, local, 20, 40, nil])
    XCTAssertEqual(
      machine.memoryAccessCounts(cpu: 0),
      HostedMemoryAccessCounts(local: 2, remote: 2, cost: UInt64(local) * 2 + 60))

    // Node 1 is farther from node 0 than node 0 is from it, and cannot
    // reach node 2 at all: that access does not happen.
    let onTwo = machine.run(cpu: 2) {
      [
        machine.touchMemory(at: 0x1_8000_0000), machine.touchMemory(at: 0x8000_0000),
        machine.touchMemory(at: 0x10_0000_0000),
      ]
    }
    XCTAssertEqual(onTwo, [local, 21, nil])
    XCTAssertEqual(
      machine.memoryAccessCounts(cpu: 2),
      HostedMemoryAccessCounts(local: 1, remote: 1, cost: UInt64(local) + 21))

    // A CPU's counts are its own.
    XCTAssertEqual(
      machine.memoryAccessCounts(cpu: 1), HostedMemoryAccessCounts(local: 0, remote: 0, cost: 0))
    XCTAssertEqual(machine.memoryAccessCounts(cpu: 0)?.remote, 2)
    XCTAssertNil(machine.memoryAccessCounts(cpu: 4))
  }

  func testTheTreeStatesTheNodeOfEachCPUAndRangeAndEveryDistance() throws {
    let machine = try machine()
    // The board's memory is part of each node's, in pieces.
    let memory = [
      try range(0x1_0000_0000, gibibyte), try range(0x8000_0000, gibibyte),
      try range(0x1_8000_0000, gibibyte), try range(0x10_0000_0000, gibibyte),
    ]
    let tree = try XCTUnwrap(ReadTree(try XCTUnwrap(machine.firmwareTree(try board(memory)))))

    let cpus = try XCTUnwrap(tree.root.child("cpus"))
    var nodeOfCPU: [UInt32: UInt32] = [:]
    for cpu in cpus.children where cpu.string("device_type") == "cpu" {
      nodeOfCPU[try XCTUnwrap(cpu.cell("reg"))] = try XCTUnwrap(cpu.cell("numa-node-id"))
    }
    XCTAssertEqual(nodeOfCPU, [0: 0, 1: 1, 2: 1, 3: 0])

    var nodeOfBase: [UInt64: UInt32] = [:]
    for node in tree.root.children where node.string("device_type") == "memory" {
      let pairs = try XCTUnwrap(node.pairs("reg"))
      nodeOfBase[pairs[0]] = try XCTUnwrap(node.cell("numa-node-id"))
    }
    XCTAssertEqual(
      nodeOfBase, [0x8000_0000: 0, 0x1_0000_0000: 1, 0x1_8000_0000: 1, 0x10_0000_0000: 2])

    let map = try XCTUnwrap(tree.root.child("distance-map"))
    XCTAssertEqual(map.string("compatible"), "numa-distance-map-v1")
    let cells = try XCTUnwrap(map.cells("distance-matrix"))
    XCTAssertEqual(cells.count % 3, 0)
    var stated: [[UInt32]: UInt32] = [:]
    for at in stride(from: 0, to: cells.count, by: 3) {
      XCTAssertNil(stated.updateValue(cells[at + 2], forKey: [cells[at], cells[at + 1]]))
    }
    XCTAssertEqual(stated.count, 9)
    for from in 0..<3 {
      for to in 0..<3 {
        XCTAssertEqual(
          stated[[UInt32(from), UInt32(to)]],
          machine.memoryNodeDistance(from: from, to: to).map { UInt32($0) })
      }
    }
  }

  func testTheACPITablesStateTheSameNodesAndDistances() throws {
    let machine = try machine()
    let memory = [
      try range(0x8000_0000, 2 * gibibyte), try range(0x1_0000_0000, 4 * gibibyte),
      try range(0x10_0000_0000, gibibyte),
    ]
    let tables = try XCTUnwrap(machine.acpiTables(try board(memory), at: tablesAt))
    let acpi = try XCTUnwrap(ReadACPI(tables))

    // SRAT: structures of a type and a length, one after another.
    let srat = try XCTUnwrap(acpi.tables["SRAT"])
    var nodeOfProcessor: [UInt64: UInt64] = [:]
    var nodeOfBase: [UInt64: UInt64] = [:]
    var lengthOfBase: [UInt64: UInt64] = [:]
    var at = 48
    while at < srat.count {
      let length = Int(srat[at + 1])
      XCTAssertGreaterThan(length, 0)
      XCTAssertLessThanOrEqual(at + length, srat.count)
      switch srat[at] {
      case 3:
        XCTAssertEqual(length, 18)
        XCTAssertEqual(ReadACPI.little(srat, at + 10, 4) & 1, 1)
        nodeOfProcessor[ReadACPI.little(srat, at + 6, 4)] = ReadACPI.little(srat, at + 2, 4)
      case 1:
        XCTAssertEqual(length, 40)
        XCTAssertEqual(ReadACPI.little(srat, at + 28, 4) & 1, 1)
        let base = ReadACPI.little(srat, at + 8, 8)
        nodeOfBase[base] = ReadACPI.little(srat, at + 2, 4)
        lengthOfBase[base] = ReadACPI.little(srat, at + 16, 8)
      default: XCTFail("structure of type \(srat[at])")
      }
      at += length
    }
    XCTAssertEqual(nodeOfProcessor, [0: 0, 1: 1, 2: 1, 3: 0])
    XCTAssertEqual(nodeOfBase, [0x8000_0000: 0, 0x1_0000_0000: 1, 0x10_0000_0000: 2])
    XCTAssertEqual(
      lengthOfBase,
      [0x8000_0000: 2 * gibibyte, 0x1_0000_0000: 4 * gibibyte, 0x10_0000_0000: gibibyte])
    // The processors are the ones the MADT names.
    let processors = try XCTUnwrap(acpi.interruptControllers()).processors
    XCTAssertEqual(Set(processors.map { UInt64($0.uid) }), Set(nodeOfProcessor.keys))

    let slit = try XCTUnwrap(acpi.tables["SLIT"])
    XCTAssertEqual(ReadACPI.little(slit, 36, 8), 3)
    XCTAssertEqual(slit.count, 44 + 9)
    for from in 0..<3 {
      for to in 0..<3 {
        XCTAssertEqual(slit[44 + from * 3 + to], machine.memoryNodeDistance(from: from, to: to))
      }
    }
  }

  func testAMachineOfOneNodeStatesNoNodes() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, lineCount: 0))
    let board = try board([try range(0x8000_0000, gibibyte)])
    let tree = try XCTUnwrap(ReadTree(try XCTUnwrap(machine.firmwareTree(board))))
    XCTAssertNil(tree.root.child("distance-map"))
    for node in tree.root.children + (tree.root.child("cpus")?.children ?? []) {
      XCTAssertFalse(node.has("numa-node-id"))
    }
    let acpi = try XCTUnwrap(ReadACPI(try XCTUnwrap(machine.acpiTables(board, at: tablesAt))))
    XCTAssertNil(acpi.tables["SRAT"])
    XCTAssertNil(acpi.tables["SLIT"])
  }

  func testMemoryTheNodesDoNotHoldWholeCannotBeDescribed() throws {
    let machine = try machine()
    // Across the end of node 0 into node 1, and outside every node.
    for memory in [
      [try range(0x8000_0000, 3 * gibibyte)], [try range(0x8000_0000, gibibyte), try range(0x20_0000_0000, gibibyte)],
    ] {
      let board = try board(memory)
      XCTAssertNil(machine.firmwareTree(board))
      XCTAssertNil(machine.acpiTables(board, at: tablesAt))
    }
    let whole = try board([try range(0x8000_0000, 2 * gibibyte)])
    XCTAssertNotNil(machine.firmwareTree(whole))
    XCTAssertNotNil(machine.acpiTables(whole, at: tablesAt))
  }
}
