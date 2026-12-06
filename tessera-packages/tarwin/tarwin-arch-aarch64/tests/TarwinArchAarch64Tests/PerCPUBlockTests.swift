import Foundation
import KCore
import TarwinArchAarch64
import Testing

/// The `.equ` values of the entry assembly's layout header, by name.
private func assemblyLayout() throws -> [String: Int] {
  let header = try String(
    contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
        "Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"), encoding: .utf8)
  var values: [String: Int] = [:]
  for line in header.split(separator: "\n") {
    let parts = line.split(whereSeparator: { $0 == " " || $0 == "," })
    if parts.count == 3, parts[0] == ".equ", let value = Int(parts[2]) {
      values[String(parts[1])] = value
    }
  }
  return values
}

/// Parity: the per-CPU control variable's stored layout is the one the entry
/// assembly addresses from TPIDR_EL1.
@Test func perCPUControlVariableHasTheEntryAssemblysLayout() throws {
  let assembly = try assemblyLayout()
  let fields: [(String, PartialKeyPath<ArmPerCPUControl>, Int)] = [
    ("TARWIN_PERCPU_EXCEPTION_TOP", \.exceptionStackTop, ArmPerCPUExceptionLayout.exceptionStackTop),
    ("TARWIN_PERCPU_EXCEPTION_NESTING", \.exceptionNesting, ArmPerCPUExceptionLayout.exceptionNesting),
    ("TARWIN_PERCPU_USER_GCS", \.userGCS, ArmPerCPUExceptionLayout.userGCS),
    ("TARWIN_PERCPU_MTE", \.memoryTagging, ArmPerCPUExceptionLayout.memoryTagging),
    ("TARWIN_PERCPU_SPECULATION", \.speculation, ArmPerCPUExceptionLayout.speculation),
    ("TARWIN_PERCPU_THREAD_WORK", \.threadWork, ArmPerCPUExceptionLayout.threadWork),
    ("TARWIN_PERCPU_THREAD_STACK_TOP", \.threadStackTop, ArmPerCPUExceptionLayout.threadStackTop),
    (
      "TARWIN_PERCPU_EXCEPTION_GCS", \.exceptionShadowStack,
      ArmPerCPUExceptionLayout.exceptionShadowStack
    ),
    (
      "TARWIN_PERCPU_USER_PAC_BANK", \.activeUserPACKeyBank,
      ArmPerCPUExceptionLayout.activeUserPACKeyBank
    ),
    ("TARWIN_PERCPU_PROCESSOR", \.processor, ArmPerCPUExceptionLayout.processor),
    (
      "TARWIN_PERCPU_PROBE_FRAME_TABLE", \.probeFrameTable,
      ArmPerCPUExceptionLayout.probeFrameTable
    ),
    (
      "TARWIN_PERCPU_PROBE_FRAME_SLOTS", \.probeFrameSlots,
      ArmPerCPUExceptionLayout.probeFrameSlots
    ),
    (
      "TARWIN_PERCPU_PROBE_FRAME_SLOT", \.probeFrameSlot,
      ArmPerCPUExceptionLayout.probeFrameSlot
    ),
  ]
  for (name, field, swiftOffset) in fields {
    let stored = MemoryLayout<ArmPerCPUControl>.offset(of: field)
    #expect(stored == assembly[name], "\(name)")
    #expect(stored == swiftOffset, "\(name)")
  }
  #expect(MemoryLayout<ArmPerCPUControl>.stride == assembly["TARWIN_PERCPU_CONTROL_SIZE"])
  #expect(MemoryLayout<ArmPerCPUControl>.stride == ArmPerCPUExceptionLayout.minimumSize)
}

private struct Accounting: Equatable {
  var interrupts: UInt64
  var flag: UInt8
}

