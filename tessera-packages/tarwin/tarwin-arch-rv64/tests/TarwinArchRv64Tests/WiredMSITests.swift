import TarwinArchRv64
import Testing

private func packedWrites(_ writes: [(UInt32, UInt32)]) -> [UInt64] {
  writes.map { UInt64($0.0) << 32 | UInt64($0.1) }
}

private func packedWrite(_ offset: UInt32, _ value: UInt32) -> UInt64 {
  UInt64(offset) << 32 | UInt64(value)
}

@Test func routesOnlyAnUnusedSupervisorSource() throws {
  let route = try #require(RvWiredMSI(source: 11, sources: 96, hartIndex: 3, identity: 65, identities: 255))
  var regs: [UInt32: UInt32] = [0: 0x8000_0004]
  var writes: [(UInt32, UInt32)] = []
  func read(_ at: UInt32) -> UInt32 { regs[at] ?? 0 }
  func write(_ at: UInt32, _ value: UInt32) {
    writes.append((at, value))
    regs[at] = at == 0 ? 0x8000_0000 | value : value
  }
  let occupiedDomains: [(UInt32, UInt32)] = [(0, 0x8000_0000), (0, 0x8000_0104),
    (11 * 4, 1 << 10), (0x1e0c, 1)]
  for (offset, value) in occupiedDomains {
    let saved = regs
    regs[offset] = value
    #expect(route.installMasked(read: read, write: write) == false)
    #expect(writes.isEmpty)
    regs = saved
  }
  #expect(route.installMasked(read: read, write: write) == true)
  let destination: UInt32 = 3 << 18 | 65
  #expect(regs[0x302c] == destination)
  route.unmask(write: write)
  route.mask(write: write)
  #expect(writes.map(\.0) == [0x2c, 0x302c, 0, 0x1cdc, 0x1edc, 0x1fdc])
  #expect(writes.suffix(3).allSatisfy { $0.1 == 11 })
}

@Test func wiredModesAreExactAndInactiveOrDetachedIsNotAWire() throws {
  #expect(RvWiredMSI(
    source: 1, sources: 96, hartIndex: 0, identity: 1, identities: 63,
    mode: .inactive) == nil)
  #expect(RvWiredMSI(
    source: 1, sources: 96, hartIndex: 0, identity: 1, identities: 63,
    mode: .detached) == nil)
  let modes: [(RvAPLICSourceMode, UInt32)] = [
    (.edgeRising, 4), (.edgeFalling, 5), (.levelHigh, 6), (.levelLow, 7)]
  for (mode, word) in modes {
    let route = try #require(RvWiredMSI(
      source: 2, sources: 96, hartIndex: 1, identity: 65, identities: 255, mode: mode))
    #expect(UInt32(route.mode.rawValue) == word)
    #expect(route.targetWord == (1 << 18) | 65)
  }
}

@Test func levelUnmaskResamplesTheWireWhileEdgeUnmaskPreservesItsLatch() throws {
  let level = try #require(RvWiredMSI(
    source: 20, sources: 96, hartIndex: 0, identity: 65, identities: 255, mode: .levelLow))
  let edge = try #require(RvWiredMSI(
    source: 21, sources: 96, hartIndex: 0, identity: 66, identities: 255, mode: .edgeRising))
  var writes: [(UInt32, UInt32)] = []
  func write(_ at: UInt32, _ value: UInt32) { writes.append((at, value)) }
  level.unmask(write: write)
  #expect(packedWrites(writes) == [
    packedWrite(RvAPLICRegister.setIPNumber, 20),
    packedWrite(RvAPLICRegister.setIENumber, 20),
  ])

  writes = []
  edge.unmask(write: write)
  #expect(packedWrites(writes) == [packedWrite(RvAPLICRegister.setIENumber, 21)])
}

