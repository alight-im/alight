import TarwinArchAarch64
import Testing

private func nativeProbeESR(_ exceptionClass: UInt64, iss: UInt64 = 0) -> ArmExceptionSyndrome {
  ArmExceptionSyndrome(rawValue: exceptionClass << 26 | iss)
}

private func nativeProbeCopyFaults() -> ArmExpectedUserCopyFaults {
  ArmExpectedUserCopyFaults(
    load8Access: 0x1000, load8Fixup: 0x1010,
    store8Access: 0x1020, store8Fixup: 0x1030,
    copyinHeadAccess: 0x2000, copyinChunkAccess: 0x2010,
    copyinTailAccess: 0x2020, copyinByteAccess: 0x2030,
    copyinFixup: 0x2040,
    copyoutHeadAccess: 0x3000, copyoutChunkAccess: 0x3010,
    copyoutTailAccess: 0x3020, copyoutByteAccess: 0x3030,
    copyoutFixup: 0x3040)
}

/// Behavioral validation of the dense logical-processor frame-slot table the
/// architecture exports to native-probe helpers.
@Test func probeFrameTablePublicationIndexesTheLogicalProcessorsSlot() throws {
  let base = UInt64(0xffff_8000_0040_0000)
  let publication = try #require(
    ArmProbeFrameTablePublication(
      processor: 37, tableBase: base, slotCount: 128, format: .bits48))
  #expect(publication.slotAddress == base + 37 * ArmNativeProbe.frameSlotBytes)
  #expect(publication.lastByte == base + 128 * ArmNativeProbe.frameSlotBytes - 1)

  // Descriptor-format evidence is explicit: the wider LPA2 kernel half is not
  // valid merely because it is a high address on a 48-bit machine.
  let wideOnly = UInt64(0xfff0_0000_0040_0000)
  #expect(
    ArmProbeFrameTablePublication(
      processor: 0, tableBase: wideOnly, slotCount: 1, format: .bits48) == nil)
  #expect(
    ArmProbeFrameTablePublication(
      processor: 0, tableBase: wideOnly, slotCount: 1, format: .bits52) != nil)
}

@Test func probeFrameTablePublicationRefusesMalformedEvidenceWithoutPartialOutput() {
  let base = UInt64(0xffff_8000_0040_0000)
  #expect(
    ArmProbeFrameTablePublication(processor: 0, tableBase: 0, slotCount: 1, format: .bits48)
      == nil)
  #expect(
    ArmProbeFrameTablePublication(
      processor: 0, tableBase: base + 4, slotCount: 1, format: .bits48) == nil)
  #expect(
    ArmProbeFrameTablePublication(
      processor: 0, tableBase: base, slotCount: 0, format: .bits48) == nil)
  #expect(
    ArmProbeFrameTablePublication(
      processor: 1, tableBase: base, slotCount: 1, format: .bits48) == nil)
  #expect(
    ArmProbeFrameTablePublication(
      processor: 0, tableBase: base, slotCount: ArmNativeProbe.processorLimit + 1,
      format: .bits48) == nil)
  // User memory is not dispatcher storage a helper may read in an interrupt.
  #expect(
    ArmProbeFrameTablePublication(
      processor: 0, tableBase: 0x0000_0000_0040_0000, slotCount: 1, format: .bits48) == nil)
  // Ending at UInt64.max is representable; one entry beyond it overflows and
  // is not a truncated table.
  #expect(
    ArmProbeFrameTablePublication(
      processor: 0, tableBase: UInt64.max - 15, slotCount: 2, format: .bits48) != nil)
  #expect(
    ArmProbeFrameTablePublication(
      processor: 0, tableBase: UInt64.max - 15, slotCount: 3, format: .bits48) == nil)
}

/// Scale coverage at the architecture ceiling: validation and indexing stay
/// fixed arithmetic for every logical processor rather than a scan.
@Test func probeFrameTableValidationCoversTheWholeProcessorCeiling() throws {
  let base = UInt64(0xffff_8000_0080_0000)
  var covered = 0
  for processor in 0..<ArmNativeProbe.processorLimit {
    let publication = try #require(
      ArmProbeFrameTablePublication(
        processor: processor,
        tableBase: base,
        slotCount: ArmNativeProbe.processorLimit,
        format: .bits48))
    #expect(publication.slotAddress == base + processor * ArmNativeProbe.frameSlotBytes)
    covered += 1
  }
  #expect(covered == 4096)
}

