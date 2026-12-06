import TarwinArchX64
import Testing

@Test func machineContextAndPerCPULayoutsMatchTheAssemblyContract() {
  #expect(X64MachineContextLayout.rbx == 0)
  #expect(X64MachineContextLayout.stackPointer == 48)
  #expect(X64MachineContextLayout.instructionPointer == 56)
  #expect(X64MachineContextLayout.shadowToken == 64)
  #expect(X64MachineContextLayout.pkru == 72)
  #expect(X64MachineContextLayout.xsave == 128)
  #expect(X64MachineContextLayout.xsave + X64MachineContextLayout.xsaveBytes == X64MachineContextLayout.size)
  #expect(X64MachineContextLayout.alignment == 64)
  #expect(X64MachineContextLayout.eagerXSaveMask == 7)
  #expect(X64MachineContextLayout.validStorage(address: 0x1000, count: X64MachineContextLayout.size))
  #expect(!X64MachineContextLayout.validStorage(address: 0x1008, count: X64MachineContextLayout.size))
  #expect(!X64MachineContextLayout.validStorage(address: 0x1000, count: X64MachineContextLayout.size - 1))
  #expect(X64MachineContextLayout.validStackTop(0x8000))
  #expect(!X64MachineContextLayout.validStackTop(0x8008))
  #expect(X64PerCPULayout.exceptionStackTop == 0)
  #expect(X64PerCPULayout.exceptionNesting == 8)
  #expect(X64PerCPULayout.syscallStackTop == 16)
  #expect(X64PerCPULayout.userSS == 32)
  #expect(X64PerCPULayout.userCS == 40)
  let size = X64PerCPULayout.minimumSize
  #expect(X64PerCPULayout.validBlock(address: 0x2000, count: size))
  #expect(!X64PerCPULayout.validBlock(address: 0x2020, count: size))
  #expect(!X64PerCPULayout.validBlock(address: 0x2000, count: size - 1))
}

@Test func perCPUControlInitializationPublishesExactEntryFacts() {
  let bytes = X64PerCPULayout.minimumSize
  let raw = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: X64PerCPULayout.alignment)
  defer { raw.deallocate() }
  raw.initializeMemory(as: UInt64.self, repeating: UInt64.max, count: bytes / 8)
  let words = UnsafeMutableBufferPointer(
    start: raw.assumingMemoryBound(to: UInt64.self), count: bytes / 8)
  let exceptionTop = UInt64(0xffff_8000_0001_0000)
  let syscallTop = UInt64(0xffff_8000_0002_0000)
  let speculation = X64EntrySpeculationControl(branchHistory: .long, fillReturnStack: true)!
  #expect(initializeX64PerCPUControlBlock(
    words, exceptionStackTop: exceptionTop, syscallStackTop: syscallTop,
    speculation: speculation, processor: 37))
  #expect(words[X64PerCPULayout.speculation / 8] == speculation.rawValue)
  #expect(words[X64PerCPULayout.exceptionStackTop / 8] == exceptionTop)
  #expect(words[X64PerCPULayout.exceptionNesting / 8] == 0)
  #expect(words[X64PerCPULayout.syscallStackTop / 8] == syscallTop)
  #expect(words[X64PerCPULayout.userStackScratch / 8] == 0)
  #expect(words[X64PerCPULayout.userSS / 8] == X64SegmentLayout.userData)
  #expect(words[X64PerCPULayout.userCS / 8] == X64SegmentLayout.userCode)
  // No thread work is owed and no thread stack is published until the
  // composition says so.
  #expect(words[X64PerCPULayout.threadWork / 8] == 0)
  #expect(words[X64PerCPULayout.threadStackTop / 8] == 0)
  #expect(words[X64PerCPULayout.processor / 8] == 37)
  #expect(words[X64PerCPULayout.probeFrameTable / 8] == 0)
  #expect(words[X64PerCPULayout.probeFrameSlots / 8] == 0)
  #expect(words[X64PerCPULayout.probeFrameSlot / 8] == 0)
  #expect(words[X64PerCPULayout.reserved / 8] == 0)
  #expect(words[(X64PerCPULayout.minimumSize / 8) - 1] == 0)
  #expect(!initializeX64PerCPUControlBlock(
    words, exceptionStackTop: exceptionTop + 8, syscallStackTop: syscallTop, speculation: .none))
  #expect(!initializeX64PerCPUControlBlock(
    words, exceptionStackTop: exceptionTop, syscallStackTop: 4096, speculation: .none))
  #expect(!initializeX64PerCPUControlBlock(
    words, exceptionStackTop: exceptionTop, syscallStackTop: syscallTop, speculation: .none,
    processor: 4096))
  // A block that ends before the last word the entry assembly reads.
  let short = UnsafeMutableBufferPointer(start: words.baseAddress, count: bytes / 8 - 1)
  #expect(!initializeX64PerCPUControlBlock(
    short, exceptionStackTop: exceptionTop, syscallStackTop: syscallTop, speculation: .none))
}

