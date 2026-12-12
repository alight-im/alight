import Testing

@testable import TarwinArchX64

private func capabilities(
  physicalBits: UInt8 = 44, cr4: UInt64 = 0x36_04f0, components: UInt64 = 0xe7,
  rdtscp: Bool = true
) -> X64GuestSystemCapabilities {
  guard let capabilities = X64GuestSystemCapabilities(
    guestPhysicalBits: physicalBits, cr4Allowed: cr4,
    extendedStateComponents: components, rdtscp: rdtscp)
  else { fatalError("test capabilities must be well formed") }
  return capabilities
}

private func descriptor(_ selector: UInt64, _ attributes: UInt64) -> UInt64 {
  selector | attributes << 16 | 0xffff << 32
}

private typealias L = X64GuestSystemStateLayout

@Test func capabilityEvidenceIsBounded() {
  #expect(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 32, cr4Allowed: 0, extendedStateComponents: 1, rdtscp: false) != nil)
  // Every implementable low CR4 bit except kernel-owned VMXE and SMXE.
  #expect(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 52, cr4Allowed: 0x3fff_9fff, extendedStateComponents: 0xe7,
      rdtscp: true) != nil)
  // Outside the width range, kernel-owned virtualization bits offered to a
  // guest, and CR4 bits that cannot exist are not machine evidence.
  #expect(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 31, cr4Allowed: 0, extendedStateComponents: 1, rdtscp: false) == nil)
  #expect(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 53, cr4Allowed: 0, extendedStateComponents: 1, rdtscp: false) == nil)
  #expect(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 44, cr4Allowed: 1 << 13, extendedStateComponents: 1, rdtscp: false)
      == nil)
  #expect(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 44, cr4Allowed: 1 << 14, extendedStateComponents: 1, rdtscp: false)
      == nil)
  #expect(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 44, cr4Allowed: 1 << 32, extendedStateComponents: 1, rdtscp: false)
      == nil)
  // The extended-state closure of the vector contract is enforced.
  #expect(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 44, cr4Allowed: 0, extendedStateComponents: 0, rdtscp: false) == nil)
  #expect(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 44, cr4Allowed: 0, extendedStateComponents: 5, rdtscp: false) == nil)
  #expect(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 44, cr4Allowed: 0, extendedStateComponents: 0x67, rdtscp: false)
      == nil)
  #expect(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 44, cr4Allowed: 0, extendedStateComponents: 0x1e7, rdtscp: false)
      == nil)
}

@Test func canonicalLinearAddresses() {
  #expect(x64GuestLinearCanonical(0))
  #expect(x64GuestLinearCanonical(0x7fff_ffff_f000))
  #expect(x64GuestLinearCanonical(0xffff_8000_0000_0000))
  #expect(x64GuestLinearCanonical(0xffff_ffff_ffff_f000))
  #expect(!x64GuestLinearCanonical(0x8000_0000_0000))
  #expect(!x64GuestLinearCanonical(0xff80_0000_0000_0000))
}

