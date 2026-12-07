/// Host hypervisor-control state for the rv64 H extension.
///
/// `tarwin_rv64_guest_run` deliberately exchanges only the integer frame,
/// entry status and trap result. The hypervisor still owes the hart an exact
/// control environment before that entry: G-stage translation in `hgatp`,
/// exception and interrupt delegation, virtual counter admission, environment
/// configuration, state-enable control, virtual-interrupt injection and
/// guest-external-interrupt routing. This file owns the architectural
/// encodings and fail-closed validation of that environment.
/// It does not choose Tarwin's delegation policy: a composition decides which
/// legal exceptions are guest-owned, while malformed reserved state can never
/// be admitted as a control word.
///
/// The encodings are those of the ratified H extension on HSXLEN=64. WPRI
/// fields are exact zero in a Tarwin control image. WARL implementation
/// narrowing is not normalized away here; publication compares readback with
/// the validated word the composition intended, so hardware that silently
/// drops a required control is machine evidence rather than a new state.
public struct Rv64HypervisorExecutionCapabilities: Equatable, Sendable {
  /// Implemented supervisor physical-address bits used for the G-stage root.
  /// Tarwin's rv64 platforms need at least a 32-bit physical machine and the
  /// x4 G-stage modes can represent no more than 59 guest-physical bits;
  /// the host root itself is capped by the implemented PPN field here.
  public let physicalAddressBits: UInt8
  /// Implemented low bits of the architectural fourteen-bit VMID field.
  /// Zero means VMID zero alone is implemented.
  public let vmidBits: UInt8
  /// GEILEN: the number of implemented guest external interrupt bits.
  /// Implemented bits are 1...GEILEN; bit zero is always reserved.
  public let guestExternalInterrupts: UInt8
  /// Whether every hart exposes Sv39x4 for G-stage translation.
  public let sv39x4: Bool
  /// Whether every hart exposes Sv48x4 for G-stage translation.
  public let sv48x4: Bool
  /// Whether every hart exposes Sv57x4 for G-stage translation.
  public let sv57x4: Bool
  /// Whether every hart implements Svadu hardware A/D updates.
  public let svadu: Bool
  /// Whether every hart implements the Ssdbltrp double-trap extension.
  /// It is not part of Tarwin's mandatory rv64 closure, so absent evidence
  /// must make `henvcfg.DTE` read-only zero rather than a guessed control.
  public let doubleTrap: Bool
  /// Whether every hart implements Shlcofideleg, making `hideleg` bit 13
  /// writable so local counter-overflow interrupts can be guest-owned.
  public let counterOverflowDelegation: Bool

  @_semantics("tarwin.context.any")
  public init?(
    physicalAddressBits: UInt8,
    vmidBits: UInt8,
    guestExternalInterrupts: UInt8,
    sv39x4: Bool,
    sv48x4: Bool,
    sv57x4: Bool,
    svadu: Bool = false,
    doubleTrap: Bool = false,
    counterOverflowDelegation: Bool = false
  ) {
    guard physicalAddressBits >= 32, physicalAddressBits <= 56,
      vmidBits <= 14, guestExternalInterrupts <= 63
    else { return nil }
    self.physicalAddressBits = physicalAddressBits
    self.vmidBits = vmidBits
    self.guestExternalInterrupts = guestExternalInterrupts
    self.sv39x4 = sv39x4
    self.sv48x4 = sv48x4
    self.sv57x4 = sv57x4
    self.svadu = svadu
    self.doubleTrap = doubleTrap
    self.counterOverflowDelegation = counterOverflowDelegation
  }
}

/// The architectural G-stage translation modes of rv64 `hgatp`.
public enum Rv64GuestTranslationMode: UInt64, Equatable, Sendable {
  case bare = 0
  case sv39x4 = 8
  case sv48x4 = 9
  case sv57x4 = 10
}

/// Validate the architectural MODE field before decoding the rest of an
/// `hgatp` image. Reserved encodings are not translated into Bare: hardware
/// treats the whole WARL triple as one control, and guessing a meaning would
/// detach the register from the tables the composition actually built.
@_semantics("tarwin.context.any")
public func rv64GuestTranslationMode(_ value: UInt64) -> Rv64GuestTranslationMode? {
  Rv64GuestTranslationMode(rawValue: value)
}

