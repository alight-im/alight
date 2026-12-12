import Testing

@testable import TarwinHV

private let full: UInt32 = SVMControls.requiredFeatures | (1 << 4) | (1 << 5) | (1 << 10)

private func controls(
  svm: Bool = true, vmCR: UInt64 = 0, asids: UInt32 = 16, features: UInt32 = full,
  vmcb: UInt64 = 0x2000, root: UInt64 = 0x3000, io: UInt64 = 0x10000, msr: UInt64 = 0x20000
) -> SVMControls? {
  SVMControls(
    svm: svm, vmCR: vmCR, asidCount: asids, features: features, physicalBits: 48,
    hostSavePA: 0x1000, vmcbPA: vmcb, nestedRoot: root, ioMapPA: io, msrMapPA: msr)
}

private func withVMCB<R>(_ body: (UnsafeMutableRawPointer) throws -> R) rethrows -> R {
  let page = UnsafeMutableRawPointer.allocate(byteCount: VMCB.size, alignment: 4096)
  page.initializeMemory(as: UInt8.self, repeating: 0, count: VMCB.size)
  defer { page.deallocate() }
  return try body(page)
}

@Test func svmIsNotOfferedWithoutEveryIsolationFeatureOrWithFirmwareLock() {
  #expect(controls() != nil)
  #expect(controls(svm: false) == nil)
  #expect(controls(vmCR: 1 << 4) == nil)
  for bit: UInt32 in [0, 3, 6, 7, 13] { #expect(controls(features: full & ~(1 << bit)) == nil) }
  #expect(controls(asids: 1) == nil)
  #expect(controls()?.x2Avic == false)
  #expect(controls(features: full | 1 << 18)?.x2Avic == true)
}

@Test func svmRejectsMisalignedOrOverlappingPrivateRegions() {
  #expect(controls(vmcb: 0x2008) == nil)
  #expect(controls(vmcb: 0x1000) == nil)
  // The I/O map spans three pages and the MSR map two.
  #expect(controls(root: 0x12000) == nil)
  #expect(controls(io: 0x1f000) == nil)
  #expect(controls(root: 0x21000) == nil)
  #expect(controls(root: 1 << 48) == nil)
}

@Test func installedVMCBEnablesNestedPagingAvicAndTheMandatoryIntercepts() throws {
  let plan = try #require(controls())
  withVMCB { vmcb in
    #expect(
      !plan.install(
        into: vmcb, asid: 0, exceptions: 0, tscOffset: 0, avicBacking: 0x5000,
        avicLogical: 0x6000, avicPhysical: 0x7000, avicMaxIndex: 3))
    #expect(
      !plan.install(
        into: vmcb, asid: 16, exceptions: 0, tscOffset: 0, avicBacking: 0x5000,
        avicLogical: 0x6000, avicPhysical: 0x7000, avicMaxIndex: 3))
    #expect(
      !plan.install(
        into: vmcb, asid: 1, exceptions: 0, tscOffset: 0, avicBacking: 0,
        avicLogical: 0x6000, avicPhysical: 0x7000, avicMaxIndex: 3))
    // AVIC publication writes machine memory. Its backing and ID pages must
    // be distinct from one another and from the control/permission regions.
    #expect(
      !plan.install(
        into: vmcb, asid: 1, exceptions: 0, tscOffset: 0, avicBacking: 0x5000,
        avicLogical: 0x5000, avicPhysical: 0x7000, avicMaxIndex: 3))
    #expect(
      !plan.install(
        into: vmcb, asid: 1, exceptions: 0, tscOffset: 0, avicBacking: 0x1000,
        avicLogical: 0x6000, avicPhysical: 0x7000, avicMaxIndex: 3))
    #expect(
      !plan.install(
        into: vmcb, asid: 1, exceptions: 0, tscOffset: 0, avicBacking: 0x5000,
        avicLogical: 0x6000, avicPhysical: 0x11000, avicMaxIndex: 3))
    #expect(
      !plan.install(
        into: vmcb, asid: 1, exceptions: 0, tscOffset: 0, avicBacking: 1 << 48,
        avicLogical: 0x6000, avicPhysical: 0x7000, avicMaxIndex: 3))
    #expect(
      plan.install(
        into: vmcb, asid: 5, exceptions: 1 << 6, tscOffset: 77, avicBacking: 0x5000,
        avicLogical: 0x6000, avicPhysical: 0x7000, avicMaxIndex: 3))
    func word(_ offset: Int) -> UInt64 { vmcb.load(fromByteOffset: offset, as: UInt64.self) }
    func half(_ offset: Int) -> UInt32 { vmcb.load(fromByteOffset: offset, as: UInt32.self) }
    #expect(word(VMCB.nestedControl) & 1 == 1)
    #expect(word(VMCB.nestedCR3) == 0x3000)
    #expect(half(VMCB.asid) == 5)
    #expect(word(VMCB.tscOffset) == 77)
    // VMRUN, VMMCALL, HLT, I/O, MSR, shutdown and physical interrupts trap.
    #expect(half(VMCB.intercept4) & 3 == 3)
    for bit in [0, 1, 24, 27, 28, 31] { #expect(half(VMCB.intercept3) & (1 << bit) != 0) }
    // The VMM's requested #UD and the host's #MC are both intercepted.
    #expect(half(VMCB.interceptExceptions) == (1 << 6) | (1 << 18))
    #expect(word(VMCB.virtualInterrupt) & (1 << 31) != 0)
    #expect(word(VMCB.avicPhysicalTable) == 0x7003)
    // The table-index field is twelve bits, not an xAPIC byte: one-page x2AVIC
    // tables admit index 0x1ff, while an index needing the multi-page extension
    // this composition does not carry refuses installation.
    #expect(
      !plan.install(
        into: vmcb, asid: 5, exceptions: 0, tscOffset: 0, avicBacking: 0x5000,
        avicLogical: 0x6000, avicPhysical: 0x7000, avicMaxIndex: 0x200))
    #expect(
      plan.install(
        into: vmcb, asid: 5, exceptions: 0, tscOffset: 0, avicBacking: 0x5000,
        avicLogical: 0x6000, avicPhysical: 0x7000, avicMaxIndex: 0x1ff))
    #expect(word(VMCB.avicPhysicalTable) == 0x71ff)
    #expect(word(VMCB.ioPermissionMap) == 0x10000 && word(VMCB.msrPermissionMap) == 0x20000)
  }
}

