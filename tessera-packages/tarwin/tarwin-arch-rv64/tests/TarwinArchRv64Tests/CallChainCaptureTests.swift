import TarwinArchRv64
import Testing

private func userReader(_ words: [UInt64: UInt64]) -> (UInt64) -> UInt64? {
  { address in words[address] }
}

/// Frame-pointer evidence follows rv64's frame record exactly: the previous
/// frame is two words below the frame base, the return PC one word below it,
/// and caller frames ascend in memory as the downward-growing stack unwinds.
@Test func rv64FrameChainDecodesCallerEdgesAndTerminatesAtZero() throws {
  let stackBase = UInt64(0x0000_0001_4000_0000)
  let stack = stackBase..<(stackBase + 0x8000)
  let capture = try #require(
    RvFramePointerCapture(stack: stack, privilege: .user))
  let leafFrame = stackBase + 0x2000
  let callerFrame = stackBase + 0x3000
  let outerFrame = stackBase + 0x4000
  let words: [UInt64: UInt64] = [
    leafFrame - 16: callerFrame,
    leafFrame - 8: 0x0000_0001_0000_2100,
    callerFrame - 16: outerFrame,
    callerFrame - 8: 0x0000_0001_0000_3100,
    outerFrame - 16: 0,
    outerFrame - 8: 0x0000_0001_0000_4100,
  ]
  let read = userReader(words)
  #expect(capture.validStart(leafFrame))

  let first = try #require(capture.step(leafFrame, read: read))
  #expect(first.next == callerFrame)
  #expect(first.pc == 0x0000_0001_0000_2100)
  let second = try #require(capture.step(first.next, read: read))
  #expect(second.next == outerFrame)
  #expect(second.pc == 0x0000_0001_0000_3100)
  let third = try #require(capture.step(second.next, read: read))
  #expect(third.next == 0)
  #expect(third.pc == 0x0000_0001_0000_4100)
  #expect(capture.validStart(0))
}

/// Malformed or cross-privilege frame evidence ends the chain. It is never
/// coerced into a caller, because a performance record must be exact evidence
/// of the interrupted context.
@Test func rv64FrameChainRefusesMalformedAndCrossPrivilegeEvidence() throws {
  let stackBase = UInt64(0x0000_0001_5000_0000)
  let stack = stackBase..<(stackBase + 0x8000)
  let capture = try #require(
    RvFramePointerCapture(stack: stack, privilege: .user))
  let frame = stackBase + 0x3000
  let kernelPC = UInt64(0xffff_8000_0000_2000)
  #expect(!capture.validStart(frame + 8))
  #expect(!capture.validStart(stackBase + 8))
  #expect(!capture.validStart(stack.upperBound + 16))

  let missing = try #require(RvFramePointerCapture(stack: stack, privilege: .user))
  #expect(missing.step(frame, read: { _ in nil }) == nil)
  #expect(
    capture.step(frame, read: userReader([frame - 16: frame, frame - 8: 0x0000_0001_0000_2000])) == nil,
    "a cycle is not a caller chain")
  #expect(
    capture.step(frame, read: userReader([frame - 16: frame - 16, frame - 8: 0x0000_0001_0000_2000])) == nil,
    "a callee frame cannot be its caller")
  #expect(
    capture.step(frame, read: userReader([frame - 16: 0, frame - 8: 0x0000_0001_0000_2001])) == nil,
    "a RISC-V instruction address has bit zero clear")
  #expect(
    capture.step(frame, read: userReader([frame - 16: 0, frame - 8: kernelPC])) == nil,
    "user evidence cannot claim a kernel return PC")
}

/// Sv57 validation follows the admitted translation mode rather than being
/// folded into a fixed 48-bit rule.
@Test func rv64CallChainValidationFollowsSv48AndSv57CanonicalHalves() throws {
  let sv57UserBase = UInt64(0x00f0_0000_0000_0000)
  let stack = sv57UserBase..<(sv57UserBase + 0x1000)
  #expect(RvFramePointerCapture(stack: stack, privilege: .user, sv57: false) == nil)
  #expect(RvFramePointerCapture(stack: stack, privilege: .user, sv57: true) != nil)

  let kernelBase = UInt64(0xffff_8000_4000_0000)
  let kernelStack = kernelBase..<(kernelBase + 0x1000)
  #expect(RvFramePointerCapture(stack: kernelStack, privilege: .user) == nil)
  #expect(RvFramePointerCapture(stack: kernelStack, privilege: .kernel) != nil)
}

