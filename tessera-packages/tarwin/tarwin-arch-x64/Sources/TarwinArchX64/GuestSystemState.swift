/// Guest control, segmentation and extended system-register transfer state
/// of one stopped x64 vCPU.
///
/// x64 never runs guest system state in the host processor's own registers:
/// the architectural image lives in the VMCB or VMCS of the virtualization
/// composition, so capture and publication are field accesses of that
/// composition rather than assembly primitives of this package. What this
/// unit owns is the canonical transfer shape: every combination the
/// processor would refuse at the next entry is refused at admission, before
/// any migration byte reaches a live vCPU object.
///
/// The forty-five architectural words are exactly the architectural slots
/// of the section 23.3 system and extended register sets: control registers
/// and EFER, the descriptor-table state, the eight segmentation units in
/// VMCB descriptor form, the system-call MSRs, PAT, TSC_AUX, XCR0, CR2, the
/// four debug-address registers with DR6 and DR7, the time-stamp counter,
/// the architectural activity state and the event being delivered at the
/// stop. The paravirtual clock, steal-time and scheduling-clock words of
/// the extended set are hypervisor composition state and deliberately do
/// not appear here, as does nothing of the local APIC or the vector unit,
/// which are separate transfer units. Three trailing words are zero so the
/// format can grow without ambiguous trailing bytes: a writer that does not
/// own a future word leaves it zero and a reader refuses nonzero bytes it
/// cannot interpret.

/// Machine facts needed to decide whether a serialized x64 system state is
/// one the hosting virtual machine could contain.
///
/// These are composition facts, not global constants: guest physical width
/// is part of the virtual machine's configuration, the offerable CR4 bits
/// derive from the machine feature intersection, the XCR0 components are
/// what the vector unit contract offers, and TSC_AUX exists only when the
/// virtualization controls expose RDTSCP. Keeping them explicit prevents a
/// snapshot made for one machine shape from being normalized onto another.
public struct X64GuestSystemCapabilities: Equatable, Sendable {
  /// Guest physical address bits the virtual machine exposes. Bounds CR3 in
  /// the long-mode translation regime.
  public let guestPhysicalBits: UInt8
  /// CR4 bits a guest of this machine may set. VMXE and SMXE are never part
  /// of the guest contract: the kernel owns them.
  public let cr4Allowed: UInt64
  /// XCR0 components the machine's guests may enable, inside the x87, SSE,
  /// AVX and AVX-512 closure of the vector transfer contract.
  public let extendedStateComponents: UInt64
  /// Whether RDTSCP and therefore TSC_AUX exist for this machine's guests.
  public let rdtscp: Bool

  @_semantics("tarwin.context.any")
  public init?(
    guestPhysicalBits: UInt8, cr4Allowed: UInt64,
    extendedStateComponents: UInt64, rdtscp: Bool
  ) {
    // VMXE (13) and SMXE (14) are never offered through this contract, and
    // no CR4 bit above bit 31 exists.
    guard guestPhysicalBits >= 32, guestPhysicalBits <= 52,
      cr4Allowed & (1 << 13 | 1 << 14) == 0, cr4Allowed >> 32 == 0
    else { return nil }
    // The extended-state closure is the vector unit contract's: x87 always,
    // AVX only with SSE, the AVX-512 triple all or nothing and only over
    // AVX, and no component outside the offerable mask.
    guard extendedStateComponents & ~X64GuestVectorStateLayout.offerableComponents == 0,
      extendedStateComponents & 1 != 0,
      extendedStateComponents & 4 == 0 || extendedStateComponents & 2 != 0
    else { return nil }
    let avx512 = extendedStateComponents & 0xe0
    guard avx512 == 0 || (avx512 == 0xe0 && extendedStateComponents & 4 != 0)
    else { return nil }
    self.guestPhysicalBits = guestPhysicalBits
    self.cr4Allowed = cr4Allowed
    self.extendedStateComponents = extendedStateComponents
    self.rdtscp = rdtscp
  }
}

