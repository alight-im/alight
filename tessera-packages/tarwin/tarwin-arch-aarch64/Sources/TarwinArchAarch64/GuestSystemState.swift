/// Machine facts needed to decide whether a serialized aarch64 EL1 system
/// state is one the hosting virtual machine could contain.
///
/// These are composition facts, not global constants: guest physical width is
/// part of the virtual machine's configuration, ASID width is machine-wide ID
/// evidence, and the optional feature set must already be the intersection
/// admitted for every CPU that can run the vCPU. Keeping them explicit
/// prevents a snapshot made for one machine shape from being normalized onto
/// another.
public struct ArmGuestSystemCapabilities: Equatable, Sendable {
  /// Guest physical address bits the virtual machine exposes to the roots of
  /// guest stage-one translation tables.
  public let guestPhysicalBits: UInt8
  /// Implemented ASID width, eight or sixteen bits.
  public let asidBits: UInt8
  /// Machine-wide optional features visible to the guest system state.
  public let features: ArmOptionalProcessorFeatures

  @_semantics("tarwin.context.any")
  public init?(
    guestPhysicalBits: UInt8,
    asidBits: UInt8,
    features: ArmOptionalProcessorFeatures
  ) {
    guard guestPhysicalBits >= 32, guestPhysicalBits <= 52,
      armASIDWidthValid(asidBits)
    else { return nil }
    self.guestPhysicalBits = guestPhysicalBits
    self.asidBits = asidBits
    self.features = features
  }

  /// Whether FEAT_LPA2 stage-one translation is machine-wide evidence.
  @_semantics("tarwin.context.any")
  public var stage1LPA2: Bool { features.contains(.lpa2Stage1) }
}

/// Word layout of the fixed aarch64 guest EL1 system-state transfer format.
///
/// The twenty-three words are the architectural EL1 control, translation,
/// exception, thread-identity, counter/timer and stack-pointer state of one
/// stopped vCPU. They are the architectural slots zero through twenty-two of
/// the §23.3 extended-register image; hypervisor activity, steal-time and
/// scheduling-clock metadata after slot twenty-two are composition state and
/// deliberately do not appear in this architecture transfer format.
public enum ArmGuestSystemStateLayout {
  public static let sctlr = 0
  public static let tcr = 1
  public static let ttbr0 = 2
  public static let ttbr1 = 3
  public static let mair = 4
  public static let amair = 5
  public static let esr = 6
  public static let far = 7
  public static let actlr = 8
  public static let cpacr = 9
  public static let tpidrEL0 = 10
  public static let tpidrroEL0 = 11
  public static let tpidrEL1 = 12
  public static let contextidr = 13
  public static let vbar = 14
  public static let cntkctl = 15
  public static let cntpCtl = 16
  public static let cntpCval = 17
  public static let cntvCtl = 18
  public static let cntvCval = 19
  public static let cntvoff = 20
  public static let par = 21
  public static let spEL0 = 22
  public static let wordCount = 23
}

/// Validate the TCR_EL1 image against the machine shape. TG0 encoding three
/// and TG1 encoding zero are unallocated; the TG1 encodings are not the TG0
/// ordering (one, two and three select 16, 4 and 64 KiB respectively). Both
/// input sizes remain in the architectural
/// 25...48-bit range unless machine-wide FEAT_LPA2 evidence admits 52 bits.
/// Without that evidence the TCR DS control itself is not reproducible. The
/// intermediate physical-size encoding must exist and
/// must not describe an output wider than the virtual machine exposes. If the
/// machine implements only eight-bit ASIDs the sixteen-bit AS control cannot
/// be reproduced and is refused.
@_semantics("tarwin.context.any")
public func armGuestTCRValid(
  _ value: UInt64, capabilities: ArmGuestSystemCapabilities
) -> Bool {
  let tg0 = (value >> 14) & 3
  let tg1 = (value >> 30) & 3
  guard tg0 != 3, tg1 != 0 else { return false }

  let maximumInput: UInt64 = capabilities.stage1LPA2 ? 52 : 48
  let t0sz = value & 0x3f
  let t1sz = (value >> 16) & 0x3f
  guard t0sz < 64, t1sz < 64 else { return false }
  let input0 = 64 - t0sz
  let input1 = 64 - t1sz
  guard input0 >= 25, input1 >= 25,
    input0 <= maximumInput, input1 <= maximumInput
  else { return false }
  if !capabilities.stage1LPA2 {
    guard value & (UInt64(1) << 59) == 0 else { return false }
  }

  let ips = (value >> 32) & 7
  guard ips != 7 else { return false }
  let ipsBits: UInt64 = [32, 36, 40, 42, 44, 48, 52][Int(ips)]
  guard ipsBits <= UInt64(capabilities.guestPhysicalBits) else { return false }

  if value & (UInt64(1) << 36) != 0 {
    return capabilities.asidBits == 16
  }
  return true
}

