/// Authenticated demand reads of committed TRFS sectors.
///
/// The storage protocol's integrity rule is not only that a corrupt sector is
/// rejected: a failed authenticated read must not supply even a prefix of a
/// user page. This helper owns that rule at the journal boundary. The output
/// buffer is scrubbed before the read and again on every failure, including a
/// media failure that partially filled it or a digest mismatch after a full
/// but corrupt read. Callers therefore never have to remember which bytes a
/// failed synchronous media operation may have written.
public enum TRFSJournalAuthenticatedRead {
  /// Read the exact plaintext sector named by `reference` and authenticate
  /// its SHA-256 digest. `before` is the backward-reference bound of the
  /// object through which the caller reached this reference: the containing
  /// record's sector for record-chain references, or the volume high-water
  /// mark for a head reference. Passing a bound makes the strict backward
  /// reference rule part of the read rather than a separate step a caller can
  /// forget.
  @discardableResult
  // Invariant: `bytes` addresses writable memory for its whole count and is
  // private to this call while media uses it.
  @unsafe public static func read<M: TRFSJournalMedia>(
    _ reference: TRFSJournalReference,
    media: M,
    before end: UInt64,
    into bytes: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard bytes.count == TRFSJournalAnchors.sectorBytes, unsafe bytes.baseAddress != nil else {
      return false
    }
    unsafe scrub(bytes)
    // `valid(before:)` admits the empty reference because absence is a valid
    // field value in anchors and records. A demand read, by contrast, is only
    // defined for a nonempty sector reference.
    guard !reference.isEmpty, reference.valid(before: end), reference.sector < media.sectors
    else { return false }
    guard unsafe media.readSector(reference.sector, into: bytes) else {
      unsafe scrub(bytes)
      return false
    }
    guard unsafe TRFSJournalSHA256.hash(UnsafeRawBufferPointer(bytes)) == reference.digest else {
      unsafe scrub(bytes)
      return false
    }
    return true
  }

  /// Read without an additional containing-record backward bound. This is
  /// for the anchor head itself, whose backward bound was already checked
  /// against the anchor's high-water mark when the anchor decoded. It still
  /// enforces the same nonzero, in-volume, digest-authenticated admission and
  /// the same scrub-on-failure rule.
  @discardableResult
  // Invariant: as `read`.
  @unsafe public static func readHead<M: TRFSJournalMedia>(
    _ reference: TRFSJournalReference,
    media: M,
    into bytes: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe read(reference, media: media, before: media.sectors, into: bytes)
  }

  // Invariant: `bytes` addresses writable memory for its whole count.
  @unsafe private static func scrub(_ bytes: UnsafeMutableRawBufferPointer) {
    // Invariant: the loop indexes exactly the writable buffer's count.
    for i in 0..<bytes.count { unsafe bytes[i] = 0 }
  }
}