/// A section's blocks: the control words first, declared variables after
/// them, one independent instance per CPU, none overlapping another.
@Test func perCPUSectionGivesEveryCPUItsOwnInstanceOfEachVariable() throws {
  var section = try #require(ArmPerCPUSection())
  let byteDeclared = section.declare(UInt8.self)
  let byte = try #require(byteDeclared)
  let accountingDeclared = section.declare(Accounting.self)
  let accounting = try #require(accountingDeclared)
  let stride = try #require(section.blockStride)
  #expect(stride % ArmPerCPUSection.blockAlignment == 0)
  #expect(section.control.byteOffset == 0)

  let cpus = 5
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: cpus * stride, alignment: 64)
  defer { arena.deallocate() }
  // Stale bytes a block must not keep.
  for index in arena.indices { arena[index] = 0xa5 }
  let first = UInt64(UInt(bitPattern: try #require(arena.baseAddress)))

  let mitigation = ArmEntrySpeculationControl.clearInstruction
  for cpu in 0..<cpus {
    let base = try #require(section.blockBase(forCPU: cpu, firstBlock: first))
    let top = 0xffff_8000_0010_0000 + UInt64(cpu) * 0x10000
    #expect(
      section.initializeBlock(
        base: base,
        control: ArmPerCPUControl(
          exceptionStackTop: top, speculation: mitigation, threadStackTop: top + 0x8000,
          processor: UInt64(cpu))))
  }
  // What the entry assembly will load, at its own offsets, and zeroed
  // variables behind it.
  for cpu in 0..<cpus {
    let block = UnsafeRawBufferPointer(rebasing: arena[(cpu * stride)..<((cpu + 1) * stride)])
    let top = 0xffff_8000_0010_0000 + UInt64(cpu) * 0x10000
    #expect(
      block.load(fromByteOffset: ArmPerCPUExceptionLayout.exceptionStackTop, as: UInt64.self) == top)
    #expect(
      block.load(fromByteOffset: ArmPerCPUExceptionLayout.exceptionNesting, as: UInt64.self) == 0)
    #expect(block.load(fromByteOffset: ArmPerCPUExceptionLayout.userGCS, as: UInt64.self) == 0)
    #expect(
      block.load(fromByteOffset: ArmPerCPUExceptionLayout.memoryTagging, as: UInt64.self) == 0)
    #expect(
      block.load(fromByteOffset: ArmPerCPUExceptionLayout.speculation, as: UInt64.self)
        == mitigation.rawValue)
    #expect(block.load(fromByteOffset: ArmPerCPUExceptionLayout.threadWork, as: UInt64.self) == 0)
    #expect(
      block.load(fromByteOffset: ArmPerCPUExceptionLayout.threadStackTop, as: UInt64.self)
        == top + 0x8000)
    #expect(block.load(fromByteOffset: ArmPerCPUExceptionLayout.activeUserPACKeyBank, as: UInt64.self) == 0)
    #expect(
      block.load(fromByteOffset: ArmPerCPUExceptionLayout.processor, as: UInt64.self) == UInt64(cpu))
    #expect(block.load(fromByteOffset: ArmPerCPUExceptionLayout.probeFrameTable, as: UInt64.self) == 0)
    #expect(block.load(fromByteOffset: ArmPerCPUExceptionLayout.probeFrameSlots, as: UInt64.self) == 0)
    #expect(block.load(fromByteOffset: ArmPerCPUExceptionLayout.probeFrameSlot, as: UInt64.self) == 0)
    #expect(block[ArmPerCPUExceptionLayout.minimumSize...].allSatisfy { $0 == 0 })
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
    #expect(try #require(section.slot(byte, forCPU: cpu, firstBlock: first)).pointee == UInt8(0xf0 + cpu))
    let control = try #require(section.slot(section.control, forCPU: cpu, firstBlock: first))
    #expect(control.pointee.exceptionStackTop == 0xffff_8000_0010_0000 + UInt64(cpu) * 0x10000)
    #expect(control.pointee.exceptionNesting == 0)
    #expect(control.pointee.threadWork == 0)
    #expect(control.pointee.activeUserPACKeyBank == 0)
  }
}

@Test func perCPUSectionRefusesBlocksTheEntryAssemblyCannotUse() throws {
  var section = try #require(ArmPerCPUSection())
  let wordDeclared = section.declare(UInt64.self)
  let word = try #require(wordDeclared)
  let stride = try #require(section.blockStride)
  let arena = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * stride, alignment: 64)
  defer { arena.deallocate() }
  let first = UInt64(UInt(bitPattern: try #require(arena.baseAddress)))
  let mitigation = ArmEntrySpeculationControl.clearInstruction
  let good = ArmPerCPUControl(
    exceptionStackTop: 0xffff_8000_0010_0000, speculation: mitigation, processor: 0)

  // A block base the assembly's alignment rule excludes.
  #expect(!section.initializeBlock(base: first + 8, control: good))
  #expect(!section.initializeBlock(base: 0, control: good))
  #expect(section.blockBase(forCPU: 0, firstBlock: first + 8) == nil)
  #expect(section.slot(word, forCPU: 0, firstBlock: first + 8) == nil)
  #expect(section.slot(word, forCPU: -1, firstBlock: first) == nil)
  // An exception stack top that is absent or not a stack alignment.
  #expect(
    !section.initializeBlock(
      base: first,
      control: ArmPerCPUControl(exceptionStackTop: 0, speculation: mitigation, processor: 0)))
  #expect(
    !section.initializeBlock(
      base: first,
      control: ArmPerCPUControl(
        exceptionStackTop: 0xffff_8000_0010_0008, speculation: mitigation, processor: 0)))
  #expect(
    !section.initializeBlock(
      base: first,
      control: ArmPerCPUControl(
        exceptionStackTop: 0xffff_8000_0010_0000, speculation: mitigation, threadStackTop: 4,
        processor: 0)))
  #expect(section.initializeBlock(base: first, control: good))

  // A variable declared in another section does not resolve in this one
  // when this one is too small to hold it.
  var larger = try #require(ArmPerCPUSection())
  _ = larger.declare(UInt64.self)
  _ = larger.declare(UInt64.self)
  let beyondDeclared = larger.declare(UInt64.self)
  let beyond = try #require(beyondDeclared)
  #expect(section.slot(beyond, forCPU: 0, firstBlock: first) == nil)
}

