import TarwinArchX64
import Testing

/// Behavioral validation of the dense logical-processor frame-slot table the
/// architecture exports to native-probe helpers.
@Test func probeFrameTablePublicationIndexesTheLogicalProcessorsSlot() throws {
  let base = UInt64(0xffff_8000_0040_0000)
  let slots = UInt64(128)
  let publication = try #require(
    X64ProbeFrameTablePublication(processor: 37, tableBase: base, slotCount: slots))
  #expect(publication.processor == 37)
  #expect(publication.tableBase == base)
  #expect(publication.slotCount == slots)
  #expect(publication.slotAddress == base + 37 * X64NativeProbe.frameSlotBytes)
  #expect(publication.lastByte == base + slots * X64NativeProbe.frameSlotBytes - 1)

  // The range rule follows the paging mode composition admitted. An LA57-only
  // kernel-half address is impossible evidence in four-level mode and exact
  // evidence when five-level paging is active.
  let la57Only = UInt64(0xff00_0000_0000_0000)
  #expect(x64CanonicalKernelAddress(la57Only, la57: true))
  #expect(X64ProbeFrameTablePublication(processor: 0, tableBase: la57Only, slotCount: 1) == nil)
  #expect(
    X64ProbeFrameTablePublication(processor: 0, tableBase: la57Only, slotCount: 1, la57: true)
      != nil)
}

@Test func probeFrameTablePublicationRefusesMalformedEvidenceWithoutPartialOutput() {
  let base = UInt64(0xffff_8000_0040_0000)
  #expect(X64ProbeFrameTablePublication(processor: 0, tableBase: 0, slotCount: 1) == nil)
  #expect(X64ProbeFrameTablePublication(processor: 0, tableBase: base + 4, slotCount: 1) == nil)
  #expect(X64ProbeFrameTablePublication(processor: 0, tableBase: base, slotCount: 0) == nil)
  #expect(X64ProbeFrameTablePublication(processor: 1, tableBase: base, slotCount: 1) == nil)
  #expect(
    X64ProbeFrameTablePublication(
      processor: 0, tableBase: base, slotCount: X64NativeProbe.processorLimit + 1) == nil)
  // A low-half or noncanonical table is not kernel memory the helper entries
  // may read in an interrupt.
  #expect(X64ProbeFrameTablePublication(processor: 0, tableBase: 0x1000, slotCount: 1) == nil)
  #expect(
    X64ProbeFrameTablePublication(
      processor: 0, tableBase: 0x0000_7fff_ffff_f000, slotCount: 2) == nil)
  // The multiplication itself is bounded by the processor limit, but the
  // inclusive end still has to fit in the address space. Ending exactly at
  // UInt64.max is valid; one entry beyond it is the overflowing case.
  #expect(
    X64ProbeFrameTablePublication(
      processor: 0, tableBase: UInt64.max - 15, slotCount: 3) == nil)
  #expect(
    X64ProbeFrameTablePublication(
      processor: 0, tableBase: UInt64.max - 15, slotCount: 2) != nil)
  #expect(
    X64ProbeFrameTablePublication(
      processor: 0, tableBase: UInt64.max - 15, slotCount: 1) != nil)
}

/// Scale coverage at the architecture ceiling: validation and indexing cost
/// stays a small fixed calculation for every logical processor, rather than
/// a scan of the table or of machine CPU evidence.
@Test func probeFrameTableValidationCoversTheWholeProcessorCeiling() throws {
  let base = UInt64(0xffff_8000_0080_0000)
  var covered = 0
  for processor in 0..<X64NativeProbe.processorLimit {
    let publication = try #require(
      X64ProbeFrameTablePublication(
        processor: processor, tableBase: base, slotCount: X64NativeProbe.processorLimit))
    #expect(publication.slotAddress == base + processor * X64NativeProbe.frameSlotBytes)
    covered += 1
  }
  #expect(covered == 4096)
  let last = try #require(
    X64ProbeFrameTablePublication(
      processor: X64NativeProbe.processorLimit - 1,
      tableBase: base,
      slotCount: X64NativeProbe.processorLimit))
  #expect(last.lastByte == base + X64NativeProbe.processorLimit * X64NativeProbe.frameSlotBytes - 1)
}