/// Construct one exact `hgatp` word. A translated root is the physical base
/// of the machine's G-stage top-level table, aligned to the architectural
/// 16 KiB x4 root-table boundary and representable in the machine's implemented
/// physical-address width. Tarwin reserves VMID zero because that operand is
/// the HFENCE.GVMA all-VMID wildcard rather than unambiguous scoped evidence,
/// so every translated mode requires a nonzero VMID. Bare has no translation
/// context, so the architecture requires VMID and PPN to be zero rather than
/// inheriting unspecified behavior.
@_semantics("tarwin.context.any")
public func rv64HGATPValue(
  mode: Rv64GuestTranslationMode,
  rootPhysical: UInt64 = 0,
  vmid: UInt16 = 0,
  capabilities: Rv64HypervisorExecutionCapabilities
) -> UInt64? {
  guard rvGuestVMIDValid(vmid) else { return nil }
  let vmidLimit: UInt64 = capabilities.vmidBits == 0 ? 1 : UInt64(1) << UInt64(capabilities.vmidBits)
  guard UInt64(vmid) < vmidLimit else { return nil }
  switch mode {
  case .bare:
    guard rootPhysical == 0, vmid == 0 else { return nil }
  case .sv39x4:
    guard vmid != 0, capabilities.sv39x4 else { return nil }
  case .sv48x4:
    guard vmid != 0, capabilities.sv48x4 else { return nil }
  case .sv57x4:
    guard vmid != 0, capabilities.sv57x4 else { return nil }
  }
  if mode != .bare {
    guard rootPhysical & 16_383 == 0,
      rootPhysical >> UInt64(capabilities.physicalAddressBits) == 0,
      rootPhysical >> 12 < UInt64(1) << 44
    else { return nil }
  }
  return mode.rawValue << 60 | UInt64(vmid) << 44 | rootPhysical >> 12
}

/// Whether a raw `hgatp` image is exactly well formed for these machine
/// capabilities. The PPN field is interpreted architecturally, including the
/// fact that a small physical machine cannot implement its high bits.
@_semantics("tarwin.context.any")
public func rv64HGATPValid(
  _ value: UInt64, capabilities: Rv64HypervisorExecutionCapabilities
) -> Bool {
  guard let mode = rv64GuestTranslationMode(value >> 60) else { return false }
  let vmid = UInt16((value >> 44) & 0x3fff)
  let rootPhysical = (value & ((UInt64(1) << 44) - 1)) << 12
  guard let reconstructed = rv64HGATPValue(
    mode: mode, rootPhysical: rootPhysical, vmid: vmid, capabilities: capabilities)
  else { return false }
  return reconstructed == value
}

/// Field constants of rv64 `hstatus` on HSXLEN=64.
public enum Rv64HStatus {
  public static let vsbe: UInt64 = 1 << 5
  public static let gva: UInt64 = 1 << 6
  public static let spv: UInt64 = 1 << 7
  public static let spvp: UInt64 = 1 << 8
  public static let hu: UInt64 = 1 << 9
  public static let vgeinMask: UInt64 = 0x3f << 12
  public static let vtvm: UInt64 = 1 << 20
  public static let vtw: UInt64 = 1 << 21
  public static let vtsr: UInt64 = 1 << 22
  public static let vsxl64: UInt64 = 2 << 32
  public static let hupmmMask: UInt64 = 3 << 48

  /// Bits that carry architectural state or control in Tarwin's exact
  /// little-endian rv64 guest shape. Every other bit is WPRI in the ratified
  /// register layout and must be zero in an image this package publishes.
  public static let definedMask: UInt64 = vsbe | gva | spv | spvp | hu | vgeinMask
    | vtvm | vtw | vtsr | vsxl64 | hupmmMask
}

/// Whether `hstatus` is an exact architectural control/state image for a
/// Tarwin rv64 guest. GVA, SPV and SPVP are trap-transition state and may be
/// either value. VSBE must be little-endian, VSXL must name XLEN=64, VGEIN
/// must be implemented by the machine's GEILEN evidence, HUPMM must not use
/// the reserved pointer-masking encoding and every WPRI bit must be zero.
@_semantics("tarwin.context.any")
public func rv64HStatusValid(
  _ value: UInt64, capabilities: Rv64HypervisorExecutionCapabilities
) -> Bool {
  guard value & ~Rv64HStatus.definedMask == 0,
    value & Rv64HStatus.vsbe == 0,
    value & (3 << 32) == Rv64HStatus.vsxl64
  else { return false }
  let vgein = (value & Rv64HStatus.vgeinMask) >> 12
  guard vgein <= UInt64(capabilities.guestExternalInterrupts) else { return false }
  let hupmm = (value & Rv64HStatus.hupmmMask) >> 48
  return hupmm != 1
}

