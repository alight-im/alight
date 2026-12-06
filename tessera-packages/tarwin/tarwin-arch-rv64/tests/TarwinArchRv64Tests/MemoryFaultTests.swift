import TarwinArchRv64
import Testing

private let copyFaults = RvExpectedUserCopyFaults(
  load8Access: 0x1000, load8Fixup: 0x1010,
  store8Access: 0x1020, store8Fixup: 0x1030,
  copyinHeadAccess: 0x2000, copyinChunkAccess: 0x2010,
  copyinTailAccess: 0x2020, copyinByteAccess: 0x2030,
  copyinFixup: 0x2040,
  copyoutHeadAccess: 0x3000, copyoutChunkAccess: 0x3010,
  copyoutTailAccess: 0x3020, copyoutByteAccess: 0x3030,
  copyoutFixup: 0x3040)

private let frame: UInt64 = 0x8020_0000
private let accessed: UInt64 = 1 << 6
private let dirty: UInt64 = 1 << 7

/// A user leaf with the given permissions, accessed and dirty clear.
private func leaf(read: Bool = true, write: Bool = false, execute: Bool = false) -> UInt64 {
  (frame >> 12) << 10 | 0x11 | (read ? 2 : 0) | (write ? 4 : 0) | (execute ? 8 : 0)
}

private func decode(
  _ cause: RvTrapCause, stval: UInt64 = 0x4000, sepc: UInt64 = 0x9000, user: Bool = true,
  leaf: UInt64? = nil, shadowInstruction: Bool = false
) -> RvMemoryFault? {
  rvMemoryFault(
    cause: cause, trapValue: stval, exceptionPC: sepc, fromUser: user, copyFaults: copyFaults,
    leaf: leaf, shadowStackInstruction: shadowInstruction)
}

@Test func rvMemoryFaultDecodesAccessesFromTheCause() {
  #expect(
    decode(.loadPageFault)
      == RvMemoryFault(address: 0x4000, access: .read, origin: .user, cause: .translation))
  #expect(
    decode(.storePageFault)
      == RvMemoryFault(address: 0x4000, access: .write, origin: .user, cause: .translation))
  #expect(
    decode(.instructionPageFault)
      == RvMemoryFault(address: 0x4000, access: .execute, origin: .user, cause: .translation))
  #expect(decode(.loadPageFault, stval: 0x3f_ffff_f123)?.address == 0x3f_ffff_f123)
  #expect(decode(.loadPageFault, user: false)?.origin == .kernel)
  #expect(
    decode(.storePageFault, stval: 0xffff_ffc0_0000_1000, user: false)?.address
      == 0xffff_ffc0_0000_1000)
}

@Test func rvMemoryFaultReadsTheReasonFromTheLeaf() {
  // The walk ended at an entry that is not valid, or at a table pointer.
  #expect(decode(.loadPageFault, leaf: 0)?.cause == .translation)
  #expect(decode(.loadPageFault, leaf: leaf() & ~1)?.cause == .translation)
  #expect(decode(.loadPageFault, leaf: (frame >> 12) << 10 | 1)?.cause == .translation)
  // A hart that does not set accessed and dirty itself faults for them.
  #expect(decode(.loadPageFault, leaf: leaf())?.cause == .translation)
  #expect(decode(.instructionPageFault, leaf: leaf(execute: true))?.cause == .translation)
  #expect(decode(.storePageFault, leaf: leaf(write: true))?.cause == .translation)
  #expect(decode(.storePageFault, leaf: leaf(write: true) | accessed)?.cause == .translation)
  // Permission is architecturally ordered before accessed/dirty update.
  // Independently forbidden accesses therefore remain permission faults even
  // when A or D is clear; treating them as demand accounting would widen the
  // rights the memory manager publishes.
  #expect(decode(.storePageFault, leaf: leaf())?.cause == .permission)
  #expect(decode(.storePageFault, leaf: leaf() | accessed)?.cause == .permission)
  #expect(decode(.instructionPageFault, leaf: leaf(read: true) | accessed)?.cause == .permission)
  #expect(decode(.loadPageFault, leaf: leaf(read: false, execute: true))?.cause == .permission)
  // Everything the hart needs is there, so the leaf forbids the access.
  #expect(decode(.storePageFault, leaf: leaf() | accessed | dirty)?.cause == .permission)
  #expect(decode(.instructionPageFault, leaf: leaf() | accessed)?.cause == .permission)
  #expect(
    decode(.loadPageFault, leaf: leaf(read: false, execute: true) | accessed)?.cause
      == .permission)
}

@Test func rvMemoryFaultRefusesWhatNoMappingRepairs() {
  let ordinary = leaf(write: true) | accessed | dirty
  for cause: RvTrapCause in [
    .instructionAddressMisaligned, .instructionAccessFault, .illegalInstruction, .breakpoint,
    .loadAddressMisaligned, .loadAccessFault, .storeAddressMisaligned, .environmentCallFromU,
    .softwareCheck, .hardwareError, .exception(14), .exception(20), .exception(63),
  ] {
    #expect(decode(cause, leaf: ordinary) == nil)
    #expect(decode(cause, user: false, leaf: ordinary) == nil)
  }
  // An interrupt whose code is a page fault's.
  #expect(decode(.interrupt(13)) == nil)
  #expect(decode(.interrupt(15)) == nil)
  // A store access fault on an ordinary page, or on no page at all, is the
  // machine's refusal and not a shadow-stack rule.
  #expect(decode(.storeAccessFault, leaf: ordinary) == nil)
  #expect(decode(.storeAccessFault) == nil)
  #expect(decode(.storeAccessFault, shadowInstruction: true) == nil)
}

