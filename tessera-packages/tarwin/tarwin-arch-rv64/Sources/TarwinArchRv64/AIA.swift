/// RISC-V Advanced Interrupt Architecture encodings used by Tarwin. These
/// are exact register and message constructors; firmware discovery, MMIO
/// serialization, interrupt-object ownership and hart routing policy remain
/// composition work.
public enum RvIMSIC {
  public static let minimumArchitecturalIdentities: UInt32 = 63
  public static let maximumIdentity: UInt32 = 2047

  public static let deliverySelect: UInt32 = 0x70
  public static let thresholdSelect: UInt32 = 0x72
  public static let pendingSelectBase: UInt32 = 0x80
  public static let enableSelectBase: UInt32 = 0xc0

  public static let deliveryDisable: UInt32 = 0
  public static let deliveryEnable: UInt32 = 1
  public static let thresholdDisable: UInt32 = 1
  public static let thresholdEnable: UInt32 = 0

  @_semantics("tarwin.context.any")
  public static func identityValid(_ identity: UInt32) -> Bool {
    identity > 0 && identity <= maximumIdentity
  }

  /// The EIP and EIE arrays are numbered in 32-bit units, but a supervisor
  /// with XLEN 64 sees only the even-numbered registers, each 64 bits wide
  /// and covering two units; selecting an odd-numbered one raises an
  /// illegal-instruction exception. Identity `n` is therefore bit `n % 64` of
  /// the register at `base + 2 * (n / 64)`.
  @_semantics("tarwin.context.any")
  public static func pendingSelect(for identity: UInt32) -> UInt32? {
    guard identityValid(identity) else { return nil }
    return pendingSelectBase + 2 * (identity / 64)
  }

  @_semantics("tarwin.context.any")
  public static func enableSelect(for identity: UInt32) -> UInt32? {
    guard identityValid(identity) else { return nil }
    return enableSelectBase + 2 * (identity / 64)
  }

  @_semantics("tarwin.context.any")
  public static func bit(for identity: UInt32) -> UInt64? {
    guard identityValid(identity) else { return nil }
    return UInt64(1) << UInt64(identity & 63)
  }

  /// Whether a number names an indirect register that exists for a 64-bit
  /// supervisor in the maximum 2,047-identity file. Implemented-file limits
  /// are firmware facts supplied by the composition; unimplemented bits read
  /// as zero.
  @_semantics("tarwin.context.any")
  public static func indirectSelectValid(_ select: UInt32) -> Bool {
    select == deliverySelect || select == thresholdSelect
      || ((pendingSelectBase...pendingSelectBase + 63).contains(select) && select & 1 == 0)
      || ((enableSelectBase...enableSelectBase + 63).contains(select) && select & 1 == 0)
  }

  /// Write-data for an MSI produced by a device or by software retriggering a
  /// vector. Identity zero is architecturally absent and never a valid MSI.
  @_semantics("tarwin.context.any")
  public static func message(identity: UInt32) -> UInt32? {
    identityValid(identity) ? identity : nil
  }

  /// Decode the supervisor TOPEI CSR. A zero value means no interrupt. A
  /// nonzero architectural value duplicates the external interrupt identity
  /// in bits 26:16 and the priority bits 10:0, with every other bit zero.
  /// The duplicate is not redundant validation input: it is the architectural
  /// claim format shared with APLIC direct mode. A mismatch or nonzero
  /// reserved bit is malformed interrupt-controller evidence, never an
  /// interrupt identity the kernel may dispatch.
  @_semantics("tarwin.context.any")
  public static func topeiIdentity(_ rawValue: UInt64) -> UInt32? {
    guard rawValue != 0 else { return nil }
    let identity = UInt32((rawValue >> 16) & 0x7ff)
    let priority = UInt32(rawValue & 0x7ff)
    let architecturalBits = (UInt64(0x7ff) << 16) | UInt64(0x7ff)
    guard identityValid(identity), priority == identity,
      rawValue & ~architecturalBits == 0
    else { return nil }
    return identity
  }

  /// Encode the architectural nonzero TOPEI value for `identity`. This is
  /// the exact inverse of `topeiIdentity` for an implemented identity: the
  /// IMSIC has no independent priority, so the architecture repeats the
  /// identity in the priority field. Firmware models, fault-injection tests
  /// and machine evidence generators use this instead of open-coding the bit
  /// positions.
  @_semantics("tarwin.context.any")
  public static func topeiValue(identity: UInt32) -> UInt64? {
    guard identityValid(identity) else { return nil }
    return (UInt64(identity) << 16) | UInt64(identity)
  }

