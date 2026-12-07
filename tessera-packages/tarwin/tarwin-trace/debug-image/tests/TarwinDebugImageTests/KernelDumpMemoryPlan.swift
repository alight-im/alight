import TarwinDebugImage
import Testing

// §28.4 rule 3: the dump contains the kernel's memory, while memory reserved
// for the writer is not evidence and is cut out before the first write.

private func plannedPieces(
  memory: [DumpExtent], reserved: [DumpExtent], storageBytes: Int = 65_536
) -> [DumpExtent]? {
  var storage = [UInt8](repeating: 0, count: storageBytes)
  return storage.withUnsafeMutableBytes { buffer in
    guard let plan = KernelDumpMemoryPlan(
      memoryCount: UInt64(memory.count),
      memoryRegion: { $0 < UInt64(memory.count) ? memory[Int($0)] : nil },
      reservedCount: UInt64(reserved.count),
      reservedRegion: { $0 < UInt64(reserved.count) ? reserved[Int($0)] : nil },
      storage: buffer)
    else { return nil }
    var pieces: [DumpExtent] = []
    var index: UInt64 = 0
    while index < plan.extentCount {
      guard let piece = plan.extent(index) else { return nil }
      pieces.append(piece)
      index += 1
    }
    return pieces
  }
}

@Test func memoryPlanWithoutWriterReservationDumpsTheWholeMemoryMap() {
  let memory = [DumpExtent(base: 0x1000, bytes: 0x3000), DumpExtent(base: 0x8000, bytes: 0x2000)]
  #expect(plannedPieces(memory: memory, reserved: []) == memory)
}

@Test func memoryPlanCutsEveryWriterReservationOutOfKernelMemory() {
  let memory = [DumpExtent(base: 0x1000, bytes: 0xf000)]
  let reserved = [
    DumpExtent(base: 0x4000, bytes: 0x1000),
    DumpExtent(base: 0x8000, bytes: 0x2000),
  ]
  #expect(plannedPieces(memory: memory, reserved: reserved) == [
    DumpExtent(base: 0x1000, bytes: 0x3000),
    DumpExtent(base: 0x5000, bytes: 0x3000),
    DumpExtent(base: 0xa000, bytes: 0x6000),
  ])
}

@Test func memoryPlanTreatsBoundaryAndContiguousReservationsExactly() {
  let memory = [
    DumpExtent(base: 0, bytes: 0x4000),
    DumpExtent(base: 0x8000, bytes: 0x4000),
  ]
  let reserved = [
    DumpExtent(base: 0, bytes: 0x1000),
    DumpExtent(base: 0x1000, bytes: 0x1000),
    DumpExtent(base: 0xa000, bytes: 0x2000),
  ]
  #expect(plannedPieces(memory: memory, reserved: reserved) == [
    DumpExtent(base: 0x2000, bytes: 0x2000),
    DumpExtent(base: 0x8000, bytes: 0x2000),
  ])
}

@Test(arguments: [
  // Unsorted memory.
  ([DumpExtent(base: 0x2000, bytes: 0x1000), DumpExtent(base: 0, bytes: 0x1000)], []),
  // A zero-length reservation is not a fact.
  ([DumpExtent(base: 0, bytes: 0x4000)], [DumpExtent(base: 0x1000, bytes: 0)]),
  // A reservation outside memory cannot be subtracted.
  ([DumpExtent(base: 0, bytes: 0x4000)], [DumpExtent(base: 0x8000, bytes: 0x1000)]),
  // A reservation may not straddle a hole between memory spans.
  (
    [DumpExtent(base: 0, bytes: 0x2000), DumpExtent(base: 0x4000, bytes: 0x2000)],
    [DumpExtent(base: 0x1000, bytes: 0x4000)]
  ),
  // A wrapped memory span is no evidence.
  ([DumpExtent(base: UInt64.max - 7, bytes: 0x1000)], []),
])
func contradictoryMemoryFactsProduceNoDumpPlan(input: ([DumpExtent], [DumpExtent])) {
  #expect(plannedPieces(memory: input.0, reserved: input.1) == nil)
}

@Test func memoryPlanRequiresExactFixedTableStorage() {
  let memory = [DumpExtent(base: 0, bytes: 0x4000)]
  let reserved = [DumpExtent(base: 0x1000, bytes: 0x1000)]
  #expect(plannedPieces(memory: memory, reserved: reserved, storageBytes: 31) == nil)
  #expect(plannedPieces(memory: memory, reserved: reserved, storageBytes: 32) != nil)
}

@Test func memoryPlanBuildsLargeFixedMapsInOneMergePass() {
  var memory: [DumpExtent] = []
  var reserved: [DumpExtent] = []
  var index: UInt64 = 0
  while index < 1024 {
    let base = index * 0x4000
    memory.append(DumpExtent(base: base, bytes: 0x3000))
    reserved.append(DumpExtent(base: base + 0x1000, bytes: 0x1000))
    index += 1
  }
  guard let pieces = plannedPieces(memory: memory, reserved: reserved) else {
    Issue.record("large valid memory map produced no plan")
    return
  }
  #expect(pieces.count == 2048)
  #expect(pieces[0] == DumpExtent(base: 0, bytes: 0x1000))
  #expect(pieces[1] == DumpExtent(base: 0x2000, bytes: 0x1000))
  #expect(pieces[2046] == DumpExtent(base: 1023 * 0x4000, bytes: 0x1000))
  #expect(pieces[2047] == DumpExtent(base: 1023 * 0x4000 + 0x2000, bytes: 0x1000))
}

@Test func dumpWrittenFromMemoryPlanOmitsOnlyWriterOwnedMemory() {
  let rig = rig()
  let memory = [DumpExtent(base: 0, bytes: 0x10000)]
  let reserved = [DumpExtent(base: 8192, bytes: 4096)]
  guard let pieces = plannedPieces(memory: memory, reserved: reserved) else {
    Issue.record("valid memory map produced no plan")
    return
  }
  let setup = DumpSetup(device: .nvmeSmallBlocks, partition: partition, extents: pieces)
  let run = runDump(setup, on: rig)
  #expect(run.result == .written)
  let stored = StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes)
  guard let header = stored.header else {
    Issue.record("no committed dump")
    return
  }
  #expect(stored.verified)
  #expect(stored.extents(header) == pieces)
  #expect(stored.payload(header) == pieces.flatMap { rig.memoryBytes(of: $0) })
}