@Test func pendingRectifiedInputAndEnableStateUseTheRightArchitecturalArrays() throws {
  let route = try #require(RvWiredMSI(
    source: 32, sources: 96, hartIndex: 0, identity: 65, identities: 255, mode: .edgeFalling))
  var regs: [UInt32: UInt32] = [:]
  func read(_ at: UInt32) -> UInt32 { regs[at] ?? 0 }
  #expect(!route.pending(read: read))
  #expect(!route.rectifiedInput(read: read))
  #expect(!route.enabled(read: read))
  regs[RvAPLICRegister.setIPBase + 4] = 1
  #expect(route.pending(read: read))
  regs[RvAPLICRegister.clearIPBase + 4] = 1
  #expect(route.rectifiedInput(read: read))
  regs[RvAPLICRegister.setIEBase + 4] = 1
  #expect(route.enabled(read: read))
}

@Test func levelServiceReopensOnlyAnAssertedLevelAndEdgePendingClearIsNarrow() throws {
  let level = try #require(RvWiredMSI(
    source: 20, sources: 96, hartIndex: 0, identity: 65, identities: 255, mode: .levelHigh))
  let edge = try #require(RvWiredMSI(
    source: 21, sources: 96, hartIndex: 0, identity: 66, identities: 255, mode: .edgeRising))
  var writes: [(UInt32, UInt32)] = []
  func write(_ at: UInt32, _ value: UInt32) { writes.append((at, value)) }
  #expect(level.completeLevelService(write: write))
  #expect(packedWrites(writes) == [packedWrite(RvAPLICRegister.setIPNumber, 20)])
  #expect(!edge.completeLevelService(write: write))
  #expect(writes.count == 1)

  writes = []
  #expect(edge.clearEdgePending(write: write))
  #expect(packedWrites(writes) == [packedWrite(RvAPLICRegister.clearIPNumber, 21)])
  writes = []
  #expect(!level.clearEdgePending(write: write))
  #expect(writes.isEmpty)
}

@Test func retargetingRequiresAMaskedSourceAndWritesTheExactTarget() throws {
  let route = try #require(RvWiredMSI(
    source: 11, sources: 96, hartIndex: 3, identity: 65, identities: 255, mode: .levelHigh))
  let rerouted = try #require(route.retargeted(hartIndex: 9))
  #expect(rerouted.hartIndex == 9)
  #expect(rerouted.targetWord == (9 << 18) | 65)
  #expect(route.retargeted(hartIndex: 1 << 14) == nil)

  var regs: [UInt32: UInt32] = [RvAPLICRegister.setIEBase: UInt32(1) << 11]
  var writes: [(UInt32, UInt32)] = []
  func read(_ at: UInt32) -> UInt32 { regs[at] ?? 0 }
  func write(_ at: UInt32, _ value: UInt32) {
    writes.append((at, value))
    regs[at] = value
  }
  #expect(!rerouted.programTargetMasked(read: read, write: write))
  #expect(writes.isEmpty)

  regs[RvAPLICRegister.setIEBase] = 0
  #expect(rerouted.programTargetMasked(read: read, write: write))
  #expect(packedWrites(writes) == [
    packedWrite(RvAPLICRegister.targetOffset(source: 11, sources: 96)!, (9 << 18) | 65)
  ])
}

@Test func rejectsOutOfRangeRoutes() {
  let invalidRoutes: [(UInt32, UInt32, UInt32, UInt32, UInt32)] = [
    (0, 96, 0, 1, 63), (97, 96, 0, 1, 63), (7, 1024, 0, 1, 63),
    (1, 96, 16384, 1, 63), (1, 96, 0, 0, 63), (1, 96, 0, 64, 63),
    (1, 96, 0, 3, 64), (1, 96, 0, 3, 4095)]
  for (source, sources, hart, id, ids) in invalidRoutes {
    #expect(RvWiredMSI(source: source, sources: sources, hartIndex: hart, identity: id, identities: ids) == nil)
  }
}