  /// Construct an IMSIC interrupt-file target address from the platform's
  /// address-layout facts. The layout is the AIA MSI target scheme: guest
  /// index at bit 12, hart index above it, and group index at the supplied
  /// absolute group shift. `base` must already have every index field zero;
  /// this function never masks away overlapping platform facts.
  @_semantics("tarwin.context.any")
  public static func interruptFileAddress(
    base: UInt64,
    guestIndexBits: UInt8,
    hartIndexBits: UInt8,
    groupIndexBits: UInt8,
    groupIndexShift: UInt8,
    hartIndex: UInt32,
    guestIndex: UInt32 = 0,
    groupIndex: UInt32 = 0
  ) -> UInt64? {
    // Firmware supplies these widths and shifts. Widen before adding them:
    // malicious or malformed facts must be refused, never overflow the UInt8
    // arithmetic of the validator itself.
    let firstGroupBit = UInt16(12) + UInt16(guestIndexBits) + UInt16(hartIndexBits)
    let groupEnd = UInt16(groupIndexShift) + UInt16(groupIndexBits)
    guard base != 0, base & 4095 == 0,
      guestIndexBits <= 12, hartIndexBits <= 16, groupIndexBits <= 16,
      UInt16(groupIndexShift) >= firstGroupBit,
      groupEnd <= 56,
      hartIndexBits == 0 || hartIndex < UInt32(1) << hartIndexBits,
      guestIndexBits == 0 || guestIndex < UInt32(1) << guestIndexBits,
      groupIndexBits == 0 || groupIndex < UInt32(1) << groupIndexBits,
      guestIndexBits != 0 || guestIndex == 0,
      hartIndexBits != 0 || hartIndex == 0,
      groupIndexBits != 0 || groupIndex == 0
    else { return nil }
    let guestMask = ((UInt64(1) << guestIndexBits) - 1) << 12
    let hartShift = 12 + UInt64(guestIndexBits)
    let hartMask = ((UInt64(1) << hartIndexBits) - 1) << hartShift
    let groupMask = ((UInt64(1) << groupIndexBits) - 1) << groupIndexShift
    guard base & (guestMask | hartMask | groupMask) == 0 else { return nil }
    return base
      | (UInt64(guestIndex) << 12)
      | (UInt64(hartIndex) << hartShift)
      | (UInt64(groupIndex) << groupIndexShift)
  }
}

public enum RvAPLICRegister {
  public static let domainConfig: UInt32 = 0x0000
  public static let sourceConfigBase: UInt32 = 0x0004
  public static let supervisorMSIConfig: UInt32 = 0x1bc8
  public static let supervisorMSIConfigHigh: UInt32 = 0x1bcc
  public static let setIPBase: UInt32 = 0x1c00
  public static let setIPNumber: UInt32 = 0x1cdc
  public static let clearIPBase: UInt32 = 0x1d00
  public static let clearIPNumber: UInt32 = 0x1ddc
  public static let setIEBase: UInt32 = 0x1e00
  public static let setIENumber: UInt32 = 0x1edc
  public static let clearIEBase: UInt32 = 0x1f00
  public static let clearIENumber: UInt32 = 0x1fdc
  public static let setIPNumberLE: UInt32 = 0x2000
  public static let setIPNumberBE: UInt32 = 0x2004
  public static let generateMSI: UInt32 = 0x3000
  public static let targetBase: UInt32 = 0x3004
  public static let interruptControlBase: UInt32 = 0x4000
  public static let interruptControlSize: UInt32 = 32

  @_semantics("tarwin.context.any")
  public static func sourceConfigOffset(source: UInt32, sources: UInt32) -> UInt32? {
    guard source > 0, source <= sources, sources <= 1023 else { return nil }
    return sourceConfigBase + (source - 1) * 4
  }

  @_semantics("tarwin.context.any")
  public static func targetOffset(source: UInt32, sources: UInt32) -> UInt32? {
    guard source > 0, source <= sources, sources <= 1023 else { return nil }
    return targetBase + (source - 1) * 4
  }

