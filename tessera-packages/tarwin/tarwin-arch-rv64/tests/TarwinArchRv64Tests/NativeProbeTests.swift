import TarwinArchRv64
import Testing

private func nativeProbeCopyFaults() -> RvExpectedUserCopyFaults {
  RvExpectedUserCopyFaults(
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
    RvProbeFrameTablePublication(processor: 37, tableBase: base, slotCount: 128))
  #expect(publication.processor == 37)
  #expect(publication.tableBase == base)
  #expect(publication.slotCount == 128)
  #expect(publication.slotAddress == base + 37 * RvNativeProbe.frameSlotBytes)
  #expect(publication.lastByte == base + 128 * RvNativeProbe.frameSlotBytes - 1)

  // The range rule follows the translation mode composition admitted. An
  // Sv57-only kernel-half address is impossible evidence in Sv48 mode and
  // exact evidence when five-level paging is active.
  let sv57Only = UInt64(0xff00_0000_0040_0000)
  #expect(rvCanonicalKernelAddress(sv57Only, sv57: true))
  #expect(!rvCanonicalKernelAddress(sv57Only, sv57: false))
  #expect(RvProbeFrameTablePublication(processor: 0, tableBase: sv57Only, slotCount: 1) == nil)
  #expect(
    RvProbeFrameTablePublication(processor: 0, tableBase: sv57Only, slotCount: 1, sv57: true)
      != nil)
}

@Test func probeFrameTablePublicationRefusesMalformedEvidenceWithoutPartialOutput() {
  let base = UInt64(0xffff_8000_0040_0000)
  #expect(RvProbeFrameTablePublication(processor: 0, tableBase: 0, slotCount: 1) == nil)
  #expect(RvProbeFrameTablePublication(processor: 0, tableBase: base + 4, slotCount: 1) == nil)
  #expect(RvProbeFrameTablePublication(processor: 0, tableBase: base, slotCount: 0) == nil)
  #expect(RvProbeFrameTablePublication(processor: 1, tableBase: base, slotCount: 1) == nil)
  #expect(
    RvProbeFrameTablePublication(
      processor: 0, tableBase: base, slotCount: RvNativeProbe.processorLimit + 1) == nil)
  // User memory is not dispatcher storage a helper may read in an interrupt.
  #expect(RvProbeFrameTablePublication(processor: 0, tableBase: 0x1000, slotCount: 1) == nil)
  #expect(
    RvProbeFrameTablePublication(
      processor: 0, tableBase: 0x0000_7fff_ffff_f000, slotCount: 2) == nil)
  // Ending exactly at UInt64.max is representable; one entry beyond it
  // overflows and is not a truncated table.
  #expect(
    RvProbeFrameTablePublication(
      processor: 0, tableBase: UInt64.max - 15, slotCount: 2) != nil)
  #expect(
    RvProbeFrameTablePublication(
      processor: 0, tableBase: UInt64.max - 15, slotCount: 3) == nil)
}

/// Scale coverage at the architecture ceiling: validation and indexing stay
/// fixed arithmetic for every logical processor rather than a scan.
@Test func probeFrameTableValidationCoversTheWholeProcessorCeiling() throws {
  let base = UInt64(0xffff_8000_0080_0000)
  var covered = 0
  for processor in 0..<RvNativeProbe.processorLimit {
    let publication = try #require(
      RvProbeFrameTablePublication(
        processor: processor,
        tableBase: base,
        slotCount: RvNativeProbe.processorLimit))
    #expect(publication.slotAddress == base + processor * RvNativeProbe.frameSlotBytes)
    covered += 1
  }
  #expect(UInt64(covered) == RvNativeProbe.processorLimit)
  let last = try #require(
    RvProbeFrameTablePublication(
      processor: RvNativeProbe.processorLimit - 1,
      tableBase: base,
      slotCount: RvNativeProbe.processorLimit))
  #expect(last.lastByte == base + RvNativeProbe.processorLimit * RvNativeProbe.frameSlotBytes - 1)
}

