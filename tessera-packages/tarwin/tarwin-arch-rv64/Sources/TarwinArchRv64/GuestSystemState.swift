/// Machine facts needed to decide whether a serialized rv64 VS-mode system
/// state is one the hosting virtual machine could contain.
///
/// These are composition facts, not global constants: the width of guest
/// physical memory is part of the virtual machine's configuration, ASIDLEN is
/// hart evidence read back through satp, Sv57 is optional machine evidence,
/// and counter-overflow delegation is hypervisor policy over the optional
/// Shlcofideleg facility. Keeping them explicit prevents a snapshot made for
/// one machine shape from being normalized onto another.
public struct Rv64GuestSystemCapabilities: Equatable, Sendable {
  /// Guest physical address bits the virtual machine exposes. The vsatp PPN
  /// field is architecturally 44 bits, so the representable root-address
  /// range ends at bit 56 even when a wider G-stage mode exists.
  public let guestPhysicalBits: UInt8
  /// Implemented low ASID bits of the harts, the value `rvASIDBits` reports.
  /// Zero means no ASID field is implemented.
  public let asidBits: UInt8
  /// Whether every hart exposes Sv57 to VS-mode.
  public let sv57: Bool
  /// Whether the hypervisor has delegated the local counter-overflow
  /// interrupt to VS-mode. Without that delegation vsip/vsie bit 13 is
  /// architecturally read-only zero in the guest file.
  public let counterOverflowDelegated: Bool

  @_semantics("tarwin.context.any")
  public init?(
    guestPhysicalBits: UInt8, asidBits: UInt8, sv57: Bool,
    counterOverflowDelegated: Bool
  ) {
    guard guestPhysicalBits >= 32, guestPhysicalBits <= 56, asidBits <= 16
    else { return nil }
    self.guestPhysicalBits = guestPhysicalBits
    self.asidBits = asidBits
    self.sv57 = sv57
    self.counterOverflowDelegated = counterOverflowDelegated
  }
}

/// Word layout of the fixed rv64 guest system-state transfer format.
///
/// The first eleven words are architectural state. The five trailing words
/// are deliberately zero so the format can grow without ambiguous trailing
/// bytes: a writer that does not own a future word must leave it zero, and a
/// reader refuses nonzero bytes it cannot interpret rather than silently
/// dropping state. Byte order and transport authentication remain snapshot
/// composition concerns; this layout is the architecture's exact word order.
public enum Rv64GuestSystemStateLayout {
  public static let vsstatus = 0
  public static let vsie = 1
  public static let vstvec = 2
  public static let vsscratch = 3
  public static let vsepc = 4
  public static let vscause = 5
  public static let vstval = 6
  public static let vsip = 7
  public static let vsatp = 8
  public static let vstimecmp = 9
  public static let htimedelta = 10
  public static let reservedBase = 11
  public static let wordCount = 16
}

/// Validate a 64-bit `vsstatus` image for Tarwin's rv64 guest contract.
///
/// SIE, SPIE, SPP, the vector and floating-point context status fields, SUM,
/// MXR, SPELP and SD may carry architectural state. UXL must be the mandatory
/// 64-bit form. UBE is zero because Tarwin's rv64 machine contract is
/// little-endian. XS and SDT are zero because no additional user extension or
/// double-trap extension is admitted by the machine evidence this package
/// validates. Every WPRI bit must be zero. Finally SD is not accepted as an
/// independent writable bit: it must agree with the visible FS/VS dirty
/// summary that hardware would expose.
@_semantics("tarwin.context.any")
public func rv64GuestVSStatusValid(_ value: UInt64) -> Bool {
  let sd: UInt64 = 1 << 63
  let allowed = Rv64SStatus.sie | Rv64SStatus.spie | Rv64SStatus.spp
    | Rv64SStatus.vectorMask | Rv64SStatus.fsMask | Rv64SStatus.sum
    | Rv64SStatus.mxr | Rv64SStatus.spelp | Rv64SStatus.uxl64 | sd
  guard value & ~allowed == 0,
    value & (3 << 32) == Rv64SStatus.uxl64
  else { return false }
  let dirty = value & Rv64SStatus.fsMask == Rv64SStatus.fsDirty
    || value & Rv64SStatus.vectorMask == Rv64SStatus.vectorDirty
  return (value & sd != 0) == dirty
}

/// Defined standard bits of the hypervisor-extension `vsip` and `vsie`
/// images Tarwin exposes. Positions 2, 6 and 10 are the virtual supervisor
/// software, timer and external interrupt positions. Bit 13 is the local
/// counter-overflow position and is legal only when the composition says it
/// was delegated to VS-mode. Bits 16 and above are platform-use interrupt
/// state, which Tarwin's AIA-only virtual interrupt controller does not
/// fabricate or accept as portable machine state.
@_semantics("tarwin.context.any")
public func rv64GuestVSInterruptsValid(
  _ value: UInt64, counterOverflowDelegated: Bool
) -> Bool {
  var mask = (UInt64(1) << 2) | (UInt64(1) << 6) | (UInt64(1) << 10)
  if counterOverflowDelegated { mask |= UInt64(1) << 13 }
  return value & ~mask == 0
}