/// Dispatcher-proved recovery takes precedence over kernel copy fixup because
/// a program counter in the current probe image is failed hit evidence, not
/// kernel copy implementation. User and interrupt slots do not consume it.
@Test func probeRecoveryEntersKernelExceptionDispatchBeforeCopyFixup() throws {
  let landing = UInt64(0xffff_8000_0000_b000)
  let recovery = try #require(
    ArmProbeTrapRecovery(programCounter: landing, argument: 99, format: .bits48))
  let syndrome = nativeProbeESR(0x25, iss: 0x0f)
  let faults = nativeProbeCopyFaults()
  #expect(
    armExceptionDisposition(
      slot: .currentSPxSync,
      syndrome: syndrome,
      exceptionLink: 0x2010,
      probeRecovery: recovery,
      copyFaults: faults) == .nativeProbeTrap(recovery))
  #expect(
    armExceptionDisposition(
      slot: .currentSPxSync,
      syndrome: syndrome,
      exceptionLink: 0x2010,
      copyFaults: faults) == .copyFixup(0x2040))
  #expect(
    armExceptionDisposition(
      slot: .currentSPxIRQ,
      syndrome: syndrome,
      exceptionLink: 0x2010,
      probeRecovery: recovery,
      copyFaults: faults) == .interrupt)
  #expect(ArmProbeTrapRecovery(programCounter: landing + 2, argument: 99, format: .bits48) == nil)
  #expect(ArmProbeTrapRecovery(programCounter: 0x4000, argument: 99, format: .bits48) == nil)
}

/// Kernel trap recovery mutation is exact: ELR and x0 are the only general
/// frame words replaced, while the interrupted stack and syndrome stay as
/// delivery recorded them.
@Test func kernelTrapResumeRedirectsProgramCounterAndFirstArgumentOnly() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard var frame = ArmTrapFrame(bytes: storage) else {
    Issue.record("frame init")
    return
  }
  let base = try #require(storage.baseAddress)
  func store(_ value: UInt64, _ offset: Int) {
    base.storeBytes(of: value, toByteOffset: offset, as: UInt64.self)
  }
  store(0xffff_8000_dead_beef, ArmTrapLayout.elr)
  store(0xffff_8000_2000_0000, ArmTrapLayout.sp)
  store(0xa | 0xc00, ArmTrapLayout.spsr)  // EL2h with a pending BTYPE expectation.
  store(0x2500_0000_0000, ArmTrapLayout.esr)
  store(0xaaaa_5555_0000_ffff, 0)  // interrupted x0
  store(0x1122_3344_5566_7788, 8)  // interrupted x1

  let landing = UInt64(0xffff_8000_0000_9000)
  let state = UInt64(0xffff_8000_3000_1000)
  let resumed = frame.resumeKernelTrap(programCounter: landing, argument: state, format: .bits48)
  #expect(resumed)
  #expect(frame.exceptionLink == landing)
  #expect(frame.integerRegister(0) == state)
  #expect(frame.integerRegister(1) == 0x1122_3344_5566_7788)
  #expect(frame.stackPointer == 0xffff_8000_2000_0000)
  #expect(frame.exceptionSyndrome.rawValue == 0x2500_0000_0000)
  #expect(frame.savedProgramState == 0xa)

  // A user-origin frame is exception evidence, never a native-probe kernel
  // trap. Refusal leaves the prior redirect intact rather than partially
  // rewriting state.
  store(0, ArmTrapLayout.spsr)
  let userResumed = frame.resumeKernelTrap(programCounter: landing, argument: 1, format: .bits48)
  #expect(!userResumed)
  store(0xa, ArmTrapLayout.spsr)
  let malformedResumed = frame.resumeKernelTrap(
    programCounter: landing + 2, argument: 1, format: .bits48)
  #expect(!malformedResumed)
  #expect(frame.exceptionLink == landing)
  #expect(frame.integerRegister(0) == state)
}
