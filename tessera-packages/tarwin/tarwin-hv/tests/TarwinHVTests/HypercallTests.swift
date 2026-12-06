import Testing

@testable import TarwinHV

@Test func armHypercallUsesExactHvcSyndromeAndImmediate() {
  let aarch64 = (UInt64(0x16) << 26) | (1 << 25) | 0x9d31
  let record = armHypercallExit(esr: aarch64)
  #expect(record?.reason == .hypercall)
  #expect(record?.hypercall?.kind == .hvc)
  #expect(record?.hypercall?.immediate == 0x9d31)
  #expect(record?.hypercall?.aarch32 == false)
  #expect(record?.address == 0 && record?.width == 0 && record?.data == 0)

  let aarch32 = (UInt64(0x12) << 26) | (1 << 25) | 0x42
  #expect(armHypercallExit(esr: aarch32)?.hypercall?.aarch32 == true)
  #expect(armHypercallExit(esr: aarch64 & ~(UInt64(1) << 25)) == nil)
  #expect(armHypercallExit(esr: aarch64 | (1 << 16)) == nil)
  #expect(armHypercallExit(esr: aarch64 | (UInt64(1) << 32)) == nil)
  #expect(armHypercallExit(esr: (UInt64(0x15) << 26) | (1 << 25) | 0x42) == nil)

  let integrated = armSystemExit(
    esr: aarch64, interruptPending: false, allow: { _, _ in false }, readGPR: { _ in 0 })
  #expect(integrated?.hypercall?.immediate == 0x9d31)
}

@Test func x64HypercallKindsRemainArchitectureExact() {
  let vmx = vmxHypercallExit(basicReason: 18)
  #expect(vmx?.reason == .hypercall)
  #expect(vmx?.hypercall?.kind == .vmcall)
  #expect(vmx?.hypercall?.immediate == 0)
  #expect(vmxHypercallExit(basicReason: 0x1_0000_0012) == nil)
  #expect(vmxHypercallExit(basicReason: 17) == nil)

  let svm = svmHypercallExit(exitCode: 0x81)
  #expect(svm?.reason == .hypercall)
  #expect(svm?.hypercall?.kind == .vmmcall)
  #expect(svm?.hypercall?.immediate == 0)
  #expect(svmHypercallExit(exitCode: 0) == nil)
  #expect(svmHypercallExit(exitCode: 1) == nil)
  #expect(svmHypercallExit(exitCode: 0x1_0000_0081) == nil)
}

@Test func rvSbiEcallIsOnlyVirtualSupervisorEnvironmentCall() {
  let record = rvHypercallExit(cause: 10)
  #expect(record?.reason == .hypercall)
  #expect(record?.hypercall?.kind == .sbiEcall)
  #expect(record?.hypercall?.immediate == 0)
  #expect(rvHypercallExit(cause: 9) == nil)
  #expect(rvHypercallExit(cause: (UInt64(1) << 63) | 10) == nil)

  var fetches = 0
  let integrated = rvSystemExit(
    cause: 10, hstatus: 0, pc: 1, stval: 0, interruptPending: true,
    fetch: { _ in
      fetches += 1
      return nil
    },
    allow: { _, _ in false }, readGPR: { _ in 0 })
  #expect(integrated?.hypercall?.kind == .sbiEcall)
  #expect(fetches == 0)
}

@Test func nonHypercallExitRecordsHaveNoHypercallMetadata() {
  let wait = armSystemExit(
    esr: 3 << 25, interruptPending: false, allow: { _, _ in false }, readGPR: { _ in 0 })
  #expect(wait?.reason == .wait)
  #expect(wait?.hypercall == nil)
  #expect(canceledExit().hypercall == nil)
}
