import TarwinArchHostedMachine
import TarwinMM
import TarwinSched
import Testing

// Tarwin §34 massive-scale conformance over §32's machine limits: the full
// 4,096-CPU placement index, the full 64-node NUMA topology holding every
// CPU, and a sparse physical memory map spanning the whole 2^52-byte physical
// address limit. Host component evidence; the on-target acceptance keys
// still require execution on Tarwin.

private final class PlacementBoardScaleStorage {
  let board: SchedulerPlacementBoard
  private let cells: UnsafeMutableBufferPointer<SchedulerPlacementCell>

  init?(cpus: Int) {
    guard let cellCount = SchedulerPlacementBoard.cellCount(cpus: cpus) else { return nil }
    cells = .allocate(capacity: cellCount)
    guard let board = SchedulerPlacementBoard(storage: cells, cpus: cpus) else {
      cells.deallocate()
      return nil
    }
    self.board = board
  }

  deinit {
    cells.deallocate()
  }
}

@Test func maximumCPUPlacementBoardIndexesEverySlotExactly() {
  let cpuCount = SchedulerPlacementBoard.maximumCPUs
  #expect(cpuCount == 4_096)
  #expect(SchedulerPlacementBoard.cellCount(cpus: cpuCount + 1) == nil)
  guard let storage = PlacementBoardScaleStorage(cpus: cpuCount) else {
    Issue.record("maximum placement board refused")
    return
  }
  let board = storage.board
  #expect(board.cpuCount == cpuCount)

  // Every slot of the maximum machine starts online and unloaded, and the
  // bounded bitmap index finds the exact first slot at both ends of the
  // population.
  #expect(board.firstUnloadedOnline(from: 0, below: cpuCount) == 0)
  #expect(board.firstUnloadedOnline(from: cpuCount - 1, below: cpuCount) == cpuCount - 1)
  var initialFailures = 0
  for slot in 0..<cpuCount {
    if !board.isOnline(slot: slot) { initialFailures += 1 }
    if board.isRunning(slot: slot) { initialFailures += 1 }
    if board.load(slot: slot) != 0 { initialFailures += 1 }
  }
  #expect(initialFailures == 0)

  // Take a strided population across all 64 bitmap words offline. Lookup must
  // skip exactly those slots without disturbing their online neighbors.
  var offline: [Int] = []
  for slot in stride(from: 0, to: cpuCount, by: 31) {
    board.setOnline(slot: slot, false)
    offline.append(slot)
  }
  var offlineFailures = 0
  for slot in offline {
    if board.isOnline(slot: slot) { offlineFailures += 1 }
    if board.firstUnloadedOnline(from: slot, below: slot + 1) != nil { offlineFailures += 1 }
    let next = slot + 1
    if next < cpuCount && !offline.contains(next)
      && board.firstUnloadedOnline(from: next, below: next + 1) != next
    {
      offlineFailures += 1
    }
  }
  #expect(offlineFailures == 0)

  // Hotplugging the whole strided population back online restores every
  // exact slot lookup across the maximum-width index.
  for slot in offline { board.setOnline(slot: slot, true) }
  var restoredFailures = 0
  for slot in stride(from: 0, to: cpuCount, by: 17) {
    if !board.isOnline(slot: slot) { restoredFailures += 1 }
    if board.firstUnloadedOnline(from: slot, below: slot + 1) != slot { restoredFailures += 1 }
  }
  #expect(restoredFailures == 0)
}

@Test func maximumNUMATopologyHoldsTheMaximumCPUPopulationExactly() {
  // 64 nodes x 64 CPUs is exactly §32's NUMA-node and CPU maxima together.
  // Each node also owns a distinct memory range so range indexing has the
  // full node population to search.
  let nodeCount = HostedMemoryNodeTopology.maximumNodeCount
  #expect(nodeCount == 64)
  let nodes = (0..<nodeCount).map { node in
    HostedMemoryNode(
      cpus: (0..<64).map { node * 64 + $0 },
      memory: [HostedFirmwareRange(base: UInt64(node) << 40, byteCount: 1 << 30)!])
  }
  guard let topology = HostedMemoryNodeTopology(nodes: nodes, remote: 20) else {
    Issue.record("maximum NUMA topology refused")
    return
  }
  #expect(topology.nodes.count == nodeCount)
  let cpus = nodes.flatMap { $0.cpus }
  #expect(cpus.count == 4_096)
  #expect(Set(cpus).count == 4_096)
  #expect(cpus.sorted() == Array(0..<4_096))

  // The full 64x64 distance matrix answers exactly: local on the diagonal,
  // the chosen remote distance everywhere else.
  var distanceFailures = 0
  for row in 0..<nodeCount {
    for column in 0..<nodeCount {
      let expected: UInt8 = row == column ? HostedMemoryNodeTopology.localDistance : 20
      if topology.distance(from: row, to: column) != expected { distanceFailures += 1 }
    }
  }
  #expect(distanceFailures == 0)

  // One node beyond the section 32 maximum is refused as input rather than
  // silently truncated.
  var tooMany = nodes
  tooMany.append(HostedMemoryNode(cpus: [4_096], memory: []))
  #expect(HostedMemoryNodeTopology(nodes: tooMany, remote: 20) == nil)
}

@Test func physicalMemoryMapAtTheFullAddressLimitCarvesThousandsOfArenasExactly() {
  // 4,096 sparse usable descriptors spread over the entire §32 physical
  // address range, including the final page below 2^52. The test needs only
  // descriptor and arena metadata: validating the range must never require
  // backing the physical memory it describes.
  let descriptorCount = 4_096
  var map: [PhysicalMemoryMapEntry] = []
  map.reserveCapacity(descriptorCount)
  for index in 0..<(descriptorCount - 1) {
    map.append(
      PhysicalMemoryMapEntry(
        base: UInt64(index) << 40, length: 4_096, kind: .usable))
  }
  map.append(
    PhysicalMemoryMapEntry(
      base: physicalMemoryAddressLimit - 4_096, length: 4_096, kind: .usable))

  map.withUnsafeBufferPointer { entries in
    #expect(validPhysicalMemoryMap(entries))
    var arenaStorage = [PageArena](
      repeating: makeArena(0, pageSize: 4_096, usable: 0), count: descriptorCount)
    arenaStorage.withUnsafeMutableBufferPointer { arenas in
      guard
        let inventory = carvePhysicalMemoryArenas(
          entries, pageSize: 4_096, into: arenas)
      else {
        Issue.record("full-range physical inventory refused")
        return
      }
      #expect(inventory.arenaCount == descriptorCount)
      #expect(inventory.usablePages == UInt64(descriptorCount))
      #expect(inventory.usableBytes == UInt64(descriptorCount) * 4_096)
      var occupiedArenas = 0
      var usableBits = 0
      for index in 0..<inventory.arenaCount {
        if arenas[index].usable != 0 { occupiedArenas += 1 }
        usableBits += arenas[index].usable.nonzeroBitCount
      }
      #expect(occupiedArenas == descriptorCount)
      #expect(usableBits == descriptorCount)
    }

    // Insufficient output storage is a clean refusal across the same large
    // input, not a partial inventory.
    var shortStorage = [PageArena](
      repeating: makeArena(0, pageSize: 4_096, usable: 0), count: descriptorCount - 1)
    shortStorage.withUnsafeMutableBufferPointer { arenas in
      #expect(carvePhysicalMemoryArenas(entries, pageSize: 4_096, into: arenas) == nil)
    }
  }
}