  @_semantics("tarwin.context.any")
  public static func indexedOffset(base: UInt32, source: UInt32, sources: UInt32) -> (offset: UInt32, mask: UInt32)? {
    guard source > 0, source <= sources, sources <= 1023 else { return nil }
    return (base + (source / 32) * 4, UInt32(1) << (source & 31))
  }
}

public enum RvAPLICSourceMode: UInt32, Sendable {
  case inactive = 0
  case detached = 1
  case edgeRising = 4
  case edgeFalling = 5
  case levelHigh = 6
  case levelLow = 7
}

public enum RvAPLICDomainConfig {
  public static let readOnly: UInt32 = 0x8000_0000
  public static let interruptEnable: UInt32 = 1 << 8
  public static let msiDelivery: UInt32 = 1 << 2
  public static let bigEndian: UInt32 = 1

  @_semantics("tarwin.context.any")
  public static func value(enable: Bool, msiDelivery: Bool, bigEndian: Bool = false) -> UInt32 {
    (enable ? interruptEnable : 0)
      | (msiDelivery ? self.msiDelivery : 0)
      | (bigEndian ? self.bigEndian : 0)
  }
}

/// Encode one non-delegated sourcecfg word. Bits 2:0 are the source mode and
/// every other low bit is zero; the delegation bit is clear by construction.
@_semantics("tarwin.context.any")
public func rvAPLICSourceConfig(mode: RvAPLICSourceMode) -> UInt32 {
  mode.rawValue
}

/// Encode one delegated sourcecfg word. When bit 10 is set, bits 9:0 are
/// exactly the child-domain index: no source-mode bits participate in that
/// form. The index is the zero-based position in the parent domain's fixed
/// child mapping; the ten-bit field admits indices 0 through 1,023.
@_semantics("tarwin.context.any")
public func rvAPLICDelegatedSourceConfig(childIndex: UInt16) -> UInt32? {
  guard childIndex < 1024 else { return nil }
  return (1 << 10) | UInt32(childIndex)
}

/// The extempore-MSI register used to synchronise a hart with earlier MSIs
/// an APLIC has sent. Bit 12 is the read-only Busy bit; Hart Index is in bits
/// 31:18 and EIID in bits 10:0 exactly as in an MSI-mode target register.
///
/// The architecture's synchronization identity is dedicated to this use. Its
/// interrupt-file pending bit is cleared first, the domain's genmsi lock is
/// held across the write and the Busy poll, and the identity's pending bit is
/// then polled until set. When that final bit is visible, every earlier MSI
/// from the same APLIC to the same hart is visible at the hart's IMSIC. The
/// lock and the choice of the reserved identity belong to the composition;
/// this type supplies the exact register encoding and decode.
public enum RvAPLICGenerateMSI {
  public static let busy: UInt32 = 1 << 12

  /// Construct one genmsi command. Identity zero cannot name an interrupt in
  /// an IMSIC file, so it is not admitted even though the EIID field can
  /// physically hold it.
  @_semantics("tarwin.context.any")
  public static func value(hartIndex: UInt32, identity: UInt32) -> UInt32? {
    guard hartIndex < 1 << 14, RvIMSIC.identityValid(identity) else { return nil }
    return (hartIndex << 18) | identity
  }

  @_semantics("tarwin.context.any")
  public static func isBusy(_ registerValue: UInt32) -> Bool {
    registerValue & busy != 0
  }

  /// The destination hart carried by a genmsi read or write value.
  @_semantics("tarwin.context.any")
  public static func hartIndex(of registerValue: UInt32) -> UInt32 {
    registerValue >> 18
  }

  /// The EIID carried by a genmsi read or write value, or nil for identity
  /// zero, which cannot name a pending bit in an IMSIC file.
  @_semantics("tarwin.context.any")
  public static func identity(of registerValue: UInt32) -> UInt32? {
    let identity = registerValue & 0x7ff
    return RvIMSIC.identityValid(identity) ? identity : nil
  }
}

/// MSI-mode target: hart index in bits 31:18, guest index in bits 17:12 and
/// the external interrupt identity in bits 10:0. Guest file zero is the
/// supervisor file, which is the only file Tarwin uses for host drivers.
@_semantics("tarwin.context.any")
public func rvAPLICMSITarget(hartIndex: UInt32, guestIndex: UInt32 = 0, identity: UInt32) -> UInt32? {
  guard hartIndex < 1 << 14, guestIndex < 1 << 6, RvIMSIC.identityValid(identity)
  else { return nil }
  return (hartIndex << 18) | (guestIndex << 12) | identity
}

