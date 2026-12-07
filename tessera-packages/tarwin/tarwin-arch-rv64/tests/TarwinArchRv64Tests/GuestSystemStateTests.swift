import TarwinArchRv64
import Testing

private func guestSystemCapabilities(
  guestPhysicalBits: UInt8 = 44, asidBits: UInt8 = 9, sv57: Bool = true,
  counterOverflowDelegated: Bool = true
) -> Rv64GuestSystemCapabilities {
  guard let capabilities = Rv64GuestSystemCapabilities(
    guestPhysicalBits: guestPhysicalBits, asidBits: asidBits, sv57: sv57,
    counterOverflowDelegated: counterOverflowDelegated)
  else { preconditionFailure("test capability shape must be valid") }
  return capabilities
}

private func guestVSATP(mode: UInt64, asid: UInt64 = 0, ppn: UInt64 = 0) -> UInt64 {
  mode << 60 | asid << 44 | ppn
}

private func guestSystemWordsEqual(
  _ left: InlineArray<16, UInt64>, _ right: InlineArray<16, UInt64>
) -> Bool {
  for index in 0..<Rv64GuestSystemStateLayout.wordCount where left[index] != right[index] {
    return false
  }
  return true
}

@Test func guestSystemResetStateIsExactAndTransferable() throws {
  let capabilities = guestSystemCapabilities()
  let state = Rv64GuestSystemState()
  #expect(Rv64GuestSystemState.valid(state.words, capabilities: capabilities))
  #expect(state.words[Rv64GuestSystemStateLayout.vsstatus] == Rv64SStatus.uxl64)
  for index in 0..<Rv64GuestSystemStateLayout.wordCount
  where index != Rv64GuestSystemStateLayout.vsstatus {
    #expect(state.words[index] == 0)
  }

  var output = InlineArray<16, UInt64>(repeating: UInt64.max)
  let copied = withUnsafeMutableBytes(of: &output) { raw in
    state.copyWords(into: raw.assumingMemoryBound(to: UInt64.self))
  }
  #expect(copied)
  #expect(guestSystemWordsEqual(output, state.words))

  var shortWords = InlineArray<15, UInt64>(repeating: 0)
  let shortResult = withUnsafeMutableBytes(of: &shortWords) { raw in
    let buffer = raw.assumingMemoryBound(to: UInt64.self)
    return (copied: state.copyWords(into: buffer), zeroed: buffer.allSatisfy { $0 == 0 })
  }
  #expect(!shortResult.copied)
  #expect(shortResult.zeroed)
}

@Test func guestSystemCapabilitiesAreMachineEvidenceNotGuesses() {
  #expect(Rv64GuestSystemCapabilities(
    guestPhysicalBits: 31, asidBits: 9, sv57: true, counterOverflowDelegated: true) == nil)
  #expect(Rv64GuestSystemCapabilities(
    guestPhysicalBits: 57, asidBits: 9, sv57: true, counterOverflowDelegated: true) == nil)
  #expect(Rv64GuestSystemCapabilities(
    guestPhysicalBits: 44, asidBits: 17, sv57: true, counterOverflowDelegated: true) == nil)
  #expect(Rv64GuestSystemCapabilities(
    guestPhysicalBits: 32, asidBits: 0, sv57: false, counterOverflowDelegated: false) != nil)
  #expect(Rv64GuestSystemCapabilities(
    guestPhysicalBits: 56, asidBits: 16, sv57: true, counterOverflowDelegated: true) != nil)
}