/// Validate one TTBR image as machine-reproducible translation-root state.
///
/// Bits 63...48 are the architectural ASID field. When TCR.AS selects the
/// eight-bit form the upper ASID bits must be zero; a sixteen-bit selection is
/// admitted only after `armGuestTCRValid` has proved machine support. Bit zero
/// is CnP rather than address state. The root-address evidence is checked for
/// width without changing granule- or alignment-specific low bits: in the
/// 48-bit TTBR format bits 47...1 carry the low root evidence, and in the
/// FEAT_LPA2 format bits 5...2 additionally carry root bits 51...48. Those
/// low bits are not rewritten because the exact alignment obligation depends
/// on the complete translation regime.
@_semantics("tarwin.context.any")
public func armGuestTTBRValid(
  _ value: UInt64,
  tcr: UInt64,
  capabilities: ArmGuestSystemCapabilities
) -> Bool {
  let sixteenBitASID = tcr & (UInt64(1) << 36) != 0
  let asid = value >> 48
  if sixteenBitASID {
    guard capabilities.asidBits == 16 else { return false }
  } else {
    guard asid < 256 else { return false }
  }

  var rootEvidence = value & ((UInt64(1) << 48) - 1) & ~UInt64(1)
  if tcr & (UInt64(1) << 59) != 0 {
    rootEvidence |= ((value >> 2) & 0xf) << 48
  }
  return rootEvidence < (UInt64(1) << capabilities.guestPhysicalBits)
}

/// Validate CPACR_EL1 as state this machine can reproduce. FPEN bits 21...20
/// are the always-defined floating-point/AdvSIMD access control. ZEN is bits
/// 17...16 and exists only with machine-wide SVE evidence; SMEN is bits
/// 25...24 and exists only with machine-wide SME evidence. TTA bit 28 exists
/// only with machine-wide MTE evidence, E0POE bit 29 only with stage-one
/// permission-overlay evidence, and TAM bit 30 only with activity-monitor
/// evidence. Partial two-bit access encodings are architectural guest state
/// and are preserved rather than normalized, but bits outside the
/// machine-supported defined fields are rejected.
@_semantics("tarwin.context.any")
public func armGuestCPACRValid(
  _ value: UInt64, capabilities: ArmGuestSystemCapabilities
) -> Bool {
  var defined = UInt64(3) << 20
  if capabilities.features.contains(.sve2) { defined |= UInt64(3) << 16 }
  if capabilities.features.contains(.sme2) { defined |= UInt64(3) << 24 }
  if capabilities.features.contains(.mte2) { defined |= UInt64(1) << 28 }
  if capabilities.features.contains(.stage1PermissionOverlay) {
    defined |= UInt64(1) << 29
  }
  if capabilities.features.contains(.activityMonitors) {
    defined |= UInt64(1) << 30
  }
  return value & ~defined == 0
}

/// Validate the two timer control words. All three low architectural bits
/// may appear in a captured image because ISTATUS is dynamic read evidence;
/// publication uses the timer primitives' compare-first/write-control order
/// and hardware ignores attempts to install the read-only status bit.
@_semantics("tarwin.context.any")
public func armGuestTimerControlValid(_ value: UInt64) -> Bool {
  ArmGuestTimerControl(rawValue: value) != nil
}