/// Shadow-stack evidence is indexed from the newest occupied SSP word upward:
/// index zero is the newest return edge and older entries sit at higher
/// addresses. The empty architectural state has no samples.
@Test func rv64ShadowStackCaptureReadsNewestThenOlderReturnEdges() throws {
  let shadowBase = UInt64(0x0000_0001_6000_0000)
  let shadow = shadowBase..<(shadowBase + 0x1000)
  let ssp = shadowBase + 0x300
  let capture = try #require(
    RvShadowStackCapture(shadow: shadow, pointer: ssp, privilege: .user))
  let words: [UInt64: UInt64] = [
    ssp: 0x0000_0001_0000_7200,
    ssp + 8: 0x0000_0001_0000_7100,
    ssp + 16: 0x0000_0001_0000_7000,
  ]
  let read = userReader(words)
  #expect(capture.slotAddress(0) == ssp)
  #expect(capture.slotAddress(1) == ssp + 8)
  #expect(capture.pc(0, read: read) == 0x0000_0001_0000_7200)
  #expect(capture.pc(1, read: read) == 0x0000_0001_0000_7100)
  #expect(capture.pc(2, read: read) == 0x0000_0001_0000_7000)
  #expect(capture.pc(3, read: read) == nil)
  #expect(capture.pc(UInt64.max, read: read) == nil)

  let empty = try #require(
    RvShadowStackCapture(shadow: shadow, pointer: shadow.upperBound, privilege: .user))
  #expect(empty.pc(0, read: read) == nil)
}

/// Cross-half, misaligned, odd and zero shadow entries end the indexed chain
/// instead of becoming serialized PCs.
@Test func rv64ShadowStackCaptureRefusesMalformedEvidence() throws {
  let shadowBase = UInt64(0x0000_0001_7000_0000)
  let shadow = shadowBase..<(shadowBase + 0x1000)
  let capture = try #require(
    RvShadowStackCapture(shadow: shadow, pointer: shadowBase, privilege: .user))
  #expect(RvShadowStackCapture(shadow: shadow, pointer: shadowBase + 4, privilege: .user) == nil)
  #expect(
    RvShadowStackCapture(
      shadow: shadow, pointer: shadow.upperBound + 8, privilege: .user) == nil)
  #expect(capture.pc(0, read: userReader([shadowBase: 0])) == nil)
  #expect(capture.pc(0, read: userReader([shadowBase: 0x0000_0001_0000_2001])) == nil)
  #expect(
    capture.pc(0, read: userReader([shadowBase: 0xffff_8000_0000_2000])) == nil)
}

/// Both chain shapes share one validated capture object and the composition
/// can choose frame or shadow evidence without repeating geometry checks in
/// its overflow interrupt path.
@Test func rv64CombinedCaptureSuppliesBothArchitecturalChainShapes() throws {
  let stackBase = UInt64(0x0000_0001_8000_0000)
  let shadowBase = UInt64(0x0000_0001_9000_0000)
  let frame = try #require(
    RvFramePointerCapture(stack: stackBase..<(stackBase + 0x1000), privilege: .user))
  let shadow = try #require(
    RvShadowStackCapture(
      shadow: shadowBase..<(shadowBase + 0x1000), pointer: shadowBase + 0x100,
      privilege: .user))
  let capture = RvCallChainCapture(framePointer: frame, shadowStack: shadow)
  let frameBase = stackBase + 0x500
  let words: [UInt64: UInt64] = [
    frameBase - 16: 0,
    frameBase - 8: 0x0000_0001_0000_8100,
    shadowBase + 0x100: 0x0000_0001_0000_9100,
  ]
  let read = userReader(words)
  let stepped = try #require(capture.frameStep(frameBase, read: read))
  #expect(stepped.next == 0)
  #expect(stepped.pc == 0x0000_0001_0000_8100)
  #expect(capture.shadowPC(0, read: read) == 0x0000_0001_0000_9100)

  let none = RvCallChainCapture()
  #expect(none.frameStep(frameBase, read: read) == nil)
  #expect(none.shadowPC(0, read: read) == nil)
}