@Test func controlStateValidation() {
  let caps = capabilities()
  // Real-mode reset control state.
  #expect(x64GuestControlStateValid(cr0: 0x6000_0010, cr3: 0, cr4: 0, efer: 0, capabilities: caps))
  // Protected mode without paging. PCIDE is long-mode state and cannot be
  // set outside it.
  #expect(
    x64GuestControlStateValid(
      cr0: 0x6000_0011, cr3: 0, cr4: caps.cr4Allowed & ~(UInt64(1) << 17), efer: 0,
      capabilities: caps))
  #expect(
    !x64GuestControlStateValid(
      cr0: 0x6000_0011, cr3: 0, cr4: caps.cr4Allowed, efer: 0, capabilities: caps))
  // Long mode: PG with PE, PAE, LME and LMA together.
  let longCr0 = UInt64(1) << 31 | 0x6000_0011
  let longCr4 = caps.cr4Allowed | 1 << 5
  let longEfer = UInt64(1) | 1 << 8 | 1 << 10 | 1 << 11
  #expect(
    x64GuestControlStateValid(
      cr0: longCr0, cr3: 0x1_0000_0000, cr4: longCr4, efer: longEfer, capabilities: caps))
  // Paging without protection is invalid.
  #expect(
    !x64GuestControlStateValid(
      cr0: UInt64(1) << 31 | 0x10, cr3: 0, cr4: 0, efer: 0, capabilities: caps))
  // NW without CD is an invalid cache mode.
  #expect(
    !x64GuestControlStateValid(
      cr0: 0x2000_0010, cr3: 0, cr4: 0, efer: 0, capabilities: caps))
  // CR4 bits the machine does not offer are not guest state.
  #expect(
    !x64GuestControlStateValid(
      cr0: 0x6000_0010, cr3: 0, cr4: 1 << 30, efer: 0, capabilities: caps))
  // LMA without LME or without paging is not reproducible.
  #expect(
    !x64GuestControlStateValid(
      cr0: longCr0, cr3: 0, cr4: longCr4, efer: 1 << 10, capabilities: caps))
  // Long mode without PAE is invalid.
  #expect(
    !x64GuestControlStateValid(
      cr0: longCr0, cr3: 0, cr4: longCr4 & ~(UInt64(1) << 5), efer: longEfer,
      capabilities: caps))
  // A root above the guest physical width is not machine state.
  #expect(
    !x64GuestControlStateValid(
      cr0: longCr0, cr3: UInt64(1) << 44, cr4: longCr4, efer: longEfer,
      capabilities: caps))
  #expect(
    x64GuestControlStateValid(
      cr0: longCr0, cr3: (UInt64(1) << 44) - 0x1000, cr4: longCr4, efer: longEfer,
      capabilities: caps))
  // PCID bits without PCIDE are invented state; the 48-bit alignment of the
  // root is itself architectural.
  #expect(
    !x64GuestControlStateValid(
      cr0: longCr0, cr3: 0x2000 | 1, cr4: longCr4 & ~(UInt64(1) << 17), efer: longEfer,
      capabilities: caps))
  #expect(
    x64GuestControlStateValid(
      cr0: longCr0, cr3: 0x2000 | 1, cr4: longCr4 | 1 << 17, efer: longEfer,
      capabilities: caps))
  // Undefined EFER bits are not transfer state.
  #expect(
    !x64GuestControlStateValid(
      cr0: 0x6000_0010, cr3: 0, cr4: 0, efer: 1 << 12, capabilities: caps))
}

@Test func segmentValidation() {
  // The reset real-mode units are valid in real mode.
  #expect(x64GuestSegmentValid(segment: L.cs, descriptorWord: descriptor(0xf000, 0x9b), base: 0xffff_0000, longMode: false))
  #expect(x64GuestSegmentValid(segment: L.ss, descriptorWord: descriptor(0, 0x93), base: 0, longMode: false))
  #expect(x64GuestSegmentValid(segment: L.tr, descriptorWord: descriptor(0, 0x8b), base: 0, longMode: false))
  #expect(x64GuestSegmentValid(segment: L.ldtr, descriptorWord: descriptor(0, 0x82), base: 0, longMode: false))
  // A 64-bit code segment in long mode.
  #expect(
    x64GuestSegmentValid(
      segment: L.cs, descriptorWord: descriptor(0, 0x9b | 1 << 9), base: 0, longMode: true))
  // 64-bit code with the default-32 bit is invalid.
  #expect(
    !x64GuestSegmentValid(
      segment: L.cs, descriptorWord: descriptor(0, 0x9b | 1 << 9 | 1 << 10), base: 0,
      longMode: true))
  // The L bit outside long mode is invented state.
  #expect(
    !x64GuestSegmentValid(
      segment: L.cs, descriptorWord: descriptor(0, 0x9b | 1 << 9), base: 0, longMode: false))
  // Code must be present.
  #expect(
    !x64GuestSegmentValid(segment: L.cs, descriptorWord: descriptor(0, 0x1b), base: 0, longMode: false))
  // The TSS is a 32-bit busy TSS; a 16-bit one exists only outside long mode.
  #expect(
    x64GuestSegmentValid(segment: L.tr, descriptorWord: descriptor(0, 0x83), base: 0, longMode: false))
  #expect(
    !x64GuestSegmentValid(segment: L.tr, descriptorWord: descriptor(0, 0x83), base: 0, longMode: true))
  // Execute-only code is not a data segment.
  #expect(
    !x64GuestSegmentValid(segment: L.ds, descriptorWord: descriptor(0, 0x98), base: 0, longMode: false))
  // An unusable data segment is fine; attribute bits 12 and above are not.
  #expect(x64GuestSegmentValid(segment: L.ds, descriptorWord: descriptor(0, 0), base: 0, longMode: false))
  #expect(
    !x64GuestSegmentValid(segment: L.ds, descriptorWord: descriptor(0, 0x1093), base: 0, longMode: false))
  // A long-mode base must be canonical; a legacy base must be 32-bit.
  #expect(
    !x64GuestSegmentValid(segment: L.fs, descriptorWord: descriptor(0, 0x93), base: 0x8000_0000_0000, longMode: true))
  #expect(
    x64GuestSegmentValid(segment: L.fs, descriptorWord: descriptor(0, 0x93), base: 0xffff_8000_0000_0000, longMode: true))
  #expect(
    !x64GuestSegmentValid(segment: L.fs, descriptorWord: descriptor(0, 0x93), base: 0x1_0000_0000, longMode: false))
}