/// Dispatcher-proved recovery is an architecture dispatch outcome only for a
/// kernel-origin synchronous trap. It is validated as kernel text before it
/// enters the dispatcher and takes precedence over copy fixup because probe
/// text is not kernel copy implementation.
@Test func kernelTrapRecoveryEvidenceEntersExceptionDispatchBeforePanic() throws {
  let landing = UInt64(0xffff_8000_0000_b000)
  let state = UInt64(0xffff_8000_3000_2000)
  #expect(X64ProbeTrapRecovery(programCounter: 0x4000, argument: state) == nil)
  #expect(X64ProbeTrapRecovery(programCounter: landing + 1, argument: state) != nil)
  let recovery = try #require(
    X64ProbeTrapRecovery(programCounter: landing, argument: state))

  let copyFaults = X64ExpectedUserCopyFaults(
    load8Access: 0x1000, load8Fixup: 0x1010,
    store8Access: 0x1020, store8Fixup: 0x1030,
    copyinHeadAccess: 0x2000, copyinChunkAccess: 0x2010,
    copyinTailAccess: 0x2020, copyinFixup: 0x2040,
    copyoutHeadAccess: 0x3000, copyoutChunkAccess: 0x3010,
    copyoutTailAccess: 0x3020, copyoutFixup: 0x3040)
  #expect(
    x64ExceptionDisposition(
      vector: UInt64(X64ExceptionVector.invalidOpcode.rawValue),
      errorCode: 0,
      instructionPointer: 0x2000,
      fromUser: false,
      probeRecovery: recovery,
      copyFaults: copyFaults) == .nativeProbeTrap(recovery))
  #expect(
    x64ExceptionDisposition(
      vector: UInt64(X64ExceptionVector.invalidOpcode.rawValue),
      errorCode: 0,
      instructionPointer: 0x2000,
      fromUser: true,
      probeRecovery: recovery,
      copyFaults: copyFaults) == .userFault(.undefinedInstruction))
  #expect(
    x64ExceptionDisposition(
      vector: 32,
      errorCode: 0,
      instructionPointer: 0x2000,
      fromUser: false,
      probeRecovery: recovery,
      copyFaults: copyFaults) == .interrupt)
}

/// Kernel trap recovery mutation is exact: RIP and RDI are the only general
/// frame words replaced, while the interrupted stack and interrupt state stay
/// exactly as delivery recorded them.
@Test func kernelTrapResumeRedirectsProgramCounterAndFirstArgumentOnly() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard var frame = X64TrapFrame(bytes: storage) else {
    Issue.record("frame init")
    return
  }
  let base = try #require(storage.baseAddress)
  func store(_ value: UInt64, _ offset: Int) {
    base.storeBytes(of: value, toByteOffset: offset, as: UInt64.self)
  }
  store(0xffff_8000_dead_beef, X64TrapLayout.rip)
  store(0xaaaa_5555_0000_ffff, X64TrapLayout.rdi)
  store(0xffff_8000_2000_0000, X64TrapLayout.rsp)
  store(0x202, X64TrapLayout.rflags)
  store(14, X64TrapLayout.vector)
  store(0x1234_5678, X64TrapLayout.error)

  let landing = UInt64(0xffff_8000_0000_9000)
  let state = UInt64(0xffff_8000_3000_1000)
  let resumed = frame.resumeKernelTrap(programCounter: landing, argument: state)
  #expect(resumed)
  #expect(frame.instructionPointer == landing)
  #expect(frame.integerRegister(5) == state)
  #expect(frame.integerRegister(7) == 0xffff_8000_2000_0000)
  #expect(frame.flags == 0x202)
  #expect(frame.vector == 14)
  #expect(frame.errorCode == 0x1234_5678)

  // A user-origin frame is exception evidence, never a native-probe kernel
  // trap, and a low-half target is not kernel text. Both refusals leave the
  // prior redirect intact.
  store(1, X64TrapLayout.fromUser)
  let userResumeRefused = !frame.resumeKernelTrap(programCounter: landing, argument: 1)
  #expect(userResumeRefused)
  store(0, X64TrapLayout.fromUser)
  let lowResumeRefused = !frame.resumeKernelTrap(programCounter: 0x4000, argument: 1)
  #expect(lowResumeRefused)
  #expect(frame.instructionPointer == landing)
  #expect(frame.integerRegister(5) == state)
}

/// FRED carries the interrupted indirect-branch tracking expectation in its
/// CS auxiliary word. Redirecting to a fixed recovery pad retires that
/// expectation; all other FRED evidence is preserved.
@Test func kernelTrapResumeClearsOnlyFredLandingPadExpectation() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard var frame = X64TrapFrame(bytes: storage) else {
    Issue.record("frame init")
    return
  }
  let base = try #require(storage.baseAddress)
  let fredCS = try #require(X64FREDCS(selector: 0x08, stackLevel: 2, waitingForEvent: true))
  base.storeBytes(of: UInt64(1), toByteOffset: X64TrapLayout.fred, as: UInt64.self)
  base.storeBytes(of: fredCS.rawValue, toByteOffset: X64TrapLayout.fredCS, as: UInt64.self)

  let landing = UInt64(0xffff_8000_0000_a000)
  let recovery = try #require(X64ProbeTrapRecovery(programCounter: landing, argument: 99))
  let fredResumed = frame.resumeKernelTrap(recovery)
  #expect(fredResumed)
  let resumedCSValue = frame.fredCS
  let resumedCS = try #require(resumedCSValue)
  #expect(!resumedCS.waitingForEvent)
  #expect(resumedCS.selector == 0x08)
  #expect(resumedCS.stackLevel == 2)
  #expect(frame.instructionPointer == landing)
  #expect(frame.integerRegister(5) == 99)
}
