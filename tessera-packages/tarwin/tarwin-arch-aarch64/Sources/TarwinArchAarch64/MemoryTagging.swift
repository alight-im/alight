/// FEAT_MTE2/FEAT_MTE3 architectural primitives used by Tarwin §13.11 and
/// §14.3. All values are exact host-constructible encodings; privileged
/// instructions and system registers are reachable only from the freestanding
/// aarch64 build after machine-wide feature proof.
public enum ArmMTETagCheckMode: UInt64, Equatable, Sendable {
  case disabled = 0
  case synchronous = 1
  case asynchronous = 2
  case asymmetric = 3

  /// Exact optional-feature requirement. MTE2 is full synchronous and
  /// asynchronous MTE; asymmetric read-synchronous/write-asynchronous checking
  /// is the MTE3 addition. Tarwin's feature decoder always sets mte2 when it
  /// reports mte3, but the check is written explicitly so malformed future
  /// input cannot gain a mode by accident.
  @_semantics("tarwin.context.any")
  public func implemented(by features: ArmOptionalProcessorFeatures) -> Bool {
    switch self {
    case .disabled: return true
    case .synchronous, .asynchronous: return features.contains(.mte2)
    case .asymmetric: return features.contains(.mte2) && features.contains(.mte3)
    }
  }
}

public enum ArmMTEUserProcessClass: UInt8, Equatable, Sendable {
  case system
  case driver
  case application
}

/// §13.11's process policy expressed in the architected TCF0 encoding.
/// System processes, drivers and development builds use synchronous checking.
/// Release applications use asymmetric checking when machine-wide MTE3 exists;
/// on an MTE2-only machine synchronous checking is the fail-closed fallback
/// because the asymmetric encodings do not exist. Without machine-wide MTE2
/// the result is disabled rather than a write to nonexistent control bits.
@_semantics("tarwin.context.any")
public func armMTEUserTagCheckMode(
  for processClass: ArmMTEUserProcessClass,
  developmentBuild: Bool,
  machineWideFeatures: ArmOptionalProcessorFeatures
) -> ArmMTETagCheckMode {
  guard machineWideFeatures.contains(.mte2) else { return .disabled }
  if developmentBuild || processClass != .application { return .synchronous }
  return machineWideFeatures.contains(.mte3) ? .asymmetric : .synchronous
}

public let armMTEGranuleBytes: UInt64 = 16
public let armMTEGranulesPer16KiBPage: UInt64 = 1024
public let armMTEPackedTagBytesPer16KiBPage: UInt64 = 512
public let armMTETagShift: UInt64 = 56
public let armMTETagMask: UInt64 = 0x0f00_0000_0000_0000
public let armMTETopByteMask: UInt64 = 0xff00_0000_0000_0000
public let armMTECanonicalSignBit: UInt64 = UInt64(1) << 55

/// Remove the whole architecturally ignored top byte and restore the canonical
/// sign extension of bit 55. This is the same logical form as TarwinMM's heap
/// model; keeping it exact here prevents a high-half kernel address from being
/// truncated to its low-half alias when a logical tag is removed.
@_semantics("tarwin.context.any")
public func armMTEUntaggedAddress(_ pointer: UInt64) -> UInt64 {
  let low = pointer & ~armMTETopByteMask
  return low & armMTECanonicalSignBit == 0 ? low : low | armMTETopByteMask
}

@_semantics("tarwin.context.any")
public func armMTETagOf(_ pointer: UInt64) -> UInt8 {
  UInt8((pointer >> armMTETagShift) & 15)
}

/// Insert a four-bit logical allocation tag. Bits 60...63 of the canonical
/// input are recreated by untagging rather than copied from the input: they
/// are not part of the allocation tag and must not silently change the half of
/// the address being tagged.
@_semantics("tarwin.context.any")
public func armMTETaggedAddress(_ address: UInt64, tag: UInt8) -> UInt64? {
  guard tag < 16 else { return nil }
  let untagged = armMTEUntaggedAddress(address)
  return (untagged & ~armMTETagMask) | (UInt64(tag) << armMTETagShift)
}

