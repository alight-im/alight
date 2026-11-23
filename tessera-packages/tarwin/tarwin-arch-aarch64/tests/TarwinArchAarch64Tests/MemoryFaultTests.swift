import TarwinArchAarch64
import Testing

private func esr(_ exceptionClass: UInt64, iss: UInt64 = 0, iss2: UInt64 = 0) -> ArmExceptionSyndrome {
  ArmExceptionSyndrome(rawValue: (exceptionClass << 26) | (iss2 << 32) | iss)
}

private let copyFaults = ArmExpectedUserCopyFaults(
  load8Access: 0x1000, load8Fixup: 0x1010,
  store8Access: 0x1020, store8Fixup: 0x1030,
  copyinHeadAccess: 0x2000, copyinChunkAccess: 0x2010,
  copyinTailAccess: 0x2020, copyinByteAccess: 0x2030,
  copyinFixup: 0x2040,
  copyoutHeadAccess: 0x3000, copyoutChunkAccess: 0x3010,
  copyoutTailAccess: 0x3020, copyoutByteAccess: 0x3030,
  copyoutFixup: 0x3040)

private let wnr: UInt64 = 1 << 6
private let cm: UInt64 = 1 << 8
private let tbi0: UInt64 = 1 << 37
private let tbi1: UInt64 = 1 << 38
private let tbid1: UInt64 = 1 << 52

private func decode(
  _ slot: ArmExceptionVectorSlot, _ syndrome: ArmExceptionSyndrome, far: UInt64 = 0x4000,
  elr: UInt64 = 0x9000, tcr: UInt64 = 0
) -> ArmMemoryFault? {
  armMemoryFault(
    slot: slot, syndrome: syndrome, faultAddress: far, exceptionLink: elr,
    copyFaults: copyFaults, translationControl: tcr)
}

@Test func memoryFaultDecodesUserAccessesAndCauses() {
  // Translation fault, level 3, read.
  #expect(
    decode(.lowerA64Sync, esr(0x24, iss: 0x07))
      == ArmMemoryFault(address: 0x4000, access: .read, origin: .user, cause: .translation))
  // Every translation and access-flag level is a translation cause.
  for status: UInt64 in [0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x2b] {
    #expect(decode(.lowerA64Sync, esr(0x24, iss: status))?.cause == .translation)
  }
  for status: UInt64 in [0x0c, 0x0d, 0x0e, 0x0f] {
    let fault = decode(.lowerA64Sync, esr(0x24, iss: status | wnr))
    #expect(fault?.cause == .permission)
    #expect(fault?.access == .write)
  }
  // An instruction abort is an execute access whatever bit 6 would say.
  #expect(
    decode(.lowerA64Sync, esr(0x20, iss: 0x0f))
      == ArmMemoryFault(address: 0x4000, access: .execute, origin: .user, cause: .permission))
  // A cache-maintenance fault reports WnR and stores nothing.
  #expect(decode(.lowerA64Sync, esr(0x24, iss: 0x07 | wnr | cm))?.access == .read)
  // A guarded-control-stack access is marked.
  let gcs = decode(.lowerA64Sync, esr(0x24, iss: 0x0f | wnr, iss2: 1 << 8))
  #expect(gcs?.guardedControlStack == true)
  #expect(gcs?.cause == .permission)
  #expect(decode(.lowerA64Sync, esr(0x24, iss: 0x0f))?.guardedControlStack == false)
}

@Test func memoryFaultRawValuesAreTheMemoryManagers() {
  // TarwinMM's PageFaultAccess, PageFaultOrigin and PageFaultCause.
  #expect(ArmMemoryFaultAccess.read.rawValue == 0)
  #expect(ArmMemoryFaultAccess.write.rawValue == 1)
  #expect(ArmMemoryFaultAccess.execute.rawValue == 2)
  #expect(ArmMemoryFaultOrigin.user.rawValue == 0)
  #expect(ArmMemoryFaultOrigin.kernelUserCopy.rawValue == 1)
  #expect(ArmMemoryFaultOrigin.kernel.rawValue == 2)
  #expect(ArmMemoryFaultCause.translation.rawValue == 0)
  #expect(ArmMemoryFaultCause.permission.rawValue == 1)
  #expect(ArmMemoryFaultCause.tagCheck.rawValue == 2)
}