@Test func privilegeCoherence() {
  // Real mode runs at privilege zero.
  #expect(
    x64GuestSegmentPrivilegeValid(
      csDescriptorWord: descriptor(0xf000, 0x9b), ssDescriptorWord: descriptor(0, 0x93),
      protectedMode: false))
  #expect(
    !x64GuestSegmentPrivilegeValid(
      csDescriptorWord: descriptor(0xf000, 0x9b),
      ssDescriptorWord: descriptor(0, 0x93 | 3 << 5), protectedMode: false))
  // Protected-mode non-conforming code matches its CPL in SS.DPL.
  #expect(
    x64GuestSegmentPrivilegeValid(
      csDescriptorWord: descriptor(0, 0x9b | 3 << 5),
      ssDescriptorWord: descriptor(0, 0x93 | 3 << 5), protectedMode: true))
  #expect(
    !x64GuestSegmentPrivilegeValid(
      csDescriptorWord: descriptor(0, 0x9b | 1 << 5),
      ssDescriptorWord: descriptor(0, 0x93 | 3 << 5), protectedMode: true))
  // Conforming code (type bit 2) does not carry CPL evidence.
  #expect(
    x64GuestSegmentPrivilegeValid(
      csDescriptorWord: descriptor(0, 0x9f), ssDescriptorWord: descriptor(0, 0x93),
      protectedMode: true))
}

@Test func extendedRegisterValidation() throws {
  let caps = capabilities()
  // PAT: every entry a defined type.
  #expect(x64GuestPATValid(0x0007_0406_0007_0406))
  #expect(!x64GuestPATValid(2))
  #expect(!x64GuestPATValid(3))
  #expect(!x64GuestPATValid(8))
  // XCR0 against the offered closure.
  #expect(x64GuestExtendedControlValid(1, capabilities: caps))
  #expect(x64GuestExtendedControlValid(0xe7, capabilities: caps))
  #expect(!x64GuestExtendedControlValid(0, capabilities: caps))
  #expect(!x64GuestExtendedControlValid(5, capabilities: caps))
  #expect(!x64GuestExtendedControlValid(0x67, capabilities: caps))
  #expect(!x64GuestExtendedControlValid(0xe9, capabilities: caps))
  let x87Only = try #require(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 44, cr4Allowed: caps.cr4Allowed, extendedStateComponents: 1,
      rdtscp: true))
  #expect(!x64GuestExtendedControlValid(0xe7, capabilities: x87Only))
  // DR6 and DR7: reset values pass, invented bits do not.
  #expect(x64GuestDebugControlValid(dr6: 0xffff_0ff0, dr7: 0x400))
  #expect(!x64GuestDebugControlValid(dr6: 0, dr7: 0x400))
  #expect(!x64GuestDebugControlValid(dr6: 0xffff_1ff0, dr7: 0x400))
  #expect(!x64GuestDebugControlValid(dr6: 0x1_0000_0000, dr7: 0x400))
  #expect(!x64GuestDebugControlValid(dr6: 0xffff_0ff0, dr7: 0))
  #expect(!x64GuestDebugControlValid(dr6: 0xffff_0ff0, dr7: 0xc00))
  #expect(x64GuestDebugControlValid(dr6: 0xffff_0ff0, dr7: 0x400 | 1 << 13))
}

@Test func eventWordValidation() {
  #expect(x64GuestEventValid(0))
  // External interrupt 32, valid bit set.
  #expect(x64GuestEventValid(UInt64(1) << 31 | 32))
  // An external interrupt must be above the exception range and carry no
  // error code.
  #expect(!x64GuestEventValid(UInt64(1) << 31 | 15))
  #expect(!x64GuestEventValid(UInt64(1) << 31 | 1 << 11 | 32))
  // NMI as type 2.
  #expect(x64GuestEventValid(UInt64(1) << 31 | 2 << 8 | 2))
  #expect(!x64GuestEventValid(UInt64(1) << 31 | 2 << 8 | 3))
  // Page fault carries an error code; divide error does not.
  let hwType = UInt64(3) << 8
  #expect(x64GuestEventValid(UInt64(1) << 31 | hwType | 1 << 11 | 14 | UInt64(0x8001) << 32))
  #expect(!x64GuestEventValid(UInt64(1) << 31 | hwType | 14))
  #expect(!x64GuestEventValid(UInt64(1) << 31 | hwType | 1 << 11 | 0))
  #expect(!x64GuestEventValid(UInt64(1) << 31 | hwType | 1 << 11 | 14 | UInt64(0x1_0000) << 32))
  // INT3 with a one-byte instruction length.
  #expect(x64GuestEventValid(UInt64(1) << 31 | 6 << 8 | 3 | UInt64(1) << 32))
  #expect(!x64GuestEventValid(UInt64(1) << 31 | 6 << 8 | 3))
  // The valid bit is mandatory and reserved information bits are zero.
  #expect(!x64GuestEventValid(32))
  #expect(!x64GuestEventValid(UInt64(1) << 31 | 1 << 12 | 32))
  // Type 7 is undefined.
  #expect(!x64GuestEventValid(UInt64(1) << 31 | 7 << 8 | 2))
}