/// Replace a random tag draw that repeats the old value. Retagging on free is
/// meaningful only if reuse never preserves the prior tag; flipping bit zero
/// is deterministic, stays in range and does not consume another entropy draw.
@_semantics("tarwin.context.any")
public func armMTEReplacementTag(old: UInt8, random: UInt8) -> UInt8 {
  let drawn = random & 15
  return drawn == old & 15 ? drawn ^ 1 : drawn
}

public struct ArmMTEGranuleSpan: Equatable, Sendable {
  public let first: UInt64
  public let last: UInt64
  public let count: UInt64

  @_semantics("tarwin.context.any")
  public init(first: UInt64, last: UInt64, count: UInt64) {
    self.first = first
    self.last = last
    self.count = count
  }
}

/// The exact 16-byte granules touched by a byte span beginning at a tagged or
/// untagged pointer. Zero-length spans touch no granule and therefore perform
/// no tag check, matching the copy routines' no-access rule.
@_semantics("tarwin.context.any")
public func armMTEGranuleSpan(address: UInt64, count: UInt64) -> ArmMTEGranuleSpan? {
  guard count != 0 else { return ArmMTEGranuleSpan(first: 0, last: 0, count: 0) }
  let untagged = armMTEUntaggedAddress(address)
  guard count - 1 <= UInt64.max - untagged else { return nil }
  let first = untagged & ~(armMTEGranuleBytes - 1)
  let last = (untagged + count - 1) & ~(armMTEGranuleBytes - 1)
  return ArmMTEGranuleSpan(first: first, last: last, count: (last - first) / armMTEGranuleBytes + 1)
}

/// Packed compression/swap tag layout shared with tarwin-mm: four bits per
/// granule, even granule in the low nibble and odd granule in the high nibble.
/// One 16 KiB page is exactly 512 packed bytes.
@_semantics("tarwin.context.any")
public func armMTEPackedTagByteUpdate(current: UInt8, granuleIndex: UInt64, tag: UInt8) -> UInt8? {
  guard granuleIndex < armMTEGranulesPer16KiBPage, tag < 16 else { return nil }
  if granuleIndex & 1 == 0 {
    return (current & 0xf0) | tag
  }
  return (current & 0x0f) | (tag << 4)
}

@_semantics("tarwin.context.any")
public func armMTEPackedTag(in byte: UInt8, granuleIndex: UInt64) -> UInt8? {
  guard granuleIndex < armMTEGranulesPer16KiBPage else { return nil }
  return granuleIndex & 1 == 0 ? byte & 15 : byte >> 4
}

@_semantics("tarwin.context.any")
public func armMTEPackedTagStorageBytes(pages16KiB: UInt64) -> UInt64? {
  guard pages16KiB <= UInt64.max / armMTEPackedTagBytesPer16KiBPage else { return nil }
  return pages16KiB * armMTEPackedTagBytesPer16KiBPage
}

// SCTLR_EL2 fields in the EL2&0 host regime. TCF0/ATA0 control host EL0
// accesses; TCF/ATA control privileged EL2 accesses.
private let armSCTLRTCF0Shift: UInt64 = 38
private let armSCTLRTCFShift: UInt64 = 40
private let armSCTLRATA0: UInt64 = UInt64(1) << 42
private let armSCTLRATA: UInt64 = UInt64(1) << 43

/// Replace exactly the user tag-checking controls in an SCTLR_EL2 value.
/// Allocation-tag access follows the mode: a disabled mode never leaves ATA0
/// set, while every checked mode requires it. All unrelated control bits are
/// preserved because bootstrap owns the complete system-control word.
@_semantics("tarwin.context.any")
public func armMTEUserTagCheckControlWrite(current: UInt64, mode: ArmMTETagCheckMode) -> UInt64 {
  let mask = UInt64(3) << armSCTLRTCF0Shift | armSCTLRATA0
  let access: UInt64 = mode == .disabled ? 0 : armSCTLRATA0
  return (current & ~mask) | (mode.rawValue << armSCTLRTCF0Shift) | access
}