@Test func asidPoolNeverReusesAnAsidWithoutAFlush() throws {
  var pool = try #require(SVMAsidPool(count: 4, owner: 0))
  #expect(SVMAsidPool(count: 1, owner: 0) == nil)
  guard
    let first = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0),
    let second = pool.assign(current: 0, currentGeneration: 0, currentOwner: 0)
  else {
    Issue.record("the fresh ASID pool could not lease")
    return
  }
  #expect(first.asid != 0 && second.asid != 0 && first.asid != second.asid)
  #expect(first.tlbControl == 0 && second.tlbControl == 0)
  // A vCPU still in the current generation on this CPU keeps its ASID
  // without a flush; the same numeric lease from another CPU's pool does not.
  let retained = pool.assign(
    current: second.asid, currentGeneration: second.generation, currentOwner: 0)
  #expect(retained == second)
  guard
    let migrated = pool.assign(
      current: second.asid, currentGeneration: second.generation, currentOwner: 1)
  else {
    Issue.record("a foreign-owner lease was not replaced")
    return
  }
  #expect(migrated.owner == 0 && migrated.asid != second.asid)

  var wrapping = try #require(SVMAsidPool(count: 4, owner: 0))
  var held: SVMAsidPool.Assignment?
  for _ in 0..<3 {
    guard let lease = wrapping.assign(current: 0, currentGeneration: 0, currentOwner: 0)
    else {
      Issue.record("the wrapping ASID pool exhausted unexpectedly")
      return
    }
    held = lease
  }
  let old = try #require(held)
  let generation = wrapping.generation
  // The pool wraps: a new generation, and the first entry flushes everything.
  guard let wrapped = wrapping.assign(current: 0, currentGeneration: 0, currentOwner: 0)
  else {
    Issue.record("the wrapping ASID pool exhausted at wrap")
    return
  }
  #expect(wrapped.generation == generation + 1 && wrapped.tlbControl == 1)
  // An older-generation holder of the same number must not keep it.
  guard
    let renewed = wrapping.assign(
      current: old.asid, currentGeneration: old.generation, currentOwner: old.owner)
  else {
    Issue.record("an old-generation ASID could not be renewed")
    return
  }
  #expect(renewed.generation == wrapped.generation && renewed.asid != wrapped.asid)
}

