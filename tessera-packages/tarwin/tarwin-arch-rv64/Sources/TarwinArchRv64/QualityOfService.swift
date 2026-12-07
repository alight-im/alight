/// Ssqosid quality-of-service identifiers and the `srmcfg` CSR boundary.
///
/// Ssqosid gives every request a hart makes to shared resource controllers a
/// Resource Control ID (RCID) and a Monitoring Counter ID (MCID). RCID is
/// allocation identity; MCID is measurement identity. Confusing the two is
/// not a cosmetic mistake: it either charges one workload's consumption to
/// another or applies the wrong capacity/bandwidth allocation. This file
/// therefore keeps the fields distinct in the type system, validates the
/// exact SXLEN=64 register image and refuses nonzero WPRI evidence.
///
/// The architectural fields are twelve-bit WARL fields. The extension does
/// not define a portable width-discovery CSR. Machine composition supplies
/// width evidence from the platform or from a bounded firmware-supported
/// discovery sequence; Tarwin then programs only values inside that evidence
/// and requires exact readback. Feature presence alone is also not access
/// evidence. When Smstateen is implemented, `mstateen0.SRMCFG` must delegate
/// access or the same CSR operation is an illegal/virtual-instruction trap.
public enum RvQualityOfServiceCSR {
  /// The architectural RV64 `srmcfg` CSR number.
  public static let address: UInt16 = 0x181

  /// RCID occupies bits 11:0 and MCID bits 27:16. All other bits are WPRI.
  public static let rcidShift: UInt8 = 0
  public static let mcidShift: UInt8 = 16
  public static let fieldWidth: UInt8 = 12
  public static let rcidMask: UInt64 = 0xfff
  public static let mcidMask: UInt64 = 0xfff << 16
  public static let definedMask: UInt64 = rcidMask | mcidMask
  public static let wpriMask: UInt64 = ~definedMask

  /// Largest architecturally representable identifier in either field.
  public static let maximumIdentifier: UInt16 = 4095
}

/// Width evidence for the two WARL fields of one machine. A width of zero
/// means the field accepts only zero; it does not mean the field is absent,
/// because the CSR exists when Ssqosid exists. Widths are machine-wide
/// intersection evidence, not the widest value any one hart happened to take.
public struct RvQualityOfServiceCapabilities: Equatable, Sendable {
  public let rcidBits: UInt8
  public let mcidBits: UInt8

  @_semantics("tarwin.context.any")
  public init?(rcidBits: UInt8, mcidBits: UInt8) {
    guard rcidBits <= RvQualityOfServiceCSR.fieldWidth,
      mcidBits <= RvQualityOfServiceCSR.fieldWidth
    else { return nil }
    self.rcidBits = rcidBits
    self.mcidBits = mcidBits
  }

  /// Whether one identifier fits the corresponding implemented field width.
  @_semantics("tarwin.context.any")
  private func fits(_ identifier: UInt16, bits: UInt8) -> Bool {
    if bits == 0 { return identifier == 0 }
    return identifier < (UInt16(1) << bits)
  }

  @_semantics("tarwin.context.any")
  public func admits(rcid: UInt16, mcid: UInt16) -> Bool {
    fits(rcid, bits: rcidBits) && fits(mcid, bits: mcidBits)
  }
}

/// One exact `srmcfg` payload. RCID controls resource allocation; MCID
/// selects usage monitoring. They are separate stored properties even though
/// both are twelve-bit numbers so a call site cannot transpose them without
/// changing types at the API boundary.
public struct RvQualityOfServiceIdentifiers: Equatable, Sendable {
  public let rcid: UInt16
  public let mcid: UInt16

  @_semantics("tarwin.context.any")
  public init?(rcid: UInt16, mcid: UInt16) {
    guard rcid <= RvQualityOfServiceCSR.maximumIdentifier,
      mcid <= RvQualityOfServiceCSR.maximumIdentifier
    else { return nil }
    self.rcid = rcid
    self.mcid = mcid
  }

  /// The reset/default allocation identity. MCID zero is a valid monitoring
  /// counter identity, not a disabled marker.
  public static let zero = RvQualityOfServiceIdentifiers(validatedRCID: 0, mcid: 0)

  @_semantics("tarwin.context.any")
  private init(validatedRCID rcid: UInt16, mcid: UInt16) {
    self.rcid = rcid
    self.mcid = mcid
  }

  /// Encode the exact SXLEN=64 register image. Every WPRI bit is zero;
  /// Tarwin never depends on a WARL write preserving nonzero reserved input.
  @_semantics("tarwin.context.any")
  public var word: UInt64 {
    UInt64(rcid) | (UInt64(mcid) << RvQualityOfServiceCSR.mcidShift)
  }

  /// Decode a complete register image. Nonzero WPRI state is malformed
  /// hardware or virtualization evidence and is never masked away.
  @_semantics("tarwin.context.any")
  public init?(word: UInt64) {
    guard word & RvQualityOfServiceCSR.wpriMask == 0 else { return nil }
    self.init(
      rcid: UInt16(word & RvQualityOfServiceCSR.rcidMask),
      mcid: UInt16((word & RvQualityOfServiceCSR.mcidMask) >> RvQualityOfServiceCSR.mcidShift))
  }

