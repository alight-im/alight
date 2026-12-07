/// AMD memory-encryption encoding in x64 page-table leaves (Tarwin §23.6,
/// continued from `ConfidentialComputingEvidence.swift`). CPUID supplies the
/// architectural C-bit position and the reduction in usable physical-address
/// width. A leaf constructor must therefore validate the data physical
/// address against the reduced width and then set the C-bit as a distinct
/// encoding bit. Passing the host width alone would either admit aliases the
/// machine cannot represent or truncate the encryption bit into data-address
/// space.
///
/// This file owns the encoding geometry shared by leaf, intermediate-table
/// and CR3 root forms. Whether a particular object, page-table page,
/// direct-map extent, device-shared page or confidential-guest frame is
/// encrypted is composition policy and ownership evidence. Device MMIO must
/// never be passed through these encrypted forms merely because encryption is
/// active for ordinary memory.
public struct X64MemoryEncryptionEncoding: Equatable, Sendable {
  /// The host physical width before encryption's reduction, matching the
  /// `paBits` argument used by the translation constructors.
  public let hostAddressBits: UInt8
  /// The width available to data physical addresses after CPUID's reduction.
  public let dataAddressBits: UInt8
  /// The architectural page-table C-bit position.
  public let encryptionBitPosition: UInt8
  /// One shifted C-bit mask, precomputed because the position is proven six
  /// bits and further bounded to a representable leaf bit here.
  public let encryptionBitMask: UInt64

  /// Pair CPUID encryption geometry with the machine's unreduced host width.
  /// Nil is exact refusal evidence for malformed geometry: the C-bit must be
  /// a page-table bit rather than a flag/permission bit, must be inside the
  /// host width and must not overlap the reduced data-address width. The last
  /// rule matters because a data address whose own bit equals the C-bit would
  /// be indistinguishable from an encrypted alias; Tarwin does not guess at a
  /// smaller width by silently clipping the address.
  @_semantics("tarwin.context.any")
  public init?(cpuid: X64AMDMemoryEncryptionCPUID, hostAddressBits: UInt8) {
    guard let dataBits = cpuid.encryptedPhysicalAddressBits(hostAddressBits: hostAddressBits),
      cpuid.encryptionBitPosition >= 12,
      cpuid.encryptionBitPosition < 52,
      cpuid.encryptionBitPosition < hostAddressBits,
      cpuid.encryptionBitPosition >= dataBits
    else { return nil }
    self.hostAddressBits = hostAddressBits
    dataAddressBits = dataBits
    encryptionBitPosition = cpuid.encryptionBitPosition
    encryptionBitMask = UInt64(1) << cpuid.encryptionBitPosition
  }

  /// The physical width a leaf constructor must apply to its data address,
  /// or nil when the evidence does not belong to the constructor's host
  /// width. Composition passes the host width as `paBits` even when the data
  /// width is reduced so mismatched evidence cannot silently encode on the
  /// wrong machine.
  @_semantics("tarwin.context.any")
  public func dataWidth(hostAddressBits paBits: UInt8) -> UInt8? {
    paBits == hostAddressBits ? dataAddressBits : nil
  }
}

/// Resolve the effective data-address width for one leaf constructor. Nil
/// means either the host width itself is outside Tarwin's supported x64 range
/// or encryption evidence names a different host width.
@_semantics("tarwin.context.any")
public func x64MemoryEncryptionDataWidth(
  paBits: UInt8,
  encryption: X64MemoryEncryptionEncoding?
) -> UInt8? {
  guard paBits >= 32, paBits <= 52 else { return nil }
  guard let encryption else { return paBits }
  return encryption.dataWidth(hostAddressBits: paBits)
}

/// Whether `pa` and the whole naturally aligned extent of `size` fit inside
/// the effective data width. `size` must already be a power-of-two leaf size.
@_semantics("tarwin.context.any")
public func x64MemoryEncryptionExtentValid(
  _ pa: UInt64,
  size: UInt64,
  dataAddressBits: UInt8
) -> Bool {
  guard dataAddressBits >= 32, dataAddressBits <= 52, size != 0,
    pa & (size - 1) == 0
  else { return false }
  let limit = UInt64(1) << UInt64(dataAddressBits)
  return pa < limit && size <= limit - pa
}

/// The encryption bit to add to an ordinary leaf, or nil for mismatched
/// evidence. The result is zero without encryption so constructors can use
/// one exact validation path.
@_semantics("tarwin.context.any")
public func x64MemoryEncryptionLeafBit(
  paBits: UInt8,
  encryption: X64MemoryEncryptionEncoding?
) -> UInt64? {
  guard let encryption else { return 0 }
  guard encryption.hostAddressBits == paBits else { return nil }
  return encryption.encryptionBitMask
}