@Test func memoryFaultRefusesWhatNoMappingRepairs() {
  // Address size, synchronous external abort (access and walk), alignment,
  // parity, TLB conflict, unsupported atomic update, unknown.
  for status: UInt64 in [0x00, 0x03, 0x10, 0x13, 0x17, 0x18, 0x1b, 0x21, 0x30, 0x31, 0x35, 0x3f] {
    #expect(decode(.lowerA64Sync, esr(0x24, iss: status)) == nil)
    #expect(decode(.currentSPxSync, esr(0x25, iss: status)) == nil)
  }
  // FAR not valid, external abort flag.
  #expect(decode(.lowerA64Sync, esr(0x24, iss: 0x07 | 1 << 10)) == nil)
  #expect(decode(.lowerA64Sync, esr(0x24, iss: 0x07 | 1 << 9)) == nil)
  // A tag-check status on an instruction fetch does not exist.
  #expect(decode(.lowerA64Sync, esr(0x20, iss: 0x11)) == nil)
  // Bits an instruction abort does not define.
  #expect(decode(.lowerA64Sync, esr(0x20, iss: 0x07 | wnr)) == nil)
  #expect(decode(.lowerA64Sync, esr(0x20, iss: 0x07 | 1 << 24)) == nil)
  // Reserved ESR bits.
  #expect(
    decode(
      .lowerA64Sync, ArmExceptionSyndrome(rawValue: UInt64(0x24) << 26 | 0x07 | UInt64(1) << 56))
      == nil)
  // Not an abort, or an abort class on the wrong vector.
  #expect(decode(.lowerA64Sync, esr(0x15)) == nil)
  #expect(decode(.lowerA64Sync, esr(0x25, iss: 0x07)) == nil)
  #expect(decode(.currentSPxSync, esr(0x24, iss: 0x07)) == nil)
  #expect(decode(.lowerA32Sync, esr(0x24, iss: 0x07)) == nil)
  #expect(decode(.lowerA64IRQ, esr(0x24, iss: 0x07)) == nil)
  #expect(decode(.currentSPxSError, esr(0x25, iss: 0x07)) == nil)
}

@Test func memoryFaultSeparatesUserCopyFromOtherKernelAccesses() {
  // At a copy routine's access instruction: resolved first, fixup recorded.
  let copy = decode(.currentSPxSync, esr(0x25, iss: 0x07 | wnr), far: 0x8000, elr: 0x3010)
  #expect(
    copy
      == ArmMemoryFault(
        address: 0x8000, access: .write, origin: .kernelUserCopy, cause: .translation,
        copyFixup: 0x3040))
  #expect(decode(.currentSP0Sync, esr(0x25, iss: 0x0d), elr: 0x1000)?.copyFixup == 0x1010)
  // The same address one instruction later is an ordinary kernel access.
  let kernel = decode(.currentSPxSync, esr(0x25, iss: 0x07), far: 0x8000, elr: 0x3014)
  #expect(kernel?.origin == .kernel)
  #expect(kernel?.copyFixup == 0)
  // A kernel instruction fetch is never a copy access, even at that address.
  let fetch = decode(.currentSPxSync, esr(0x21, iss: 0x07), far: 0x3010, elr: 0x3010)
  #expect(fetch?.origin == .kernel)
  #expect(fetch?.access == .execute)
  // A user fault whose return address equals a kernel label stays a user fault.
  #expect(decode(.lowerA64Sync, esr(0x24, iss: 0x07), elr: 0x3010)?.origin == .user)
}

@Test func memoryFaultRemovesTheTopByteOnlyWhereItIsIgnored() {
  let user: UInt64 = 0x5a00_0000_1234_4000
  let kernel: UInt64 = 0x3aff_8000_1234_4000  // bit 55 set, tagged top byte
  let data = esr(0x24, iss: 0x07)
  // No top-byte ignore: the address is what the processor used, so it stays
  // non-canonical and unmapped.
  #expect(decode(.lowerA64Sync, data, far: user)?.address == user)
  #expect(decode(.lowerA64Sync, data, far: user, tcr: tbi1)?.address == user)
  #expect(decode(.lowerA64Sync, data, far: user, tcr: tbi0)?.address == 0x0000_0000_1234_4000)
  let kernelData = esr(0x25, iss: 0x07)
  #expect(decode(.currentSPxSync, kernelData, far: kernel, tcr: tbi0)?.address == kernel)
  #expect(
    decode(.currentSPxSync, kernelData, far: kernel, tcr: tbi1 | tbid1)?.address
      == 0xffff_8000_1234_4000)
  // Data-only top-byte ignore leaves an instruction fetch's top byte alone.
  #expect(
    decode(.currentSPxSync, esr(0x21, iss: 0x07), far: kernel, tcr: tbi1 | tbid1)?.address
      == kernel)
  #expect(
    decode(.currentSPxSync, esr(0x21, iss: 0x07), far: kernel, tcr: tbi1)?.address
      == 0xffff_8000_1234_4000)
  // A tag-check fault reports FAR[63:60] as unknown bits.
  let tag = decode(.lowerA64Sync, esr(0x24, iss: 0x11 | wnr), far: 0xf300_0000_0000_4010, tcr: tbi0)
  #expect(
    tag
      == ArmMemoryFault(
        address: 0x0000_0000_0000_4010, access: .write, origin: .user, cause: .tagCheck))
}
