import Testing

@testable import TarwinArchX64

@Test func amdViPasidSlotsFollowArchitecturalLevelWidths() {
  #expect(X64AmdViPasidSlots.widthBits(tableLevels: 0) == 9)
  #expect(X64AmdViPasidSlots.widthBits(tableLevels: 1) == 18)
  #expect(X64AmdViPasidSlots.widthBits(tableLevels: 2) == 20)
  #expect(X64AmdViPasidSlots.widthBits(tableLevels: 3) == nil)
  #expect(X64AmdViPasidSlots.minimumTableLevels(pasidBits: 1) == 0)
  #expect(X64AmdViPasidSlots.minimumTableLevels(pasidBits: 9) == 0)
  #expect(X64AmdViPasidSlots.minimumTableLevels(pasidBits: 10) == 1)
  #expect(X64AmdViPasidSlots.minimumTableLevels(pasidBits: 19) == 2)
  #expect(X64AmdViPasidSlots.minimumTableLevels(pasidBits: 20) == 2)
  #expect(X64AmdViPasidSlots.minimumTableLevels(pasidBits: 21) == nil)

  #expect(X64AmdViPasidSlots(pasid: 511, tableLevels: 0) != nil)
  #expect(X64AmdViPasidSlots(pasid: 512, tableLevels: 0) == nil)
  #expect(X64AmdViPasidSlots(pasid: 0x3ffff, tableLevels: 1) != nil)
  #expect(X64AmdViPasidSlots(pasid: 0x40000, tableLevels: 1) == nil)
  #expect(X64AmdViPasidSlots(pasid: 0xfffff, tableLevels: 2) != nil)
  #expect(X64AmdViPasidSlots(pasid: 0x1_00000, tableLevels: 2) == nil)

  guard let slots = X64AmdViPasidSlots(pasid: 0xabcde, tableLevels: 2) else {
    Issue.record("valid twenty-bit PASID was rejected")
    return
  }
  #expect(slots.index(level: 2) == 2)
  #expect(slots.index(level: 1) == 350)
  #expect(slots.index(level: 0) == 222)
  #expect(slots.index(level: 3) == nil)
}

@Test func amdViPasidEntriesRoundTripOnlyExactShapes() {
  let root = UInt64(0x80_0000)
  guard let context = X64AmdViPasidContextEntry.context(root: root) else {
    Issue.record("valid PASID context root was rejected")
    return
  }
  #expect(context.validPresent())
  #expect(context.address == root)
  #expect(X64AmdViPasidContextEntry.context(root: root | 1) == nil)
  #expect(X64AmdViPasidContextEntry.context(root: 0) == nil)
  #expect(!X64AmdViPasidContextEntry(rawValue: context.rawValue | (1 << 7)).validPresent())

  guard let detached = X64AmdViPasidContextEntry.detached(root: root) else {
    Issue.record("valid detached PASID root was rejected")
    return
  }
  #expect(!detached.isPresent)
  #expect(detached.rawValue == root)
}

@Test func amdViPasidTablesInstallWalkAndQuarantineContextsExactly() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  guard var tables = X64AmdViPasidContextTables(
    backing: backing, physical: 0x40_0000, tableLevels: 1)
  else {
    Issue.record("valid PASID context-table arena was rejected")
    return
  }
  let first = UInt64(0x100_0000)
  let second = UInt64(0x101_0000)
  let third = UInt64(0x102_0000)

  let installedZero = tables.install(pasid: 0, contextRoot: first)
  let installedOne = tables.install(pasid: 1, contextRoot: second)
  let installedHigh = tables.install(pasid: 512, contextRoot: third)
  #expect(installedZero)
  #expect(installedOne)
  #expect(installedHigh)
  #expect(tables.usedPages == 3)
  #expect(tables.contextState(pasid: 0) == .live(root: first))
  #expect(tables.contextState(pasid: 1) == .live(root: second))
  #expect(tables.contextState(pasid: 512) == .live(root: third))
  #expect(tables.contextState(pasid: 2) == .vacant)
  #expect(tables.contextState(pasid: 0x40000) == nil)

  let duplicateInstall = tables.install(pasid: 1, contextRoot: third)
  let aliasingInstall = tables.install(pasid: 3, contextRoot: 0x40_1000)
  let misalignedInstall = tables.install(pasid: 3, contextRoot: 0x103_0001)
  #expect(!duplicateInstall)
  #expect(!aliasingInstall)
  #expect(!misalignedInstall)

  let detachedRoot = tables.detach(pasid: 1)
  #expect(detachedRoot == second)
  #expect(tables.contextState(pasid: 1) == .detached(root: second))
  let repeatedDetach = tables.detach(pasid: 1)
  #expect(repeatedDetach == nil)
  let wrongClear = tables.clearDetached(pasid: 1, root: first)
  #expect(wrongClear == nil)
  #expect(tables.contextState(pasid: 1) == .detached(root: second))
  let correctClear = tables.clearDetached(pasid: 1, root: second)
  #expect(correctClear == true)
  #expect(tables.contextState(pasid: 1) == .vacant)
  let reinstalled = tables.install(pasid: 1, contextRoot: third)
  #expect(reinstalled)
}

