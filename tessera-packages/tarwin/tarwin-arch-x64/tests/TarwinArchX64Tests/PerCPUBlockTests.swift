import Foundation
import KCore
import TarwinArchX64
import Testing

/// The `.equ` values of the entry assembly, by name.
private func assemblyLayout() throws -> [String: Int] {
  let source = try String(
    contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
        "Sources/TarwinArchX64Asm/Entry.S"), encoding: .utf8)
  var values: [String: Int] = [:]
  for line in source.split(separator: "\n") {
    let parts = line.split(whereSeparator: { $0 == " " || $0 == "," })
    if parts.count == 3, parts[0] == ".equ", let value = Int(parts[2]) {
      values[String(parts[1])] = value
    }
  }
  return values
}

/// Parity: the per-CPU control variable's stored layout is the one the entry
/// assembly addresses from the per-CPU base.
@Test func perCPUControlVariableHasTheEntryAssemblysLayout() throws {
  let assembly = try assemblyLayout()
  let fields: [(String, PartialKeyPath<X64PerCPUControl>, Int)] = [
    ("TARWIN_X64_PERCPU_EXCEPTION_TOP", \.exceptionStackTop, X64PerCPULayout.exceptionStackTop),
    ("TARWIN_X64_PERCPU_EXCEPTION_NESTING", \.exceptionNesting, X64PerCPULayout.exceptionNesting),
    ("TARWIN_X64_PERCPU_SYSCALL_TOP", \.syscallStackTop, X64PerCPULayout.syscallStackTop),
    ("TARWIN_X64_PERCPU_USER_RSP", \.userStackScratch, X64PerCPULayout.userStackScratch),
    ("TARWIN_X64_PERCPU_USER_SS", \.userSS, X64PerCPULayout.userSS),
    ("TARWIN_X64_PERCPU_USER_CS", \.userCS, X64PerCPULayout.userCS),
    ("TARWIN_X64_PERCPU_SPECULATION", \.speculation, X64PerCPULayout.speculation),
    ("TARWIN_X64_PERCPU_THREAD_WORK", \.threadWork, X64PerCPULayout.threadWork),
    ("TARWIN_X64_PERCPU_THREAD_STACK_TOP", \.threadStackTop, X64PerCPULayout.threadStackTop),
    ("TARWIN_X64_PERCPU_PROCESSOR", \.processor, X64PerCPULayout.processor),
    ("TARWIN_X64_PERCPU_PROBE_FRAME_TABLE", \.probeFrameTable, X64PerCPULayout.probeFrameTable),
    ("TARWIN_X64_PERCPU_PROBE_FRAME_SLOTS", \.probeFrameSlots, X64PerCPULayout.probeFrameSlots),
    ("TARWIN_X64_PERCPU_PROBE_FRAME_SLOT", \.probeFrameSlot, X64PerCPULayout.probeFrameSlot),
    ("TARWIN_X64_PERCPU_RESERVED", \.reserved0, X64PerCPULayout.reserved),
  ]
  for (name, field, swiftOffset) in fields {
    let stored = MemoryLayout<X64PerCPUControl>.offset(of: field)
    #expect(stored == assembly[name], "\(name)")
    #expect(stored == swiftOffset, "\(name)")
  }
  #expect(MemoryLayout<X64PerCPUControl>.stride == assembly["TARWIN_X64_PERCPU_CONTROL_SIZE"])
  #expect(MemoryLayout<X64PerCPUControl>.stride == X64PerCPULayout.minimumSize)
}

private struct Accounting: Equatable {
  var interrupts: UInt64
  var flag: UInt8
}

private func exceptionTop(_ cpu: Int) -> UInt64 { 0xffff_8000_0010_0000 + UInt64(cpu) * 0x10000 }

