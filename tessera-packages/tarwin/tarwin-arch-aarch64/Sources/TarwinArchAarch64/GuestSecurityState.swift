/// Guest pointer-authentication and memory-tagging register transfer state.
///
/// `ArmGuestSystemState` owns control and translation registers. The security
/// state here is deliberately separate: PAC keys are secret key material and
/// MTE random-tag state exists only when the guest is admitted with FEAT_MTE2.
/// These objects are exact architectural transfer images, not transport
/// security. A migration or snapshot composition must authenticate and protect
/// key material in its own format; these primitives only prove the machine
/// image shape and copy it without truncation.
///
/// Publication is meaningful only while the stopped vCPU's lower-exception-
/// level register bank is installed on the current CPU. That is the same
/// ownership boundary as guest system-state capture and publication: the
/// hypervisor switches host and guest ownership around the primitive and never
/// treats the values as host process state.

/// Word order of one complete guest pointer-authentication bank. The order is
/// APIA, APIB, APDA, APDB and APGA, low word then high word, matching the
/// kernel and user-process key-bank order used everywhere else in the
/// architecture package.
public enum ArmGuestPACStateLayout {
  public static let apiaLo = 0
  public static let apiaHi = 1
  public static let apibLo = 2
  public static let apibHi = 3
  public static let apdaLo = 4
  public static let apdaHi = 5
  public static let apdbLo = 6
  public static let apdbHi = 7
  public static let apgaLo = 8
  public static let apgaHi = 9
  public static let wordCount = 10
  public static let byteCount = wordCount * 8
}

/// HCR_EL2 controls that expose the complete pointer-authentication contract
/// to a guest. API controls pointer-authentication instructions and APK the
/// key registers; exposing only one half would make state transfer or guest
/// execution depend on silent emulation rather than direct architectural
/// behavior.
public enum ArmGuestPACHypervisorControl {
  public static let api = UInt64(1) << 41
  public static let apk = UInt64(1) << 40
  public static let completeExposure = api | apk

  /// Add complete PAC exposure while preserving every unrelated HCR bit.
  @_semantics("tarwin.context.any")
  public static func write(current: UInt64) -> UInt64 {
    current | completeExposure
  }

  /// Exact readback evidence for complete direct exposure.
  @_semantics("tarwin.context.any")
  public static func exposed(_ value: UInt64) -> Bool {
    value & completeExposure == completeExposure
  }
}

/// One complete guest pointer-authentication key bank. Every 64-bit key word
/// is opaque architectural state: unlike user-process key generation, this
/// transfer format does not reject an all-zero bank. A guest may deliberately
/// publish weak keys and migration must preserve bit-for-bit state; whether a
/// newly created guest receives nonzero keys is a policy decision above this
/// architecture primitive.
public struct ArmGuestPACState: Equatable, Sendable {
  public let words: InlineArray<10, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<ArmGuestPACStateLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  /// The deterministic zero state used before a composition installs generated
  /// or migrated keys. It is not claimed to be secret key material.
  @_semantics("tarwin.context.any")
  public init() {
    words = InlineArray<10, UInt64>(repeating: 0)
  }

  /// Copy one exact ten-word bank. The fixed-width type is already complete,
  /// so every bit pattern is representable architectural state.
  @_semantics("tarwin.context.any")
  public init(words candidate: InlineArray<10, UInt64>) {
    words = candidate
  }

  /// Validate the count of caller-owned transfer storage. There are no
  /// reserved key bits to reject.
  @_semantics("tarwin.context.any")
  public static func valid(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    words.count == ArmGuestPACStateLayout.wordCount
  }

  /// Copy the canonical ten words into caller-owned storage. False for the
  /// wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == ArmGuestPACStateLayout.wordCount else { return false }
    for index in 0..<ArmGuestPACStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }

  /// Whether every word is zero. This is diagnostic evidence for composition
  /// policy, never a validity rejection of architectural transfer state.
  @_semantics("tarwin.context.any")
  public var allZero: Bool {
    var combined: UInt64 = 0
    for index in 0..<ArmGuestPACStateLayout.wordCount { combined |= words[index] }
    return combined == 0
  }

  /// Erase one exactly sized caller-owned copy. This does not erase other
  /// copies of the value type; it is for the pinned transfer buffer a
  /// composition destroys after switching or migration.
  @_semantics("tarwin.context.any")
  @discardableResult
  public static func eraseWords(_ storage: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard storage.count == ArmGuestPACStateLayout.wordCount else { return false }
    for index in 0..<ArmGuestPACStateLayout.wordCount { unsafe storage[index] = 0 }
    return true
  }
}