@Test func activityValidation() {
  #expect(x64GuestActivityValid(0, event: 0))
  #expect(x64GuestActivityValid(L.halted, event: 0))
  #expect(x64GuestActivityValid(L.awaitingStartup, event: 0))
  #expect(
    x64GuestActivityValid(
      L.blockedBySti | L.nmiBlocked, event: UInt64(1) << 31 | 32))
  // Halted and waiting are exclusive, as are the STI and MOV-SS blocking
  // bits.
  #expect(!x64GuestActivityValid(L.halted | L.awaitingStartup, event: 0))
  #expect(!x64GuestActivityValid(L.blockedBySti | L.blockedByMovSs, event: 0))
  // A processor that is not executing holds no delivery state.
  #expect(!x64GuestActivityValid(L.halted | L.blockedBySti, event: 0))
  #expect(!x64GuestActivityValid(L.halted, event: UInt64(1) << 31 | 32))
  #expect(x64GuestActivityValid(L.halted, event: 0))
  // No undefined activity bit.
  #expect(!x64GuestActivityValid(1 << 5, event: 0))
}

@Test func resetStateValidatesAndRoundTrips() {
  let caps = capabilities()
  let reset = X64GuestSystemState()
  #expect(X64GuestSystemState.valid(reset.words, capabilities: caps))

  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: L.wordCount)
  defer { storage.deallocate() }
  #expect(reset.copyWords(into: storage))
  #expect(X64GuestSystemState.valid(UnsafeBufferPointer(storage), capabilities: caps))
  let copy = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: L.wordCount - 1)
  defer { copy.deallocate() }
  #expect(!reset.copyWords(into: copy))
}

@Test func candidateAdmissionRejectsMalformedImages() throws {
  let caps = capabilities()
  var words = X64GuestSystemState().words
  #expect(X64GuestSystemState(words: words, capabilities: caps) != nil)

  // A long-mode configuration whose CS is not 64-bit is inconsistent:
  // construct a valid long-mode image first and then break it.
  words[L.cr0] = UInt64(1) << 31 | 0x6000_0011
  words[L.cr4] = caps.cr4Allowed | 1 << 5
  words[L.efer] = 1 | 1 << 8 | 1 << 10 | 1 << 11
  words[L.segmentBase] = descriptor(0, 0x9b | 1 << 9)
  #expect(X64GuestSystemState(words: words, capabilities: caps) != nil)

  // Reserved trailing words refuse nonzero migration bytes.
  words[L.reservedBase] = 1
  #expect(X64GuestSystemState(words: words, capabilities: caps) == nil)
  words[L.reservedBase] = 0

  // Noncanonical LSTAR is not reproducible machine state.
  words[L.lstar] = 0x8000_0000_0000
  #expect(X64GuestSystemState(words: words, capabilities: caps) == nil)
  words[L.lstar] = 0xffff_ffff_ffff_f000
  #expect(X64GuestSystemState(words: words, capabilities: caps) != nil)

  // TSC_AUX cannot exist without RDTSCP.
  words[L.tscAux] = 7
  #expect(X64GuestSystemState(words: words, capabilities: caps) != nil)
  let noRdtscp = try #require(
    X64GuestSystemCapabilities(
      guestPhysicalBits: 44, cr4Allowed: caps.cr4Allowed,
      extendedStateComponents: caps.extendedStateComponents, rdtscp: false))
  #expect(X64GuestSystemState(words: words, capabilities: noRdtscp) == nil)
  words[L.tscAux] = 0

  // A paused processor delivering an event is not one machine state.
  words[L.activity] = L.halted
  words[L.event] = UInt64(1) << 31 | 32
  #expect(X64GuestSystemState(words: words, capabilities: caps) == nil)
  words[L.activity] = 0
  #expect(X64GuestSystemState(words: words, capabilities: caps) != nil)

  // The identity round-trips through the value form.
  let admitted = try #require(X64GuestSystemState(words: words, capabilities: caps))
  #expect(admitted == X64GuestSystemState(words: words, capabilities: caps))
  words[L.tsc] = 0x1122_3344_5566_7788
  #expect(admitted != X64GuestSystemState(words: words, capabilities: caps))
}
