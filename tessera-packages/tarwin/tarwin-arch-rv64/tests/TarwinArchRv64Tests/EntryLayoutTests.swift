import Testing
@testable import TarwinArchRv64

@Test func machineContextLayoutMatchesTheAssemblyContract() {
  #expect(Rv64MachineContextLayout.s0 == 0)
  #expect(Rv64MachineContextLayout.s11 == 88)
  #expect(Rv64MachineContextLayout.ra == 96)
  #expect(Rv64MachineContextLayout.stackPointer == 104)
  #expect(Rv64MachineContextLayout.fcsr == 112)
  #expect(Rv64MachineContextLayout.shadowPointer == 120)
  #expect(Rv64MachineContextLayout.f0 == 128)
  #expect(Rv64MachineContextLayout.f0 + Rv64MachineContextLayout.floatingPointBytes == 384)
  #expect(Rv64MachineContextLayout.vectorType == 384)
  #expect(Rv64MachineContextLayout.vectorLength == 392)
  #expect(Rv64MachineContextLayout.vectorStart == 400)
  #expect(Rv64MachineContextLayout.vectorCSR == 408)
  #expect(Rv64MachineContextLayout.vectorLengthBytes == 416)
  #expect(Rv64MachineContextLayout.vectorRegisters == 448)
  #expect(Rv64MachineContextLayout.fixedHeaderBytes == 448)
  #expect(Rv64MachineContextLayout.vectorRegisterBytes(vlenb: 0) == nil)
  #expect(Rv64MachineContextLayout.vectorRegisterBytes(vlenb: 3) == nil)
  #expect(Rv64MachineContextLayout.vectorRegisterBytes(vlenb: 16_384) == nil)
  #expect(Rv64MachineContextLayout.vectorRegisterBytes(vlenb: 16) == 512)
  #expect(Rv64MachineContextLayout.size(vlenb: 16) == 960)
  #expect(Rv64MachineContextLayout.size(vlenb: 128) == 4544)
  #expect(Rv64MachineContextLayout.size(vlenb: 16)! % Rv64MachineContextLayout.alignment == 0)
  #expect(Rv64MachineContextLayout.validStorage(address: 4096, count: 960, vlenb: 16))
  #expect(!Rv64MachineContextLayout.validStorage(address: 4096, count: 959, vlenb: 16))
  #expect(!Rv64MachineContextLayout.validStorage(address: 4100, count: 960, vlenb: 16))
  #expect(Rv64PerCPULayout.entryT4 == 40)
  #expect(Rv64PerCPULayout.entryT5 == 48)
  #expect(Rv64PerCPULayout.entryUserSSP == 56)
  #expect(Rv64PerCPULayout.kernelSSP == 64)
}

@Test func trapLayoutStoresEveryGeneralRegisterOnce() {
  #expect(Rv64TrapLayout.ra == 0)
  #expect(Rv64TrapLayout.sp == 8)
  #expect(Rv64TrapLayout.a0 == 72)
  #expect(Rv64TrapLayout.a7 == 128)
  #expect(Rv64TrapLayout.t6 == 240)
  #expect(Rv64TrapLayout.sepc == 248)
  #expect(Rv64TrapLayout.f0 == 296)
  #expect(Rv64TrapLayout.f0 + Rv64TrapLayout.floatingPointBytes == 552)
  #expect(Rv64TrapLayout.userSSP == 552)
  #expect(Rv64TrapLayout.kernelSSP == 560)
  #expect(Rv64TrapLayout.size == 568)
  #expect(Rv64TrapLayout.allocationSize == 576)
  #expect(Rv64TrapLayout.allocationSize % Rv64TrapLayout.alignment == 0)
}

@Test func trapFrameMutationUsesTheRv64SystemCallContract() {
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  var frame = Rv64TrapFrame(base: UInt64(UInt(bitPattern: bytes.baseAddress!)))!
  let initiallySystemCall = frame.isSystemCall
  #expect(!initiallySystemCall)
  let initialMutation = frame.setCallResults(status: 1, detail: 2, value0: 3, value1: 4)
  #expect(!initialMutation)
  frame.storeWord(Rv64TrapLayout.scause, Rv64TrapLayout.ecallFromU)
  frame.storeWord(Rv64TrapLayout.sepc, 0x0000_0001_0000_2000)
  let user = frame.isUser
  let systemCall = frame.isSystemCall
  let mutation = frame.setCallResults(status: 0x11, detail: 0x22, value0: 0x33, value1: 0x44)
  #expect(user)
  #expect(systemCall)
  #expect(mutation)
  let a0 = frame.loadWord(Rv64TrapLayout.a0)
  let a1 = frame.loadWord(Rv64TrapLayout.a1)
  let a2 = frame.loadWord(Rv64TrapLayout.a2)
  let a3 = frame.loadWord(Rv64TrapLayout.a3)
  #expect(a0 == 0x11)
  #expect(a1 == 0x22)
  #expect(a2 == 0x33)
  #expect(a3 == 0x44)
  #expect(frame.loadWord(Rv64TrapLayout.sepc) == 0x0000_0001_0000_2004)
}

@Test func sv48SatpAndShadowSizingAreArchitectural() {
  #expect(Rv64Satp.sv48(rootPhysical: 0, asid: 1) == nil)
  #expect(Rv64Satp.sv48(rootPhysical: 0x1234, asid: 1) == nil)
  let satp = Rv64Satp.sv48(rootPhysical: 0x1234_5000, asid: 0x2a)
  #expect(satp != nil)
  #expect((satp! >> 60) == Rv64Satp.modeSv48)
  #expect((satp! >> 44) & Rv64Satp.asidMask == 0x2a)
  #expect((satp! & ((UInt64(1) << 44) - 1)) == 0x1234_5000 >> 12)
  #expect(Rv64Satp.sv48(rootPhysical: UInt64(1) << 44, asid: 0) != nil)
  let sv57 = Rv64Satp.sv57(rootPhysical: 0x1234_5000, asid: 0x2a)
  #expect(sv57 != nil && (sv57! >> 60) == Rv64Satp.modeSv57)
  #expect(rvUserShadowStackBytes(stackBytes: 0) == nil)
  #expect(rvUserShadowStackBytes(stackBytes: 4096) == 16 * 1024)
  #expect(rvUserShadowStackBytes(stackBytes: 24 * 1024) == 16 * 1024)
  #expect(rvUserShadowStackBytes(stackBytes: 256 * 1024) == 32 * 1024)
  #expect(rvLandingPadImmediateValid(4095))
  #expect(rvLandingPadImmediateValid(4096))
  #expect(rvLandingPadImmediateValid(0xfffff))
  #expect(!rvLandingPadImmediateValid(0x1_00000))

  #expect(rvLandingPadInstruction(0) == 0x17)
  #expect(rvLandingPadInstruction(0x12345) == 0x1234_5017)
  #expect(rvLandingPadInstruction(0xfffff) == 0xffff_f017)
  #expect(rvLandingPadInstruction(0x1_00000) == nil)
  #expect(rvLandingPadImmediate(of: 0x1234_5017) == 0x12345)
  #expect(rvLandingPadImmediate(of: 0x1234_5097) == nil)  // AUIPC x1 is not LPAD.
}
