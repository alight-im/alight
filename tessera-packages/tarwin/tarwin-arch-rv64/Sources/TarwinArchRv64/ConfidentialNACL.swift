/// CoVE's Nested Acceleration (NACL) shared-memory boundary.
///
/// A confidential vCPU cannot disclose its whole architectural register file
/// to the untrusted host. CoVE therefore uses the NACL shared-memory layout:
/// the TSM writes only the trap CSRs and GPRs relevant to an exit and reads
/// only the completion registers relevant to the host's answer. Tarwin keeps
/// that boundary exact. Scratch memory is cleared before a run so stale host
/// bytes cannot masquerade as TSM output, CSR indexing follows the NACL
/// ten-bit transform, and guest-page-fault addresses are reconstructed with
/// overflow checking rather than unchecked shifts.
public enum RvCoveNACLLayout {
  public static let scratchWords = 256
  public static let guestGPRWords = 32
  public static let reservedWords = 240
  public static let dirtyBitmapWords = 16
  public static let csrWords = 1024

  public static let dirtyBitmapBase = scratchWords + reservedWords
  public static let csrBase = dirtyBitmapBase + dirtyBitmapWords
  public static let totalWords = csrBase + csrWords
  public static let byteCount = totalWords * 8

  public static let htimedeltaCSR: UInt16 = 0x605
  public static let htvalCSR: UInt16 = 0x643
  public static let htinstCSR: UInt16 = 0x64a
  public static let hgatpCSR: UInt16 = 0x680
  public static let vsieCSR: UInt16 = 0x204
  public static let vstimecmpCSR: UInt16 = 0x24d

  /// Transform a hypervisor or virtual-supervisor CSR number into its NACL
  /// ten-bit index: `{csr[11:10], csr[7:0]}`. Bits 9:8 must be binary 10,
  /// which is the architectural HS/VS CSR quadrant; supervisor CSRs such as
  /// `stval` are not secretly folded into this array.
  @_semantics("tarwin.context.any")
  public static func csrIndex(_ csr: UInt16) -> Int? {
    guard csr & 0x300 == 0x200 else { return nil }
    return Int(((UInt32(csr) & 0xc00) >> 2) | (UInt32(csr) & 0xff))
  }

  /// Whether a word buffer is exactly one aligned NACL image. Larger memory
  /// may back it physically, but this primitive accepts the exact structural
  /// word count so trailing host data cannot be mistaken for architectural
  /// state.
  @_semantics("tarwin.context.any")
  public static func validImage(address: UInt64, wordCount: Int) -> Bool {
    wordCount == totalWords && address != 0 && address & 7 == 0
  }
}

// Invariant: callers first prove `image.count == totalWords`; CSR indices are
// ten bits and the base offset keeps every access inside the image.
@_semantics("tarwin.context.any")
private func rvCoveNACLValid(_ image: UnsafeBufferPointer<UInt64>) -> Bool {
  guard let base = image.baseAddress else { return false }
  return RvCoveNACLLayout.validImage(
    address: UInt64(UInt(bitPattern: base)), wordCount: image.count)
}

/// Read one HS/VS CSR from a complete NACL image. Nil means malformed storage
/// or a CSR outside the representable hypervisor quadrants.
// Invariant: `rvCoveNACLValid` proves exact backing length and alignment;
// `csrIndex` is below 1024, so the indexed read is inside the image.
@_semantics("tarwin.context.any")
public func rvCoveNACLReadCSR(
  from image: UnsafeBufferPointer<UInt64>, csr: UInt16
) -> UInt64? {
  guard unsafe rvCoveNACLValid(image), let index = RvCoveNACLLayout.csrIndex(csr)
  else { return nil }
  return unsafe image[RvCoveNACLLayout.csrBase + index]
}