/// Word layout of the fixed x64 guest system-state transfer format.
///
/// Words zero through twenty-three are the architectural slots of the
/// section 23.3 system register set in their exact order: control state,
/// descriptor tables and the eight segmentation units as a descriptor word
/// (selector in bits 0...15, attributes in VMCB form in bits 16...31, limit
/// in bits 32...63) followed by a base word. Words twenty-four through
/// forty-four are the architectural slots of the extended set in their
/// exact order. The three trailing words are reserved zero.
public enum X64GuestSystemStateLayout {
  public static let cr0 = 0
  public static let cr3 = 1
  public static let cr4 = 2
  public static let efer = 3
  public static let gdtrBase = 4
  public static let gdtrLimit = 5
  public static let idtrBase = 6
  public static let idtrLimit = 7
  /// Index of the first segment unit. Unit `i` has its descriptor word at
  /// `segmentBase + 2 * i` and its base at `segmentBase + 2 * i + 1`.
  public static let segmentBase = 8
  public static let cs = 0, ds = 1, es = 2, fs = 3, gs = 4, ss = 5, tr = 6, ldtr = 7
  public static let segmentCount = 8
  public static let sysenterCs = 24
  public static let sysenterEsp = 25
  public static let sysenterEip = 26
  public static let star = 27
  public static let lstar = 28
  public static let cstar = 29
  public static let sfmask = 30
  public static let kernelGsBase = 31
  public static let pat = 32
  public static let tscAux = 33
  public static let xcr0 = 34
  public static let cr2 = 35
  public static let dr0 = 36
  public static let dr6 = 40
  public static let dr7 = 41
  public static let tsc = 42
  public static let activity = 43
  public static let event = 44
  public static let reservedBase = 45
  public static let wordCount = 48

  /// Activity word bits. Halted and waiting-for-startup are the
  /// architectural activity states of a stopped processor; the three
  /// blocking bits are the architectural interruptibility state VM entry
  /// restores exactly.
  public static let halted: UInt64 = 1
  public static let awaitingStartup: UInt64 = 2
  public static let blockedBySti: UInt64 = 4
  public static let blockedByMovSs: UInt64 = 8
  public static let nmiBlocked: UInt64 = 16
}

/// Whether a linear address is canonical in the guest contract. The x64
/// guest contract never presents five-level paging to a guest, so the
/// canonical form is the 48-bit one on every machine shape.
@_semantics("tarwin.context.any")
public func x64GuestLinearCanonical(_ address: UInt64) -> Bool {
  let top = address >> 47
  return top == 0 || top == 0x1ffff
}

/// Validate the control-register and EFER quadruple against the machine
/// shape. CR0's upper half is reserved, paging requires protection, and NW
/// without CD is an invalid cache mode. LMA is exactly LME with paging and
/// long mode requires PAE. In the long-mode regime CR3 is guest physical
/// evidence bounded by the machine width, with PCID bits only when PCIDE is
/// set; outside it CR3 is a 32-bit physical root and PCIDE cannot be set.
@_semantics("tarwin.context.any")
public func x64GuestControlStateValid(
  cr0: UInt64, cr3: UInt64, cr4: UInt64, efer: UInt64,
  capabilities: X64GuestSystemCapabilities
) -> Bool {
  let pe = cr0 & 1 != 0
  let pg = cr0 >> 31 & 1 != 0
  guard cr0 >> 32 == 0, !pg || pe, cr0 >> 29 & 1 == 0 || cr0 >> 30 & 1 != 0
  else { return false }
  guard cr4 & ~capabilities.cr4Allowed == 0 else { return false }
  // EFER: SCE, LME, LMA and NXE only.
  let lme = efer >> 8 & 1 != 0
  let lma = efer >> 10 & 1 != 0
  guard efer & ~(1 | 1 << 8 | 1 << 10 | 1 << 11) == 0, lma == (lme && pg),
    !lma || cr4 >> 5 & 1 != 0
  else { return false }
  if lma {
    guard cr3 >> UInt64(capabilities.guestPhysicalBits) == 0 else { return false }
    // Without PCIDE the PCID half of CR3 cannot carry state; bits 3 and 4
    // are the page-table cache controls and remain architectural.
    if cr4 >> 17 & 1 == 0 && cr3 & 0xfe7 != 0 { return false }
  } else {
    guard cr3 >> 32 == 0, cr4 >> 17 & 1 == 0 else { return false }
  }
  return true
}