@Test func kernelFloatingPointBracketStorageValidationIsExact() {
  let size = X64KernelFloatingPointLayout.size
  let alignment = UInt64(X64KernelFloatingPointLayout.alignment)
  #expect(size % X64KernelFloatingPointLayout.alignment == 0)
  #expect(X64KernelFloatingPointLayout.validStorage(
    address: 0x10000, count: size))
  #expect(X64KernelFloatingPointLayout.validStorage(
    address: 0x10000, count: size + 4096))
  #expect(!X64KernelFloatingPointLayout.validStorage(
    address: 0x10000 + alignment / 2, count: size))
  #expect(!X64KernelFloatingPointLayout.validStorage(address: 0x10000, count: size - 1))
  #expect(!X64KernelFloatingPointLayout.validStorage(address: 0, count: size))
}

@Test func trapFrameLayoutAndBoundedResultMutation() {
  #expect(X64TrapLayout.xsave == 256)
  #expect(X64TrapLayout.xsave % X64TrapLayout.alignment == 0)
  #expect(X64TrapLayout.iretTail == X64TrapLayout.xsave + X64TrapLayout.xsaveBytes)
  #expect(X64TrapLayout.allocationSize >= X64TrapLayout.iretTail + 40)
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard var frame = X64TrapFrame(bytes: storage) else {
    Issue.record("frame init")
    return
  }
  storage.baseAddress!.storeBytes(of: UInt64(1), toByteOffset: X64TrapLayout.fromUser, as: UInt64.self)
  storage.baseAddress!.storeBytes(of: X64TrapLayout.syscallVector, toByteOffset: X64TrapLayout.vector, as: UInt64.self)
  let isSyscall = frame.isSyscall
  let setResults = frame.setCallResults(status: 1, detail: 2, value0: 3, value1: 4)
  let result0 = frame.integerRegister(0)
  let result1 = frame.integerRegister(3)
  let result2 = frame.integerRegister(4)
  let result3 = frame.integerRegister(5)
  let missing = frame.integerRegister(16)
  #expect(isSyscall)
  #expect(setResults)
  #expect(result0 == 1)
  #expect(result1 == 2)
  #expect(result2 == 3)
  #expect(result3 == 4)
  #expect(missing == nil)
  storage.baseAddress!.storeBytes(of: UInt64(0), toByteOffset: X64TrapLayout.vector, as: UInt64.self)
  let rejectedResults = frame.setCallResults(status: 9, detail: 9, value0: 9, value1: 9)
  #expect(!rejectedResults)
}