/// Write one HS/VS CSR in a complete NACL image. This is primarily the
/// single-step promotion path reflecting ordinary VM state to the TSM; CoVE
/// run exits do not use the dirty bitmap as authority.
// Invariant: the exact-length and ten-bit-index proof is identical to the
// read path; the caller owns the image exclusively for the write.
@_semantics("tarwin.context.any")
@unsafe public func rvCoveNACLWriteCSR(
  into image: UnsafeMutableBufferPointer<UInt64>, csr: UInt16, value: UInt64
) -> Bool {
  let constImage = UnsafeBufferPointer(image)
  guard unsafe rvCoveNACLValid(constImage), let index = RvCoveNACLLayout.csrIndex(csr)
  else { return false }
  unsafe image[RvCoveNACLLayout.csrBase + index] = value
  return true
}

/// Read one disclosed guest GPR. Index zero is x0 and remains ordinary image
/// memory here because the TSM/host ABI uses the uniform thirty-two-word GPR
/// area; treating x0 as nonzero architectural data would be a guest execution
/// decision, not a storage encoding detail.
// Invariant: the exact-length proof bounds every GPR index below 32 to the
// first thirty-two words of the image.
@_semantics("tarwin.context.any")
public func rvCoveNACLReadGPR(
  from image: UnsafeBufferPointer<UInt64>, index: UInt8
) -> UInt64? {
  guard index < 32, unsafe rvCoveNACLValid(image) else { return nil }
  return unsafe image[Int(index)]
}

// Invariant: same exact-image and index bounds as the read; the caller owns
// the image exclusively for the write.
@_semantics("tarwin.context.any")
@unsafe public func rvCoveNACLWriteGPR(
  into image: UnsafeMutableBufferPointer<UInt64>, index: UInt8, value: UInt64
) -> Bool {
  let constImage = UnsafeBufferPointer(image)
  guard index < 32, unsafe rvCoveNACLValid(constImage)
  else { return false }
  unsafe image[Int(index)] = value
  return true
}

/// Clear the function-specific scratch area before the first run or when
/// beginning to process a newly returned exit. The TSM writes only the minimum
/// registers needed by an exit; clearing at exit-processing time makes stale
/// host bytes distinguishable from fresh TSM disclosure without destroying an
/// in-flight completion. This operation must not be inserted blindly before
/// every resume: a forwarded-ECALL result or MMIO load value written by the
/// host is exactly the input the TSM must read on that resume. Write such
/// input after the clear, once the preceding exit has been classified.
/// CSRs outside the scratch area are deliberately preserved because
/// single-step promotion uses them as input.
// Invariant: the exact-length proof bounds the first 256 writes. The caller
// owns the image exclusively and no TSM read is concurrent with the clear.
@_semantics("tarwin.context.any")
@unsafe public func rvCoveNACLClearScratch(
  _ image: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  let constImage = UnsafeBufferPointer(image)
  guard unsafe rvCoveNACLValid(constImage)
  else { return false }
  for index in 0..<RvCoveNACLLayout.scratchWords { unsafe image[index] = 0 }
  return true
}

/// Arguments of a VS-mode ECALL forwarded to the host. a0...a5 are ordinary
/// operands, a6 is the function selector and a7 the extension identifier.
/// Values are not filtered here: the host service owning the extension must
/// validate them before use.
public struct RvCoveForwardedCall: Equatable, Sendable {
  public let a0, a1, a2, a3, a4, a5, a6, a7: UInt64

  @_semantics("tarwin.context.any")
  public init(a0: UInt64, a1: UInt64, a2: UInt64, a3: UInt64, a4: UInt64, a5: UInt64, a6: UInt64, a7: UInt64) {
    self.a0 = a0
    self.a1 = a1
    self.a2 = a2
    self.a3 = a3
    self.a4 = a4
    self.a5 = a5
    self.a6 = a6
    self.a7 = a7
  }