/// Whether `hstatus` can precede a guest `sret`. Without SPV the privileged
/// architecture would return into the host rather than VS-mode; this is the
/// same admission fact `RvGuestRunWord.admits` enforces at the assembly edge,
/// kept here so complete control-state validation cannot omit it.
@_semantics("tarwin.context.any")
public func rv64HStatusAdmitsGuestEntry(
  _ value: UInt64, capabilities: Rv64HypervisorExecutionCapabilities
) -> Bool {
  rv64HStatusValid(value, capabilities: capabilities) && value & Rv64HStatus.spv != 0
}

/// Writable guest-delegation positions in `hedeleg` under Tarwin's rv64
/// baseline. Bit zero is excluded because the mandatory C extension makes
/// IALIGN=16, so instruction-address-misaligned cannot be delegated as a
/// live exception. Bits 9, 10, 11, 16 and 20...23 are host-owned causes:
/// environment calls from more privileged modes, the double trap and every
/// G-stage or virtual-instruction cause can never be handed to VS-mode.
public let rv64GuestDelegatableExceptionMask: UInt64 =
  0x0000_0000_000c_b1fe

/// Whether an exception-delegation word is architecturally well formed for
/// this port. This validates the control shape, not policy: a composition may
/// delegate any subset of the writable causes while keeping hypercall and
/// second-stage fault ownership exact.
@_semantics("tarwin.context.any")
public func rv64HypervisorExceptionDelegationValid(_ value: UInt64) -> Bool {
  value & ~rv64GuestDelegatableExceptionMask == 0
}

/// The three standard VS-level interrupt positions of `hideleg`: virtual
/// supervisor software (2), timer (6) and external (10). Platform interrupt
/// causes are deliberately outside the portable mask: Tarwin's direct AIA
/// injection uses guest external interrupt evidence, not a guessed semantic
/// for implementation-specific causes.
public let rv64GuestDelegatableInterruptMask: UInt64 =
  (UInt64(1) << 2) | (UInt64(1) << 6) | (UInt64(1) << 10)

/// Whether an interrupt-delegation word is portable architectural evidence.
@_semantics("tarwin.context.any")
public func rv64HypervisorInterruptDelegationValid(
  _ value: UInt64, counterOverflowDelegation: Bool = false
) -> Bool {
  var mask = rv64GuestDelegatableInterruptMask
  if counterOverflowDelegation { mask |= UInt64(1) << 13 }
  return value & ~mask == 0
}

/// Portable writable positions of `hie`: the three virtual interrupt enables
/// (VSSIE bit 2, VSTIE bit 6 and VSEIE bit 10) plus the supervisor guest
/// external interrupt enable (SGEIE bit 12). Hypervisor-specific platform
/// causes are outside this portable image for the same reason as `hideleg`:
/// their exact routing semantics are implementation evidence, not portable
/// architecture.
public let rv64HypervisorInterruptEnableMask: UInt64 =
  (UInt64(1) << 2) | (UInt64(1) << 6) | (UInt64(1) << 10) | (UInt64(1) << 12)

/// Whether `hie` is portable architectural evidence. A composition may enable
/// any subset; injection remains controlled separately by `hvip`, `hgeie` and
/// interrupt-file ownership.
@_semantics("tarwin.context.any")
public func rv64HypervisorInterruptEnableValid(
  _ value: UInt64, guestExternalInterrupts: UInt8 = 63
) -> Bool {
  var mask = rv64HypervisorInterruptEnableMask
  if guestExternalInterrupts == 0 { mask &= ~(UInt64(1) << 12) }
  return value & ~mask == 0
}

/// Writable standard positions of `hvip`: VSSIP bit 2, VSTIP bit 6 and VSEIP
/// bit 10. `hip` itself is not part of the control image because its external
/// and timer bits are read-only summaries of these sources and interrupt-file
/// state; capturing a read-only summary as control would let stale evidence be
/// republished as if it were an independent input.
public let rv64HypervisorVirtualInterruptPendingMask: UInt64 =
  (UInt64(1) << 2) | (UInt64(1) << 6) | (UInt64(1) << 10)