@_semantics("tarwin.context.any")
public func armMTEKernelTagCheckControlWrite(current: UInt64, mode: ArmMTETagCheckMode) -> UInt64 {
  let mask = UInt64(3) << armSCTLRTCFShift | armSCTLRATA
  let access: UInt64 = mode == .disabled ? 0 : armSCTLRATA
  return (current & ~mask) | (mode.rawValue << armSCTLRTCFShift) | access
}

@_semantics("tarwin.context.any")
private func armMTEModeFromTwoBits(_ bits: UInt64) -> ArmMTETagCheckMode {
  switch bits & 3 {
  case 0: return .disabled
  case 1: return .synchronous
  case 2: return .asynchronous
  default: return .asymmetric
  }
}

@_semantics("tarwin.context.any")
public func armMTEUserTagCheckMode(of control: UInt64) -> ArmMTETagCheckMode {
  armMTEModeFromTwoBits(control >> armSCTLRTCF0Shift)
}

@_semantics("tarwin.context.any")
public func armMTEKernelTagCheckMode(of control: UInt64) -> ArmMTETagCheckMode {
  armMTEModeFromTwoBits(control >> armSCTLRTCFShift)
}

// TCR_EL2 fields used for logical tags. TBI0 is required for tagged user
// pointers. For the kernel upper half TBI1 is data-only (TBID1), so tagged
// data pointers are top-byte-ignored while instruction-fetch top bytes stay
// significant. TCMA1 is
// set for the kernel match-all tag used by allocation-tag maintenance; TCMA0
// deliberately remains clear so a user allocation tagged 0xf is still checked.
@_semantics("tarwin.context.any")
public func armMTETranslationControlWrite(current: UInt64) -> UInt64 {
  let tcma0 = UInt64(1) << 57
  let tbid0 = UInt64(1) << 51
  return (current & ~(tcma0 | tbid0))
    | (UInt64(1) << 37)  // TBI0
    | (UInt64(1) << 38)  // TBI1
    | (UInt64(1) << 52)  // TBID1
    | (UInt64(1) << 58)  // TCMA1
}

@_semantics("tarwin.context.any")
public func armMTETranslationControlMatches(_ value: UInt64) -> Bool {
  let tbi0 = UInt64(1) << 37
  let tbi1 = UInt64(1) << 38
  let tbid0 = UInt64(1) << 51
  let tbid1 = UInt64(1) << 52
  let tcma0 = UInt64(1) << 57
  let tcma1 = UInt64(1) << 58
  return value & (tbi0 | tbi1 | tbid1 | tcma1) == (tbi0 | tbi1 | tbid1 | tcma1)
    && value & (tbid0 | tcma0) == 0
}

/// HCR_EL2.ATA (bit 56) makes MTE instructions and system registers
/// architecturally accessible rather than trapped in the host regime. The bit
/// is optional-feature control and may be published only after machine-wide
/// FEAT_MTE2 evidence; all baseline E2H/TGE/RW bits are preserved.
@_semantics("tarwin.context.any")
public func armMTEHypervisorControlWrite(current: UInt64) -> UInt64 {
  current | (UInt64(1) << 56)
}

@_semantics("tarwin.context.any")
public func armMTEHypervisorControlMatches(_ value: UInt64) -> Bool {
  value & (UInt64(1) << 56) != 0
}

/// RGSR_EL1 construction. A nonzero 16-bit seed is mandatory when programming
/// the generator because the architecture does not require a useful sequence
/// from a zero implementation-specific seed.
@_semantics("tarwin.context.any")
public func armMTERandomSeedValue(tag: UInt8, seed: UInt16) -> UInt64? {
  guard tag < 16, seed != 0 else { return nil }
  return UInt64(tag) | (UInt64(seed) << 8)
}