  // Invariant: the exact-image proof makes x10...x17 (a0...a7) valid reads at
  // word indices 10...17.
  @_semantics("tarwin.context.any")
  public init?(nacl image: UnsafeBufferPointer<UInt64>) {
    guard unsafe rvCoveNACLValid(image) else { return nil }
    self.init(
      a0: unsafe image[10], a1: unsafe image[11], a2: unsafe image[12],
      a3: unsafe image[13], a4: unsafe image[14], a5: unsafe image[15],
      a6: unsafe image[16], a7: unsafe image[17])
  }
}

/// Complete a forwarded ECALL in the two architectural result registers.
/// CoVE gives the TSM permission to read a0/a1 for this completion; every
/// other scratch GPR remains host-private scratch and must not become result
/// evidence by accident.
// Invariant: the exact-image proof bounds writes to word indices ten and
// eleven; the caller owns the image exclusively.
@_semantics("tarwin.context.any")
@unsafe public func rvCoveNACLWriteForwardedResult(
  into image: UnsafeMutableBufferPointer<UInt64>, a0: UInt64, a1: UInt64
) -> Bool {
  let constImage = UnsafeBufferPointer(image)
  guard unsafe rvCoveNACLValid(constImage)
  else { return false }
  unsafe image[10] = a0
  unsafe image[11] = a1
  return true
}

/// Reconstruct the guest physical fault address CoVE defines as
/// `(htval << 2) | (stval & 0x3)`. The arithmetic is checked: a value outside
/// the admitted guest-physical width is malformed machine evidence, not an
/// address to truncate and probe.
@_semantics("tarwin.context.any")
public func rvCoveGuestFaultAddress(
  htval: UInt64, stval: UInt64, guestPhysicalBits: UInt8
) -> UInt64? {
  guard guestPhysicalBits > 0, guestPhysicalBits <= 64 else { return nil }
  let (shifted, shiftOverflow) = htval.multipliedReportingOverflow(by: 4)
  guard !shiftOverflow else { return nil }
  let address = shifted | (stval & 3)
  if guestPhysicalBits < 64 {
    guard address < UInt64(1) << UInt64(guestPhysicalBits) else { return nil }
  }
  return address
}

/// The host-relevant classification of a confidential-vCPU exit. Unknown or
/// architecture-future causes remain visible rather than being folded into a
/// demand-page or emulation case.
public enum RvCoveHostExitKind: UInt8, Equatable, Sendable {
  case interrupt = 0
  case forwardedEnvironmentCall = 1
  case guestInstructionPageFault = 2
  case guestLoadPageFault = 3
  case virtualInstruction = 4
  case guestStorePageFault = 5
  case otherException = 6
}

/// One exit report formed from the SBI run result and the host's scause.
/// `resumable` is the sbiret value exactly as CoVE defines it; classification
/// never implies that the vCPU can be re-entered when that value is nonzero.
public struct RvCoveHostExit: Equatable, Sendable {
  public let cause: RvTrapCause
  public let resumable: Bool

  @_semantics("tarwin.context.any")
  public init(scause: UInt64, resumable: Bool) {
    cause = RvTrapCause(rawValue: scause)
    self.resumable = resumable
  }

  @_semantics("tarwin.context.any")
  public var kind: RvCoveHostExitKind {
    if cause.isInterrupt { return .interrupt }
    switch cause.code {
    case 10: return .forwardedEnvironmentCall
    case 20: return .guestInstructionPageFault
    case 21: return .guestLoadPageFault
    case 22: return .virtualInstruction
    case 23: return .guestStorePageFault
    default: return .otherException
    }
  }

  /// Whether the exit kind uses the guest-page-fault address reconstruction
  /// documented for load and store exits. Instruction page faults may carry
  /// related architectural evidence, but CoVE's text defines the composition
  /// explicitly for the data faults; widening it here would invent ABI state.
  @_semantics("tarwin.context.any")
  public var usesDataFaultAddress: Bool {
    kind == .guestLoadPageFault || kind == .guestStorePageFault
  }
}