@Test func guestVSStatusValidationPreservesOnlyArchitecturalState() {
  let dynamic = Rv64SStatus.uxl64 | Rv64SStatus.sie | Rv64SStatus.spie
    | Rv64SStatus.spp | Rv64SStatus.sum | Rv64SStatus.mxr | Rv64SStatus.spelp
    | Rv64SStatus.fsInitial | Rv64SStatus.vectorClean
  #expect(rv64GuestVSStatusValid(dynamic))

  // A dirty unit requires the read-only architectural SD summary; an SD bit
  // without a dirty unit is not a state hardware can expose.
  let dirty = dynamic | Rv64SStatus.fsDirty | (1 << 63)
  #expect(rv64GuestVSStatusValid(dirty))
  #expect(!rv64GuestVSStatusValid(dirty & ~(1 << 63)))
  #expect(!rv64GuestVSStatusValid(dynamic | (1 << 63)))

  // WPRI state, a nonzero big-endian byte, nonzero custom-extension state,
  // double-trap state and non-64-bit UXL are all outside Tarwin's admitted
  // rv64 guest machine shape.
  for rejected in [
    UInt64(1),
    1 << 6,
    1 << 15,
    1 << 24,
  ] {
    #expect(!rv64GuestVSStatusValid(dynamic | rejected))
  }
  #expect(!rv64GuestVSStatusValid(dynamic & ~Rv64SStatus.uxl64))
  #expect(!rv64GuestVSStatusValid((dynamic & ~Rv64SStatus.uxl64) | Rv64SStatus.uxl32))
}

@Test func guestVSInterruptValidationFollowsDelegationEvidence() {
  let standard = (UInt64(1) << 2) | (UInt64(1) << 6) | (UInt64(1) << 10)
  #expect(rv64GuestVSInterruptsValid(standard, counterOverflowDelegated: false))
  #expect(!rv64GuestVSInterruptsValid(standard | 1 << 13, counterOverflowDelegated: false))
  #expect(rv64GuestVSInterruptsValid(standard | 1 << 13, counterOverflowDelegated: true))
  // Host-level and platform-use positions are not VS state Tarwin can expose
  // through its AIA interrupt-controller contract.
  for bit in [0, 1, 3, 5, 9, 11, 12, 14, 15, 16, 63] {
    #expect(!rv64GuestVSInterruptsValid(UInt64(1) << bit, counterOverflowDelegated: true))
  }
}

@Test func guestVectorAndProgramControlCSRsRejectReservedEncodings() {
  #expect(rv64GuestVSTVecValid(0xffff_ffff_ffff_fffc))
  #expect(rv64GuestVSTVecValid(0xffff_ffff_ffff_fffd))
  #expect(!rv64GuestVSTVecValid(2))
  #expect(!rv64GuestVSTVecValid(3))
  #expect(rv64GuestVSEPCValid(0xffff_ffff_ffff_fffe))
  #expect(!rv64GuestVSEPCValid(1))
}

@Test func guestVSATPValidationUsesModeASIDAndGuestPhysicalEvidence() {
  let capabilities = guestSystemCapabilities(
    guestPhysicalBits: 44, asidBits: 9, sv57: true,
    counterOverflowDelegated: true)
  #expect(rv64GuestVSATPValid(guestVSATP(mode: Rv64Satp.modeBare), capabilities: capabilities))
  #expect(rv64GuestVSATPValid(
    guestVSATP(mode: Rv64Satp.modeSv39, asid: 511, ppn: (1 << 32) - 1),
    capabilities: capabilities))
  #expect(rv64GuestVSATPValid(
    guestVSATP(mode: Rv64Satp.modeSv48, asid: 0, ppn: 0x1234),
    capabilities: capabilities))
  #expect(rv64GuestVSATPValid(
    guestVSATP(mode: Rv64Satp.modeSv57, asid: 1, ppn: 2),
    capabilities: capabilities))

  // One bit beyond the implemented ASID, one page beyond the guest physical
  // range, an unknown mode and undelegated Sv57 evidence are all refused.
  #expect(!rv64GuestVSATPValid(
    guestVSATP(mode: Rv64Satp.modeSv39, asid: 512), capabilities: capabilities))
  #expect(!rv64GuestVSATPValid(
    guestVSATP(mode: Rv64Satp.modeSv39, ppn: 1 << 32), capabilities: capabilities))
  #expect(!rv64GuestVSATPValid(guestVSATP(mode: 11), capabilities: capabilities))
  let noSv57 = guestSystemCapabilities(
    guestPhysicalBits: 44, asidBits: 9, sv57: false,
    counterOverflowDelegated: true)
  #expect(!rv64GuestVSATPValid(
    guestVSATP(mode: Rv64Satp.modeSv57), capabilities: noSv57))
  let noASIDs = guestSystemCapabilities(
    guestPhysicalBits: 44, asidBits: 0, sv57: true,
    counterOverflowDelegated: true)
  #expect(rv64GuestVSATPValid(
    guestVSATP(mode: Rv64Satp.modeSv39), capabilities: noASIDs))
  #expect(!rv64GuestVSATPValid(
    guestVSATP(mode: Rv64Satp.modeSv39, asid: 1), capabilities: noASIDs))
}

