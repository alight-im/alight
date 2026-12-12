import Testing

@testable import TarwinHV

@Test func armSysregDecodeRequiresDelegationAndHonorsXZR() {
  let base: UInt64 = (0x18 << 26) | (1 << 25) | (3 << 20) | (4 << 1)
  var reads = 0
  func decode(_ esr: UInt64, _ pending: Bool = false) -> ExitRecord? {
    armSystemExit(
      esr: esr, interruptPending: pending, allow: { id, _ in id == 0xc020 },
      readGPR: {
        reads += 1
        return $0 + 1
      })
  }
  #expect(decode(base | 9 << 5)?.data == 10)
  #expect(decode(base | 31 << 5)?.data == 0 && reads == 1)
  #expect(decode(base | 7 << 5 | 1)?.registerIndex == 7 && reads == 1)
  #expect(decode(base ^ 1 << 17) == nil)
  #expect(decode(3 << 25)?.reason == .wait)
  #expect(decode(3 << 25, true) == nil && decode(3 << 25 | 1) == nil)
}

@Test func armMalformedSyndromesRefuseBeforeDelegationOrRegisterAuthority() {
  let sysreg: UInt64 = (0x18 << 26) | (1 << 25) | (3 << 20) | (4 << 1) | (9 << 5)
  for esr in [sysreg | (1 << 32), sysreg | (1 << 22), sysreg | (1 << 23), sysreg | (1 << 24)] {
    var policyCalls = 0
    var registerReads = 0
    #expect(
      armSystemExit(
        esr: esr, interruptPending: false,
        allow: { _, _ in
          policyCalls += 1
          return true
        },
        readGPR: { _ in
          registerReads += 1
          return 1
        }) == nil)
    #expect(policyCalls == 0 && registerReads == 0)
  }

  let wfi: UInt64 = (1 << 26) | (1 << 25)
  for esr in [wfi | (1 << 32), wfi | 1, wfi | 4, wfi | (1 << 24)] {
    #expect(armSystemExit(esr: esr, interruptPending: false, allow: { _, _ in true }, readGPR: { _ in 0 }) == nil)
  }

  let hvc: UInt64 = (0x16 << 26) | (1 << 25) | 0x42
  #expect(armHypercallExit(esr: hvc)?.hypercall?.immediate == 0x42)
  #expect(armHypercallExit(esr: hvc | (1 << 24)) == nil)
  #expect(armHypercallExit(esr: hvc | (1 << 32)) == nil)
}

@Test func armPsciPowerCallsBecomeLifecycleExitsWithoutHypercallMetadata() {
  let esr: UInt64 = (0x16 << 26) | (1 << 25)
  func decode(_ x0: UInt64) -> ExitRecord? {
    armSystemExit(
      esr: esr, interruptPending: false, allow: { _, _ in true },
      readGPR: { $0 == 0 ? x0 : 0 })
  }
  let off = decode(0x8400_0008)
  #expect(off?.reason == .shutdown && off?.hypercall == nil && off?.registerIndex == 0)
  #expect(decode(0x8400_0009)?.reason == .reset)
  #expect(decode(0x8400_0012)?.reason == .reset)
  #expect(decode(0xc400_0012)?.reason == .reset)
  let cpuOn = decode(0x8400_0003)
  #expect(cpuOn?.reason == .hypercall && cpuOn?.hypercall?.kind == .hvc)
}

@Test func rvSbiPowerCallsBecomeLifecycleExitsWithoutHypercallMetadata() {
  func decode(extensionID: UInt64, function: UInt64 = 0, resetType: UInt64 = 0) -> ExitRecord? {
    rvSystemExit(
      cause: 10, hstatus: 0, pc: 0, stval: 0, interruptPending: false,
      fetch: { _ in nil }, allow: { _, _ in true },
      readGPR: {
        switch $0 {
        case 17: return extensionID
        case 16: return function
        case 10: return resetType
        default: return 0
        }
      })
  }
  let legacy = decode(extensionID: 8)
  #expect(legacy?.reason == .shutdown && legacy?.hypercall == nil)
  #expect(decode(extensionID: 0x5352_5354, resetType: 0)?.reason == .shutdown)
  #expect(decode(extensionID: 0x5352_5354, resetType: 1)?.reason == .reset)
  #expect(decode(extensionID: 0x5352_5354, resetType: 2)?.reason == .reset)
  #expect(decode(extensionID: 0x5352_5354, resetType: 0x1234_0000_0000_0000)?.reason == .shutdown)
  #expect(decode(extensionID: 0x5352_5354, resetType: 0xffff_0000_0000_0002)?.reason == .reset)
  let reserved = decode(extensionID: 0x5352_5354, resetType: 3)
  #expect(reserved?.reason == .hypercall && reserved?.hypercall?.kind == .sbiEcall)
  #expect(decode(extensionID: 0x5352_5354, function: 1, resetType: 1)?.reason == .hypercall)
  let reservedFunction = decode(extensionID: 0x5352_5354, function: 2, resetType: 1)
  #expect(reservedFunction?.reason == .hypercall)
}

@Test func rvVirtualCSRReadsDoNotDelegateRMWOrWaitWhilePending() {
  func decode(_ inst: UInt64, _ status: UInt64 = 0x180, _ pending: Bool = false) -> ExitRecord? {
    rvSystemExit(
      cause: 22, hstatus: status, pc: 0x8002, stval: inst, interruptPending: pending,
      fetch: { $0 == 0x8002 ? 0x2873 : 0x1800 },
      allow: { csr, _ in csr == 0x180 }, readGPR: { $0 + 1 })
  }
  #expect(decode(0)?.registerIndex == 16)
  #expect(decode(0x1800_3873)?.address == 0x180)
  #expect(decode(0x1800_9873) == nil && decode(0x1800_1873) == nil)
  #expect(decode(0x1800_2873, 0x80) == nil && decode(0x1810_2873) == nil)
  #expect(decode(0x1050_0073)?.reason == .wait && decode(0x1050_0073, 0x180, true) == nil)

  // csrw 0x180, x9 is one pure write when rd is x0; with a nonzero rd it
  // is a read/write pair this single-record decoder refuses and the vCPU run
  // path composes as two ordered system-register exits.
  let write = (UInt64(0x180) << 20) | (UInt64(9) << 15) | (UInt64(1) << 12) | UInt64(0x73)
  #expect(decode(write)?.write == true)
  #expect(decode(write)?.data == 10 && decode(write)?.registerIndex == 9)
  #expect(decode(write | (7 << 7)) == nil)
}