@_semantics("tarwin.context.any")
public func armMTERandomSeedFields(_ value: UInt64) -> (tag: UInt8, seed: UInt16)? {
  let validMask = UInt64(0xf) | (UInt64(0xffff) << 8)
  guard value & ~validMask == 0 else { return nil }
  return (UInt8(value & 0xf), UInt16((value >> 8) & 0xffff))
}

/// GCR_EL1 construction. Low bits are the architecture's per-tag exclusion
/// mask. Rejecting an all-excluded mask is fail-closed composition validation:
/// IRG cannot produce a useful tag when every value is excluded.
@_semantics("tarwin.context.any")
public func armMTEGenerationControl(excludedTagMask: UInt16, random: Bool) -> UInt64? {
  guard excludedTagMask != 0xffff else { return nil }
  return UInt64(excludedTagMask) | (random ? UInt64(1) << 16 : 0)
}

public struct ArmMTETagFaultStatus: Equatable, Sendable {
  public let rawValue: UInt64
  public let ttbr0Access: Bool
  public let ttbr1Access: Bool

  /// TFSR_EL2/TFSRE0_EL1 use bit zero for the TTBR0 half and bit one for
  /// the TTBR1 half of their translation regime. In the privileged TFSR_EL2
  /// view bit one is kernel-memory evidence; in TFSRE0_EL1 it is raw evidence
  /// that composition should never see from a correctly permissioned user
  /// process. Reserved bits are invalid register evidence and fail closed.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & ~UInt64(3) == 0 else { return nil }
    self.rawValue = rawValue
    ttbr0Access = rawValue & 1 != 0
    ttbr1Access = rawValue & 2 != 0
  }
}

public struct ArmMTETagFaultSnapshot: Equatable, Sendable {
  public let rawValue: UInt64
  public let user: ArmMTETagFaultStatus
  public let privileged: ArmMTETagFaultStatus

  /// Context-switch storage encoding: raw TFSRE0_EL1 bits in bits 0...1 and
  /// raw TFSR_EL2 bits in bits 8...9. All other bits must be zero so a
  /// malformed context cannot carry invented fault state.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & ~UInt64(0x303) == 0,
      let user = ArmMTETagFaultStatus(rawValue: rawValue & 3),
      let privileged = ArmMTETagFaultStatus(rawValue: (rawValue >> 8) & 3)
    else { return nil }
    self.rawValue = rawValue
    self.user = user
    self.privileged = privileged
  }
}

@_semantics("tarwin.context.any")
public func armMTETagFaultSnapshot(user: ArmMTETagFaultStatus, privileged: ArmMTETagFaultStatus) -> UInt64 {
  user.rawValue | (privileged.rawValue << 8)
}

/// Per-CPU exception-control bits consumed by the entry assembly. Bit zero is
/// published only after MTE is machine-wide, kernel synchronous checking is in
/// SCTLR_EL2, and tag generation/memory attributes have been programmed. Bit
/// one records that at least one runnable user mode can produce asynchronous
/// faults and therefore context switch synchronizes, consumes and preserves
/// TFSRE0/TFSR evidence in the outgoing machine context.
@_semantics("tarwin.context.any")
public func armMTEExceptionControl(kernelChecking: Bool, asynchronousUserChecking: Bool) -> UInt64 {
  (kernelChecking ? 1 : 0) | (asynchronousUserChecking ? 2 : 0)
}