@Test func trapFrameCarriesValidatedUserControlFlowState() {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard var frame = X64TrapFrame(bytes: storage) else {
    Issue.record("frame init")
    return
  }
  let absentControl = frame.userControlFlow
  let absentSSP = frame.userShadowStackPointer
  #expect(absentControl == nil)
  #expect(absentSSP == nil)
  storage.baseAddress!.storeBytes(of: UInt64(1), toByteOffset: X64TrapLayout.fromUser, as: UInt64.self)

  let control = X64UserCET.tarwinUser | X64UserCET.suppressDisable
  let shadow = UInt64(0x1_0000_8000)
  #expect(X64UserCET.validTarwinState(control))
  #expect(!X64UserCET.validTarwinState(control | X64UserCET.noTrackEnable))
  #expect(!X64UserCET.validTarwinState(control | X64UserCET.legacyInterworkEnable))
  #expect(!X64UserCET.validTarwinState(control | X64UserCET.shadowStackWriteEnable))
  #expect(!X64UserCET.validTarwinState(control & ~X64UserCET.shadowStackEnable))
  #expect(X64UserCET.validTarwinState(control | X64UserCET.suppress))
  #expect(X64UserCET.validTarwinState(control | X64UserCET.waitForEndBranch))
  #expect(!X64UserCET.validTarwinState(control | (UInt64(1) << 9)))
  #expect(!X64UserCET.validTarwinState(control | (UInt64(1) << 12)))

  let installed = frame.setUserControlFlow(control: control, shadowStackPointer: shadow, la57: false)
  let readControl = frame.userControlFlow
  let readSSP = frame.userShadowStackPointer
  let valid = frame.validUserControlFlow(la57: false)
  #expect(installed)
  #expect(readControl == control)
  #expect(readSSP == shadow)
  #expect(valid)

  let bypassRejected = frame.setUserControlFlow(
    control: control | X64UserCET.noTrackEnable, shadowStackPointer: shadow, la57: false)
  let misalignedRejected = frame.setUserControlFlow(
    control: control, shadowStackPointer: shadow + 4, la57: false)
  let kernelRejected = frame.setUserControlFlow(
    control: control, shadowStackPointer: 0xffff_8000_0000_8000, la57: false)
  let unchangedControl = frame.userControlFlow
  let unchangedSSP = frame.userShadowStackPointer
  #expect(!bypassRejected)
  #expect(!misalignedRejected)
  #expect(!kernelRejected)
  #expect(unchangedControl == control)
  #expect(unchangedSSP == shadow)

  storage.baseAddress!.storeBytes(of: UInt64(0), toByteOffset: X64TrapLayout.fromUser, as: UInt64.self)
  let kernelFrameWrite = frame.setUserControlFlow(control: control, shadowStackPointer: shadow, la57: false)
  let kernelFrameControl = frame.userControlFlow
  #expect(!kernelFrameWrite)
  #expect(kernelFrameControl == nil)
}

@Test func trapFrameCarriesExactLazyVectorTrapEvidence() {
  #expect(X64TrapLayout.xfdError == 240)
  #expect(X64TrapLayout.xfdError < X64TrapLayout.xsave)
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard let frame = X64TrapFrame(bytes: storage) else {
    Issue.record("frame init")
    return
  }
  storage.baseAddress!.storeBytes(of: UInt64(1), toByteOffset: X64TrapLayout.fromUser, as: UInt64.self)
  storage.baseAddress!.storeBytes(of: UInt64(7), toByteOffset: X64TrapLayout.vector, as: UInt64.self)
  storage.baseAddress!.storeBytes(
    of: x64XFDAMXDataComponentMask, toByteOffset: X64TrapLayout.xfdError, as: UInt64.self)
  let captured = frame.extendedFeatureDisableError
  let disposition = frame.disposition(copyFaults: .empty)
  #expect(captured == x64XFDAMXDataComponentMask)
  #expect(disposition == .enableExtendedVector(.amx))

  storage.baseAddress!.storeBytes(
    of: UInt64(1) << 17, toByteOffset: X64TrapLayout.xfdError, as: UInt64.self)
  let configurationOnly = frame.disposition(copyFaults: .empty)
  #expect(configurationOnly == .userFault(.floatingPointAccess))

  storage.baseAddress!.storeBytes(of: UInt64(14), toByteOffset: X64TrapLayout.vector, as: UInt64.self)
  let wrongVector = frame.extendedFeatureDisableError
  #expect(wrongVector == nil)
  storage.baseAddress!.storeBytes(of: UInt64(7), toByteOffset: X64TrapLayout.vector, as: UInt64.self)
  storage.baseAddress!.storeBytes(of: UInt64(0), toByteOffset: X64TrapLayout.fromUser, as: UInt64.self)
  let kernelEntry = frame.extendedFeatureDisableError
  #expect(kernelEntry == nil)
}