/// Validate one segmentation unit's descriptor word and base. The
/// attributes are in VMCB form: type in bits 0...3, S at 4, DPL at 5...6,
/// present at 7, available at 8, long at 9, default at 10 and granularity
/// at 11, with bits 12...15 zero. In the long-mode regime every base is a
/// canonical linear address; outside it every base is 32 bits.
@_semantics("tarwin.context.any")
public func x64GuestSegmentValid(
  segment: Int, descriptorWord: UInt64, base: UInt64, longMode: Bool
) -> Bool {
  guard segment >= 0, segment < X64GuestSystemStateLayout.segmentCount else { return false }
  let attributes = descriptorWord >> 16 & 0xffff
  let present = attributes >> 7 & 1 != 0
  guard attributes >> 12 == 0 else { return false }
  if longMode {
    guard x64GuestLinearCanonical(base) else { return false }
  } else {
    guard base >> 32 == 0 else { return false }
  }
  switch segment {
  case X64GuestSystemStateLayout.cs:
    // Present code segment; 64-bit code is never also default-32.
    guard present, attributes & 0x18 == 0x18 else { return false }
    if attributes >> 9 & 1 != 0 {
      guard longMode, attributes >> 10 & 1 == 0 else { return false }
    }
  case X64GuestSystemStateLayout.tr:
    // A busy TSS: 16-bit only outside long mode.
    let type = attributes & 0x1f
    guard present, type == 0xb || (!longMode && type == 3) else { return false }
  case X64GuestSystemStateLayout.ldtr:
    if present { guard attributes & 0x1f == 2 else { return false } }
  default:
    // Data, or readable code, when usable.
    if present {
      guard attributes >> 4 & 1 != 0, attributes & 0xa != 0x8 else { return false }
    }
  }
  return true
}

/// Validate the complete segmentation image's privilege coherence. CPL
/// lives in SS.DPL; real mode runs at zero, and the code segment's DPL
/// matches for non-conforming code.
@_semantics("tarwin.context.any")
public func x64GuestSegmentPrivilegeValid(
  csDescriptorWord: UInt64, ssDescriptorWord: UInt64, protectedMode: Bool
) -> Bool {
  let ssDpl = ssDescriptorWord >> 21 & 3
  let csAttributes = csDescriptorWord >> 16
  if !protectedMode && ssDpl != 0 { return false }
  if protectedMode && csAttributes & 4 == 0 && csAttributes >> 5 & 3 != ssDpl {
    return false
  }
  return true
}

/// Validate one XCR0 image against the offered component closure. x87 is
/// architectural and always set, AVX requires SSE, and the AVX-512 triple
/// is all or nothing over AVX.
@_semantics("tarwin.context.any")
public func x64GuestExtendedControlValid(
  _ value: UInt64, components: UInt64
) -> Bool {
  let avx512 = value & 0xe0
  return value & 1 != 0 && value & ~components == 0 && (value & 4 == 0 || value & 2 != 0)
    && (avx512 == 0 || (avx512 == 0xe0 && value & 4 != 0))
}

/// Validate one XCR0 image against the machine capabilities' offered
/// component closure.
@_semantics("tarwin.context.any")
public func x64GuestExtendedControlValid(
  _ value: UInt64, capabilities: X64GuestSystemCapabilities
) -> Bool {
  x64GuestExtendedControlValid(
    value, components: capabilities.extendedStateComponents)
}

/// Validate one PAT image: every one of the eight entries is a defined
/// architectural memory type. Encodings two and three are unallocated.
@_semantics("tarwin.context.any")
public func x64GuestPATValid(_ value: UInt64) -> Bool {
  for entry in 0..<8 {
    let type = value >> UInt64(8 * entry) & 0xff
    guard type < 8, type != 2, type != 3 else { return false }
  }
  return true
}

