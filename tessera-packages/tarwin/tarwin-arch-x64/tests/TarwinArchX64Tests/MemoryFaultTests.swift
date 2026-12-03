import TarwinArchX64
import Testing

private let copyFaults = X64ExpectedUserCopyFaults(
  load8Access: 0x1000, load8Fixup: 0x1010,
  store8Access: 0x1020, store8Fixup: 0x1030,
  copyinHeadAccess: 0x2000, copyinChunkAccess: 0x2010,
  copyinTailAccess: 0x2020, copyinFixup: 0x2040,
  copyoutHeadAccess: 0x3000, copyoutChunkAccess: 0x3010,
  copyoutTailAccess: 0x3020, copyoutFixup: 0x3040)

private let present: UInt64 = 1 << 0
private let write: UInt64 = 1 << 1
private let userAccess: UInt64 = 1 << 2
private let reservedBit: UInt64 = 1 << 3
private let fetch: UInt64 = 1 << 4
private let protectionKey: UInt64 = 1 << 5
private let shadowStack: UInt64 = 1 << 6
private let sgx: UInt64 = 1 << 15

private func decode(
  _ error: UInt64, vector: UInt64 = 14, cr2: UInt64 = 0x4000, rip: UInt64 = 0x9000,
  user: Bool = true
) -> X64MemoryFault? {
  x64MemoryFault(
    vector: vector, errorCode: error, faultAddress: cr2, instructionPointer: rip,
    fromUser: user, copyFaults: copyFaults)
}

@Test func x64MemoryFaultDecodesUserAccessesAndCauses() {
  #expect(
    decode(userAccess)
      == X64MemoryFault(address: 0x4000, access: .read, origin: .user, cause: .translation))
  #expect(
    decode(userAccess | write)
      == X64MemoryFault(address: 0x4000, access: .write, origin: .user, cause: .translation))
  #expect(
    decode(userAccess | write | present)
      == X64MemoryFault(address: 0x4000, access: .write, origin: .user, cause: .permission))
  #expect(
    decode(userAccess | fetch | present)
      == X64MemoryFault(address: 0x4000, access: .execute, origin: .user, cause: .permission))
  #expect(decode(userAccess | fetch)?.access == .execute)
  #expect(decode(userAccess | fetch)?.cause == .translation)
  // The address is the one the processor reported, in either half.
  #expect(decode(userAccess, cr2: 0x7fff_ffff_f123)?.address == 0x7fff_ffff_f123)
  #expect(decode(0, cr2: 0xffff_8000_0000_1008, user: false)?.address == 0xffff_8000_0000_1008)
}

@Test func x64MemoryFaultMarksShadowStackAndProtectionKeyFaults() {
  // A shadow-stack access to a page that is not there, and to one that is
  // not a shadow stack.
  let missing = decode(userAccess | shadowStack | write)
  #expect(missing?.shadowStack == true)
  #expect(missing?.cause == .translation)
  let refused = decode(userAccess | shadowStack | present)
  #expect(refused?.shadowStack == true)
  #expect(refused?.cause == .permission)
  #expect(refused?.access == .read)
  #expect(decode(userAccess | present)?.shadowStack == false)

  let key = decode(userAccess | protectionKey | present | write)
  #expect(key?.protectionKey == true)
  #expect(key?.cause == .permission)
  #expect(decode(userAccess | present | write)?.protectionKey == false)
}

@Test func x64MemoryFaultRefusesWhatNoMappingRepairs() {
  for vector: UInt64 in [0, 8, 12, 13, 17, 18, 21, 32, 255, 256] {
    #expect(decode(userAccess, vector: vector) == nil)
  }
  // A reserved bit in a paging entry, SGX, and every bit the decoder does
  // not know, alone and beside known bits.
  #expect(decode(reservedBit | present) == nil)
  #expect(decode(reservedBit | present | userAccess | write) == nil)
  #expect(decode(sgx | userAccess) == nil)
  for bit in 7..<64 where bit != 15 {
    #expect(decode(UInt64(1) << UInt64(bit)) == nil)
    #expect(decode(UInt64(1) << UInt64(bit) | userAccess | present) == nil)
  }
  // Combinations the architecture never reports.
  #expect(decode(userAccess | protectionKey) == nil)
  #expect(decode(userAccess | fetch | write) == nil)
  #expect(decode(userAccess | fetch | shadowStack | present) == nil)
}

@Test func x64MemoryFaultOriginFollowsTheAccess() {
  // The processor's own supervisor access while user code ran.
  #expect(decode(0, user: true)?.origin == .kernel)
  #expect(decode(present | write, user: true)?.origin == .kernel)
  // The kernel's access outside the copy routines, on either half.
  #expect(decode(0, user: false)?.origin == .kernel)
  #expect(decode(present | write, cr2: 0xffff_8000_0000_0000, user: false)?.origin == .kernel)
  // A user access made by the kernel (WRUSS) is not a copy access.
  #expect(decode(userAccess | shadowStack | write, user: false)?.origin == .kernel)
  #expect(decode(userAccess | write, rip: 0x1020, user: false)?.origin == .kernel)
}

@Test func x64MemoryFaultNamesTheCopyRoutineFixup() {
  let accesses: [(UInt64, UInt64)] = [
    (0x1000, 0x1010), (0x1020, 0x1030), (0x2000, 0x2040), (0x2010, 0x2040), (0x2020, 0x2040),
    (0x3000, 0x3040), (0x3010, 0x3040), (0x3020, 0x3040),
  ]
  for (access, fixup) in accesses {
    // Not yet resident, and resident but read-only (copy on write).
    for error in [0, write, present | write] {
      let fault = decode(error, rip: access, user: false)
      #expect(fault?.origin == .kernelUserCopy)
      #expect(fault?.copyFixup == fixup)
    }
  }
  // The same program counter in a user frame is the user's own fault.
  let user = decode(userAccess, rip: 0x1000, user: true)
  #expect(user?.origin == .user)
  #expect(user?.copyFixup == 0)
  // A fetch at a copy instruction is not a copy access, and neither is a
  // fault one instruction away.
  #expect(decode(fetch | present, rip: 0x1000, user: false)?.origin == .kernel)
  #expect(decode(0, rip: 0x1001, user: false)?.origin == .kernel)
  #expect(decode(0, rip: 0x1010, user: false)?.copyFixup == 0)
}