/// Defined RGSR_EL1 bits in transfer form: the four-bit tag field at bits
/// 0...3 and the sixteen-bit seed field at bits 8...23. A zero seed is exact
/// transfer state even though host random-tag programming policy requires a
/// nonzero useful seed; migration is not the place at which a guest's chosen
/// register value may be rewritten.
@_semantics("tarwin.context.any")
public func armGuestMTERandomSeedValid(_ value: UInt64) -> Bool {
  value & ~(UInt64(0xf) | (UInt64(0xffff) << 8)) == 0
}

/// Defined GCR_EL1 bits in transfer form: the sixteen-bit exclusion mask and
/// RRND at bit 16. Even an all-excluding mask is preserved exactly; rejection
/// of that mask is initial host programming policy, not a property of guest
/// migration state.
@_semantics("tarwin.context.any")
public func armGuestMTEGenerationControlValid(_ value: UInt64) -> Bool {
  value & ~(UInt64(0xffff) | (UInt64(1) << 16)) == 0
}

/// Defined tag-fault-status bits. TFSR_EL1 carries the guest kernel regime's
/// two translation-half bits and TFSRE0_EL1 the corresponding user-regime
/// bits; both registers share the two-bit architectural shape used by the
/// existing host MTE primitives.
@_semantics("tarwin.context.any")
public func armGuestMTETagFaultsValid(_ value: UInt64) -> Bool {
  value & ~UInt64(3) == 0
}

/// Word order of one complete guest MTE control-register image. SCTLR_EL1's
/// tag-checking mode remains in `ArmGuestSystemState`, PSTATE.TCO remains in
/// the run state's saved program status, and allocation tags remain memory
/// contents. These four words are the additional per-vCPU EL1 control and
/// fault-status registers needed to make that state complete.
public enum ArmGuestMTEStateLayout {
  public static let rgsr = 0
  public static let gcr = 1
  public static let tfsrEL1 = 2
  public static let tfsre0EL1 = 3
  public static let wordCount = 4
  public static let byteCount = wordCount * 8
}

/// Exact MTE control state of one stopped aarch64 vCPU. This object exists
/// only with machine-wide FEAT_MTE2 evidence. FEAT_MTE3 changes which TCF
/// encodings in SCTLR_EL1 are meaningful; it does not change this register
/// image.
public struct ArmGuestMTEState: Equatable, Sendable {
  public let words: InlineArray<4, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<ArmGuestMTEStateLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  /// The deterministic reset register state: zero RGSR/GCR state and no
  /// pending fault bits. Tag checking itself remains controlled by the SCTLR
  /// and PSTATE images owned elsewhere. This is initial state construction
  /// only; it is valid transfer input solely because its reserved bits are
  /// exact.
  @_semantics("tarwin.context.any")
  public init() {
    words = InlineArray<4, UInt64>(repeating: 0)
  }

  /// Validate and copy one complete four-word candidate for a machine with
  /// MTE2. The optional-feature proof is part of admission because the
  /// registers do not exist as guest state on a non-MTE machine.
  @_semantics("tarwin.context.any")
  public init?(
    words candidate: InlineArray<4, UInt64>,
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) {
    guard Self.valid(candidate, machineWideFeatures: machineWideFeatures) else { return nil }
    words = candidate
  }

