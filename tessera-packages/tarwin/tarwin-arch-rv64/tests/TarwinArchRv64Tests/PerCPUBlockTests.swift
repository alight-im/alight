import Foundation
import KCore
import TarwinArchRv64
import Testing

/// The `.equ` values of the entry assembly, by name.
private func assemblyLayout() throws -> [String: Int] {
  let source = try String(
    contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
        "Sources/TarwinArchRv64Asm/Entry.S"), encoding: .utf8)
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
  let fields: [(String, PartialKeyPath<RvPerCPUControl>, Int)] = [
    ("TARWIN_RV64_PERCPU_EXCEPTION_TOP", \.exceptionStackTop, Rv64PerCPULayout.exceptionStackTop),
    ("TARWIN_RV64_PERCPU_EXCEPTION_NESTING", \.exceptionNesting, Rv64PerCPULayout.exceptionNesting),
    ("TARWIN_RV64_PERCPU_ENTRY_T6", \.entryT6, Rv64PerCPULayout.entryT6),
    ("TARWIN_RV64_PERCPU_ENTRY_SP", \.entrySP, Rv64PerCPULayout.entrySP),
    ("TARWIN_RV64_PERCPU_USER_TP", \.userTP, Rv64PerCPULayout.userTP),
    ("TARWIN_RV64_PERCPU_ENTRY_T4", \.entryT4, Rv64PerCPULayout.entryT4),
    ("TARWIN_RV64_PERCPU_ENTRY_T5", \.entryT5, Rv64PerCPULayout.entryT5),
    ("TARWIN_RV64_PERCPU_ENTRY_USER_SSP", \.entryUserSSP, Rv64PerCPULayout.entryUserSSP),
    ("TARWIN_RV64_PERCPU_KERNEL_SSP", \.kernelSSP, Rv64PerCPULayout.kernelSSP),
    ("TARWIN_RV64_PERCPU_THREAD_WORK", \.threadWork, Rv64PerCPULayout.threadWork),
    ("TARWIN_RV64_PERCPU_THREAD_STACK_TOP", \.threadStackTop, Rv64PerCPULayout.threadStackTop),
    ("TARWIN_RV64_PERCPU_SPECULATION", \.speculation, Rv64PerCPULayout.speculation),
    ("TARWIN_RV64_PERCPU_PROCESSOR", \.processor, Rv64PerCPULayout.processor),
    ("TARWIN_RV64_PERCPU_PROBE_FRAME_TABLE", \.probeFrameTable, Rv64PerCPULayout.probeFrameTable),
    ("TARWIN_RV64_PERCPU_PROBE_FRAME_SLOTS", \.probeFrameSlots, Rv64PerCPULayout.probeFrameSlots),
    ("TARWIN_RV64_PERCPU_PROBE_FRAME_SLOT", \.probeFrameSlot, Rv64PerCPULayout.probeFrameSlot),
  ]
  for (name, field, swiftOffset) in fields {
    let stored = MemoryLayout<RvPerCPUControl>.offset(of: field)
    #expect(stored == assembly[name], "\(name)")
    #expect(stored == swiftOffset, "\(name)")
  }
  #expect(MemoryLayout<RvPerCPUControl>.stride == assembly["TARWIN_RV64_PERCPU_CONTROL_SIZE"])
  #expect(MemoryLayout<RvPerCPUControl>.stride == Rv64PerCPULayout.minimumSize)
}

private struct Accounting: Equatable {
  var interrupts: UInt64
  var flag: UInt8
}

private func exceptionTop(_ cpu: Int) -> UInt64 { 0xffff_8000_0010_0000 + UInt64(cpu) * 0x10000 }