/// Whether `vstvec` is architecturally well formed. The base field occupies
/// bits 63...2 and MODE admits only Direct and Vectored; encodings two and
/// three are reserved. Additional vectored-mode alignment is implementation-
/// specific and therefore remains hardware evidence rather than something a
/// portable snapshot may invent.
@_semantics("tarwin.context.any")
public func rv64GuestVSTVecValid(_ value: UInt64) -> Bool {
  value & 3 <= 1
}

/// Whether `vsepc` has the mandatory IALIGN=16 low-bit form. Canonicality of
/// the guest virtual address is mode- and translation-dependent and is proven
/// by the walker, not by truncating WARL trap state here.
@_semantics("tarwin.context.any")
public func rv64GuestVSEPCValid(_ value: UInt64) -> Bool {
  value & 1 == 0
}

/// Validate the raw `vsatp` word against the machine shape. Bare, Sv39 and
/// Sv48 are baseline guest modes for an admitted rv64 host; Sv57 requires
/// machine-wide optional evidence. Unsupported encodings are not normalized
/// because an active VS-mode write of one would be ignored by hardware.
///
/// ASID and PPN are meaningful WARL fields in every mode, including Bare:
/// hardware may retain them even when translation is inactive. They are
/// therefore bounds-checked rather than forced to zero. The physical bounds
/// are guest-physical bits because the root is itself translated by the
/// machine's G-stage tables.
@_semantics("tarwin.context.any")
public func rv64GuestVSATPValid(
  _ value: UInt64, capabilities: Rv64GuestSystemCapabilities
) -> Bool {
  let mode = value >> 60
  guard mode == Rv64Satp.modeBare || mode == Rv64Satp.modeSv39
    || mode == Rv64Satp.modeSv48
    || (capabilities.sv57 && mode == Rv64Satp.modeSv57)
  else { return false }
  let asid = (value >> 44) & Rv64Satp.asidMask
  if capabilities.asidBits == 0 {
    guard asid == 0 else { return false }
  } else if capabilities.asidBits < 16 {
    guard asid < UInt64(1) << UInt64(capabilities.asidBits) else { return false }
  }
  let ppn = value & ((UInt64(1) << 44) - 1)
  let implementedPPNBits = Int(capabilities.guestPhysicalBits) - 12
  if implementedPPNBits < 44 {
    guard ppn >> UInt64(implementedPPNBits) == 0 else { return false }
  }
  return true
}

/// Copy-validated, fixed-width state of the virtual supervisor control
/// registers and architectural timer controls belonging to one stopped rv64
/// vCPU.
///
/// This is not the hypervisor's policy state: hstatus, hedeleg, hideleg,
/// hgatp, henvcfg and interrupt-file ownership remain machine/run-path
/// composition. It is the complete per-vCPU VS CSR and timer image that a
/// snapshot or migration must preserve while those policies remain fixed.
/// Mutation is all-or-nothing: an invalid candidate leaves the live state
/// untouched.
public struct Rv64GuestSystemState: Equatable, Sendable {
  /// Exact words in `Rv64GuestSystemStateLayout` order.
  public let words: InlineArray<16, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<Rv64GuestSystemStateLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  /// Architectural reset state for a new vCPU: interrupt state off, control
  /// state zero, translation Bare, timer delta zero, and UXL fixed to the
  /// mandatory 64-bit form. Scalar floating-point and vector units are off
  /// until guest code or the restoring hypervisor publishes otherwise.
  @_semantics("tarwin.context.any")
  public init() {
    var words = InlineArray<16, UInt64>(repeating: 0)
    words[Rv64GuestSystemStateLayout.vsstatus] = Rv64SStatus.uxl64
    self.words = words
  }

  /// Validate and copy one complete candidate state. Every reserved-format
  /// word must be zero, and every architectural field must satisfy the
  /// standalone validation helpers. `vsscratch`, `vscause` and `vstval` are
  /// exact WARL/WLRL values: their 64-bit images carry no portable reserved
  /// bits that this package may reject without implementation-specific
  /// evidence.
  @_semantics("tarwin.context.any")
  public init?(
    words candidate: InlineArray<16, UInt64>,
    capabilities: Rv64GuestSystemCapabilities
  ) {
    guard Self.valid(candidate, capabilities: capabilities) else { return nil }
    words = candidate
  }