/// Dispatcher-proved recovery takes precedence over kernel copy fixup because
/// a program counter in the current probe image is failed hit evidence, not
/// kernel copy implementation. User frames and interrupt causes do not
/// consume it.
@Test func probeRecoveryEntersKernelExceptionDispatchBeforeCopyFixup() throws {
  let landing = UInt64(0xffff_8000_0000_b000)
  let recovery = try #require(RvProbeTrapRecovery(programCounter: landing, argument: 99))
  let faults = nativeProbeCopyFaults()
  #expect(
    rvExceptionDisposition(
      cause: .loadPageFault,
      trapValue: 0,
      exceptionPC: 0x2000,
      fromUser: false,
      probeRecovery: recovery,
      copyFaults: faults) == .nativeProbeTrap(recovery))
  #expect(
    rvExceptionDisposition(
      cause: .loadPageFault,
      trapValue: 0,
      exceptionPC: 0x2000,
      fromUser: false,
      copyFaults: faults) == .copyFixup(0x2040))
  #expect(
    rvExceptionDisposition(
      cause: .loadPageFault,
      trapValue: 0,
      exceptionPC: 0x2000,
      fromUser: true,
      probeRecovery: recovery,
      copyFaults: faults) == .userFault(.dataAbort))
  #expect(
    rvExceptionDisposition(
      cause: .supervisorExternalInterrupt,
      trapValue: 0,
      exceptionPC: 0x2000,
      fromUser: false,
      probeRecovery: recovery,
      copyFaults: faults) == .interrupt)
  #expect(RvProbeTrapRecovery(programCounter: landing + 1, argument: 99) == nil)
  #expect(RvProbeTrapRecovery(programCounter: 0x4000, argument: 99) == nil)
}

/// Kernel trap recovery mutation is exact: sepc and a0 are the only general
/// frame words replaced, a stale Zicfilp expectation is retired, and the
/// interrupted stack, syndrome and status otherwise stay as delivery recorded
/// them.
@Test func kernelTrapResumeRedirectsProgramCounterAndFirstArgumentOnly() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard var frame = Rv64TrapFrame(base: UInt64(UInt(bitPattern: try #require(storage.baseAddress))))
  else {
    Issue.record("frame init")
    return
  }
  let landing = UInt64(0xffff_8000_0000_9000)
  let state = UInt64(0xffff_8000_3000_1000)
  frame.storeWord(Rv64TrapLayout.sepc, 0xffff_8000_dead_beef)
  frame.storeWord(Rv64TrapLayout.a0, 0xaaaa_5555_0000_ffff)
  frame.storeWord(Rv64TrapLayout.a1, 0x1122_3344_5566_7788)
  frame.storeWord(Rv64TrapLayout.sp, 0xffff_8000_2000_0000)
  frame.storeWord(Rv64TrapLayout.scause, RvTrapCause.loadPageFault.rawValue)
  frame.storeWord(Rv64TrapLayout.stval, 0x1234_5678)
  frame.storeWord(
    Rv64TrapLayout.sstatus,
    Rv64TrapLayout.sstatusSPP | Rv64SStatus.spelp | Rv64SStatus.spie)

  let resumed = frame.resumeKernelTrap(programCounter: landing, argument: state)
  #expect(resumed)
  #expect(frame.loadWord(Rv64TrapLayout.sepc) == landing)
  #expect(frame.loadWord(Rv64TrapLayout.a0) == state)
  #expect(frame.loadWord(Rv64TrapLayout.a1) == 0x1122_3344_5566_7788)
  #expect(frame.loadWord(Rv64TrapLayout.sp) == 0xffff_8000_2000_0000)
  #expect(frame.loadWord(Rv64TrapLayout.scause) == RvTrapCause.loadPageFault.rawValue)
  #expect(frame.loadWord(Rv64TrapLayout.stval) == 0x1234_5678)
  #expect(frame.loadWord(Rv64TrapLayout.sstatus) & Rv64SStatus.spelp == 0)
  #expect(frame.loadWord(Rv64TrapLayout.sstatus) & Rv64SStatus.spie != 0)

  // A user-origin frame is exception evidence, never a native-probe kernel
  // trap, and malformed recovery evidence is refused without a partial write.
  frame.storeWord(Rv64TrapLayout.sstatus, 0)
  let userResumed = frame.resumeKernelTrap(programCounter: landing, argument: 1)
  #expect(!userResumed)
  frame.storeWord(Rv64TrapLayout.sstatus, Rv64TrapLayout.sstatusSPP | Rv64SStatus.spelp)
  let malformedResumed = frame.resumeKernelTrap(programCounter: landing + 1, argument: 1)
  #expect(!malformedResumed)
  #expect(frame.loadWord(Rv64TrapLayout.sepc) == landing)
  #expect(frame.loadWord(Rv64TrapLayout.a0) == state)
}