@Test func trapFramePreservesDeliveredFREDEventEvidence() {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard let event = X64FREDEventInfo(
    selector: UInt16(X64SegmentLayout.userData), stiState: false, softwareEvent: true,
    vector: 1, type: .other, inEnclave: false, longMode: true, nested: false,
    instructionLength: 2),
    let cs = X64FREDCS(selector: UInt16(X64SegmentLayout.userCode), stackLevel: 0, waitingForEvent: true)
  else {
    Issue.record("architectural FRED words rejected")
    return
  }
  storage.baseAddress!.storeBytes(of: UInt64(1), toByteOffset: X64TrapLayout.fred, as: UInt64.self)
  storage.baseAddress!.storeBytes(of: event.rawValue, toByteOffset: X64TrapLayout.fredEventInfo, as: UInt64.self)
  storage.baseAddress!.storeBytes(of: UInt64(0xfeed_cafe), toByteOffset: X64TrapLayout.fredEventData, as: UInt64.self)
  storage.baseAddress!.storeBytes(of: cs.rawValue, toByteOffset: X64TrapLayout.fredCS, as: UInt64.self)
  guard let frame = X64TrapFrame(bytes: storage) else {
    Issue.record("frame init")
    return
  }
  let usesFRED = frame.usesFRED
  let decodedEvent = frame.fredEventInfo
  let decodedData = frame.fredEventData
  let decodedCS = frame.fredCS
  #expect(usesFRED)
  #expect(decodedEvent == event)
  #expect(decodedData == 0xfeed_cafe)
  #expect(decodedCS == cs)

  storage.baseAddress!.storeBytes(of: UInt64(0), toByteOffset: X64TrapLayout.fred, as: UInt64.self)
  let legacyUsesFRED = frame.usesFRED
  let legacyEvent = frame.fredEventInfo
  let legacyData = frame.fredEventData
  let legacyCS = frame.fredCS
  #expect(!legacyUsesFRED)
  #expect(legacyEvent == nil)
  #expect(legacyData == nil)
  #expect(legacyCS == nil)
}

@Test func interruptDescriptorsEncodeOffsetsAndValidateTheGate() {
  let offset: UInt64 = 0xffff_8000_0000_1180
  guard let gate = X64InterruptDescriptor(offset: offset, ist: 2) else {
    Issue.record("gate")
    return
  }
  #expect(gate.offset == offset)
  #expect(gate.ist == 2)
  #expect(gate.isPresentInterruptGate)
  #expect(X64InterruptDescriptor(offset: 1 << 32, ist: 0) == nil)
  #expect(X64InterruptDescriptor(offset: offset, ist: 8) == nil)
  let la57Offset: UInt64 = 0xff00_0000_0000_1180
  #expect(X64InterruptDescriptor(offset: la57Offset, ist: 0) == nil)
  #expect(X64InterruptDescriptor(offset: la57Offset, ist: 0, la57: true)?.offset == la57Offset)
  #expect(X64InterruptDescriptor(offset: 0x00ff_0000_0000_0000, ist: 0, la57: true) == nil)
  #expect(X64InterruptDescriptor.entryAddress(base: 0x2000, vector: 255) == 0x2000 + 255 * 16)
  #expect(X64InterruptDescriptor.entryAddress(base: 0x2001, vector: 0) == nil)
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 10, alignment: 2)
  defer { bytes.deallocate() }
  #expect(x64WriteIDTPointer(into: bytes, base: 0x1234_5600, entries: 256))
  #expect(bytes.load(fromByteOffset: 0, as: UInt16.self) == 4095)
  var encodedBase: UInt64 = 0
  for index in 0..<8 { encodedBase |= UInt64(bytes[index + 2]) << (index * 8) }
  #expect(encodedBase == 0x1234_5600)
  #expect(!x64WriteIDTPointer(into: bytes, base: 0x1234_5600, entries: 257))
}