/// A section's blocks: the control words first, declared variables after
/// them, one independent instance per CPU, none overlapping another.
@Test func perCPUSectionGivesEveryCPUItsOwnInstanceOfEachVariable() throws {
  var section = try #require(X64PerCPUSection())
  let byteDeclared = section.declare(UInt8.self)
  let byte = try #require(byteDeclared)
  let accountingDeclared = section.declare(Accounting.self)
  let accounting = try #require(accountingDeclared)
  let stride = try #require(section.blockStride)
  #expect(stride % X64PerCPUSection.blockAlignment == 0)
  #expect(section.control.byteOffset == 0)

  let cpus = 5
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: cpus * stride, alignment: 64)
  defer { arena.deallocate() }
  // Stale bytes a block must not keep.
  for index in arena.indices { arena[index] = 0xa5 }
  let first = UInt64(UInt(bitPattern: try #require(arena.baseAddress)))

  let mitigation = try #require(X64EntrySpeculationControl(branchHistory: .long, fillReturnStack: true))
  for cpu in 0..<cpus {
    let base = try #require(section.blockBase(forCPU: cpu, firstBlock: first))
    #expect(
      section.initializeBlock(
        base: base,
        control: X64PerCPUControl(
          exceptionStackTop: exceptionTop(cpu), syscallStackTop: exceptionTop(cpu) + 0x4000,
          speculation: mitigation, threadStackTop: exceptionTop(cpu) + 0x8000, processor: UInt64(cpu))))
  }
  // What the entry assembly will load, at its own offsets, and zeroed
  // variables behind it.
  for cpu in 0..<cpus {
    let block = UnsafeRawBufferPointer(rebasing: arena[(cpu * stride)..<((cpu + 1) * stride)])
    func word(_ offset: Int) -> UInt64 { block.load(fromByteOffset: offset, as: UInt64.self) }
    #expect(word(X64PerCPULayout.exceptionStackTop) == exceptionTop(cpu))
    #expect(word(X64PerCPULayout.exceptionNesting) == 0)
    #expect(word(X64PerCPULayout.syscallStackTop) == exceptionTop(cpu) + 0x4000)
    #expect(word(X64PerCPULayout.speculation) == mitigation.rawValue)
    #expect(word(X64PerCPULayout.threadWork) == 0)
    #expect(word(X64PerCPULayout.threadStackTop) == exceptionTop(cpu) + 0x8000)
    #expect(word(X64PerCPULayout.userStackScratch) == 0)
    #expect(word(X64PerCPULayout.userSS) == X64SegmentLayout.userData)
    #expect(word(X64PerCPULayout.userCS) == X64SegmentLayout.userCode)
    #expect(word(X64PerCPULayout.processor) == UInt64(cpu))
    #expect(word(X64PerCPULayout.probeFrameTable) == 0)
    #expect(word(X64PerCPULayout.probeFrameSlots) == 0)
    #expect(word(X64PerCPULayout.probeFrameSlot) == 0)
    #expect(word(X64PerCPULayout.reserved) == 0)
    #expect(word(X64PerCPULayout.minimumSize - 8) == 0)
    #expect(block[X64PerCPULayout.minimumSize...].allSatisfy { $0 == 0 })
  }

  // Writes to one CPU's instances change no other CPU's and no control word.
  for cpu in 0..<cpus {
    let slot = try #require(section.slot(accounting, forCPU: cpu, firstBlock: first))
    slot.pointee = Accounting(interrupts: UInt64(cpu) &* 0x0101_0101_0101_0101 | 0x80, flag: 0xff)
    try #require(section.slot(byte, forCPU: cpu, firstBlock: first)).pointee = UInt8(0xf0 + cpu)
  }
  for cpu in 0..<cpus {
    let slot = try #require(section.slot(accounting, forCPU: cpu, firstBlock: first))
    #expect(
      slot.pointee
        == Accounting(interrupts: UInt64(cpu) &* 0x0101_0101_0101_0101 | 0x80, flag: 0xff))
    #expect(
      try #require(section.slot(byte, forCPU: cpu, firstBlock: first)).pointee == UInt8(0xf0 + cpu))
    let control = try #require(section.slot(section.control, forCPU: cpu, firstBlock: first))
    #expect(control.pointee.exceptionStackTop == exceptionTop(cpu))
    #expect(control.pointee.exceptionNesting == 0)
    #expect(control.pointee.threadWork == 0)
  }
}