@Test func amdViPasidTablesReachEveryTwentyBitPASIDThroughThreeLevels() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 18 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  guard var tables = X64AmdViPasidContextTables(
    backing: backing, physical: 0x60_0000, tableLevels: 2)
  else {
    Issue.record("valid three-level PASID table arena was rejected")
    return
  }
  let pasids: [UInt32] = [0, 1, 511, 512, 0x3ffff, 0x40000, 0xabcde, 0xfffff]
  for (offset, pasid) in pasids.enumerated() {
    let root = UInt64(0x200_0000 + offset * 4096)
    let installed = tables.install(pasid: pasid, contextRoot: root)
    #expect(installed)
    #expect(tables.contextState(pasid: pasid) == .live(root: root))
  }
  #expect(tables.contextState(pasid: 0xffffe) == .vacant)
}

@Test func amdViPasidTableDamageIsNotReinterpretedAsOwnership() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  guard var tables = X64AmdViPasidContextTables(
    backing: backing, physical: 0x80_0000, tableLevels: 1)
  else {
    Issue.record("valid PASID damage-fixture arena was rejected")
    return
  }
  let root = UInt64(0x300_0000)
  let installed = tables.install(pasid: 1, contextRoot: root)
  #expect(installed)
  guard let base = backing.baseAddress else {
    Issue.record("allocated backing had no base")
    return
  }
  // PASID one in a two-level shape lives in the first allocated child page,
  // leaf slot one. Adding a nonzero reserved bit must remain damage evidence.
  base.storeBytes(of: root | 1 | (UInt64(1) << 7), toByteOffset: 4096 + 8, as: UInt64.self)
  #expect(tables.contextState(pasid: 1) == .damaged)
  let damagedDetach = tables.detach(pasid: 1)
  #expect(damagedDetach == nil)
}

@Test func amdViPasidOperationCostIsFlatAcrossPopulation() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  defer { backing.deallocate() }
  guard var tables = X64AmdViPasidContextTables(
    backing: backing, physical: 0xa0_0000, tableLevels: 2)
  else {
    Issue.record("valid PASID scale arena was rejected")
    return
  }
  let measuredPASID = UInt32(300)
  let measuredRoot = UInt64(0x400_0000)
  let clock = ContinuousClock()
  func roundCost(rounds: Int) -> Duration {
    clock.measure {
      for _ in 0..<rounds {
        guard tables.install(pasid: measuredPASID, contextRoot: measuredRoot) else {
          Issue.record("PASID install round failed")
          return
        }
        guard tables.contextState(pasid: measuredPASID) == .live(root: measuredRoot) else {
          Issue.record("installed PASID was not live")
          return
        }
        guard tables.detach(pasid: measuredPASID) == measuredRoot else {
          Issue.record("PASID detach round failed")
          return
        }
        guard tables.clearDetached(pasid: measuredPASID, root: measuredRoot) == true else {
          Issue.record("PASID clear round failed")
          return
        }
      }
    }
  }

  let early = roundCost(rounds: 2_000)
  for pasid in UInt32(0)..<measuredPASID {
    let root = UInt64(0x401_0000) + UInt64(pasid) * 4096
    guard tables.install(pasid: pasid, contextRoot: root) else {
      Issue.record("resident PASID population install failed")
      return
    }
  }
  _ = roundCost(rounds: 100_000)
  let late = roundCost(rounds: 2_000)
  print(
    "x64 AMD-Vi PASID round: \(early / 2_000) empty, \(late / 2_000) with 300 resident sibling contexts after 100,000 intervening operations"
  )
  #expect(late < early * 8 + .milliseconds(5))
}
