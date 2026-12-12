/// A sector reference as TRFS anchors use one: a partition-relative sector
/// index followed by the SHA-256 of that sector's plaintext bytes.
public struct TRFSJournalReference: Equatable {
  public let sector: UInt64
  public let digest: TRFSJournalDigest

  public init(sector: UInt64, digest: TRFSJournalDigest) {
    self.sector = sector
    self.digest = digest
  }

  /// Make the reference that authenticates one complete plaintext sector.
  /// TRFS fixes SHA-256 as the reference digest; callers outside the journal
  /// must not have to duplicate the primitive to name the sector they append.
  // Invariant: `plaintext` addresses readable memory for its whole count.
  @unsafe public init?(sector: UInt64, plaintext: UnsafeRawBufferPointer) {
    guard plaintext.count == TRFSJournalAnchors.sectorBytes, unsafe plaintext.baseAddress != nil else {
      return nil
    }
    self.sector = sector
    self.digest = unsafe TRFSJournalSHA256.hash(plaintext)
  }

  // Invariant: `at...at + 39` is inside readable memory `bytes` addresses.
  @unsafe init(_ bytes: UnsafeRawBufferPointer, at: Int) {
    sector = unsafe bytes.journalWord(at)
    digest = unsafe TRFSJournalDigest(UnsafeRawBufferPointer(rebasing: bytes[(at + 8)..<(at + 40)]))!
  }

  public static var empty: Self {
    TRFSJournalReference(sector: 0, digest: .zero)
  }

  public var isEmpty: Bool { self == .empty }

  // Invariant: `at...at + 39` is inside writable memory `bytes` addresses.
  @unsafe func encode(into bytes: UnsafeMutableRawBufferPointer, at: Int) {
    unsafe bytes.journalPut(at, sector)
    unsafe digest.encode(into: bytes, at: at + 8)
  }

  func valid(before end: UInt64) -> Bool {
    isEmpty || (sector >= 2 && sector < end && digest != .zero)
  }
}

/// The complete publication state carried by one anchor. `firstUnused` is the
/// append-only high-water mark: every sector below it other than the two anchor
/// slots belongs to a committed snapshot or to an allocated reserved extent.
/// Generation one is the formatter's anchor exactly: empty head, first unused
/// sector two. Only that generation is constrained to the pair; a later
/// generation may describe written records or a branch's empty root.
public struct TRFSJournalAnchor: Equatable {
  public var generation: UInt64
  public var firstUnused: UInt64
  public var volumeSectors: UInt64
  public var head: TRFSJournalReference

  public init(
    generation: UInt64, firstUnused: UInt64, volumeSectors: UInt64,
    head: TRFSJournalReference
  ) {
    self.generation = generation
    self.firstUnused = firstUnused
    self.volumeSectors = volumeSectors
    self.head = head
  }

  public var slot: UInt64 { generation & 1 }
}

public enum TRFSJournalAnchorDecode: Equatable {
  case blank
  case torn
  case malformed
  case valid(TRFSJournalAnchor)
}

public enum TRFSJournalRecovery: Equatable {
  /// Both anchors are blank or torn. This is a formatted-never or corrupted-
  /// never-published device image, never authorization to autoformat.
  case blank
  /// The newest checksum-valid anchor, whose head verification succeeded.
  case selected(TRFSJournalAnchor)
  /// A sector read failed. I/O failure is never treated as a blank or torn
  /// anchor, because doing so could erase a valid newer generation.
  case mediaFailure
  /// A checksum-valid anchor was unsupported or malformed, or the two valid
  /// anchors disagree about the append-only direction of the high-water mark.
  case malformed
  /// The selected anchor is well formed but the metadata head it names did
  /// not authenticate or validate. This is damage, never absence.
  case headInvalid(TRFSJournalAnchor)
}

/// Exact TRFS v1 anchor encoding, decoding and two-anchor recovery. The codec
/// is deliberately independent of namespace records: its contract is the
/// storage protocol of Publication, while TRFS's record layer remains the
/// authority for what the head reference means.
public enum TRFSJournalAnchors {
  public static let sectorBytes = 4096
  static let magic: UInt64 = 0x0001_0000_5346_5254  // TRFS, version 1 at byte 6