/// Validate the DR6 and DR7 images. The upper halves and the always-clear
/// bits are zero and the always-set bits are set. DR7.GD (bit 13) is
/// architectural debug-register-access detection state and restores
/// exactly; RTM (bit 11) is outside the admitted x64 feature closure, and
/// bits 12, 14 and 15 are reserved.
@_semantics("tarwin.context.any")
public func x64GuestDebugControlValid(dr6: UInt64, dr7: UInt64) -> Bool {
  dr6 >> 32 == 0 && dr6 & 0x1000 == 0 && dr6 & 0xffff_0ff0 == 0xffff_0ff0
    && dr7 >> 32 == 0 && dr7 & 0xd800 == 0 && dr7 & 0x400 != 0
}

/// Validate one event word as a delivery VM entry accepts: zero for none,
/// or the interruption-information word (vector, type, error-code flag, bit
/// 31 valid) with the error code or instruction length in the high half.
@_semantics("tarwin.context.any")
public func x64GuestEventValid(_ word: UInt64) -> Bool {
  if word == 0 { return true }
  let info = word & 0xffff_ffff
  let high = word >> 32
  let vector = info & 0xff
  let type = info >> 8 & 7
  let hasCode = info >> 11 & 1 != 0
  guard info >> 31 == 1, info & 0x7fff_f000 == 0 else { return false }
  switch type {
  case 0:
    // External interrupt.
    return vector >= 16 && !hasCode && high == 0
  case 2:
    // NMI.
    return vector == 2 && !hasCode && high == 0
  case 3:
    // Hardware exception.
    guard vector < 32, vector != 2 else { return false }
    let carries = vector == 8 || (10...14).contains(vector) || vector == 17 || vector == 21
    return hasCode == carries && (hasCode ? high >> 16 == 0 : high == 0)
  case 4:
    // INT n: the high half is the instruction's length.
    return !hasCode && (1...15).contains(high)
  case 5:
    // INT1, privileged software exception.
    return vector == 1 && !hasCode && (1...15).contains(high)
  case 6:
    // INT3 or INTO.
    return (vector == 3 || vector == 4) && !hasCode && (1...15).contains(high)
  default:
    return false
  }
}

/// Validate the architectural activity word. Only the five defined bits
/// exist; a processor cannot be both halted and waiting for a startup
/// message, the two blocking bits of one sequence cannot disagree, and
/// nothing is being delivered to, or blocked on, a processor that is not
/// executing.
@_semantics("tarwin.context.any")
public func x64GuestActivityValid(_ activity: UInt64, event: UInt64) -> Bool {
  typealias L = X64GuestSystemStateLayout
  guard activity >> 5 == 0,
    activity & (L.halted | L.awaitingStartup) != L.halted | L.awaitingStartup,
    activity & (L.blockedBySti | L.blockedByMovSs) != L.blockedBySti | L.blockedByMovSs
  else { return false }
  if activity & (L.halted | L.awaitingStartup) != 0 {
    guard activity & (L.blockedBySti | L.blockedByMovSs) == 0, event == 0
    else { return false }
  }
  return true
}