@Test func controlAndShadowStackEncodings() {
  #expect(X64CR4.tarwinMandatory & X64CR4.smep != 0)
  #expect(X64CR4.tarwinMandatory & X64CR4.smap != 0)
  #expect(X64CR4.tarwinMandatory & X64CR4.umip != 0)
  #expect(X64CR4.tarwinMandatory & X64CR4.cet != 0)
  #expect(X64SupervisorCET.tarwinKernel & X64SupervisorCET.shadowStackEnable != 0)
  #expect(X64SupervisorCET.tarwinKernel & X64SupervisorCET.indirectBranchTrackingEnable != 0)
  #expect(X64SupervisorCET.tarwinKernel & X64SupervisorCET.noTrackEnable == 0)
  #expect(X64SupervisorCET.tarwinKernel & X64SupervisorCET.legacyInterworkEnable == 0)
  #expect(X64UserCET.tarwinUser & X64UserCET.shadowStackEnable != 0)
  #expect(X64UserCET.tarwinUser & X64UserCET.indirectBranchTrackingEnable != 0)
  #expect(X64UserCET.tarwinUser & X64UserCET.noTrackEnable == 0)
  #expect(X64UserCET.tarwinUser & X64UserCET.legacyInterworkEnable == 0)
  let tokenAddress: UInt64 = 0xffff_8000_0010_0ff8
  #expect(x64SupervisorShadowToken(address: tokenAddress) == tokenAddress)
  #expect(x64SupervisorShadowToken(address: tokenAddress | 1) == nil)
  #expect(x64SupervisorShadowToken(address: 0x1000) == nil)
  #expect(x64ShadowRestoreTokenValue(tokenAddress: tokenAddress) == (tokenAddress + 8) | 1)
  #expect(x64ShadowRestoreTokenValue(tokenAddress: tokenAddress | 1) == nil)
  let entryAddress: UInt64 = 0xffff_8000_0000_2000
  let initialShadow = x64InitialSupervisorShadowStack(
    tokenAddress: tokenAddress, threadEntry: entryAddress)
  #expect(initialShadow?.restoreToken == (tokenAddress + 8) | 1)
  #expect(initialShadow?.returnAddress == entryAddress)
  #expect(
    x64InitialSupervisorShadowStack(tokenAddress: tokenAddress, threadEntry: entryAddress + 1)
      == nil)
  #expect(x64SupervisorShadowToken(address: 0xff00000000000000, la57: true) != nil)
  #expect(x64SupervisorShadowToken(address: 0xff00000000000000, la57: false) == nil)
  #expect(x64ShadowStackActive(rdsspResult: 0x2000))
  #expect(!x64ShadowStackActive(rdsspResult: 1))
  #expect(!x64ShadowStackActive(rdsspResult: 0x2001))
  #expect(x64UserShadowStackBytes(stackBytes: 64 * 1024) == 16 * 1024)
  #expect(x64UserShadowStackBytes(stackBytes: 256 * 1024) == 32 * 1024)
  #expect(x64UserShadowStackBytes(stackBytes: 4095) == nil)
  let kernel = x64KernelStackAllocation(shadowBytes: 8192)
  #expect(kernel?.stackBytes == 24 * 1024 && kernel?.total == 4096 + 24 * 1024 + 8192)
  #expect(x64KernelStackAllocation(shadowBytes: 1000) == nil)
}

@Test func gdtAndTssEncodingsMatchTheFixedLayout() {
  #expect(X64GDTLayout.byteCount == 56)
  #expect(X64GDTLayout.tssSelector == 0x28)
  #expect(x64CodeDescriptor(user: false) != x64CodeDescriptor(user: true))
  #expect(x64DataDescriptor(user: false) != x64DataDescriptor(user: true))
  #expect(x64TSSDescriptor(base: 0, limit: 103) == nil)
  #expect(x64TSSDescriptor(base: 0xffff_8000_0010_0000, limit: 102) == nil)
  let pair = x64TSSDescriptor(base: 0xffff_8000_0010_0000, limit: 103)
  #expect(pair != nil)
  #expect(pair!.high == 0xffff_8000)
  let gdt = UnsafeMutableRawBufferPointer.allocate(byteCount: 56, alignment: 8)
  defer { gdt.deallocate() }
  #expect(x64WriteGDT(into: gdt, tssBase: 0xffff_8000_0010_0000))
  #expect(gdt.load(fromByteOffset: 0, as: UInt64.self) == 0)
  #expect(gdt.load(fromByteOffset: X64GDTLayout.kernelCodeIndex * 8, as: UInt64.self) != 0)
  let tss = UnsafeMutableRawBufferPointer.allocate(byteCount: 104, alignment: 8)
  defer { tss.deallocate() }
  #expect(
    x64WriteTSS(
      into: tss, rsp0: 0xffff_8000_0020_0000,
      ist: (
        0xffff_8000_0021_0000, 0xffff_8000_0022_0000, 0xffff_8000_0023_0000,
        0xffff_8000_0024_0000, 0xffff_8000_0025_0000, 0xffff_8000_0026_0000,
        0xffff_8000_0027_0000)))
  var rspBytes: UInt64 = 0
  for i in 0..<8 { rspBytes |= UInt64(tss.load(fromByteOffset: 4 + i, as: UInt8.self)) << UInt64(i * 8) }
  #expect(rspBytes == 0xffff_8000_0020_0000)
  #expect(tss.load(fromByteOffset: 102, as: UInt16.self) == 104)
  let la57Stack: UInt64 = 0xff00_0000_0020_0000
  #expect(
    !x64WriteTSS(
      into: tss, rsp0: la57Stack,
      ist: (
        la57Stack, la57Stack, la57Stack, la57Stack, la57Stack, la57Stack, la57Stack)))
  #expect(
    x64WriteTSS(
      into: tss, rsp0: la57Stack,
      ist: (
        la57Stack, la57Stack, la57Stack, la57Stack, la57Stack, la57Stack, la57Stack),
      la57: true))
}