/// Whether `hvip` contains only architecturally writable virtual interrupt
/// sources in Tarwin's portable image.
@_semantics("tarwin.context.any")
public func rv64HypervisorVirtualInterruptPendingValid(_ value: UInt64) -> Bool {
  value & ~rv64HypervisorVirtualInterruptPendingMask == 0
}

/// Whether `hcounteren` is a well-formed 32-bit counter-enable register on
/// rv64. Its bit meanings match `scounteren`; implemented-width narrowing is
/// proven by exact publication readback rather than hidden here.
@_semantics("tarwin.context.any")
public func rv64HypervisorCounterEnableValid(_ value: UInt64) -> Bool {
  value & ~UInt64(Rv64CounterEnable.knownBits) == 0
}

/// Whether `hgeie` is exact for the hart's GEILEN evidence. Implemented
/// guest external interrupt numbers are 1...GEILEN; zero is always reserved
/// and every higher bit is read-only zero.
@_semantics("tarwin.context.any")
public func rv64HypervisorGuestExternalEnableValid(
  _ value: UInt64, capabilities: Rv64HypervisorExecutionCapabilities
) -> Bool {
  guard capabilities.guestExternalInterrupts != 0 else { return value == 0 }
  let implemented = capabilities.guestExternalInterrupts == 63
    ? UInt64.max << 1
    : ((UInt64(1) << UInt64(capabilities.guestExternalInterrupts)) - 1) << 1
  return value & ~implemented == 0
}

/// Field constants of rv64 `henvcfg`.
public enum Rv64HEnvironmentConfiguration {
  public static let fiom: UInt64 = 1 << 0
  public static let lpe: UInt64 = 1 << 2
  public static let sse: UInt64 = 1 << 3
  public static let cbieMask: UInt64 = 3 << 4
  public static let cbcfe: UInt64 = 1 << 6
  public static let cbze: UInt64 = 1 << 7
  public static let pmmMask: UInt64 = 3 << 32
  public static let dte: UInt64 = 1 << 59
  public static let adue: UInt64 = 1 << 61
  public static let pbmte: UInt64 = 1 << 62
  public static let stce: UInt64 = 1 << 63

  public static let definedMask: UInt64 = fiom | lpe | sse | cbieMask | cbcfe | cbze
    | pmmMask | dte | adue | pbmte | stce
}

/// Whether `henvcfg` is a complete exact control image for the admitted
/// machine. RVA23/Tarwin evidence supplies the cache-control, CFI,
/// pointer-masking, Svpbmt and Sstc fields; Svadu and Ssdbltrp remain
/// explicit capability input. Reserved CBIE and PMM encodings are malformed
/// even when every other bit is zero.
@_semantics("tarwin.context.any")
public func rv64HypervisorEnvironmentValid(
  _ value: UInt64, capabilities: Rv64HypervisorExecutionCapabilities
) -> Bool {
  guard value & ~Rv64HEnvironmentConfiguration.definedMask == 0,
    (value & Rv64HEnvironmentConfiguration.cbieMask) >> 4 != 2,
    (value & Rv64HEnvironmentConfiguration.pmmMask) >> 32 != 1
  else { return false }
  if !capabilities.svadu && value & Rv64HEnvironmentConfiguration.adue != 0 { return false }
  if !capabilities.doubleTrap && value & Rv64HEnvironmentConfiguration.dte != 0 { return false }
  return true
}

/// Word order of the fixed hypervisor-control image exchanged with the
/// run-path composition. `hie` and `hvip` are per-vCPU interrupt control,
/// while `hip` is deliberately absent because it is read-only summary
/// evidence. `htimedelta` is included because it is a per-vCPU
/// virtual clock control rather than machine policy; `hstateen0...3` are the
/// guest's exact Smstateen access boundary; the VS CSRs themselves remain in
/// `Rv64GuestSystemState`.
public enum Rv64HypervisorControlLayout {
  public static let hstatus = 0
  public static let hedeleg = 1
  public static let hideleg = 2
  public static let hie = 3
  public static let hvip = 4
  public static let hcounteren = 5
  public static let henvcfg = 6
  public static let hgeie = 7
  public static let hgatp = 8
  public static let htimedelta = 9
  public static let hstateen0 = 10
  public static let hstateen1 = 11
  public static let hstateen2 = 12
  public static let hstateen3 = 13
  public static let wordCount = 14
}