  /// Whether this identity is representable in the machine's WARL widths.
  @_semantics("tarwin.context.any")
  public func admitted(by capabilities: RvQualityOfServiceCapabilities) -> Bool {
    capabilities.admits(rcid: rcid, mcid: mcid)
  }
}

/// Validate a programming request before the CSR write. The machine-wide
/// optional feature and supervisor-access delegation are explicit inputs
/// because neither can be inferred from the desired identifier values.
@_semantics("tarwin.context.any")
public func rvQualityOfServiceProgramValid(
  _ identifiers: RvQualityOfServiceIdentifiers,
  capabilities: RvQualityOfServiceCapabilities,
  machineWideFeature: Bool,
  supervisorAccessDelegated: Bool
) -> Bool {
  machineWideFeature && supervisorAccessDelegated && identifiers.admitted(by: capabilities)
}

/// Whether `readback` proves exactly the intended image under the machine's
/// WARL evidence. Since composition never programs out-of-width identifiers,
/// exact equality of decoded fields is required; partial or aliased WARL
/// readback is refusal evidence rather than a narrower success.
@_semantics("tarwin.context.any")
public func rvQualityOfServiceReadbackAccepted(
  intended: RvQualityOfServiceIdentifiers,
  readback: UInt64,
  capabilities: RvQualityOfServiceCapabilities
) -> Bool {
  guard intended.admitted(by: capabilities),
    let decoded = RvQualityOfServiceIdentifiers(word: readback)
  else { return false }
  return decoded == intended
}

/// The two attribution points of one kernel/user round trip. Kernel work is
/// charged to the kernel identity selected by composition; the hart is
/// switched to the thread identity immediately before user restoration. This
/// ordering is architectural timing policy, not part of the CSR encoding, so
/// it is represented explicitly instead of hidden in a boolean.
public enum RvQualityOfServiceAttributionPoint: UInt8, Equatable, Sendable {
  case kernelEntry = 0
  case userExit = 1
}

/// One thread's exact QoS context-switch contract. `kernel` and `thread`
/// may be equal (an unattributed system remains valid), but both must fit the
/// machine's WARL widths. Resource-controller ownership and class assignment
/// remain composition policy.
public struct RvQualityOfServiceThreadContext: Equatable, Sendable {
  public let kernel: RvQualityOfServiceIdentifiers
  public let thread: RvQualityOfServiceIdentifiers

  @_semantics("tarwin.context.any")
  public init?(
    kernel: RvQualityOfServiceIdentifiers,
    thread: RvQualityOfServiceIdentifiers,
    capabilities: RvQualityOfServiceCapabilities
  ) {
    guard kernel.admitted(by: capabilities), thread.admitted(by: capabilities)
    else { return nil }
    self.kernel = kernel
    self.thread = thread
  }

  /// The image owed at one architectural attribution point.
  @_semantics("tarwin.context.any")
  public func image(at point: RvQualityOfServiceAttributionPoint) -> RvQualityOfServiceIdentifiers {
    switch point {
    case .kernelEntry: return kernel
    case .userExit: return thread
    }
  }

  /// Whether a hart currently carrying `current` needs a CSR write before
  /// this attribution point. The comparison is exact and constant-time; no
  /// history or controller population can change the cost of a context
  /// switch. Redundant writes are avoided because WARL CSR publication is a
  /// serialized architectural operation on some implementations.
  @_semantics("tarwin.context.any")
  public func writeNeeded(
    current: RvQualityOfServiceIdentifiers,
    at point: RvQualityOfServiceAttributionPoint
  ) -> Bool {
    current != image(at: point)
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_read_srmcfg") private func readSRMCFG() -> UInt64

  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_write_srmcfg") private func writeSRMCFG(_ value: UInt64)

  /// Read and decode `srmcfg`. nil means nonzero WPRI evidence. The caller
  /// must already have machine-wide Ssqosid and supervisor-access-delegation
  /// evidence; without that proof the instruction can trap rather than
  /// return, exactly as with the Zkr seed CSR boundary.
  @_semantics("tarwin.context.any")
  public func rvReadQualityOfServiceIdentifiers() -> RvQualityOfServiceIdentifiers? {
    RvQualityOfServiceIdentifiers(word: readSRMCFG())
  }

  /// Program `srmcfg` and require exact readback. This primitive performs
  /// one write and one read; it does not retry WARL failure into a different
  /// value. False means the machine did not publish the validated identity.
  @_semantics("tarwin.context.any")
  public func rvWriteQualityOfServiceIdentifiers(
    _ identifiers: RvQualityOfServiceIdentifiers,
    capabilities: RvQualityOfServiceCapabilities,
    machineWideFeature: Bool,
    supervisorAccessDelegated: Bool
  ) -> Bool {
    guard rvQualityOfServiceProgramValid(
      identifiers,
      capabilities: capabilities,
      machineWideFeature: machineWideFeature,
      supervisorAccessDelegated: supervisorAccessDelegated)
    else { return false }
    writeSRMCFG(identifiers.word)
    return rvQualityOfServiceReadbackAccepted(
      intended: identifiers,
      readback: readSRMCFG(),
      capabilities: capabilities)
  }
#endif
