import TarwinArchAarch64
import Testing

private func trapFrameAccepted(_ bytes: UnsafeMutableRawBufferPointer) -> Bool {
  if ArmTrapFrame(bytes: bytes) != nil { return true }
  return false
}

@Test func trapFrameBoundsAndResultRegisters() throws {
  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.size + 16, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  let base = try #require(bytes.baseAddress)
  base.storeBytes(of: UInt64(9), toByteOffset: 0, as: UInt64.self)
  base.storeBytes(of: UInt64(30), toByteOffset: 30 * 8, as: UInt64.self)
  base.storeBytes(of: UInt64(0x1000), toByteOffset: ArmTrapLayout.sp, as: UInt64.self)
  base.storeBytes(of: UInt64(0x2000), toByteOffset: ArmTrapLayout.elr, as: UInt64.self)
  base.storeBytes(of: (UInt64(0x15) << 26) | 0x42, toByteOffset: ArmTrapLayout.esr, as: UInt64.self)
  base.storeBytes(of: UInt64(0xdead_beef), toByteOffset: ArmTrapLayout.faultAddress, as: UInt64.self)
  base.storeBytes(of: UInt64(0xfeed), toByteOffset: ArmTrapLayout.tpidr, as: UInt64.self)
  base.storeBytes(of: UInt64(0x0000_4000_8000), toByteOffset: ArmTrapLayout.userGCSPointer, as: UInt64.self)
  base.storeBytes(of: UInt64(0x0075), toByteOffset: ArmTrapLayout.userPermissionOverlay, as: UInt64.self)
  base.storeBytes(of: UInt64(0x1122_3344_5566_7788), toByteOffset: ArmTrapLayout.vectors, as: UInt64.self)

  guard case .some(var view) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing trap frame view")
    return
  }
  let x0 = view.integerRegister(0)
  let x30 = view.integerRegister(30)
  let x31 = view.integerRegister(31)
  let sp = view.stackPointer
  let elr = view.exceptionLink
  let syndrome = view.exceptionSyndrome
  let faultAddress = view.faultAddress
  let threadPointer = view.userThreadPointer
  let gcsPointer = view.userGCSPointer
  let permissionOverlay = view.userPermissionOverlay
  let vector0 = view.vectorHalf(0)
  let vector63 = view.vectorHalf(63)
  let vector64 = view.vectorHalf(64)
  let user = view.isUserException
  let resumable = view.canResumeUser
  #expect(x0 == 9)
  #expect(x30 == 30)
  #expect(x31 == nil)
  #expect(sp == 0x1000)
  #expect(elr == 0x2000)
  #expect(syndrome.exceptionClass == ArmExceptionClass.svc64)
  #expect(syndrome.immediate16 == 0x42)
  #expect(faultAddress == 0xdead_beef)
  #expect(threadPointer == 0xfeed)
  #expect(gcsPointer == 0x0000_4000_8000)
  #expect(permissionOverlay == 0x0075)
  #expect(vector0 == 0x1122_3344_5566_7788)
  #expect(vector63 == 0)
  #expect(vector64 == nil)
  #expect(user)
  #expect(resumable)

  let setX0 = view.setResultRegister(0, 7)
  let setX3 = view.setResultRegister(3, 8)
  let setX4 = view.setResultRegister(4, 9)
  #expect(setX0)
  #expect(setX3)
  #expect(!setX4)
  #expect(base.load(fromByteOffset: 0, as: UInt64.self) == 7)
  #expect(base.load(fromByteOffset: 24, as: UInt64.self) == 8)
  #expect(base.load(fromByteOffset: 32, as: UInt64.self) == 0)

  base.storeBytes(of: UInt64(4), toByteOffset: ArmTrapLayout.spsr, as: UInt64.self)
  let kernelResumable = view.canResumeUser
  #expect(!kernelResumable)

  let architecturalOnly = UnsafeMutableRawBufferPointer(start: base, count: ArmTrapLayout.size)
  if case .some(let partial) = ArmTrapFrame(bytes: architecturalOnly) {
    #expect(partial.faultAddress == nil)
  } else {
    Issue.record("architectural-state-sized trap frame was rejected")
  }
  let short = UnsafeMutableRawBufferPointer(start: base, count: ArmTrapLayout.size - 1)
  #expect(!trapFrameAccepted(short))
  let unaligned = UnsafeMutableRawBufferPointer(start: base + 1, count: ArmTrapLayout.size)
  #expect(!trapFrameAccepted(unaligned))
}
