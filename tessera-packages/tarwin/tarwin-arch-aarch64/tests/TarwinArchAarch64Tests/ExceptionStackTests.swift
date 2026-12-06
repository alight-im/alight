import TarwinArchAarch64
import Testing

@Test func perCPUExceptionStackRequiresGuardedStackAndMappedControlBlock() {
  let page: UInt64 = 16384
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * Int(page), alignment: 16)
  defer { arena.deallocate() }
  guard var tables = ArmKernelTranslation(backing: arena, physical: 0x80_000) else {
    Issue.record("could not initialize a private kernel root")
    return
  }

  let high: UInt64 = 0xffff_8000_0000_0000
  let stackVA = high + page
  let stackPA: UInt64 = 0x10_0000
  let controlPageVA = high + 4 * page
  let controlPagePA: UInt64 = 0x20_0000
  let controlVA = controlPageVA + 128
  let controlPA = controlPagePA + 128
  let insertedStack0 = tables.insert(virtual: stackVA, physical: stackPA, write: true, execute: false)
  let insertedStack1 = tables.insert(virtual: stackVA + page, physical: stackPA + page, write: true, execute: false)
  let insertedControl = tables.insert(virtual: controlPageVA, physical: controlPagePA, write: true, execute: false)
  #expect(insertedStack0)
  #expect(insertedStack1)
  #expect(insertedControl)

  guard let valid = ArmPerCPUExceptionStack(
    tables: tables,
    controlVA: controlVA, controlPA: controlPA, controlBytes: UInt64(ArmPerCPUExceptionLayout.minimumSize),
    stackVA: stackVA, stackPA: stackPA)
  else {
    Issue.record("valid per-CPU exception topology rejected")
    return
  }
  #expect(valid.control == controlVA..<controlVA + UInt64(ArmPerCPUExceptionLayout.minimumSize))
  #expect(valid.controlPhysical == controlPA..<controlPA + UInt64(ArmPerCPUExceptionLayout.minimumSize))
  #expect(valid.stack == stackVA..<stackVA + 2 * page)
  #expect(valid.stackPhysical == stackPA..<stackPA + 2 * page)
  #expect(valid.stackTop == stackVA + 2 * page)

  let wordCount = ArmPerCPUExceptionLayout.minimumSize / 8
  let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
  defer { words.deallocate() }
  words.initialize(repeating: .max)
  let loop = ArmEntrySpeculationControl.branchLoop(iterations: 32)!
  #expect(valid.initializeControlWords(words, speculation: loop, processor: 7))
  #expect(words[4] == 2 | 32 << 8)
  #expect(words[5] == 0)
  #expect(words[6] == 0)
  // The kernel-GCS gate is clear and no exception shadow stack is named.
  #expect(words[ArmPerCPUExceptionLayout.userGCS / 8] == 0)
  #expect(words[ArmPerCPUExceptionLayout.exceptionShadowStack / 8] == 0)
  #expect(words[ArmPerCPUExceptionLayout.activeUserPACKeyBank / 8] == 0)
  #expect(words[ArmPerCPUExceptionLayout.processor / 8] == 7)
  #expect(words[ArmPerCPUExceptionLayout.probeFrameTable / 8] == 0)
  #expect(words[ArmPerCPUExceptionLayout.probeFrameSlots / 8] == 0)
  #expect(words[ArmPerCPUExceptionLayout.probeFrameSlot / 8] == 0)
  let short = UnsafeMutableBufferPointer<UInt64>(start: words.baseAddress, count: wordCount - 1)
  #expect(!valid.initializeControlWords(short, speculation: .none, processor: 7))
  #expect(words[0] == valid.stackTop)
  #expect(words[1] == 0)
  #expect(words[2] == 0)
  #expect(words[3] == 0)

  #expect(valid.writeMemoryTaggingControl(words, value: 1))
  #expect(words[3] == 1)
  #expect(valid.writeMemoryTaggingControl(words, value: 3))
  #expect(words[3] == 3)
  #expect(!valid.writeMemoryTaggingControl(words, value: 4))
  #expect(words[3] == 3)

  // Every negative case mutates one architectural invariant and fails closed.
  #expect(
    ArmPerCPUExceptionStack(
      tables: tables,
      controlVA: controlVA, controlPA: controlPA,
      controlBytes: UInt64(ArmPerCPUExceptionLayout.minimumSize) - 8,
      stackVA: stackVA, stackPA: stackPA) == nil)
  #expect(
    ArmPerCPUExceptionStack(
      tables: tables,
      controlVA: controlVA - 8, controlPA: controlPA, controlBytes: UInt64(ArmPerCPUExceptionLayout.minimumSize),
      stackVA: stackVA, stackPA: stackPA) == nil)
  #expect(
    ArmPerCPUExceptionStack(
      tables: tables,
      controlVA: controlVA, controlPA: controlPA + page, controlBytes: UInt64(ArmPerCPUExceptionLayout.minimumSize),
      stackVA: stackVA, stackPA: stackPA) == nil)
  #expect(
    ArmPerCPUExceptionStack(
      tables: tables,
      controlVA: stackVA, controlPA: controlPA, controlBytes: UInt64(ArmPerCPUExceptionLayout.minimumSize),
      stackVA: stackVA, stackPA: stackPA) == nil)
  #expect(
    ArmPerCPUExceptionStack(
      tables: tables,
      controlVA: controlVA, controlPA: stackPA, controlBytes: UInt64(ArmPerCPUExceptionLayout.minimumSize),
      stackVA: stackVA, stackPA: stackPA) == nil)
  #expect(
    ArmPerCPUExceptionStack(
      tables: tables,
      controlVA: controlVA, controlPA: controlPA, controlBytes: UInt64(ArmPerCPUExceptionLayout.minimumSize),
      stackVA: stackVA + 8, stackPA: stackPA) == nil)

  let shortWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  defer { shortWords.deallocate() }
  shortWords.initialize(repeating: 0)
  #expect(!valid.initializeControlWords(shortWords, speculation: .none, processor: 7))
}

@Test func perCPUExceptionStackAdmitsLPA2KernelRangeAndWidePhysicalMemory() {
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
  let controlPageVA = high + 4 * page
  let stackPA: UInt64 = 1 << 48
  let controlPagePA: UInt64 = stackPA + 4 * page
  let insertedStack0 = tables.insert(virtual: stackVA, physical: stackPA, write: true, execute: false)
  let insertedStack1 = tables.insert(virtual: stackVA + page, physical: stackPA + page, write: true, execute: false)
  let insertedControl = tables.insert(virtual: controlPageVA, physical: controlPagePA, write: true, execute: false)
  #expect(insertedStack0 && insertedStack1 && insertedControl)

  let valid = ArmPerCPUExceptionStack(
    tables: tables,
    controlVA: controlPageVA + 128, controlPA: controlPagePA + 128,
    controlBytes: UInt64(ArmPerCPUExceptionLayout.minimumSize), stackVA: stackVA, stackPA: stackPA)
  #expect(valid != nil)

  // A byte count beyond the output-address regime is refused rather than
  // overflowing the range arithmetic.
  #expect(
    ArmPerCPUExceptionStack(
      tables: tables,
      controlVA: controlPageVA + 128, controlPA: controlPagePA + 128,
      controlBytes: tables.format.physicalLimit + 8,
      stackVA: stackVA, stackPA: stackPA) == nil)
}