/// A section's blocks: the control words first, declared variables after
/// them, one independent instance per CPU, none overlapping another.
@Test func perCPUSectionGivesEveryCPUItsOwnInstanceOfEachVariable() throws {
  var section = try #require(RvPerCPUSection())
  let byteDeclared = section.declare(UInt8.self)
  let byte = try #require(byteDeclared)
  let accountingDeclared = section.declare(Accounting.self)
  let accounting = try #require(accountingDeclared)
  let stride = try #require(section.blockStride)
  #expect(stride % RvPerCPUSection.blockAlignment == 0)
  #expect(section.control.byteOffset == 0)

  let cpus = 5
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: cpus * stride, alignment: 64)
  defer { arena.deallocate() }
  // Stale bytes a block must not keep.
  for index in arena.indices { arena[index] = 0xa5 }
  let first = UInt64(UInt(bitPattern: try #require(arena.baseAddress)))

  let mitigation = try #require(RvEntrySpeculationControl.overwrite(branchHistoryIterations: 12, returnStackDepth: 8))
  for cpu in 0..<cpus {
    let base = try #require(section.blockBase(forCPU: cpu, firstBlock: first))
    #expect(
      section.initializeBlock(
        base: base,
        control: RvPerCPUControl(
          exceptionStackTop: exceptionTop(cpu), kernelSSP: exceptionTop(cpu) + 0x4000,
          speculation: mitigation, threadStackTop: exceptionTop(cpu) + 0x8000,
          processor: UInt64(cpu))))
  }
  // What the entry assembly will load, at its own offsets, and zeroed
  // variables behind it.
  for cpu in 0..<cpus {
    let block = UnsafeRawBufferPointer(rebasing: arena[(cpu * stride)..<((cpu + 1) * stride)])
    func word(_ offset: Int) -> UInt64 { block.load(fromByteOffset: offset, as: UInt64.self) }
    #expect(word(Rv64PerCPULayout.exceptionStackTop) == exceptionTop(cpu))
    #expect(word(Rv64PerCPULayout.exceptionNesting) == 0)
    #expect(word(Rv64PerCPULayout.kernelSSP) == exceptionTop(cpu) + 0x4000)
    #expect(word(Rv64PerCPULayout.speculation) == mitigation.rawValue)
    #expect(word(Rv64PerCPULayout.threadWork) == 0)
    #expect(word(Rv64PerCPULayout.threadStackTop) == exceptionTop(cpu) + 0x8000)
    #expect(word(Rv64PerCPULayout.processor) == UInt64(cpu))
    #expect(word(Rv64PerCPULayout.probeFrameTable) == 0)
    #expect(word(Rv64PerCPULayout.probeFrameSlots) == 0)
    #expect(word(Rv64PerCPULayout.probeFrameSlot) == 0)
    for scratch in [
      Rv64PerCPULayout.entryT6, Rv64PerCPULayout.entrySP, Rv64PerCPULayout.userTP,
      Rv64PerCPULayout.entryT4, Rv64PerCPULayout.entryT5, Rv64PerCPULayout.entryUserSSP,
    ] { #expect(word(scratch) == 0) }
    #expect(block[Rv64PerCPULayout.minimumSize...].allSatisfy { $0 == 0 })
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
    #expect(control.pointee.processor == UInt64(cpu))
    #expect(control.pointee.probeFrameSlot == 0)
  }
}

/// The block a section writes is the block the word-buffer initializer
/// writes: the two ways of building a control block agree on every word.
@Test func perCPUSectionWritesTheSameControlWordsAsTheWordInitializer() throws {
  let section = try #require(RvPerCPUSection())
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
  let mitigation = try #require(RvEntrySpeculationControl.overwrite(branchHistoryIterations: 12, returnStackDepth: 8))
  #expect(
    section.initializeBlock(
      base: UInt64(UInt(bitPattern: try #require(bySection.baseAddress))),
      control: RvPerCPUControl(
        exceptionStackTop: exceptionTop(1), kernelSSP: exceptionTop(2), speculation: mitigation,
        processor: 1)))
  #expect(
    initializeRv64PerCPUControlBlock(
      UnsafeMutableBufferPointer(
        start: try #require(byWords.baseAddress).assumingMemoryBound(to: UInt64.self),
        count: Rv64PerCPULayout.minimumSize / 8),
      exceptionStackTop: exceptionTop(1), kernelSSP: exceptionTop(2), speculation: mitigation,
      processor: 1))
  let size = Rv64PerCPULayout.minimumSize
  #expect(bySection[..<size].elementsEqual(byWords[..<size]))
}

@Test func perCPUSectionRefusesBlocksTheEntryAssemblyCannotUse() throws {
  var section = try #require(RvPerCPUSection())
  let wordDeclared = section.declare(UInt64.self)
  let word = try #require(wordDeclared)
  let stride = try #require(section.blockStride)
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * stride, alignment: 64)
  defer { arena.deallocate() }
  let first = UInt64(UInt(bitPattern: try #require(arena.baseAddress)))
  let mitigation = try #require(RvEntrySpeculationControl.overwrite(branchHistoryIterations: 12, returnStackDepth: 8))
  let top = exceptionTop(0)
  func control(_ exception: UInt64, _ second: UInt64, thread: UInt64 = 0) -> RvPerCPUControl {
    RvPerCPUControl(
      exceptionStackTop: exception, kernelSSP: second, speculation: mitigation,
      threadStackTop: thread, processor: 0)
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
  // Logical processor and probe publication words are composition-owned
  // control evidence. An out-of-range dense number, or probe state supplied
  // before the validated publication operation, is not a boot block.
  var denseOutOfRange = control(top, top)
  denseOutOfRange.processor = RvLogicalProcessor.limit
  #expect(!section.initializeBlock(base: first, control: denseOutOfRange))
  var prematureProbePublication = control(top, top)
  prematureProbePublication.probeFrameSlot = 0xffff_8000_5000_0000
  #expect(!section.initializeBlock(base: first, control: prematureProbePublication))
  #expect(section.initializeBlock(base: first, control: control(top, top)))

  // A variable declared in another section does not resolve in this one
  // when this one is too small to hold it.
  var larger = try #require(RvPerCPUSection())
  _ = larger.declare(UInt64.self)
  _ = larger.declare(UInt64.self)
  let beyondDeclared = larger.declare(UInt64.self)
  let beyond = try #require(beyondDeclared)
  #expect(section.slot(beyond, forCPU: 0, firstBlock: first) == nil)
}