@Test func tscScalingMatchesFrequencyRatioInBothEncodings() throws {
  for encoding in [X64TscScaling.Encoding.svm, .vmx] {
    var scale = try #require(
      X64TscScaling(hostHz: 3_000_000_000, guestHz: 2_000_000_000, encoding: encoding))
    #expect(!scale.isIdentity)
    scale.setGuestTsc(1_000, atHost: 9_000_000_000)
    #expect(scale.guestTsc(atHost: 9_000_000_000) == 1_000)
    // Three host seconds are two guest seconds, within one tick of rounding.
    let later = scale.guestTsc(atHost: 18_000_000_000)
    #expect(later >= 6_000_000_999 && later <= 6_000_001_000)
    // A deadline never fires early, and at most the flooring slack late.
    let host = try #require(scale.hostDeadline(forGuest: 2_000_001_000, now: 9_000_000_000))
    #expect(scale.guestTsc(atHost: host) >= 2_000_001_000)
    #expect(scale.guestTsc(atHost: host - 3) < 2_000_001_000)
    #expect(scale.hostDeadline(forGuest: 5, now: 9_000_000_000) == 9_000_000_000)
    let same = try #require(X64TscScaling(hostHz: 2_400_000_000, guestHz: 2_400_000_000, encoding: encoding))
    #expect(same.isIdentity && same.guestTsc(atHost: 123_456_789) == 123_456_789)
  }
  // SVM's ratio has eight integer bits; VMX's sixteen.
  #expect(X64TscScaling(hostHz: 1_000, guestHz: 300_000, encoding: .svm) == nil)
  #expect(X64TscScaling(hostHz: 1_000, guestHz: 300_000, encoding: .vmx) != nil)
  #expect(X64TscScaling(hostHz: 0, guestHz: 1, encoding: .svm) == nil)
  #expect(X64TscScaling(hostHz: 1 << 40, guestHz: 1, encoding: .svm) == nil)
}

@Test func tscOffsetSurvivesCounterWrap() throws {
  var scale = try #require(X64TscScaling(hostHz: 1_000, guestHz: 1_000, encoding: .svm))
  scale.setGuestTsc(UInt64.max - 5, atHost: 100)
  #expect(scale.guestTsc(atHost: 110) == 4)
}

private func classify(_ state: SVMExitState, handled: Set<UInt32> = []) -> SVMExitDisposition {
  svmExit(state) { index, _ in handled.contains(index) }
}

@Test func svmPortIOExitsCarryExactShape() throws {
  // OUT dx, ax to port 0x3f8: SZ16, A64.
  guard
    case .exit(let out) = classify(
      SVMExitState(code: 0x7b, info1: 0x03f8_0000 | (1 << 5) | (1 << 9), info2: 0, rax: 0x1234_5678))
  else {
    Issue.record("no exit")
    return
  }
  #expect(out.reason == .portIo && out.write && out.width == 2 && out.data == 0x5678)
  #expect(out.portIO?.port == 0x3f8)
  // REP INSB with a 32-bit address size truncates the count register.
  guard
    case .exit(let ins) = classify(
      SVMExitState(
        code: 0x7b, info1: 0x0060_0000 | 1 | 4 | 8 | (1 << 4) | (1 << 8), info2: 0,
        rcx: 0xffff_ffff_0000_0003, stringAddress: 0x9000))
  else {
    Issue.record("no exit")
    return
  }
  let info = try #require(ins.portIO)
  #expect(info.input && info.string && info.repeated && info.count == 3)
  #expect(info.memoryAddress == 0x9000 && ins.data == 0)
  // No operand size, two sizes, or a zero repeat count are not I/O exits.
  for bad: UInt64 in [1 << 9, (1 << 4) | (1 << 5) | (1 << 9), 1 << 4] {
    guard case .failed = classify(SVMExitState(code: 0x7b, info1: bad, info2: 0)) else {
      Issue.record("accepted \(bad)")
      continue
    }
  }
  guard
    case .failed = classify(
      SVMExitState(code: 0x7b, info1: 4 | 8 | (1 << 4) | (1 << 9), info2: 0, rcx: 0))
  else {
    Issue.record("accepted zero count")
    return
  }
}