/// Copy-validated, fixed-width state of the EL1 system registers and
/// architectural timer controls belonging to one stopped aarch64 vCPU.
///
/// This is not the hypervisor's policy state: HCR_EL2, stage-two translation,
/// interrupt-controller ownership, memory tagging, pointer authentication,
/// scalable-vector units and scheduling metadata remain machine/run-path
/// composition. It is the complete per-vCPU EL1 system image that a snapshot
/// or migration must preserve while those policies remain fixed. Mutation is
/// admission-controlled: invalid candidate input is refused before the first
/// live register write.
public struct ArmGuestSystemState: Equatable, Sendable {
  /// Exact words in `ArmGuestSystemStateLayout` order.
  public let words: InlineArray<23, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<ArmGuestSystemStateLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  /// The reset shape shared with the §23.3 extended-register contract:
  /// control and exception state zero, a narrow 32/32-bit translation input
  /// shape, and no enabled timer or user counter access. Architectural reset
  /// of many EL1 registers is otherwise implementation-defined; this is the
  /// deterministic state Tarwin gives a newly constructed vCPU.
  @_semantics("tarwin.context.any")
  public init() {
    var words = InlineArray<23, UInt64>(repeating: 0)
    words[ArmGuestSystemStateLayout.tcr] = 32 | (32 << 16) | (2 << 30)
    self.words = words
  }

  /// Validate and copy one complete candidate state.
  @_semantics("tarwin.context.any")
  public init?(
    words candidate: InlineArray<23, UInt64>,
    capabilities: ArmGuestSystemCapabilities
  ) {
    guard Self.valid(candidate, capabilities: capabilities) else { return nil }
    words = candidate
  }

