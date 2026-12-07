import TarwinHV
import Testing

// §34.1 hypervisor exception/debug exit conformance. These tests pin the
// production architectural classifier and the fixed exit wire together: an
// exit may carry architectural evidence, but it may never mint register,
// port or hypercall authority for a kind that does not have one.

@Test func svmExceptionExitsCarryArchitecturalDataWithoutRegisterAuthority() {
  guard case .exit(let divide) = svmExit(
    SVMExitState(code: SVMExitCode.exceptionBase, info1: 0x1234, info2: 0),
    kernelHandles: { _, _ in false }),
    case .exit(let pageFault) = svmExit(
      SVMExitState(code: SVMExitCode.exceptionBase + 14, info1: 2, info2: 0xdead_0000),
      kernelHandles: { _, _ in false }),
    case .hostEvent = svmExit(
      SVMExitState(code: SVMExitCode.exceptionBase + 18, info1: 0, info2: 0),
      kernelHandles: { _, _ in false }),
    case .failed = svmExit(
      SVMExitState(code: SVMExitCode.exceptionBase + 32, info1: 0, info2: 0),
      kernelHandles: { _, _ in false })
  else {
    Issue.record("SVM exception classification did not produce the architectural dispositions")
    return
  }
  #expect(
    divide.reason == .exception && divide.address == 0 && divide.data == 0x1234
      && divide.registerIndex == 0 && pageFault.reason == .exception
      && pageFault.address == 14 && pageFault.data == 0xdead_0000
      && pageFault.registerIndex == 0)
}

@Test func svmOnlyDebugVectorsBecomeDebugExits() {
  guard case .exit(let db) = svmExit(
    SVMExitState(code: SVMExitCode.exceptionBase + 1, info1: 0, info2: 0),
    kernelHandles: { _, _ in false }),
    case .exit(let bp) = svmExit(
      SVMExitState(code: SVMExitCode.exceptionBase + 3, info1: 0, info2: 0),
      kernelHandles: { _, _ in false }),
    case .exit(let nmi) = svmExit(
      SVMExitState(code: SVMExitCode.exceptionBase + 2, info1: 0, info2: 0),
      kernelHandles: { _, _ in false })
  else {
    Issue.record("SVM debug classification did not produce exits")
    return
  }
  #expect(
    db.reason == .debug && db.address == 1 && bp.reason == .debug && bp.address == 3
      && db.registerIndex == 0 && bp.registerIndex == 0 && nmi.reason == .exception)
}

@Test func exceptionAndDebugWireRecordsCannotMintMetadata() {
  let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: exitRecordWordCount)
  words.initialize(repeating: 0xffff)
  defer { words.deallocate() }

  let exception = ExitRecord(
    reason: .exception, address: 14, width: 0, write: false, data: 0xdead_0000,
    registerIndex: 0)
  let debug = ExitRecord(
    reason: .debug, address: 3, width: 0, write: false, data: 0, registerIndex: 0)
  let badException = ExitRecord(
    reason: .exception, address: 14, width: 0, write: false, data: 0, registerIndex: 9)
  let badDebug = ExitRecord(
    reason: .debug, address: 1, width: 0, write: false, data: 0, registerIndex: 4)

  #expect(
    encodeExit(exception, into: words) && words[0] == 6 && words[1] == 14
      && words[4] == 0xdead_0000 && words[5] == 0 && words[6] == 0 && words[11] == 0
      && encodeExit(debug, into: words) && words[0] == 7 && words[1] == 3
      && words[4] == 0 && words[5] == 0 && words[6] == 0 && words[11] == 0
      && !encodeExit(badException, into: words) && !encodeExit(badDebug, into: words))
}

@Test func unclassifiedSynchronousTrapsStayOutOfSystemExitDecode() {
  let unknownArm: UInt64 = (0x3f << 26) | (1 << 25)
  let armDebug: UInt64 = (0x3c << 26) | (1 << 25)
  #expect(
    armSystemExit(
      esr: unknownArm, interruptPending: false,
      allow: { _, _ in true }, readGPR: { _ in 0 }) == nil
      && armSystemExit(
        esr: armDebug, interruptPending: false,
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil
      && rvSystemExit(
        cause: 22, hstatus: 0x180, pc: 0x2000, stval: 0x73,
        interruptPending: false, fetch: { _ in nil },
        allow: { _, _ in true }, readGPR: { _ in 0 }) == nil)
}