  /// Validate a fixed sixteen-word buffer in transfer order. This helper is
  /// the boundary a register-set implementation calls before pinning or
  /// publishing user input, so malformed state is refused before any live
  /// vCPU object is entered.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: UnsafeBufferPointer<UInt64>,
    capabilities: Rv64GuestSystemCapabilities
  ) -> Bool {
    guard words.count == Rv64GuestSystemStateLayout.wordCount else { return false }
    for index in Rv64GuestSystemStateLayout.reservedBase..<Rv64GuestSystemStateLayout.wordCount {
      guard unsafe words[index] == 0 else { return false }
    }
    return rv64GuestVSStatusValid(unsafe words[Rv64GuestSystemStateLayout.vsstatus])
      && rv64GuestVSInterruptsValid(
        unsafe words[Rv64GuestSystemStateLayout.vsie],
        counterOverflowDelegated: capabilities.counterOverflowDelegated)
      && rv64GuestVSTVecValid(unsafe words[Rv64GuestSystemStateLayout.vstvec])
      && rv64GuestVSEPCValid(unsafe words[Rv64GuestSystemStateLayout.vsepc])
      && rv64GuestVSInterruptsValid(
        unsafe words[Rv64GuestSystemStateLayout.vsip],
        counterOverflowDelegated: capabilities.counterOverflowDelegated)
      && rv64GuestVSATPValid(
        unsafe words[Rv64GuestSystemStateLayout.vsatp], capabilities: capabilities)
  }

  /// Validate the value form of the transfer format.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: InlineArray<16, UInt64>, capabilities: Rv64GuestSystemCapabilities
  ) -> Bool {
    for index in Rv64GuestSystemStateLayout.reservedBase..<Rv64GuestSystemStateLayout.wordCount {
      guard words[index] == 0 else { return false }
    }
    return rv64GuestVSStatusValid(words[Rv64GuestSystemStateLayout.vsstatus])
      && rv64GuestVSInterruptsValid(
        words[Rv64GuestSystemStateLayout.vsie],
        counterOverflowDelegated: capabilities.counterOverflowDelegated)
      && rv64GuestVSTVecValid(words[Rv64GuestSystemStateLayout.vstvec])
      && rv64GuestVSEPCValid(words[Rv64GuestSystemStateLayout.vsepc])
      && rv64GuestVSInterruptsValid(
        words[Rv64GuestSystemStateLayout.vsip],
        counterOverflowDelegated: capabilities.counterOverflowDelegated)
      && rv64GuestVSATPValid(
        words[Rv64GuestSystemStateLayout.vsatp], capabilities: capabilities)
  }

  /// Copy the canonical sixteen words into caller-owned transfer storage.
  /// False for the wrong count; nothing is written in that case. The copy is
  /// bounded by the fixed format and never allocates.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == Rv64GuestSystemStateLayout.wordCount else { return false }
    for index in 0..<Rv64GuestSystemStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_guest_system_capture")
  @_semantics("tarwin.context.any")
  private func rvGuestSystemCapture(_ storage: UInt64)

  @_extern(c, "tarwin_rv64_guest_system_publish")
  @_semantics("tarwin.context.any")
  private func rvGuestSystemPublish(_ storage: UInt64)

  /// Capture the stopped vCPU's complete VS-system register set into one
  /// validated value. The assembly transfer writes all eleven architectural
  /// words and zeroes the reserved format words before this function applies
  /// the machine-shape boundary; malformed or noncanonical hardware evidence
  /// therefore produces nil rather than a publishable guest state.
  // Invariant: the caller of this `@unsafe` function vouches that it runs in
  // HS-mode on the hart whose VS CSRs belong to the stopped vCPU, that
  // interrupts are disabled or the vCPU cannot otherwise be entered during
  // the copy, and that the machine contract includes the hypervisor extension
  // and Sstc. The temporary inline array is contiguous storage of exactly the
  // transfer format and does not escape the call.
  @_semantics("tarwin.context.any")
  @unsafe public func captureRv64GuestSystemState(
    capabilities: Rv64GuestSystemCapabilities
  ) -> Rv64GuestSystemState? {
    var words = InlineArray<16, UInt64>(repeating: 0)
    withUnsafeMutableBytes(of: &words) { raw in
      guard let base = unsafe raw.baseAddress else { return }
      rvGuestSystemCapture(UInt64(UInt(bitPattern: base)))
    }
    return Rv64GuestSystemState(words: words, capabilities: capabilities)
  }

  /// Publish one already validated VS-system state to the stopped vCPU's
  /// register file. False performs no write. The reverse order installs timer
  /// and translation control before trap and interrupt state and finishes
  /// with `vsstatus`, so no intermediate state is presented as a complete
  /// guest context to a subsequent entry.
  // Invariant: as for capture, plus the caller vouches that the value came
  // from the same machine shape or from a migration admission that proved it
  // against these capabilities. The inline array passed to assembly is the
  // exact sixteen-word transfer image and does not escape the call.
  @_semantics("tarwin.context.any")
  @discardableResult
  @unsafe public func publishRv64GuestSystemState(
    _ state: Rv64GuestSystemState,
    capabilities: Rv64GuestSystemCapabilities
  ) -> Bool {
    guard Rv64GuestSystemState.valid(state.words, capabilities: capabilities)
    else { return false }
    var words = state.words
    withUnsafeBytes(of: &words) { raw in
      guard let base = unsafe raw.baseAddress else { return }
      rvGuestSystemPublish(UInt64(UInt(bitPattern: base)))
    }
    return true
  }
#endif