/// Scale coverage: chain validation and indexed shadow access are fixed
/// arithmetic, so a capture can bound a long corrupted chain through the
/// sample writer without scanning memory beyond each decoded word.
@Test func rv64CallChainValidationStaysConstantAcrossLargeIndexSpace() throws {
  let shadowBase = UInt64(0x0000_0001_a000_0000)
  let shadow = shadowBase..<(shadowBase + 0x1000)
  let capture = try #require(
    RvShadowStackCapture(shadow: shadow, pointer: shadowBase, privilege: .user))
  var validSlots = 0
  var index: UInt64 = 0
  while index < 4096 {
    if capture.slotAddress(index) != nil { validSlots += 1 }
    index += 1
  }
  #expect(validSlots == 512)
  #expect(capture.slotAddress(511) == shadow.upperBound - 8)
  #expect(capture.slotAddress(512) == nil)
}

/// The trap frame supplies the interrupted PC and frame pointer exactly; user
/// entries use their captured user SSP while kernel entries use the exact kernel
/// SSP trap delivery captured. Cross-half or malformed state is not sampled.
@Test func rv64PerformanceSampleContextExtractsUserAndKernelTrapEvidence() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard var frame = Rv64TrapFrame(base: UInt64(UInt(bitPattern: try #require(storage.baseAddress))))
  else {
    Issue.record("frame init")
    return
  }
  let userPC = UInt64(0x0000_0001_2000_0000)
  let userFP = UInt64(0x0000_0001_4000_3000)
  let userSSP = UInt64(0x0000_0001_6000_0200)
  frame.storeWord(Rv64TrapLayout.sepc, userPC)
  frame.storeWord(Rv64TrapLayout.s0, userFP)
  frame.storeWord(Rv64TrapLayout.userSSP, userSSP)
  frame.storeWord(Rv64TrapLayout.sstatus, 0)

  guard let user = RvPerformanceSampleContext(frame: frame) else {
    Issue.record("user sample context")
    return
  }
  #expect(user.privilege == .user)
  #expect(user.interruptedPC == userPC)
  #expect(user.framePointer == userFP)
  #expect(user.shadowStackPointer == userSSP)

  frame.storeWord(Rv64TrapLayout.sstatus, Rv64TrapLayout.sstatusSPP)
  let kernelPC = UInt64(0xffff_8000_0000_4000)
  let kernelFP = UInt64(0xffff_8000_4000_5000)
  let kernelSSP = UInt64(0xffff_8000_5000_0300)
  frame.storeWord(Rv64TrapLayout.sepc, kernelPC)
  frame.storeWord(Rv64TrapLayout.s0, kernelFP)
  frame.storeWord(Rv64TrapLayout.kernelSSP, kernelSSP)
  guard let kernel = RvPerformanceSampleContext(frame: frame) else {
    Issue.record("kernel sample context")
    return
  }
  #expect(kernel.privilege == .kernel)
  #expect(kernel.interruptedPC == kernelPC)
  #expect(kernel.framePointer == kernelFP)
  #expect(kernel.shadowStackPointer == kernelSSP)
}

/// Extracted evidence composes with composition-owned stack extents only when
/// the interrupted pointers are contained by the exact extents being sampled.
@Test func rv64PerformanceSampleContextBuildsCaptureOnlyInsideOwnedExtents() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard var frame = Rv64TrapFrame(base: UInt64(UInt(bitPattern: try #require(storage.baseAddress))))
  else {
    Issue.record("frame init")
    return
  }
  let stackBase = UInt64(0x0000_0001_8000_0000)
  let shadowBase = UInt64(0x0000_0001_9000_0000)
  frame.storeWord(Rv64TrapLayout.sepc, 0x0000_0001_2000_0000)
  frame.storeWord(Rv64TrapLayout.s0, stackBase + 0x500)
  frame.storeWord(Rv64TrapLayout.userSSP, shadowBase + 0x100)
  frame.storeWord(Rv64TrapLayout.sstatus, 0)
  guard let context = RvPerformanceSampleContext(frame: frame) else {
    Issue.record("sample context")
    return
  }

  let capture = try #require(
    context.chainCapture(
      ordinaryStack: stackBase..<(stackBase + 0x1000),
      shadowStack: shadowBase..<(shadowBase + 0x1000)))
  #expect(capture.framePointer?.validStart(stackBase + 0x500) == true)
  #expect(capture.shadowStack?.slotAddress(0) == shadowBase + 0x100)

  // A neighboring thread's similarly shaped memory is not evidence for this
  // interrupted context: the sample fails closed when containment does not
  // hold.
  #expect(
    context.chainCapture(
      ordinaryStack: (stackBase + 0x1000)..<(stackBase + 0x2000),
      shadowStack: shadowBase..<(shadowBase + 0x1000)) == nil)
  #expect(
    context.chainCapture(
      ordinaryStack: stackBase..<(stackBase + 0x1000),
      shadowStack: (shadowBase + 0x1000)..<(shadowBase + 0x2000)) == nil)
}

/// Malformed trap-frame return-edge state cannot become a sample merely
/// because the trap frame itself exists.
@Test func rv64PerformanceSampleContextRefusesMalformedTrapEvidence() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard var frame = Rv64TrapFrame(base: UInt64(UInt(bitPattern: try #require(storage.baseAddress))))
  else {
    Issue.record("frame init")
    return
  }
  frame.storeWord(Rv64TrapLayout.sstatus, 0)
  frame.storeWord(Rv64TrapLayout.userSSP, 0x0000_0001_6000_0000)
  frame.storeWord(Rv64TrapLayout.s0, 0)
  frame.storeWord(Rv64TrapLayout.sepc, 0x2000)
  let lowPCContext = RvPerformanceSampleContext(frame: frame)
  #expect(lowPCContext == nil, "low memory is not a Tarwin user PC")

  frame.storeWord(Rv64TrapLayout.sepc, 0x0000_0001_2000_0001)
  let oddPCContext = RvPerformanceSampleContext(frame: frame)
  #expect(oddPCContext == nil, "an odd PC is not rv64 instruction evidence")

  frame.storeWord(Rv64TrapLayout.sepc, 0x0000_0001_2000_0000)
  frame.storeWord(Rv64TrapLayout.s0, 0x0000_0001_4000_0008)
  let misalignedFPContext = RvPerformanceSampleContext(frame: frame)
  #expect(misalignedFPContext == nil, "frame bases are 16-byte aligned")

  frame.storeWord(Rv64TrapLayout.s0, 0)
  frame.storeWord(Rv64TrapLayout.userSSP, 0xffff_8000_0000_1000)
  let kernelSSPContext = RvPerformanceSampleContext(frame: frame)
  #expect(kernelSSPContext == nil, "a user frame cannot carry kernel SSP evidence")
}

/// A sample context carries the translation mode it was extracted under into
/// extent validation, so an Sv57-only user range cannot be reinterpreted as
/// Sv48 evidence later in the overflow path.
@Test func rv64PerformanceSampleContextCarriesTranslationModeIntoCapture() throws {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard var frame = Rv64TrapFrame(base: UInt64(UInt(bitPattern: try #require(storage.baseAddress))))
  else {
    Issue.record("frame init")
    return
  }
  let stackBase = UInt64(0x00f0_0000_0000_0000)
  let shadowBase = UInt64(0x00f0_0000_0000_1000)
  frame.storeWord(Rv64TrapLayout.sstatus, 0)
  frame.storeWord(Rv64TrapLayout.sepc, stackBase)
  frame.storeWord(Rv64TrapLayout.s0, stackBase + 0x200)
  frame.storeWord(Rv64TrapLayout.userSSP, shadowBase + 0x100)
  let sv48Context = RvPerformanceSampleContext(frame: frame, sv57: false)
  #expect(sv48Context == nil)
  guard let context = RvPerformanceSampleContext(frame: frame, sv57: true) else {
    Issue.record("sv57 sample context")
    return
  }
  #expect(context.sv57)
  #expect(
    context.chainCapture(
      ordinaryStack: stackBase..<(stackBase + 0x1000),
      shadowStack: shadowBase..<(shadowBase + 0x1000)) != nil)
}