/// Copy-validated, fixed-width control, segmentation and extended
/// system-register state of one stopped x64 vCPU.
///
/// This is not the hypervisor's policy state: the VMCB or VMCS ownership,
/// the control fields, APIC virtualization, the paravirtual clock and every
/// scheduling word remain machine/run-path composition. It is the complete
/// per-vCPU architectural system image a snapshot or migration must
/// preserve while those policies remain fixed. Mutation is
/// admission-controlled: invalid candidate input is refused before the
/// first live vCPU object is entered.
public struct X64GuestSystemState: Equatable, Sendable {
  /// Exact words in `X64GuestSystemStateLayout` order.
  public let words: InlineArray<48, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<X64GuestSystemStateLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  /// The architectural reset state shared with the section 23.3 register
  /// contract: real mode at the reset code segment, no paging, the defined
  /// reset PAT, XCR0 holding x87 only, and the architectural DR6/DR7
  /// reset values. The time-stamp counter of a newly constructed vCPU reads
  /// zero.
  @_semantics("tarwin.context.any")
  public init() {
    var words = InlineArray<48, UInt64>(repeating: 0)
    typealias L = X64GuestSystemStateLayout
    words[L.cr0] = 0x6000_0010  // CD, NW, ET
    words[L.gdtrLimit] = 0xffff
    words[L.idtrLimit] = 0xffff
    func descriptor(_ selector: UInt64, _ attributes: UInt64) -> UInt64 {
      selector | attributes << 16 | 0xffff << 32
    }
    words[L.segmentBase] = descriptor(0xf000, 0x9b)
    words[L.segmentBase + 1] = 0xffff_0000
    for segment in 1...5 {
      words[L.segmentBase + segment * 2] = descriptor(0, 0x93)
    }
    words[L.segmentBase + L.tr * 2] = descriptor(0, 0x8b)
    words[L.segmentBase + L.ldtr * 2] = descriptor(0, 0x82)
    words[L.pat] = 0x0007_0406_0007_0406
    words[L.xcr0] = 1
    words[L.dr6] = 0xffff_0ff0
    words[L.dr7] = 0x400
    self.words = words
  }

  /// Validate and copy one complete candidate state.
  @_semantics("tarwin.context.any")
  public init?(
    words candidate: InlineArray<48, UInt64>,
    capabilities: X64GuestSystemCapabilities
  ) {
    guard Self.valid(candidate, capabilities: capabilities) else { return nil }
    words = candidate
  }