@Test func svmExitsSeparateHostEventsKernelWorkAndVmmExits() {
  for code: UInt64 in [0x60, 0x61, 0x62, 0x63, 0x64, 0x40 + 18] {
    guard case .hostEvent = classify(SVMExitState(code: code, info1: 0, info2: 0)) else {
      Issue.record("\(code) reached the VMM")
      continue
    }
  }
  guard case .exit(let idle) = classify(SVMExitState(code: 0x78, info1: 0, info2: 0)),
    idle.reason == .wait
  else {
    Issue.record("HLT")
    return
  }
  // HLT with an interrupt already pending never becomes a wait exit.
  guard case .hostEvent = classify(SVMExitState(code: 0x78, info1: 0, info2: 0, interruptPending: true))
  else {
    Issue.record("HLT pending")
    return
  }
  guard case .exit(let call) = classify(SVMExitState(code: 0x81, info1: 0, info2: 0)),
    call.hypercall?.kind == .vmmcall
  else {
    Issue.record("VMMCALL")
    return
  }
  guard case .exit(let stop) = classify(SVMExitState(code: 0x7f, info1: 0, info2: 0)),
    stop.reason == .shutdown
  else {
    Issue.record("shutdown")
    return
  }
  guard case .exit(let debug) = classify(SVMExitState(code: 0x43, info1: 0, info2: 0)),
    debug.reason == .debug
  else {
    Issue.record("#BP")
    return
  }
  guard case .exit(let fault) = classify(SVMExitState(code: 0x4e, info1: 2, info2: 0xdead000)),
    fault.reason == .exception, fault.address == 14, fault.data == 0xdead000
  else {
    Issue.record("#PF")
    return
  }
  for code: UInt64 in [UInt64.max, 0x80, 0x403, 0x999] {
    guard case .failed = classify(SVMExitState(code: code, info1: 0, info2: 0)) else {
      Issue.record("\(code) accepted")
      continue
    }
  }
}

@Test func svmMsrExitsGoToTheKernelOnlyForRegistersItOwns() {
  let write = SVMExitState(code: 0x7c, info1: 1, info2: 0, rax: 0xffff_ffff_0000_0002, rcx: 0x1b, rdx: 7)
  guard case .kernelRegister(let index, let isWrite, let value) = classify(write, handled: [0x1b])
  else {
    Issue.record("kernel MSR")
    return
  }
  #expect(index == 0x1b && isWrite && value == 0x7_0000_0002)
  guard case .exit(let record) = classify(write), record.reason == .systemRegister,
    record.address == 0x1b, record.write, record.data == 0x7_0000_0002
  else {
    Issue.record("VMM MSR")
    return
  }
  guard case .failed = classify(SVMExitState(code: 0x7c, info1: 2, info2: 0)) else {
    Issue.record("bad MSR direction")
    return
  }
}