/// Direct-mode target: hart index in bits 31:18 and a nonzero 8-bit priority
/// in bits 7:0. Direct mode is useful only in early diagnostics; device MSI
/// delivery through IMSIC is Tarwin's production form.
@_semantics("tarwin.context.any")
public func rvAPLICDirectTarget(hartIndex: UInt32, priority: UInt8) -> UInt32? {
  guard hartIndex < 1 << 14, priority != 0 else { return nil }
  return (hartIndex << 18) | UInt32(priority)
}

/// APLIC MSI-address configuration written to smsiaddrcfg/smsiaddrcfgh. The
/// input is the base page-number of the supervisor MSI target region plus the
/// platform's hart/group index widths and shifts exactly as firmware reports
/// them. The lock bit is never set by construction.
public struct RvAPLICMSIAddressConfiguration: Equatable, Sendable {
  public let low: UInt32
  public let high: UInt32

  @_semantics("tarwin.context.any")
  public init?(
    basePPN: UInt64,
    lowHartIndexWidth: UInt8,
    lowHartIndexShift: UInt8,
    highHartIndexWidth: UInt8,
    highHartIndexShift: UInt8
  ) {
    guard basePPN < 1 << 44,
      lowHartIndexWidth <= 15, lowHartIndexShift <= 7,
      highHartIndexWidth <= 7, highHartIndexShift <= 31
    else { return nil }
    low = UInt32(truncatingIfNeeded: basePPN)
    high = UInt32(truncatingIfNeeded: basePPN >> 32) & 0xfff
      | UInt32(highHartIndexShift) << 24
      | UInt32(lowHartIndexShift) << 20
      | UInt32(highHartIndexWidth) << 16
      | UInt32(lowHartIndexWidth) << 12
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_imsic_read") private func imsicIndirectRead(_ select: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_imsic_write") private func imsicIndirectWrite(_ select: UInt64, _ value: UInt64)

  /// Read one IMSIC indirect register on the current hart. The caller owns
  /// local interrupt exclusion because `siselect`/`sireg` are a per-hart
  /// two-register window, not one atomic indirect access.
  @_semantics("tarwin.context.any")
  public func rvIMSICReadIndirect(select: UInt32) -> UInt64? {
    guard RvIMSIC.indirectSelectValid(select) else { return nil }
    return imsicIndirectRead(UInt64(select))
  }

  /// Write one IMSIC indirect register on the current hart, preserving the
  /// caller's original `siselect` value through the assembly primitive.
  @_semantics("tarwin.context.any")
  public func rvIMSICWriteIndirect(select: UInt32, value: UInt64) -> Bool {
    guard RvIMSIC.indirectSelectValid(select) else { return false }
    imsicIndirectWrite(UInt64(select), value)
    return true
  }

  /// Enable or disable delivery from the current supervisor interrupt file.
  @_semantics("tarwin.context.any")
  public func rvIMSICSetDeliveryEnabled(_ enabled: Bool) {
    _ = rvIMSICWriteIndirect(
      select: RvIMSIC.deliverySelect,
      value: UInt64(enabled ? RvIMSIC.deliveryEnable : RvIMSIC.deliveryDisable))
  }

  /// Enable or disable the current file's interrupt-priority threshold.
  @_semantics("tarwin.context.any")
  public func rvIMSICSetThresholdEnabled(_ enabled: Bool) {
    _ = rvIMSICWriteIndirect(
      select: RvIMSIC.thresholdSelect,
      value: UInt64(enabled ? RvIMSIC.thresholdEnable : RvIMSIC.thresholdDisable))
  }

  /// Set or clear one implemented enable bit. This helper deliberately does
  /// not hide the read-modify-write race discipline: composition must already
  /// exclude interrupt handlers and other indirect-window users on this hart.
  @_semantics("tarwin.context.any")
  public func rvIMSICSetIdentityEnabled(_ identity: UInt32, enabled: Bool) -> Bool {
    guard let select = RvIMSIC.enableSelect(for: identity),
      let bit = RvIMSIC.bit(for: identity),
      let old = rvIMSICReadIndirect(select: select)
    else { return false }
    let new = enabled ? old | bit : old & ~bit
    return rvIMSICWriteIndirect(select: select, value: new)
  }
#endif
