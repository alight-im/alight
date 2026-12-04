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

@Test func kernelThreadStackAdmitsLPA2KernelRangeAndWidePhysicalMemory() {
  let page: UInt64 = 16384
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * Int(page), alignment: 16)
  defer { arena.deallocate() }
  guard var tables = ArmKernelTranslation(
    backing: arena, physical: 0x80_000, format: .bits52)
  else {
    Issue.record("could not initialize a 52-bit private kernel root")
    return
  }

  let high = armKernelHalfBase(format: .bits52)
  let stackVA = high + page
  let shadowVA = high + 8 * page
  let stackPA: UInt64 = 1 << 48
  let shadowPA: UInt64 = stackPA + 4 * page
  let insertedStack0 = tables.insert(virtual: stackVA, physical: stackPA, write: true, execute: false)
  let insertedStack1 = tables.insert(virtual: stackVA + page, physical: stackPA + page, write: true, execute: false)
  let insertedShadow = tables.insert(virtual: shadowVA, physical: shadowPA, write: true, execute: false)
  #expect(insertedStack0 && insertedStack1 && insertedShadow)

  let valid = ArmKernelThreadStack(
    tables: tables, stackVA: stackVA, stackPA: stackPA,
    shadowVA: shadowVA, shadowPA: shadowPA, shadowBytes: page)
  #expect(valid != nil)

  // A 52-bit physical frame is not evidence in the 48-bit format, and a
  // virtual address in the LPA2 extension is not Tarwin kernel memory there.
  #expect(stackPA >= ArmDescriptorFormat.bits48.physicalLimit)
  #expect(!armKernelRangeContains(stackVA, format: .bits48))
}

@Test func stopStacksAdmitLPA2KernelRangeAndWidePhysicalMemory() {
  let page: UInt64 = 16384
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * Int(page), alignment: 16)
  defer { arena.deallocate() }
  guard var tables = ArmKernelTranslation(
    backing: arena, physical: 0x80_000, format: .bits52)
  else {
    Issue.record("could not initialize a 52-bit private kernel root")
    return
  }

  let high = armKernelHalfBase(format: .bits52)
  let outgoingVA = high + page
  let schedulerVA = high + 8 * page
  let outgoingPA: UInt64 = 1 << 48
  let schedulerPA: UInt64 = outgoingPA + 8 * page
  var inserted = true
  for index: UInt64 in 0..<2 {
    inserted = tables.insert(
      virtual: outgoingVA + index * page, physical: outgoingPA + index * page,
      write: true, execute: false) && inserted
    inserted = tables.insert(
      virtual: schedulerVA + index * page, physical: schedulerPA + index * page,
      write: true, execute: false) && inserted
  }
  #expect(inserted)

  guard let stacks = ArmStopStacks(
    tables: tables, outgoingVA: outgoingVA, outgoingPA: outgoingPA,
    schedulerVA: schedulerVA, schedulerPA: schedulerPA)
  else {
    Issue.record("valid 52-bit stop-stack topology rejected")
    return
  }
  #expect(stacks.outgoing == outgoingVA..<outgoingVA + 2 * page)
  #expect(stacks.scheduler == schedulerVA..<schedulerVA + 2 * page)
  let frame = outgoingVA + page - 16
  #expect(stacks.destination(frame: frame, hostRoot: tables.physicalRoot) == schedulerVA + 2 * page)
}