  /// Validate a fixed twenty-three-word buffer in transfer order. This is
  /// the boundary a register-set implementation calls before pinning or
  /// publishing user input, so malformed state is refused before any live
  /// vCPU object is entered.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: UnsafeBufferPointer<UInt64>,
    capabilities: ArmGuestSystemCapabilities
  ) -> Bool {
    guard words.count == ArmGuestSystemStateLayout.wordCount else { return false }
    typealias L = ArmGuestSystemStateLayout
    let tcr = unsafe words[L.tcr]
    return armGuestTCRValid(tcr, capabilities: capabilities)
      && armGuestTTBRValid(
        unsafe words[L.ttbr0], tcr: tcr, capabilities: capabilities)
      && armGuestTTBRValid(
        unsafe words[L.ttbr1], tcr: tcr, capabilities: capabilities)
      && armGuestCPACRValid(unsafe words[L.cpacr], capabilities: capabilities)
      && ArmGuestCounterControlState(rawValue: unsafe words[L.cntkctl]) != nil
      && armGuestTimerControlValid(unsafe words[L.cntpCtl])
      && armGuestTimerControlValid(unsafe words[L.cntvCtl])
  }

  /// Validate the value form of the transfer format.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: InlineArray<23, UInt64>, capabilities: ArmGuestSystemCapabilities
  ) -> Bool {
    typealias L = ArmGuestSystemStateLayout
    let tcr = words[L.tcr]
    return armGuestTCRValid(tcr, capabilities: capabilities)
      && armGuestTTBRValid(words[L.ttbr0], tcr: tcr, capabilities: capabilities)
      && armGuestTTBRValid(words[L.ttbr1], tcr: tcr, capabilities: capabilities)
      && armGuestCPACRValid(words[L.cpacr], capabilities: capabilities)
      && ArmGuestCounterControlState(rawValue: words[L.cntkctl]) != nil
      && armGuestTimerControlValid(words[L.cntpCtl])
      && armGuestTimerControlValid(words[L.cntvCtl])
  }

  /// Copy the canonical twenty-three words into caller-owned transfer
  /// storage. False for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == ArmGuestSystemStateLayout.wordCount else { return false }
    for index in 0..<ArmGuestSystemStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_guest_system_capture")
  @_semantics("tarwin.context.any")
  private func armGuestSystemCoreCapture(_ storage: UInt64)

  @_extern(c, "tarwin_aarch64_guest_system_publish")
  @_semantics("tarwin.context.any")
  private func armGuestSystemCorePublish(_ storage: UInt64)

  /// Capture the stopped vCPU's complete EL1 system state into one validated
  /// value. The assembly transfer captures the system-control, translation,
  /// exception, thread-identity, CNTVOFF, PAR and SP_EL0 words; the validated
  /// counter-control and timer primitives supply their own registers so this
  /// object remains the architecture's one exact access path for those
  /// registers. The caller must serialize the vCPU: control registers are
  /// static while it cannot enter, but timer ISTATUS remains dynamic counter
  /// evidence and is not an atomic multi-register sample.
  // Invariant: the caller of this `@unsafe` function vouches that it runs at
  // EL2 on the CPU whose lower-level system registers currently belong to the
  // stopped vCPU, that host ownership of those registers is switched around
  // the operation, that interrupts are masked or the vCPU cannot otherwise be
  // entered during the copy, and that the inline array is the exact contiguous
  // transfer storage passed to assembly without escaping the call.
  @_semantics("tarwin.context.any")
  @unsafe public func captureArmGuestSystemState(
    capabilities: ArmGuestSystemCapabilities
  ) -> ArmGuestSystemState? {
    var words = InlineArray<23, UInt64>(repeating: 0)
    withUnsafeMutableBytes(of: &words) { raw in
      guard let base = unsafe raw.baseAddress else { return }
      armGuestSystemCoreCapture(UInt64(UInt(bitPattern: base)))
    }
    typealias L = ArmGuestSystemStateLayout
    guard let counterControl = armCaptureGuestCounterControlState(),
      let physicalTimer = armCaptureGuestPhysicalTimer(),
      let virtualTimer = armCaptureGuestVirtualTimer()
    else { return nil }
    words[L.cntkctl] = counterControl.rawValue
    words[L.cntpCtl] = physicalTimer.control.rawValue
    words[L.cntpCval] = physicalTimer.compareValue
    words[L.cntvCtl] = virtualTimer.control.rawValue
    words[L.cntvCval] = virtualTimer.compareValue
    return ArmGuestSystemState(words: words, capabilities: capabilities)
  }

  /// Publish one already validated EL1 system state to the stopped vCPU's
  /// register file. Invalid input performs no write. The core transfer first
  /// installs translation and control state in reverse dependency order and
  /// finishes with SCTLR_EL1; the existing exact counter and timer primitives
  /// then publish CNTKCTL and both compare/control pairs with compare values
  /// before controls. A false result after input validation is hardware or
  /// context inconsistency and the caller must not enter the vCPU from the
  /// partially published register file.
  // Invariant: as for capture, plus the caller vouches that the value came
  // from the same machine shape or from a migration admission that proved it
  // against these capabilities. The inline array passed to assembly is the
  // exact twenty-three-word transfer image and does not escape the call.
  @_semantics("tarwin.context.any")
  @discardableResult
  @unsafe public func publishArmGuestSystemState(
    _ state: ArmGuestSystemState,
    capabilities: ArmGuestSystemCapabilities
  ) -> Bool {
    guard ArmGuestSystemState.valid(state.words, capabilities: capabilities)
    else { return false }
    typealias L = ArmGuestSystemStateLayout
    guard let counterControl = ArmGuestCounterControlState(
      rawValue: state.words[L.cntkctl]),
      let physicalControl = ArmGuestTimerControl(rawValue: state.words[L.cntpCtl]),
      let virtualControl = ArmGuestTimerControl(rawValue: state.words[L.cntvCtl])
    else { return false }

    var words = state.words
    withUnsafeBytes(of: &words) { raw in
      guard let base = unsafe raw.baseAddress else { return }
      armGuestSystemCorePublish(UInt64(UInt(bitPattern: base)))
    }
    guard armPublishGuestCounterControlState(counterControl),
      armPublishGuestPhysicalTimer(
        ArmGuestTimerRegisterState(
          control: physicalControl, compareValue: state.words[L.cntpCval])),
      armPublishGuestVirtualTimer(
        ArmGuestTimerRegisterState(
          control: virtualControl, compareValue: state.words[L.cntvCval]))
    else { return false }
    return true
  }
#endif