@Test func rvMemoryFaultExplainsShadowStackStoreFaults() {
  let shadow = rvUserShadowStackPage(frame)
  let ordinary = leaf(write: true) | accessed | dirty
  // An ordinary store to shadow-stack memory.
  #expect(
    decode(.storeAccessFault, leaf: shadow)
      == RvMemoryFault(
        address: 0x4000, access: .write, origin: .user, cause: .permission, shadowStack: true))
  // A shadow-stack instruction on memory that is not a shadow stack.
  #expect(
    decode(.storeAccessFault, leaf: ordinary, shadowInstruction: true)
      == RvMemoryFault(
        address: 0x4000, access: .write, origin: .user, cause: .permission, shadowStack: true))
  // A shadow-stack instruction on a shadow-stack page breaks neither rule.
  #expect(decode(.storeAccessFault, leaf: shadow, shadowInstruction: true) == nil)
  // The first push onto a shadow-stack page is a store page fault.
  let first = decode(.storePageFault, leaf: shadow, shadowInstruction: true)
  #expect(first?.cause == .translation)
  #expect(first?.shadowStack == true)
  #expect(decode(.storePageFault, shadowInstruction: true)?.shadowStack == true)
  // Reading shadow-stack memory is allowed, so a load fault on it is an
  // ordinary one; executing it is forbidden like any data.
  #expect(decode(.loadPageFault, leaf: shadow)?.shadowStack == false)
  #expect(decode(.instructionPageFault, leaf: shadow | accessed)?.cause == .permission)
  // A shadow-stack instruction never reports a load or a fetch.
  #expect(decode(.loadPageFault, shadowInstruction: true) == nil)
  #expect(decode(.instructionPageFault, shadowInstruction: true) == nil)
}

@Test func rvMemoryFaultNamesTheCopyRoutineFixup() {
  let accesses: [(UInt64, UInt64)] = [
    (0x1000, 0x1010), (0x1020, 0x1030), (0x2000, 0x2040), (0x2010, 0x2040), (0x2020, 0x2040),
    (0x2030, 0x2040), (0x3000, 0x3040), (0x3010, 0x3040), (0x3020, 0x3040), (0x3030, 0x3040),
  ]
  for (access, fixup) in accesses {
    for cause: RvTrapCause in [.loadPageFault, .storePageFault] {
      let fault = decode(cause, sepc: access, user: false)
      #expect(fault?.origin == .kernelUserCopy)
      #expect(fault?.copyFixup == fixup)
    }
  }
  // A copy to an address that names shadow-stack memory is a failed copy.
  let shadow = decode(
    .storeAccessFault, sepc: 0x3010, user: false, leaf: rvUserShadowStackPage(frame))
  #expect(shadow?.origin == .kernelUserCopy)
  #expect(shadow?.copyFixup == 0x3040)
  #expect(shadow?.shadowStack == true)
  // The same program counter in a user frame is the user's own fault.
  let user = decode(.loadPageFault, sepc: 0x1000)
  #expect(user?.origin == .user)
  #expect(user?.copyFixup == 0)
  // A fetch at a copy instruction, a fault beside one, and the kernel's own
  // shadow-stack instruction are not copy accesses.
  #expect(decode(.instructionPageFault, sepc: 0x1000, user: false)?.origin == .kernel)
  #expect(decode(.loadPageFault, sepc: 0x1002, user: false)?.origin == .kernel)
  #expect(
    decode(.storePageFault, sepc: 0x1020, user: false, shadowInstruction: true)?.origin
      == .kernel)
}

@Test func rvShadowStackAccessInstructionsAreRecognized() {
  // As the assembler encodes them: sspush ra and t0, sspopchk ra and t0,
  // their compressed forms, ssamoswap.d and ssamoswap.w a0, a1, (t0).
  for word: UInt32 in [
    0xce10_4073, 0xce50_4073, 0xcdc0_c073, 0xcdc2_c073, 0x48b2_b52f, 0x48b2_a52f,
  ] {
    #expect(rvIsShadowStackAccess(instruction: word))
  }
  #expect(rvIsShadowStackAccess(instruction: 0x6081))
  #expect(rvIsShadowStackAccess(instruction: 0x6281))
  // What follows a compressed instruction is not part of it.
  #expect(rvIsShadowStackAccess(instruction: 0xffff_6081))
  // ssrdp a0 reads the pointer, not memory; the other may-be-operations,
  // sspush of another register, amoswap.d, sd, and c.mop.3 are not
  // shadow-stack accesses.
  for word: UInt32 in [
    0xcdc0_4573, 0xce60_4073, 0xcdc3_4073, 0xce10_4173, 0x08b2_b52f, 0x00b2_b023, 0x6181, 0x6481,
    0x0000_0013,
  ] {
    #expect(!rvIsShadowStackAccess(instruction: word))
  }
}