  /// Validate caller-owned transfer storage without copying it. Wrong count,
  /// absent machine-wide MTE2 evidence or a reserved bit in any control word
  /// is refusal evidence.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: UnsafeBufferPointer<UInt64>,
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard words.count == ArmGuestMTEStateLayout.wordCount,
      machineWideFeatures.contains(.mte2)
    else { return false }
    typealias L = ArmGuestMTEStateLayout
    return armGuestMTERandomSeedValid(unsafe words[L.rgsr])
      && armGuestMTEGenerationControlValid(unsafe words[L.gcr])
      && armGuestMTETagFaultsValid(unsafe words[L.tfsrEL1])
      && armGuestMTETagFaultsValid(unsafe words[L.tfsre0EL1])
  }

  /// Validate the value form of the transfer image.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: InlineArray<4, UInt64>,
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard machineWideFeatures.contains(.mte2) else { return false }
    typealias L = ArmGuestMTEStateLayout
    return armGuestMTERandomSeedValid(words[L.rgsr])
      && armGuestMTEGenerationControlValid(words[L.gcr])
      && armGuestMTETagFaultsValid(words[L.tfsrEL1])
      && armGuestMTETagFaultsValid(words[L.tfsre0EL1])
  }

  /// Copy the canonical four words into caller-owned transfer storage. False
  /// for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == ArmGuestMTEStateLayout.wordCount else { return false }
    for index in 0..<ArmGuestMTEStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_guest_pac_capture")
  @_semantics("tarwin.context.any")
  private func armGuestPACAssemblyCapture(_ storage: UInt64)

  @_extern(c, "tarwin_aarch64_guest_pac_publish")
  @_semantics("tarwin.context.any")
  private func armGuestPACAssemblyPublish(_ storage: UInt64)

  /// Capture the stopped vCPU's complete PAC key bank. The returned memory
  /// contains secret architectural key material and must be erased by the
  /// composition when its transfer use ends.
  // Invariant: the caller of this `@unsafe` function vouches that it runs at
  // EL2 on the CPU whose lower-level key registers currently belong to the
  // stopped vCPU, that host and guest ownership of the bank is switched around
  // the operation, and that the inline array passed to assembly is exact
  // contiguous transfer storage that does not escape the call.
  @_semantics("tarwin.context.any")
  @unsafe public func captureArmGuestPACState() -> ArmGuestPACState {
    var words = InlineArray<10, UInt64>(repeating: 0)
    withUnsafeMutableBytes(of: &words) { raw in
      guard let base = unsafe raw.baseAddress else { return }
      armGuestPACAssemblyCapture(UInt64(UInt(bitPattern: base)))
    }
    return ArmGuestPACState(words: words)
  }

  /// Publish one complete PAC key bank to the stopped vCPU's lower-level
  /// registers. Publication is exact and unconditional because every word of
  /// key material is representable architectural state; direct exposure to the
  /// guest additionally requires both HCR API/APK controls.
  // Invariant: as for capture. The caller additionally vouches that the input
  // bank is either the vCPU's own migrated state or policy-approved initial key
  // material, and that no host key depends on these registers while they are
  // owned by the guest bank.
  @_semantics("tarwin.context.any")
  @unsafe public func publishArmGuestPACState(_ state: ArmGuestPACState) {
    var words = state.words
    withUnsafeBytes(of: &words) { raw in
      guard let base = unsafe raw.baseAddress else { return }
      armGuestPACAssemblyPublish(UInt64(UInt(bitPattern: base)))
    }
  }

  @_extern(c, "tarwin_aarch64_guest_mte_capture")
  @_semantics("tarwin.context.any")
  private func armGuestMTEAssemblyCapture(_ storage: UInt64)

  @_extern(c, "tarwin_aarch64_guest_mte_publish")
  @_semantics("tarwin.context.any")
  private func armGuestMTEAssemblyPublish(_ storage: UInt64)

  /// Capture the stopped vCPU's complete MTE control state after machine-wide
  /// MTE2 proof. Nil without that proof. Tag memory itself remains guest RAM
  /// state and is not copied by this register transfer.
  // Invariant: as for PAC capture, plus the caller vouches that asynchronous
  // tag-fault synchronization for the stopped vCPU has already run if its
  // snapshot is meant to be atomic with interrupt delivery. The copy itself is
  // exact register evidence, not that higher-level synchronization protocol.
  @_semantics("tarwin.context.any")
  @unsafe public func captureArmGuestMTEState(
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> ArmGuestMTEState? {
    guard machineWideFeatures.contains(.mte2) else { return nil }
    var words = InlineArray<4, UInt64>(repeating: 0)
    withUnsafeMutableBytes(of: &words) { raw in
      guard let base = unsafe raw.baseAddress else { return }
      armGuestMTEAssemblyCapture(UInt64(UInt(bitPattern: base)))
    }
    return ArmGuestMTEState(
      words: words, machineWideFeatures: machineWideFeatures)
  }

  /// Publish one already validated MTE state. False for absent machine-wide
  /// MTE2 evidence or reserved bits. A false result performs no write; the
  /// composition must not enter a vCPU whose admitted state could not be
  /// installed.
  // Invariant: as for PAC publication. The input has already been proven
  // against the machine whose lower-level registers are being written.
  @_semantics("tarwin.context.any")
  @discardableResult
  @unsafe public func publishArmGuestMTEState(
    _ state: ArmGuestMTEState,
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard ArmGuestMTEState.valid(
      state.words, machineWideFeatures: machineWideFeatures)
    else { return false }
    var words = state.words
    withUnsafeBytes(of: &words) { raw in
      guard let base = unsafe raw.baseAddress else { return }
      armGuestMTEAssemblyPublish(UInt64(UInt(bitPattern: base)))
    }
    return true
  }
#endif