/// Validated host hypervisor-control state belonging to one stopped or
/// entering rv64 vCPU on one machine shape.
public struct Rv64HypervisorControlState: Equatable, Sendable {
  public let words: InlineArray<14, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<Rv64HypervisorControlLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  /// Validate and copy one complete fixed-width image. `htimedelta` is
  /// unconstrained because wraparound is the architectural way negative
  /// clock offsets are represented. Every other word must independently be
  /// exact for the machine capabilities.
  @_semantics("tarwin.context.any")
  public init?(
    words candidate: InlineArray<14, UInt64>,
    capabilities: Rv64HypervisorExecutionCapabilities
  ) {
    guard Self.valid(candidate, capabilities: capabilities) else { return nil }
    words = candidate
  }

  /// Validate a caller-owned fixed image without copying it. This is the
  /// all-or-nothing admission boundary before publication to a live hart.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: UnsafeBufferPointer<UInt64>,
    capabilities: Rv64HypervisorExecutionCapabilities
  ) -> Bool {
    guard words.count == Rv64HypervisorControlLayout.wordCount else { return false }
    return rv64HStatusValid(unsafe words[Rv64HypervisorControlLayout.hstatus], capabilities: capabilities)
      && rv64HypervisorExceptionDelegationValid(unsafe words[Rv64HypervisorControlLayout.hedeleg])
      && rv64HypervisorInterruptDelegationValid(
        unsafe words[Rv64HypervisorControlLayout.hideleg],
        counterOverflowDelegation: capabilities.counterOverflowDelegation)
      && rv64HypervisorInterruptEnableValid(
        unsafe words[Rv64HypervisorControlLayout.hie],
        guestExternalInterrupts: capabilities.guestExternalInterrupts)
      && rv64HypervisorVirtualInterruptPendingValid(unsafe words[Rv64HypervisorControlLayout.hvip])
      && rv64HypervisorCounterEnableValid(unsafe words[Rv64HypervisorControlLayout.hcounteren])
      && rv64HypervisorEnvironmentValid(unsafe words[Rv64HypervisorControlLayout.henvcfg], capabilities: capabilities)
      && rv64HypervisorGuestExternalEnableValid(unsafe words[Rv64HypervisorControlLayout.hgeie], capabilities: capabilities)
      && rv64HGATPValid(unsafe words[Rv64HypervisorControlLayout.hgatp], capabilities: capabilities)
      && rv64HypervisorStateEnableValid(unsafe words[Rv64HypervisorControlLayout.hstateen0], index: 0)
      && rv64HypervisorStateEnableValid(unsafe words[Rv64HypervisorControlLayout.hstateen1], index: 1)
      && rv64HypervisorStateEnableValid(unsafe words[Rv64HypervisorControlLayout.hstateen2], index: 2)
      && rv64HypervisorStateEnableValid(unsafe words[Rv64HypervisorControlLayout.hstateen3], index: 3)
  }

  /// Validate the value form of the control image.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: InlineArray<14, UInt64>,
    capabilities: Rv64HypervisorExecutionCapabilities
  ) -> Bool {
    rv64HStatusValid(words[Rv64HypervisorControlLayout.hstatus], capabilities: capabilities)
      && rv64HypervisorExceptionDelegationValid(words[Rv64HypervisorControlLayout.hedeleg])
      && rv64HypervisorInterruptDelegationValid(
        words[Rv64HypervisorControlLayout.hideleg],
        counterOverflowDelegation: capabilities.counterOverflowDelegation)
      && rv64HypervisorInterruptEnableValid(
        words[Rv64HypervisorControlLayout.hie],
        guestExternalInterrupts: capabilities.guestExternalInterrupts)
      && rv64HypervisorVirtualInterruptPendingValid(words[Rv64HypervisorControlLayout.hvip])
      && rv64HypervisorCounterEnableValid(words[Rv64HypervisorControlLayout.hcounteren])
      && rv64HypervisorEnvironmentValid(words[Rv64HypervisorControlLayout.henvcfg], capabilities: capabilities)
      && rv64HypervisorGuestExternalEnableValid(words[Rv64HypervisorControlLayout.hgeie], capabilities: capabilities)
      && rv64HGATPValid(words[Rv64HypervisorControlLayout.hgatp], capabilities: capabilities)
      && rv64HypervisorStateEnableValid(words[Rv64HypervisorControlLayout.hstateen0], index: 0)
      && rv64HypervisorStateEnableValid(words[Rv64HypervisorControlLayout.hstateen1], index: 1)
      && rv64HypervisorStateEnableValid(words[Rv64HypervisorControlLayout.hstateen2], index: 2)
      && rv64HypervisorStateEnableValid(words[Rv64HypervisorControlLayout.hstateen3], index: 3)
  }

  /// Whether this state is sufficient for the assembly guest-entry boundary.
  /// Entry additionally needs the validated VS system state, vector state,
  /// interrupt-file ownership and memory composition; this predicate covers
  /// only the host-control half owned here.
  @_semantics("tarwin.context.any")
  public func admitsGuestEntry(capabilities: Rv64HypervisorExecutionCapabilities) -> Bool {
    rv64HStatusAdmitsGuestEntry(
      words[Rv64HypervisorControlLayout.hstatus], capabilities: capabilities)
  }

  /// Copy the canonical fourteen words into caller-owned transfer storage.
  /// False for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == Rv64HypervisorControlLayout.wordCount else { return false }
    for index in 0..<Rv64HypervisorControlLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_write_hypervisor_control")
  @_semantics("tarwin.context.any")
  private func writeHypervisorControlAssembly(_ words: UInt64)

  @_extern(c, "tarwin_rv64_read_hypervisor_control")
  @_semantics("tarwin.context.any")
  private func readHypervisorControlAssembly(_ words: UInt64)

  /// Publish a validated complete hypervisor-control image on this hart.
  ///
  /// The caller owns the hart, has interrupts disabled and has ensured no
  /// guest is running in the slot being reprogrammed. This primitive performs
  /// no partial publication: the value type exists only after all fourteen words
  /// passed machine-shape validation. Writing `hgatp` is followed by full
  /// architectural G-stage and VS-stage fences because a control transition can
  /// retire one VMID while activating another or change stage-one table
  /// interpretation.
  ///
  /// False means the memory was not word aligned or did not contain the
  /// exact validated image. In that case no CSR is touched.
  @_semantics("tarwin.context.any")
  @unsafe public func publishRv64HypervisorControl(
    _ state: borrowing Rv64HypervisorControlState,
    capabilities: Rv64HypervisorExecutionCapabilities
  ) -> Bool {
    guard state.admitsGuestEntry(capabilities: capabilities) else { return false }
    var copy = state.words
    let published = withUnsafeBytes(of: &copy) { bytes in
      guard let base = bytes.baseAddress, UInt(UInt(bitPattern: base)) & 7 == 0 else { return false }
      writeHypervisorControlAssembly(UInt64(UInt(bitPattern: base)))
      return true
    }
    return published
  }

  /// Capture the live hypervisor-control words into caller-owned storage and
  /// validate the complete image. This is exact WARL readback evidence: a nil
  /// result means the hart cannot represent the control shape Tarwin requires
  /// or the output storage was unsuitable, never that the malformed register
  /// contents were normalized.
  @_semantics("tarwin.context.any")
  @unsafe public func captureRv64HypervisorControl(
    into output: UnsafeMutableBufferPointer<UInt64>,
    capabilities: Rv64HypervisorExecutionCapabilities
  ) -> Rv64HypervisorControlState? {
    guard output.count == Rv64HypervisorControlLayout.wordCount,
      let base = unsafe output.baseAddress,
      UInt(UInt(bitPattern: base)) & 7 == 0
    else { return nil }
    readHypervisorControlAssembly(UInt64(UInt(bitPattern: base)))
    var words = InlineArray<14, UInt64>(repeating: 0)
    for index in 0..<Rv64HypervisorControlLayout.wordCount {
      words[index] = unsafe output[index]
    }
    return Rv64HypervisorControlState(words: words, capabilities: capabilities)
  }

  /// Publish then capture one image and require exact agreement. This is the
  /// machine-admission operation for WARL narrowing: hardware that silently
  /// drops a required delegation, environment or translation-control bit does
  /// not merely produce a different policy, it fails admission.
  @_semantics("tarwin.context.any")
  @unsafe public func publishRv64HypervisorControlExactly(
    _ state: borrowing Rv64HypervisorControlState,
    into capture: UnsafeMutableBufferPointer<UInt64>,
    capabilities: Rv64HypervisorExecutionCapabilities
  ) -> Bool {
    guard publishRv64HypervisorControl(state, capabilities: capabilities),
      let captured = captureRv64HypervisorControl(into: capture, capabilities: capabilities)
    else { return false }
    return captured == state
  }
#endif