@Test func userGCSPublicationPreservesEveryOtherOptionalStateBit() throws {
  let current = ArmPerCPUExceptionLayout.kernelGCSActive
    | ArmPerCPUExceptionLayout.userPermissionOverlayActive
  let published = try #require(
    ArmPerCPUControl.userGCSPublicationWord(
      current: current, machineWideFeatures: [.gcs], exceptionNesting: 0))
  #expect(published == current | ArmPerCPUExceptionLayout.userGCSActive)
}

@Test func userGCSPublicationIsIdempotentBeforeTheFirstException() throws {
  let current = ArmPerCPUExceptionLayout.userGCSActive
    | ArmPerCPUExceptionLayout.kernelGCSActive
  let published = try #require(
    ArmPerCPUControl.userGCSPublicationWord(
      current: current, machineWideFeatures: [.gcs], exceptionNesting: 0))
  #expect(published == current)
}

@Test func userGCSPublicationRefusesMissingMachineWideEvidence() {
  #expect(
    ArmPerCPUControl.userGCSPublicationWord(
      current: 0, machineWideFeatures: [], exceptionNesting: 0) == nil)
}

@Test func userGCSPublicationRefusesAFrameCapturedBeforeTheGate() {
  #expect(
    ArmPerCPUControl.userGCSPublicationWord(
      current: 0, machineWideFeatures: [.gcs], exceptionNesting: 1) == nil)
}

@Test func userPermissionOverlayPublicationPreservesEveryOtherOptionalStateBit() throws {
  let current = ArmPerCPUExceptionLayout.userGCSActive
    | ArmPerCPUExceptionLayout.kernelGCSActive
  let published = try #require(
    ArmPerCPUControl.userPermissionOverlayPublicationWord(
      current: current, machineWideFeatures: [.stage1PermissionOverlay], exceptionNesting: 0))
  #expect(published == current | ArmPerCPUExceptionLayout.userPermissionOverlayActive)
}

@Test func userPermissionOverlayPublicationIsIdempotentBeforeTheFirstException() throws {
  let current = ArmPerCPUExceptionLayout.userGCSActive
    | ArmPerCPUExceptionLayout.userPermissionOverlayActive
  let published = try #require(
    ArmPerCPUControl.userPermissionOverlayPublicationWord(
      current: current, machineWideFeatures: [.stage1PermissionOverlay], exceptionNesting: 0))
  #expect(published == current)
}

@Test func userPermissionOverlayPublicationRefusesMissingMachineWideEvidence() {
  #expect(
    ArmPerCPUControl.userPermissionOverlayPublicationWord(
      current: 0, machineWideFeatures: [], exceptionNesting: 0) == nil)
}

@Test func userPermissionOverlayPublicationRefusesAFrameCapturedBeforeTheGate() {
  #expect(
    ArmPerCPUControl.userPermissionOverlayPublicationWord(
      current: 0, machineWideFeatures: [.stage1PermissionOverlay], exceptionNesting: 1) == nil)
}

@Test func userPACKeySeparationPublicationPreservesEveryOtherOptionalStateBit() throws {
  let current = ArmPerCPUExceptionLayout.userGCSActive
    | ArmPerCPUExceptionLayout.kernelGCSActive
    | ArmPerCPUExceptionLayout.userPermissionOverlayActive
  let published = try #require(
    ArmPerCPUControl.userPACKeySeparationPublicationWord(
      current: current, machineSupported: true, kernelControlFlowEnabled: true,
      exceptionNesting: 0))
  #expect(published == current | ArmPerCPUExceptionLayout.userPACKeySeparationActive)
}

@Test func userPACKeySeparationPublicationRefusesMissingProofsOrAFrameBeforeTheGate() {
  #expect(
    ArmPerCPUControl.userPACKeySeparationPublicationWord(
      current: 0, machineSupported: false, kernelControlFlowEnabled: true,
      exceptionNesting: 0) == nil)
  #expect(
    ArmPerCPUControl.userPACKeySeparationPublicationWord(
      current: 0, machineSupported: true, kernelControlFlowEnabled: false,
      exceptionNesting: 0) == nil)
  #expect(
    ArmPerCPUControl.userPACKeySeparationPublicationWord(
      current: 0, machineSupported: true, kernelControlFlowEnabled: true,
      exceptionNesting: 1) == nil)
}

@Test func userPACKeySeparationPublicationIsIdempotentBeforeTheFirstException() throws {
  let current = ArmPerCPUExceptionLayout.userGCSActive
    | ArmPerCPUExceptionLayout.userPACKeySeparationActive
  let published = try #require(
    ArmPerCPUControl.userPACKeySeparationPublicationWord(
      current: current, machineSupported: true, kernelControlFlowEnabled: true,
      exceptionNesting: 0))
  #expect(published == current)
}
