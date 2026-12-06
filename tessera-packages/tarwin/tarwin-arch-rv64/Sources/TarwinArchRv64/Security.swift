/// RVA23/Svpbmt/Sstc CSR and feature constants used by composition. Values
/// are architectural encodings; the hardware-enable sequence remains assembly
/// and boot-composition work.
public enum Rv64SStatus {
  public static let sie: UInt64 = 1 << 1
  public static let spie: UInt64 = 1 << 5
  public static let spp: UInt64 = 1 << 8
  /// VS is the vector-extension status field, exactly analogous to FS.
  /// It is not a virtualization-mode field: hypervisor virtualization state
  /// lives in hstatus, never in sstatus bits 10...9.
  public static let vectorMask: UInt64 = 3 << 9
  public static let vectorOff: UInt64 = 0
  public static let vectorInitial: UInt64 = 1 << 9
  public static let vectorClean: UInt64 = 2 << 9
  public static let vectorDirty: UInt64 = 3 << 9
  public static let fsMask: UInt64 = 3 << 13
  public static let fsOff: UInt64 = 0
  public static let fsInitial: UInt64 = 1 << 13
  public static let fsClean: UInt64 = 2 << 13
  public static let fsDirty: UInt64 = 3 << 13
  public static let xsMask: UInt64 = 3 << 15
  public static let sum: UInt64 = 1 << 18
  public static let mxr: UInt64 = 1 << 19
  /// Zicfilp expected-landing-pad state recorded in sstatus. A trap return
  /// restores this state, so native-probe recovery clears a stale expectation
  /// belonging to the trapping instruction stream before resuming the fixed
  /// recovery pad.
  public static let spelp: UInt64 = 1 << 23
  public static let uxl32: UInt64 = 1 << 32
  public static let uxl64: UInt64 = 2 << 32
}

/// satp mode field and Sv48 encoding helpers.
public enum Rv64Satp {
  public static let modeBare: UInt64 = 0
  public static let modeSv39: UInt64 = 8
  public static let modeSv48: UInt64 = 9
  public static let modeSv57: UInt64 = 10
  public static let asidMask: UInt64 = 0xffff

  /// The satp PPN field is 44 bits of page number, so a page-aligned root
  /// may occupy the architectural 56-bit physical-address space. The mode
  /// itself does not narrow the PPN encoding.
  @_semantics("tarwin.context.any")
  public static func sv48(rootPhysical: UInt64, asid: UInt16) -> UInt64? {
    guard rootPhysical != 0, rootPhysical & 4095 == 0, rootPhysical < UInt64(1) << 56
    else { return nil }
    return (modeSv48 << 60) | (UInt64(asid) << 44) | (rootPhysical >> 12)
  }

  @_semantics("tarwin.context.any")
  public static func sv57(rootPhysical: UInt64, asid: UInt16) -> UInt64? {
    guard rootPhysical != 0, rootPhysical & 4095 == 0, rootPhysical < UInt64(1) << 56
    else { return nil }
    return (modeSv57 << 60) | (UInt64(asid) << 44) | (rootPhysical >> 12)
  }
}

/// Zicfiss/Zicfilp are mandatory. There is no valid optional fallback; these
/// predicates validate only topology inputs before machine-specific enablement.
@_semantics("tarwin.context.any")
public func rvUserShadowStackBytes(stackBytes: UInt64) -> UInt64? {
  guard stackBytes >= 4096, stackBytes <= UInt64(1) << 47 else { return nil }
  let minimum = max(UInt64(16_384), stackBytes / 8)
  let remainder = minimum & 4095
  return remainder == 0 ? minimum : minimum + 4096 - remainder
}

/// An LPAD immediate is the architectural 20-bit landing-pad label. Tarwin
/// kernel exported primitive entries use label zero; nonzero labels are user
/// ABI work. The Zicfilp encoding is the otherwise nonsensical AUIPC form
/// with destination x0: bits 31...12 carry the label, bits 11...7 are zero
/// and bits 6...0 are the AUIPC opcode 0x17.
@_semantics("tarwin.context.any")
public func rvLandingPadImmediateValid(_ immediate: UInt32) -> Bool { immediate < (1 << 20) }

/// Serialize one LPAD instruction. Keeping this as one exact control-format
/// encoder prevents a nonzero user label from being truncated into the wrong
/// architectural label by a composition-specific bit splice.
@_semantics("tarwin.context.any")
public func rvLandingPadInstruction(_ immediate: UInt32) -> UInt32? {
  guard rvLandingPadImmediateValid(immediate) else { return nil }
  return (immediate << 12) | 0x17
}

/// Decode one exact LPAD instruction. AUIPC forms with a nonzero destination
/// register remain ordinary AUIPC instructions, never landing pads.
@_semantics("tarwin.context.any")
public func rvLandingPadImmediate(of instruction: UInt32) -> UInt32? {
  guard instruction & 0xfff == 0x17 else { return nil }
  return instruction >> 12
}

/// Whether an stvec base is a direct-mode kernel entry address in the active
/// translation mode. rv64 kernel text is upper-half; the boundary is Sv48 or
/// Sv57 specific, never the lower Sv39 boundary used by some other kernels.
@_semantics("tarwin.context.any")
public func rvTrapVectorValid(_ address: UInt64, sv57: Bool) -> Bool {
  address != 0 && address & 3 == 0 && rvCanonicalKernelAddress(address, sv57: sv57)
}