@Test func guestSystemStateAdmitsACompleteArchitecturalSnapshot() throws {
  let capabilities = guestSystemCapabilities()
  var words = Rv64GuestSystemState().words
  words[Rv64GuestSystemStateLayout.vsstatus] = Rv64SStatus.uxl64
    | Rv64SStatus.sie | Rv64SStatus.spie | Rv64SStatus.spp
    | Rv64SStatus.fsDirty | 1 << 63
  words[Rv64GuestSystemStateLayout.vsie] = 1 << 2 | 1 << 6 | 1 << 13
  words[Rv64GuestSystemStateLayout.vstvec] = 0x0000_0001_0000_0001
  words[Rv64GuestSystemStateLayout.vsscratch] = 0x2222_2222_2222_2222
  words[Rv64GuestSystemStateLayout.vsepc] = 0x0000_0000_4000_0000
  words[Rv64GuestSystemStateLayout.vscause] = 1 << 63 | 10
  words[Rv64GuestSystemStateLayout.vstval] = 0xdead_beef
  words[Rv64GuestSystemStateLayout.vsip] = 1 << 10
  words[Rv64GuestSystemStateLayout.vsatp] = guestVSATP(
    mode: Rv64Satp.modeSv48, asid: 77, ppn: 0x345)
  words[Rv64GuestSystemStateLayout.vstimecmp] = 0x0000_0001_0000_0000
  words[Rv64GuestSystemStateLayout.htimedelta] = 0xffff_ffff_ffff_f000

  let state = try #require(Rv64GuestSystemState(words: words, capabilities: capabilities))
  #expect(guestSystemWordsEqual(state.words, words))
  var transfer = InlineArray<16, UInt64>(repeating: 0)
  let transferResult = withUnsafeMutableBytes(of: &transfer) { raw in
    let buffer = raw.assumingMemoryBound(to: UInt64.self)
    return (copied: state.copyWords(into: buffer),
      valid: Rv64GuestSystemState.valid(UnsafeBufferPointer(buffer), capabilities: capabilities))
  }
  #expect(transferResult.copied)
  #expect(transferResult.valid)
}

@Test func malformedGuestSystemStateIsRefusedBeforeMutation() {
  let capabilities = guestSystemCapabilities()
  let valid = Rv64GuestSystemState().words
  for (index, value) in [
    (Rv64GuestSystemStateLayout.vsstatus, Rv64SStatus.uxl64 | 1),
    (Rv64GuestSystemStateLayout.vsie, UInt64(1)),
    (Rv64GuestSystemStateLayout.vstvec, UInt64(2)),
    (Rv64GuestSystemStateLayout.vsepc, UInt64(1)),
    (Rv64GuestSystemStateLayout.vsip, UInt64(1) << 12),
    (Rv64GuestSystemStateLayout.vsatp, guestVSATP(mode: 15)),
    (Rv64GuestSystemStateLayout.reservedBase, UInt64(1)),
    (Rv64GuestSystemStateLayout.wordCount - 1, UInt64(1) << 63),
  ] {
    var words = valid
    words[index] = value
    #expect(Rv64GuestSystemState(words: words, capabilities: capabilities) == nil)
    #expect(!Rv64GuestSystemState.valid(words, capabilities: capabilities))
  }
  // The accepted baseline still admits the timer control words as arbitrary
  // exact architectural time state.
  #expect(Rv64GuestSystemState(words: valid, capabilities: capabilities) != nil)
}