@Test func x64PortIOExitsCarryExactTransactionsWithoutRegisterAuthority() {
  let scalarOutQualification: UInt64 = 1 | 64 | (0x3f8 << 16)
  let repeatedInsQualification: UInt64 = 3 | 8 | 16 | 32 | (0x60 << 16)
  let scalarOut = x64PortIOExit(
    qualification: scalarOutQualification, rax: 0xffff_ffff_ffff_1234,
    rcx: 0, memoryAddress: 0)
  let repeatedIns = x64PortIOExit(
    qualification: repeatedInsQualification, rax: 0, rcx: 0x1_0000_0003,
    memoryAddress: 0x9000)
  let malformedReserved = x64PortIOExit(
    qualification: repeatedInsQualification | 0x80, rax: 0, rcx: 1, memoryAddress: 0)
  let malformedStringImmediate = x64PortIOExit(
    qualification: 16 | 64 | (1 << 16), rax: 0, rcx: 1, memoryAddress: 0)
  let malformedZeroCount = x64PortIOExit(
    qualification: repeatedInsQualification, rax: 0, rcx: 0, memoryAddress: 0x9000)

  #expect(
    scalarOut?.reason == .portIo && scalarOut?.write == true && scalarOut?.width == 2
      && scalarOut?.data == 0x1234 && scalarOut?.registerIndex == 0
      && scalarOut?.portIO?.port == 0x3f8 && scalarOut?.portIO?.immediatePort == true
      && scalarOut?.portIO?.count == 1 && repeatedIns?.write == false
      && repeatedIns?.width == 4 && repeatedIns?.data == 0
      && repeatedIns?.portIO?.input == true && repeatedIns?.portIO?.string == true
      && repeatedIns?.portIO?.count == 0x1_0000_0003
      && repeatedIns?.portIO?.memoryAddress == 0x9000 && malformedReserved == nil
      && malformedStringImmediate == nil && malformedZeroCount == nil)
}

@Test func portIOWireCarriesPortFieldsOnly() {
  let scalarOut = x64PortIOExit(
    qualification: 1 | 64 | (0x3f8 << 16), rax: 0x1234, rcx: 0, memoryAddress: 0)
  guard let scalarOut else {
    Issue.record("valid scalar OUT did not decode")
    return
  }
  let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: exitRecordWordCount)
  words.initialize(repeating: 0xffff)
  defer { words.deallocate() }
  let wrongReason = ExitRecord(
    reason: .mmio, address: 0x3f8, width: 2, write: true, data: 0x1234,
    registerIndex: 0, portIO: scalarOut.portIO)

  #expect(
    encodeExit(scalarOut, into: words) && words[0] == 2 && words[1] == 0x3f8
      && words[2] == 2 && words[3] == 1 && words[4] == 0x1234 && words[5] == 0
      && words[6] == 0x3f8 && words[7] == (2 | (1 << 11)) && words[8] == 1
      && words[9] == 0 && words[10] == 0x1234 && !encodeExit(wrongReason, into: words))
}

@Test func tscOffsetAndScalingAreExactAcrossArchitecturalEncodings() {
  guard var svm = X64TscScaling(hostHz: 1_000_000_000, guestHz: 2_000_000_000, encoding: .svm),
    var vmx = X64TscScaling(hostHz: 1_000_000_000, guestHz: 2_000_000_000, encoding: .vmx)
  else {
    Issue.record("representable ratios were refused")
    return
  }
  svm.setGuestTsc(1_000, atHost: 100)
  vmx.setGuestTsc(1_000, atHost: 100)
  #expect(
    svm.guestTsc(atHost: 101) == 1_002 && vmx.guestTsc(atHost: 101) == 1_002
      && svm.hostDeadline(forGuest: 1_003, now: 101) == 102
      && vmx.hostDeadline(forGuest: 1_003, now: 101) == 102
      && svm.hostDeadline(forGuest: 1_002, now: 101) == 101
      && vmx.hostDeadline(forGuest: 1_002, now: 101) == 101
      && X64TscScaling(hostHz: 0, guestHz: 1, encoding: .svm) == nil
      && X64TscScaling(hostHz: 1, guestHz: 0, encoding: .vmx) == nil
      && X64TscScaling(hostHz: 1_000_000, guestHz: 512_000_000, encoding: .vmx) != nil
      && X64TscScaling(hostHz: 1_000_000, guestHz: 512_000_000, encoding: .svm) == nil)
}

@Test func paravirtualClockPublicationIsExactAndNeverStableMidUpdate() {
  let record = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
  record.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  defer { record.deallocate() }
  guard let first = ParavirtualClock(
    guestTscHz: 2_400_000_000, tscTimestamp: 5, systemTime: 9, stable: true),
    let second = ParavirtualClock(
      guestTscHz: 3_000_000_000, tscTimestamp: 50, systemTime: 90, stable: false)
  else {
    Issue.record("representable pvclock frequencies were refused")
    return
  }
  first.publish(to: record, barrier: {})
  var sawStableMidUpdate = false
  second.publish(
    to: record,
    barrier: {
      if ParavirtualClock.read(record, barrier: {}) != nil { sawStableMidUpdate = true }
    })
  #expect(
    ParavirtualClock.read(record, barrier: {}) == second && !sawStableMidUpdate
      && second.nanoseconds(atGuestTsc: 50) == 90
      && ParavirtualClock(guestTscHz: 0, tscTimestamp: 0, systemTime: 0, stable: true) == nil)
}

@Test func stealTimeCountsAndPublishesOnlyRunnableWaiting() {
  var account = StealTimeAccount()
  account.scheduled(at: 100)
  account.descheduled(at: 200, runnable: true)
  account.scheduled(at: 260)
  account.descheduled(at: 300, runnable: false)
  account.becameRunnable(at: 500)
  account.becameRunnable(at: 520)
  account.scheduled(at: 530)
  let record = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
  record.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  defer { record.deallocate() }
  var roundTrips = true
  for format in [StealTimeFormat.x64, .arm, .sbi] {
    record.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    roundTrips =
      roundTrips && account.publish(to: record, format: format, barrier: {})
      && StealTimeAccount.read(record, format: format, barrier: {})?.stolen == 90
  }
  #expect(account.stolen == 90 && roundTrips)
}
