import Testing

@testable import TarwinArchX64

private func x64InitialTestTranslation(paBits: UInt8 = 48) -> X64UserTranslation? {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this test backing for its lifetime; tests leak it
  // deliberately rather than risking deallocation while the noncopyable walk view exists.
  guard var tables = X64UserTranslation(backing: storage, physical: 0x100000, paBits: paBits)
  else { return nil }
  let entryVA: UInt64 = 0x1_0000_0000
  guard tables.insert(virtual: entryVA, physical: 0x200000, write: false, execute: true),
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

@Test func userShadowStackLeafUsesWriteZeroDirtyOneEncoding() {
  let leaf = x64UserShadowStackPage(0x300000, paBits: 48)
  #expect(leaf & 1 != 0)
  #expect(leaf & 2 == 0)
  #expect(leaf & 4 != 0)
  #expect(leaf & 0x40 != 0)
  #expect(leaf & (1 << 63) != 0)
  #expect(x64UserShadowStackPage(0x300001, paBits: 48) == 0)
}

@Test func initialControlStackValidatesExactShadowPagesAndGuards() {
  guard let tables = x64InitialTestTranslation() else {
    Issue.record("translation construction failed")
    return
  }
  let shadow = UInt64(0x1_0004_0000)..<UInt64(0x1_0004_4000)
  let control = X64InitialControlStack(
    tables: tables, shadow: shadow, physical: 0x300000, stackBytes: 128 * 1024)
  #expect(control != nil)
  #expect(control?.pointer == shadow.upperBound)
  #expect(control?.root == tables.physicalRoot)
  #expect(
    X64InitialControlStack(
      tables: tables, shadow: shadow.lowerBound..<shadow.upperBound - 4096,
      physical: 0x300000, stackBytes: 128 * 1024) == nil)

  // A shadow extent larger than a narrow physical-address width is invalid
  // evidence, not arithmetic overflow. The lookup must fail before scanning
  // any leaf or subtracting the extent from the physical limit.
  guard let narrowTables = x64InitialTestTranslation(paBits: 32) else {
    Issue.record("narrow translation construction failed")
    return
  }
  let hugeShadow = shadow.lowerBound..<shadow.lowerBound + (UInt64(1) << 33)
  #expect(
    X64InitialControlStack(
      tables: narrowTables, shadow: hugeShadow, physical: 0x300000,
      stackBytes: UInt64(1) << 36) == nil)
}

@Test func initialStateSerializesAnIRETFrame() {
  guard let tables = x64InitialTestTranslation() else {
    Issue.record("translation construction failed")
    return
  }
  let entry = UInt64(0x1_0000_0100)
  let stack = UInt64(0x1_0002_0000)..<UInt64(0x1_0002_2000)
  guard
    let state = X64InitialState(
      tables: tables, entry: entry, imageRX: UInt64(0x1_0000_0000)..<UInt64(0x1_0000_1000),
      bootstrapChannel: 0x1234_5678_9abc_def0, stack: stack, tcb: 0x1_0000_8040)
  else {
    Issue.record("initial state rejected valid input")
    return
  }
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment)
  defer { storage.deallocate() }
  #expect(state.writeTrapFrame(into: storage))
  func word(_ offset: Int) -> UInt64 {
    storage.baseAddress!.load(fromByteOffset: offset, as: UInt64.self)
  }
  #expect(word(X64TrapLayout.rip) == entry)
  #expect(word(X64TrapLayout.rsp) == stack.upperBound)
  #expect(word(X64TrapLayout.rdi) == 0x1234_5678_9abc_def0)
  #expect(word(X64TrapLayout.rflags) == 0x202)
  #expect(word(X64TrapLayout.cs) == X64SegmentLayout.userCode)
  #expect(word(X64TrapLayout.ss) == X64SegmentLayout.userData)
  #expect(word(X64TrapLayout.fromUser) == 1)
  #expect(word(X64TrapLayout.xsave) == 0)
  #expect(word(X64TrapLayout.xsave + 24) == 0x1f80)
  #expect(word(X64TrapLayout.xsave + 512) == 0)
}

@Test func initialStateRejectsLargeLeafInUserStackGuard() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this backing for its lifetime; the test leaks it
  // deliberately rather than risking deallocation while the walk view exists.
  guard var tables = X64UserTranslation(backing: storage, physical: 0x100000, paBits: 48)
  else {
    Issue.record("translation construction failed")
    return
  }

  let stackLower = UInt64(0x1_0020_0000)
  let largeBase = stackLower - 2 * 1024 * 1024
  let insertedLarge = tables.insertLarge(
    virtual: largeBase, physical: 0x200000, write: true, execute: false,
    level: .page2MiB)
  let insertedEntry = tables.insert(
    virtual: 0x1_0040_0000, physical: 0x500000, write: false, execute: true)
  let insertedStack0 = tables.insert(
    virtual: stackLower, physical: 0x400000, write: true, execute: false)
  let insertedStack1 = tables.insert(
    virtual: stackLower + 4096, physical: 0x401000, write: true, execute: false)
  let insertedTCB = tables.insert(
    virtual: 0x1_0060_0000, physical: 0x510000, write: true, execute: false)
  #expect(insertedLarge && insertedEntry && insertedStack0 && insertedStack1 && insertedTCB)

  // The entire 64 KiB guard lies at the end of the transparent 2 MiB leaf,
  // while the usable stack begins in the following large-page slot.
  #expect(X64InitialState(
    tables: tables, entry: 0x1_0040_0100,
    imageRX: UInt64(0x1_0040_0000)..<UInt64(0x1_0040_1000),
    bootstrapChannel: 1, stack: stackLower..<(stackLower + 8192),
    tcb: 0x1_0060_0040) == nil)
}

@Test func initialControlStackRejectsLargeLeafAtUpperGuard() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this backing for its lifetime; the test leaks it
  // deliberately rather than risking deallocation while the walk view exists.
  guard var tables = X64UserTranslation(backing: storage, physical: 0x100000, paBits: 48)
  else {
    Issue.record("translation construction failed")
    return
  }

  let shadowUpper = UInt64(0x1_0020_0000)
  let shadowLower = shadowUpper - 16 * 4096
  let insertedLarge = tables.insertLarge(
    virtual: shadowUpper, physical: 0x600000, write: true, execute: false,
    level: .page2MiB)
  #expect(insertedLarge)
  for page in 0..<4 {
    let inserted = tables.insertShadow(
      virtual: shadowLower + UInt64(page) * 4096,
      physical: 0x300000 + UInt64(page) * 4096)
    #expect(inserted)
  }

  // The large leaf starts exactly at the first guard page above the shadow
  // stack; it does not overlap the four exact shadow leaves themselves.
  #expect(X64InitialControlStack(
    tables: tables, shadow: shadowLower..<shadowUpper, physical: 0x300000,
    stackBytes: 128 * 1024) == nil)
}
