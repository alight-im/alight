import Testing

@testable import TarwinArchRv64

private func rvInitialTestTranslation() -> RvUserTranslation? {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this test backing for its lifetime; tests leak it
  // deliberately rather than risking deallocation while the noncopyable walk view exists.
  guard var tables = RvUserTranslation(backing: storage, physical: 0x100000) else { return nil }
  guard tables.insert(virtual: 0x1_0000_0000, physical: 0x200000, write: false, execute: true),
    tables.insert(virtual: 0x1_0000_8000, physical: 0x201000, write: true, execute: false),
    tables.insert(virtual: 0x1_0002_0000, physical: 0x202000, write: true, execute: false),
    tables.insert(virtual: 0x1_0002_1000, physical: 0x203000, write: true, execute: false)
  else { return nil }
  for page in 0..<4 {
    guard
      tables.insertShadow(
        virtual: 0x1_0004_0000 + UInt64(page) * 4096,
        physical: 0x300000 + UInt64(page) * 4096)
    else { return nil }
  }
  return tables
}

@Test func userShadowStackLeafUsesTheZicfissWriteOnlyEncoding() {
  let leaf = rvUserShadowStackPage(0x300000)
  #expect(leaf & 1 != 0)  // valid
  #expect(leaf & 2 == 0)  // R=0
  #expect(leaf & 4 != 0)  // W=1
  #expect(leaf & 8 == 0)  // X=0
  #expect(leaf & 16 != 0)  // user
  #expect(rvUserShadowStackPage(0x300001) == 0)
}

@Test func initialControlStackValidatesExactShadowPagesAndGuards() {
  guard let tables = rvInitialTestTranslation() else {
    Issue.record("translation construction failed")
    return
  }
  let shadow = UInt64(0x1_0004_0000)..<UInt64(0x1_0004_4000)
  let control = RvInitialControlStack(
    tables: tables, shadow: shadow, physical: 0x300000, stackBytes: 128 * 1024)
  #expect(control != nil)
  #expect(control?.pointer == shadow.upperBound)
  #expect(control?.root == tables.physicalRoot)
}

@Test func initialStateSerializesAnSRETFrame() {
  guard let tables = rvInitialTestTranslation() else {
    Issue.record("translation construction failed")
    return
  }
  let entry = UInt64(0x1_0000_0100)
  let stack = UInt64(0x1_0002_0000)..<UInt64(0x1_0002_2000)
  let ssp = UInt64(0x1_0004_4000)
  guard
    let state = RvInitialState(
      tables: tables, entry: entry, imageRX: UInt64(0x1_0000_0000)..<UInt64(0x1_0000_1000),
      bootstrapChannel: 0x1234_5678_9abc_def0, stack: stack, tcb: 0x1_0000_8040,
      userSSP: ssp)
  else {
    Issue.record("initial state rejected valid input")
    return
  }
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment)
  defer { storage.deallocate() }
  #expect(state.writeTrapFrame(into: storage))
  func word(_ offset: Int) -> UInt64 {
    storage.baseAddress!.load(fromByteOffset: offset, as: UInt64.self)
  }
  #expect(word(Rv64TrapLayout.sepc) == entry)
  #expect(word(Rv64TrapLayout.sp) == stack.upperBound)
  #expect(word(Rv64TrapLayout.tp) == 0x1_0000_8040)
  #expect(word(Rv64TrapLayout.a0) == 0x1234_5678_9abc_def0)
  #expect(word(Rv64TrapLayout.userSSP) == ssp)
  #expect(word(Rv64TrapLayout.fromUser) == 1)
  #expect(word(Rv64TrapLayout.sstatus) & Rv64SStatus.spp == 0)
  #expect(word(Rv64TrapLayout.sstatus) & Rv64SStatus.spie != 0)
  #expect(word(Rv64TrapLayout.sstatus) & Rv64SStatus.fsMask == Rv64SStatus.fsInitial)
  #expect(word(Rv64TrapLayout.sstatus) & Rv64SStatus.vectorMask == Rv64SStatus.vectorInitial)
  #expect(word(Rv64TrapLayout.sstatus) & (3 << 32) == Rv64SStatus.uxl64)
}