@_semantics("tarwin.context.any")
public func armMTEExceptionControlValid(_ value: UInt64) -> Bool {
  value & ~UInt64(3) == 0
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_read_rgsr") private func readRGSR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_write_rgsr") private func writeRGSR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_read_gcr") private func readGCR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_write_gcr") private func writeGCR(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_read_tfsr_el2") private func readTFSREL2() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_write_tfsr_el2") private func writeTFSREL2(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_read_tfsre0_el1") private func readTFSRE0EL1() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_write_tfsre0_el1") private func writeTFSRE0EL1(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_write_tco") private func writeTCO(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_irg") private func irg(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_load_granule_tag") private func loadGranuleTag(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_store_granule_tag") private func storeGranuleTag(_ address: UInt64, _ tag: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_zero_and_tag") private func zeroAndTag(_ address: UInt64, _ count: UInt64, _ tag: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_save_page_tags") private func savePageTags(_ page: UInt64, _ storage: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mte_restore_page_tags") private func restorePageTags(_ page: UInt64, _ storage: UInt64)

  /// Replace only the user tag-checking fields in live SCTLR_EL2. This is
  /// the scheduler/process-composition boundary for §13.11: select the mode
  /// proved for the process before publishing its user state, never as a
  /// speculative probe. MTE2 remains required even for `.disabled` because
  /// the encodings do not exist without the feature.
  @_semantics("tarwin.context.any")
  public func armMTEWriteUserTagCheckMode(
    _ mode: ArmMTETagCheckMode, machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard machineWideFeatures.contains(.mte2), mode.implemented(by: machineWideFeatures)
    else { return false }
    let updated = armMTEUserTagCheckControlWrite(current: armReadEL2SystemControl(), mode: mode)
    armWriteEL2SystemControl(updated)
    let readback = armReadEL2SystemControl()
    return armMTEUserTagCheckMode(of: readback) == mode
      && (readback & (UInt64(1) << 42) != 0) == (mode != .disabled)
  }

  /// Replace only the privileged kernel tag-checking fields. §14.3 selects
  /// synchronous checking when MTE exists; other modes are representable for
  /// architecture completeness but are not a relaxation of that requirement.
  @_semantics("tarwin.context.any")
  public func armMTEWriteKernelTagCheckMode(
    _ mode: ArmMTETagCheckMode, machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard machineWideFeatures.contains(.mte2), mode.implemented(by: machineWideFeatures)
    else { return false }
    let updated = armMTEKernelTagCheckControlWrite(current: armReadEL2SystemControl(), mode: mode)
    armWriteEL2SystemControl(updated)
    let readback = armReadEL2SystemControl()
    return armMTEKernelTagCheckMode(of: readback) == mode
      && (readback & (UInt64(1) << 43) != 0) == (mode != .disabled)
  }

  /// Publish HCR_EL2.ATA after machine-wide MTE proof. Readback is exact
  /// because a trapped or featureless write is never useful admission evidence.
  @_semantics("tarwin.context.any")
  public func armMTEWriteHypervisorControl(machineWideFeatures: ArmOptionalProcessorFeatures) -> Bool {
    guard machineWideFeatures.contains(.mte2) else { return false }
    armWriteHypervisorControl(armMTEHypervisorControlWrite(current: armReadHypervisorControl()))
    return armMTEHypervisorControlMatches(armReadHypervisorControl())
  }

  /// Program validated random-tag state. The caller must first have proved
  /// MTE machine-wide; the register encodings do not exist otherwise.
  @_semantics("tarwin.context.any")
  public func armMTEWriteRandomTagState(tag: UInt8, seed: UInt16, excludedTagMask: UInt16, random: Bool) -> Bool {
    guard let seedValue = armMTERandomSeedValue(tag: tag, seed: seed),
      let control = armMTEGenerationControl(excludedTagMask: excludedTagMask, random: random)
    else { return false }
    writeRGSR(seedValue)
    writeGCR(control)
    return readRGSR() == seedValue && readGCR() == control
  }

  @_semantics("tarwin.context.any")
  public func armMTEReadRandomTagState() -> (seed: UInt64, control: UInt64) {
    (readRGSR(), readGCR())
  }

  /// TCO is inverted checking control: one suppresses checking, zero enables
  /// it. Only the exact Boolean inputs are accepted.
  @_semantics("tarwin.context.any")
  public func armMTEWriteTagCheckOverride(suppressed: Bool) {
    writeTCO(suppressed ? 1 : 0)
  }

  @_semantics("tarwin.context.any")
  public func armMTEReadPrivilegedTagFaults() -> ArmMTETagFaultStatus? {
    ArmMTETagFaultStatus(rawValue: readTFSREL2())
  }

  /// Writing zero is the architected consumption operation for pending
  /// asynchronous tag faults. The caller performs the required DSB before the
  /// write when synchronizing asynchronous state for thread exit or switch.
  @_semantics("tarwin.context.any")
  public func armMTEConsumePrivilegedTagFaults() {
    writeTFSREL2(0)
  }

  @_semantics("tarwin.context.any")
  public func armMTEReadUserTagFaults() -> ArmMTETagFaultStatus? {
    ArmMTETagFaultStatus(rawValue: readTFSRE0EL1())
  }

  @_semantics("tarwin.context.any")
  public func armMTEConsumeUserTagFaults() {
    writeTFSRE0EL1(0)
  }

  /// Generate a random logical tag for a canonical nonzero tagged-memory
  /// address. The caller must have programmed nonzero RGSR/GCR state; the
  /// result's low address bits remain the canonical input.
  @_semantics("tarwin.context.any")
  public func armMTEGenerateTaggedAddress(_ address: UInt64) -> UInt64? {
    let untagged = armMTEUntaggedAddress(address)
    guard untagged != 0 else { return nil }
    return irg(untagged)
  }

  @_semantics("tarwin.context.any")
  public func armMTELoadTagGranule(at address: UInt64) -> UInt8? {
    guard address != 0, address & (armMTEGranuleBytes - 1) == 0 else { return nil }
    return UInt8(loadGranuleTag(armMTEUntaggedAddress(address)) & 15)
  }

  @_semantics("tarwin.context.any")
  public func armMTEStoreTagGranule(at address: UInt64, tag: UInt8) -> Bool {
    guard address != 0, address & (armMTEGranuleBytes - 1) == 0, tag < 16 else { return false }
    storeGranuleTag(armMTEUntaggedAddress(address), UInt64(tag))
    return true
  }

  /// Zero a whole number of granules and give every one the same allocation
  /// tag. This is the allocator initialization/retagging primitive; object
  /// publication ordering is the caller's release operation.
  @_semantics("tarwin.context.any")
  public func armMTEZeroMemoryAndTag(at address: UInt64, byteCount: UInt64, tag: UInt8) -> Bool {
    let untagged = armMTEUntaggedAddress(address)
    guard untagged != 0, untagged & (armMTEGranuleBytes - 1) == 0,
      byteCount != 0, byteCount & (armMTEGranuleBytes - 1) == 0,
      byteCount <= UInt64.max - untagged,
      tag < 16
    else { return false }
    zeroAndTag(untagged, byteCount, UInt64(tag))
    return true
  }

  /// Save or restore exactly one 16 KiB page's 512 packed tag bytes. The page
  /// must be pinned private tagged memory and the storage pinned kernel memory;
  /// restore destinations remain unpublished until composition validates and
  /// publishes the complete frame.
  @_semantics("tarwin.context.any")
  @unsafe public func armMTESave16KiBPageTags(
    pageAddress: UInt64, into storage: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard pageAddress & 16383 == 0, storage.count >= Int(armMTEPackedTagBytesPer16KiBPage),
      let base = storage.baseAddress
    else { return false }
    savePageTags(armMTEUntaggedAddress(pageAddress), UInt64(UInt(bitPattern: base)))
    return true
  }

  @_semantics("tarwin.context.any")
  @unsafe public func armMTERestore16KiBPageTags(
    pageAddress: UInt64, from storage: UnsafeRawBufferPointer
  ) -> Bool {
    guard pageAddress & 16383 == 0, storage.count >= Int(armMTEPackedTagBytesPer16KiBPage),
      let base = storage.baseAddress
    else { return false }
    restorePageTags(armMTEUntaggedAddress(pageAddress), UInt64(UInt(bitPattern: base)))
    return true
  }
#endif
