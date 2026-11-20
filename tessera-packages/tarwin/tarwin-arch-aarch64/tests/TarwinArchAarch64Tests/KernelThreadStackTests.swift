import TarwinArchAarch64
import Testing

@Test func kernelThreadStackRequiresExactGuarded32KiBTopologyAndSeparateShadow() {
  let page: UInt64 = 16384
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * Int(page), alignment: 16)
  defer { arena.deallocate() }
  guard var tables = ArmKernelTranslation(backing: arena, physical: 0x80_000) else {
    Issue.record("could not initialize a private kernel root")
    return
  }

  let high: UInt64 = 0xffff_8000_0000_0000
  let guardVA = high
  let stackVA = high + page
  let shadowVA = high + 8 * page
  let stackPA: UInt64 = 0x10_0000
  let shadowPA: UInt64 = 0x20_0000
  let insertedStack0 = tables.insert(
    virtual: stackVA, physical: stackPA, write: true, execute: false)
  let insertedStack1 = tables.insert(
    virtual: stackVA + page, physical: stackPA + page, write: true, execute: false)
  let insertedShadow = tables.insert(
    virtual: shadowVA, physical: shadowPA, write: true, execute: false)
  #expect(insertedStack0)
  #expect(insertedStack1)
  #expect(insertedShadow)

  guard let valid = ArmKernelThreadStack(
    tables: tables, stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: page)
  else {
    Issue.record("valid kernel stack topology rejected")
    return
  }
  #expect(valid.stack == stackVA..<stackVA + 2 * page)
  #expect(valid.shadow == shadowVA..<shadowVA + page)
  #expect(valid.stackTop == stackVA + 2 * page)
  #expect(valid.initialShadowPointer == shadowVA + page - 8)
  #expect(valid.initialShadowPointer & 7 == 0)
  #expect(guardVA + page == stackVA)

  // Every negative case mutates exactly one topology fact and must fail closed.
  #expect(
    ArmKernelThreadStack(
      tables: tables, stackVA: stackVA + 8, stackPA: stackPA,
      shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: page) == nil)
  #expect(
    ArmKernelThreadStack(
      tables: tables, stackVA: stackVA, stackPA: stackPA,
      shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: 0) == nil)
  #expect(
    ArmKernelThreadStack(
      tables: tables, stackVA: stackVA, stackPA: stackPA,
      shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: page / 2) == nil)
  #expect(
    ArmKernelThreadStack(
      tables: tables, stackVA: stackVA, stackPA: stackPA,
      shadowVA: guardVA, shadowPA: shadowPA, shadowBytes: page) == nil)
  #expect(
    ArmKernelThreadStack(
      tables: tables, stackVA: stackVA, stackPA: stackPA,
      shadowVA: shadowVA, shadowPA: stackPA, shadowBytes: page) == nil)
  #expect(
    ArmKernelThreadStack(
      tables: tables, stackVA: stackVA, stackPA: stackPA,
      shadowVA: high + 64 * page, shadowPA: shadowPA, shadowBytes: page) == nil)
}