@Test func nestedFaultFeedsTheMmioDecoderFromDecodeAssistBytes() throws {
  // mov [rbx], eax (89 03) faulting on an unmapped guest-physical page.
  guard
    case .nestedFault(let qualification, let address) = classify(
      SVMExitState(code: 0x400, info1: 2 | 4, info2: 0xfee0_1000))
  else {
    Issue.record("no fault")
    return
  }
  try withVMCB { vmcb in
    vmcb.storeBytes(of: 2, toByteOffset: VMCB.fetchedCount, as: UInt8.self)
    vmcb.storeBytes(of: 0x89, toByteOffset: VMCB.fetchedBytes, as: UInt8.self)
    vmcb.storeBytes(of: 0x03, toByteOffset: VMCB.fetchedBytes + 1, as: UInt8.self)
    let access = try #require(
      X64MMIOAccess(
        qualification: qualification, guestPhysicalAddress: address, instructionLength: nil,
        longMode: true, defaultOperand16: false, readGPR: { $0 == 0 ? 0xaabb_ccdd : 0 },
        fetch: { svmFetchedByte(UnsafeRawPointer(vmcb), $0) }, registered: { _, _ in true }))
    #expect(access.instructionLength == 2 && access.write && access.width == 4)
    #expect(access.exit(readGPR: { _ in 0xaabb_ccdd }).data == 0xaabb_ccdd)
    // With only one assist byte the instruction cannot be decoded: no MMIO effect.
    vmcb.storeBytes(of: 1, toByteOffset: VMCB.fetchedCount, as: UInt8.self)
    #expect(
      X64MMIOAccess(
        qualification: qualification, guestPhysicalAddress: address, instructionLength: nil,
        longMode: true, defaultOperand16: false, readGPR: { _ in 0 },
        fetch: { svmFetchedByte(UnsafeRawPointer(vmcb), $0) }, registered: { _, _ in true }) == nil)
  }
  // A fault during the guest's own table walk is not an operand access.
  guard
    case .nestedFault(let walk, _) = classify(
      SVMExitState(code: 0x400, info1: 2 | (1 << 32), info2: 0x1000))
  else {
    Issue.record("no walk fault")
    return
  }
  #expect(walk & (1 << 6) == 0)
  guard case .failed = classify(SVMExitState(code: 0x400, info1: 8, info2: 0)) else {
    Issue.record("reserved-bit fault accepted")
    return
  }
}

@Test func avicExitsAndTableEntries() throws {
  let entry = try #require(
    SVMAvicPhysicalEntry(backingPage: 0x5000, hostApicID: 9, running: true))
  #expect(entry.valid && entry.running && entry.raw & 0xff == 9)
  #expect(entry.descheduled() & (1 << 62) == 0 && entry.descheduled() >> 63 == 1)
  // The host APIC identifier field is twelve bits independent of the guest's
  // xAPIC/x2APIC mode; only values outside that architectural field refuse.
  #expect(SVMAvicPhysicalEntry(backingPage: 0x5000, hostApicID: 0x100, running: true) != nil)
  #expect(SVMAvicPhysicalEntry(backingPage: 0x5000, hostApicID: 0xfff, running: true) != nil)
  #expect(SVMAvicPhysicalEntry(backingPage: 0x5000, hostApicID: 0x1000, running: true) == nil)
  #expect(SVMAvicPhysicalEntry(backingPage: 0x5001, hostApicID: 1, running: true) == nil)
  guard
    case .avicIncompleteIPI(let icr, let index, let failure) = classify(
      SVMExitState(code: 0x401, info1: 0x2_0000_4031, info2: (1 << 32) | 2))
  else {
    Issue.record("IPI")
    return
  }
  #expect(icr == 0x2_0000_4031 && index == 2 && failure == .targetNotRunning)
  guard
    case .avicUnaccelerated(let offset, let write, let vector) = classify(
      SVMExitState(code: 0x402, info1: (1 << 32) | 0x380, info2: 0x41))
  else {
    Issue.record("noaccel")
    return
  }
  #expect(offset == 0x380 && write && vector == 0x41)
}

@Test func invalidVmrunQuarantinesTheVMCB() {
  var state = SVMRunState()
  var entries = 0
  #expect(state.run(enter: { entries += 1 }, readCode: { 0x81 }) == 0x81)
  #expect(state.run(enter: { entries += 1 }, readCode: { UInt64.max }) == nil)
  #expect(state.run(enter: { entries += 1 }, readCode: { 0x81 }) == nil)
  #expect(entries == 2)
}