  /// Validate a fixed forty-eight-word buffer in transfer order. This is
  /// the boundary a register-set implementation calls before pinning or
  /// publishing user input, so malformed state is refused before any live
  /// vCPU object is entered.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: UnsafeBufferPointer<UInt64>,
    capabilities: X64GuestSystemCapabilities
  ) -> Bool {
    guard words.count == X64GuestSystemStateLayout.wordCount else { return false }
    typealias L = X64GuestSystemStateLayout
    let cr0 = unsafe words[L.cr0]
    let cr4 = unsafe words[L.cr4]
    let efer = unsafe words[L.efer]
    guard x64GuestControlStateValid(
      cr0: cr0, cr3: unsafe words[L.cr3], cr4: cr4, efer: efer,
      capabilities: capabilities)
    else { return false }
    guard x64GuestLinearCanonical(unsafe words[L.gdtrBase]),
      unsafe words[L.gdtrLimit] <= 0xffff,
      x64GuestLinearCanonical(unsafe words[L.idtrBase]),
      unsafe words[L.idtrLimit] <= 0xffff
    else { return false }
    let longMode = efer >> 10 & 1 != 0
    for segment in 0..<L.segmentCount {
      guard x64GuestSegmentValid(
        segment: segment,
        descriptorWord: unsafe words[L.segmentBase + segment * 2],
        base: unsafe words[L.segmentBase + segment * 2 + 1],
        longMode: longMode)
      else { return false }
    }
    guard x64GuestSegmentPrivilegeValid(
      csDescriptorWord: unsafe words[L.segmentBase + L.cs * 2],
      ssDescriptorWord: unsafe words[L.segmentBase + L.ss * 2],
      protectedMode: cr0 & 1 != 0)
    else { return false }

    guard unsafe words[L.sysenterCs] >> 32 == 0,
      x64GuestLinearCanonical(unsafe words[L.sysenterEsp]),
      x64GuestLinearCanonical(unsafe words[L.sysenterEip]),
      x64GuestLinearCanonical(unsafe words[L.lstar]),
      x64GuestLinearCanonical(unsafe words[L.cstar]),
      unsafe words[L.sfmask] >> 32 == 0,
      x64GuestLinearCanonical(unsafe words[L.kernelGsBase])
    else { return false }
    if capabilities.rdtscp {
      guard unsafe words[L.tscAux] >> 32 == 0 else { return false }
    } else {
      guard unsafe words[L.tscAux] == 0 else { return false }
    }
    let xcr0 = unsafe words[L.xcr0]
    guard xcr0 == 1 || x64GuestExtendedControlValid(xcr0, capabilities: capabilities),
      x64GuestLinearCanonical(unsafe words[L.cr2]),
      x64GuestPATValid(unsafe words[L.pat])
    else { return false }
    for index in 0..<4 {
      guard x64GuestLinearCanonical(unsafe words[L.dr0 + index]) else { return false }
    }
    guard x64GuestDebugControlValid(dr6: unsafe words[L.dr6], dr7: unsafe words[L.dr7])
    else { return false }
    let event = unsafe words[L.event]
    guard x64GuestActivityValid(unsafe words[L.activity], event: event),
      x64GuestEventValid(event)
    else { return false }
    for index in L.reservedBase..<L.wordCount {
      guard unsafe words[index] == 0 else { return false }
    }
    return true
  }

  /// Validate the value form of the transfer format.
  @_semantics("tarwin.context.any")
  public static func valid(
    _ words: InlineArray<48, UInt64>, capabilities: X64GuestSystemCapabilities
  ) -> Bool {
    typealias L = X64GuestSystemStateLayout
    let cr0 = words[L.cr0]
    let cr4 = words[L.cr4]
    let efer = words[L.efer]
    guard x64GuestControlStateValid(
      cr0: cr0, cr3: words[L.cr3], cr4: cr4, efer: efer, capabilities: capabilities)
    else { return false }
    guard x64GuestLinearCanonical(words[L.gdtrBase]), words[L.gdtrLimit] <= 0xffff,
      x64GuestLinearCanonical(words[L.idtrBase]), words[L.idtrLimit] <= 0xffff
    else { return false }
    let longMode = efer >> 10 & 1 != 0
    for segment in 0..<L.segmentCount {
      guard x64GuestSegmentValid(
        segment: segment,
        descriptorWord: words[L.segmentBase + segment * 2],
        base: words[L.segmentBase + segment * 2 + 1],
        longMode: longMode)
      else { return false }
    }
    guard x64GuestSegmentPrivilegeValid(
      csDescriptorWord: words[L.segmentBase + L.cs * 2],
      ssDescriptorWord: words[L.segmentBase + L.ss * 2],
      protectedMode: cr0 & 1 != 0)
    else { return false }

    guard words[L.sysenterCs] >> 32 == 0,
      x64GuestLinearCanonical(words[L.sysenterEsp]),
      x64GuestLinearCanonical(words[L.sysenterEip]),
      x64GuestLinearCanonical(words[L.lstar]),
      x64GuestLinearCanonical(words[L.cstar]),
      words[L.sfmask] >> 32 == 0,
      x64GuestLinearCanonical(words[L.kernelGsBase])
    else { return false }
    if capabilities.rdtscp {
      guard words[L.tscAux] >> 32 == 0 else { return false }
    } else {
      guard words[L.tscAux] == 0 else { return false }
    }
    let xcr0 = words[L.xcr0]
    guard xcr0 == 1 || x64GuestExtendedControlValid(xcr0, capabilities: capabilities),
      x64GuestLinearCanonical(words[L.cr2]),
      x64GuestPATValid(words[L.pat])
    else { return false }
    for index in 0..<4 {
      guard x64GuestLinearCanonical(words[L.dr0 + index]) else { return false }
    }
    guard x64GuestDebugControlValid(dr6: words[L.dr6], dr7: words[L.dr7])
    else { return false }
    let event = words[L.event]
    guard x64GuestActivityValid(words[L.activity], event: event),
      x64GuestEventValid(event)
    else { return false }
    for index in L.reservedBase..<L.wordCount {
      guard words[index] == 0 else { return false }
    }
    return true
  }

  /// Copy the canonical forty-eight words into caller-owned transfer
  /// storage. False for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == X64GuestSystemStateLayout.wordCount else { return false }
    for index in 0..<X64GuestSystemStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}