/// The block a section writes is the block the word-buffer initializer
/// writes: the two ways of building a control block agree on every word.
@Test func perCPUSectionWritesTheSameControlWordsAsTheWordInitializer() throws {
  let section = try #require(X64PerCPUSection())
  let stride = try #require(section.blockStride)
  let bySection = UnsafeMutableRawBufferPointer.allocate(byteCount: stride, alignment: 64)
  let byWords = UnsafeMutableRawBufferPointer.allocate(byteCount: stride, alignment: 64)
  defer {
    bySection.deallocate()
    byWords.deallocate()
  }
  for index in 0..<stride {
    bySection[index] = 0x5a
    byWords[index] = 0x5a
  }
  let mitigation = try #require(X64EntrySpeculationControl(branchHistory: .long, fillReturnStack: true))
  #expect(
    section.initializeBlock(
      base: UInt64(UInt(bitPattern: try #require(bySection.baseAddress))),
      control: X64PerCPUControl(
        exceptionStackTop: exceptionTop(1), syscallStackTop: exceptionTop(2), speculation: mitigation, processor: 1)))
  #expect(
    initializeX64PerCPUControlBlock(
      UnsafeMutableBufferPointer(
        start: try #require(byWords.baseAddress).assumingMemoryBound(to: UInt64.self),
        count: X64PerCPULayout.minimumSize / 8),
      exceptionStackTop: exceptionTop(1), syscallStackTop: exceptionTop(2), speculation: mitigation,
      processor: 1))
  let size = X64PerCPULayout.minimumSize
  #expect(bySection[..<size].elementsEqual(byWords[..<size]))
}

@Test func perCPUSectionRefusesBlocksTheEntryAssemblyCannotUse() throws {
  var section = try #require(X64PerCPUSection())
  let wordDeclared = section.declare(UInt64.self)
  let word = try #require(wordDeclared)
  let stride = try #require(section.blockStride)
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * stride, alignment: 64)
  defer { arena.deallocate() }
  let first = UInt64(UInt(bitPattern: try #require(arena.baseAddress)))
  let mitigation = try #require(X64EntrySpeculationControl(branchHistory: .long, fillReturnStack: true))
  let top = exceptionTop(0)
  func control(
    _ exception: UInt64, _ second: UInt64, thread: UInt64 = 0,
    processor: UInt64 = 0
  ) -> X64PerCPUControl {
    X64PerCPUControl(
      exceptionStackTop: exception, syscallStackTop: second, speculation: mitigation,
      threadStackTop: thread, processor: processor)
  }

  // A block base the assembly's alignment rule excludes.
  #expect(!section.initializeBlock(base: first + 8, control: control(top, top)))
  #expect(!section.initializeBlock(base: 0, control: control(top, top)))
  #expect(section.blockBase(forCPU: 0, firstBlock: first + 8) == nil)
  #expect(section.slot(word, forCPU: 0, firstBlock: first + 8) == nil)
  #expect(section.slot(word, forCPU: -1, firstBlock: first) == nil)
  // Stack tops that are absent, outside the kernel half or misaligned.
  #expect(!section.initializeBlock(base: first, control: control(0, top)))
  #expect(!section.initializeBlock(base: first, control: control(top, 0)))
  #expect(!section.initializeBlock(base: first, control: control(0x0000_7000_0010_0000, top)))
  #expect(!section.initializeBlock(base: first, control: control(top + 4, top)))
  #expect(!section.initializeBlock(base: first, control: control(top, top + 4)))
  #expect(!section.initializeBlock(base: first, control: control(top, top, thread: top + 4)))
  #expect(!section.initializeBlock(base: first, control: control(top, top, thread: 0x1000)))
  #expect(
    !section.initializeBlock(
      base: first, control: control(top, top, processor: X64LogicalProcessor.limit)))
  #expect(section.initializeBlock(base: first, control: control(top, top)))

  // A variable declared in another section does not resolve in this one
  // when this one is too small to hold it.
  var larger = try #require(X64PerCPUSection())
  _ = larger.declare(UInt64.self)
  _ = larger.declare(UInt64.self)
  let beyondDeclared = larger.declare(UInt64.self)
  let beyond = try #require(beyondDeclared)
  #expect(section.slot(beyond, forCPU: 0, firstBlock: first) == nil)
}