  // Invariant: `sector` addresses readable memory for its whole count.
  @unsafe public static func decode(
    _ sector: UnsafeRawBufferPointer, slot: UInt64, volumeSectors: UInt64
  ) -> TRFSJournalAnchorDecode {
    guard sector.count == sectorBytes, slot <= 1, volumeSectors >= 4 else { return .malformed }
    var blank = true
    // Invariant: the count guard above proves every index is inside the
    // complete anchor sector.
    for i in 0..<sectorBytes where unsafe sector[i] != 0 {
      blank = false
      break
    }
    if blank { return .blank }
    let checksum = unsafe TRFSJournalSHA256.hash(UnsafeRawBufferPointer(rebasing: sector[..<4064]))
    let storedChecksum = unsafe TRFSJournalDigest(
      UnsafeRawBufferPointer(rebasing: sector[4064..<4096]))!
    guard checksum == storedChecksum else { return .torn }
    let anchor = TRFSJournalAnchor(
      generation: unsafe sector.journalWord(8),
      firstUnused: unsafe sector.journalWord(16),
      volumeSectors: unsafe sector.journalWord(24),
      head: unsafe TRFSJournalReference(sector, at: 32))
    guard unsafe sector.journalWord(0) == magic,
      anchor.volumeSectors == volumeSectors,
      unsafe zeros(sector, from: 72, before: 4064),
      anchor.generation != 0,
      anchor.generation & 1 == slot,
      anchor.firstUnused >= 2,
      anchor.firstUnused <= volumeSectors,
      anchor.head.valid(before: anchor.firstUnused),
      anchor.generation != 1 || (anchor.firstUnused == 2 && anchor.head.isEmpty)
    else { return .malformed }
    return .valid(anchor)
  }

  /// Encode one complete anchor into a caller-owned sector. False means the
  /// output buffer or anchor shape is outside the format; nothing is written
  /// in that case. Bytes 72...4063 are always zeroed before the checksum.
  @discardableResult
  // Invariant: `sector` addresses writable memory for its whole count.
  @unsafe public static func encode(
    _ anchor: TRFSJournalAnchor, into sector: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard sector.count == sectorBytes,
      anchor.generation != 0,
      anchor.volumeSectors >= 4,
      anchor.firstUnused >= 2,
      anchor.firstUnused <= anchor.volumeSectors,
      anchor.head.valid(before: anchor.firstUnused),
      anchor.generation != 1 || (anchor.firstUnused == 2 && anchor.head.isEmpty)
    else { return false }
    // Invariant: the count guard above proves every index and fixed-format
    // field offset is inside the complete anchor sector.
    for i in 0..<sectorBytes { unsafe sector[i] = 0 }
    unsafe sector.journalPut(0, magic)
    unsafe sector.journalPut(8, anchor.generation)
    unsafe sector.journalPut(16, anchor.firstUnused)
    unsafe sector.journalPut(24, anchor.volumeSectors)
    unsafe anchor.head.encode(into: sector, at: 32)
    unsafe TRFSJournalSHA256.hash(UnsafeRawBufferPointer(rebasing: sector[..<4064]))
      .encode(into: sector, at: 4064)
    return true
  }

  /// Read both anchors and select the newest generation that can be used. A
  /// checksum-invalid anchor is a torn publication and ignored; a checksum-
  /// valid malformed anchor is damage and fails the whole recovery. When both
  /// anchors are valid their high-water marks must move forward with
  /// generation: otherwise reusing the tail could overwrite a committed sector.
  // Invariant: `scratch` addresses writable memory for its whole count and
  // remains private to this call while media operations use it.
  @unsafe public static func recover<M: TRFSJournalMedia>(
    media: M,
    scratch: UnsafeMutableRawBufferPointer,
    verifyHead: (TRFSJournalReference) -> Bool = { _ in true }
  ) -> TRFSJournalRecovery {
    guard scratch.count == sectorBytes, unsafe scratch.baseAddress != nil, media.sectors >= 4 else {
      return .malformed
    }
    var selected: TRFSJournalAnchor?
    for slot in UInt64(0)...1 {
      guard unsafe media.readSector(slot, into: scratch) else { return .mediaFailure }
      switch unsafe decode(UnsafeRawBufferPointer(scratch), slot: slot, volumeSectors: media.sectors) {
      case .blank, .torn:
        continue
      case .malformed:
        return .malformed
      case .valid(let anchor):
        if let older = selected {
          if anchor.generation == older.generation { return .malformed }
          let higher = anchor.generation > older.generation ? anchor : older
          let lower = anchor.generation > older.generation ? older : anchor
          guard higher.firstUnused >= lower.firstUnused else { return .malformed }
        }
        if anchor.generation > (selected?.generation ?? 0) { selected = anchor }
      }
    }
    guard let anchor = selected else { return .blank }
    guard anchor.head.isEmpty || verifyHead(anchor.head) else { return .headInvalid(anchor) }
    return .selected(anchor)
  }

  // Invariant: `from..<before` is inside readable memory `bytes` addresses.
  @unsafe static func zeros(_ bytes: UnsafeRawBufferPointer, from: Int, before: Int) -> Bool {
    // Invariant: the caller's contract puts `from..<before` inside the
    // buffer.
    for i in from..<before where unsafe bytes[i] != 0 { return false }
    return true
  }
}