@Test func gdtPublishesOnlyCompleteIOPermissionTSSShapes() {
  let base: UInt64 = 0xffff_8000_0010_0000
  let gdt = UnsafeMutableRawBufferPointer.allocate(byteCount: X64GDTLayout.byteCount, alignment: 8)
  defer { gdt.deallocate() }

  // The two composable shapes are the architectural contract: no bitmap, or
  // the whole 8,192-bit map plus terminator. Limits between them would give
  // wide IN/OUT instructions partial-map edge behavior Tarwin does not expose.
  #expect(!x64WriteGDT(into: gdt, tssBase: base, tssLimit: 104))
  #expect(!x64WriteGDT(into: gdt, tssBase: base, tssLimit: 8_295))
  #expect(x64WriteGDT(into: gdt, tssBase: base, tssLimit: X64IOPermissionLayout.tssLimitWithBitmap))
  let low = gdt.load(fromByteOffset: X64GDTLayout.tssIndex * 8, as: UInt64.self)
  #expect(low & 0xffff == UInt64(X64IOPermissionLayout.tssLimitWithBitmap & 0xffff))
  #expect((low >> 32) & 0xf == UInt64((X64IOPermissionLayout.tssLimitWithBitmap >> 16) & 0xf))

  #expect(x64WriteGDT(into: gdt, tssBase: base, tssLimit: X64IOPermissionLayout.tssLimitWithoutBitmap))
  let bitmaplessLow = gdt.load(fromByteOffset: X64GDTLayout.tssIndex * 8, as: UInt64.self)
  #expect(bitmaplessLow & 0xffff == UInt64(X64IOPermissionLayout.tssLimitWithoutBitmap))
}

@Test func syscallMsrEncodingsAreArchitectural() {
  #expect(X64EFER.tarwinMandatory & X64EFER.sce != 0)
  #expect(X64EFER.tarwinMandatory & X64EFER.nxe != 0)
  #expect(X64SyscallMask.tarwin & X64SyscallMask.interrupt != 0)
  #expect(X64SyscallMask.tarwin & X64SyscallMask.direction != 0)
  #expect(x64StarValue(kernelCode: X64SegmentLayout.kernelData, userCode: X64SegmentLayout.userCode) == nil)
  let star = x64StarValue(kernelCode: X64SegmentLayout.kernelCode, userCode: X64SegmentLayout.userCode)
  #expect(star != nil)
  #expect((star! >> 32) & 0xffff == X64SegmentLayout.kernelCode)
  #expect((star! >> 48) & 0xffff == X64SegmentLayout.userCode)
  #expect(!x64SyscallEntryValid(0x401000))
  #expect(x64SyscallEntryValid(0xffff_8000_0001_0000))
  #expect(!x64SyscallEntryValid(0xff00_0000_0001_0000))
  #expect(x64SyscallEntryValid(0xff00_0000_0001_0000, la57: true))
  #expect(!x64SyscallEntryValid(0x00ff_0000_0001_0000, la57: true))
}
