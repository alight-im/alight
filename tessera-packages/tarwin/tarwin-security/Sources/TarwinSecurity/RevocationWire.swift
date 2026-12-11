// Canonical train-carried revocation-list bytes (Tarwin.md section 25.3).
// The kernel validates the complete signed member once when a train installs,
// then performs load-time binary searches directly in those immutable bytes.
// No parsed heap representation is needed on the load path.

private let revocationWireMagic0: UInt8 = 0x54  // T
private let revocationWireMagic1: UInt8 = 0x52  // R
private let revocationWireMagic2: UInt8 = 0x56  // V
private let revocationWireMagic3: UInt8 = 0x31  // 1
private let revocationWireHeaderBytes = 20
private let revocationWireBuildBytes = 32
private let revocationWireSerialBytes = 24

private func revocationWireLe32(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
  UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
    | UInt32(bytes[at + 3]) << 24
}

private func revocationWireLe64(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt64 {
  var value = UInt64(0)
  for index in 0..<8 {
    value |= UInt64(bytes[at + index]) << UInt64(index * 8)
  }
  return value
}

private func revocationWireRole(_ role: SigningRole) -> UInt8 {
  switch role {
  case .release: return 0
  case .device: return 1
  case .developer: return 2
  case .enrolledPlatform: return 3
  }
}

private func revocationWireSigningRole(_ role: UInt8) -> SigningRole? {
  switch role {
  case 0: return .release
  case 1: return .device
  case 2: return .developer
  case 3: return .enrolledPlatform
  default: return nil
  }
}

/// Compare the four little-endian u64 words of one canonical build
/// identifier. The digest is opaque; this fixed order is part of the wire
/// format, not a semantic ordering of cryptographic content.
private func revocationWireCompareBuild(
  _ bytes: UnsafeRawBufferPointer, _ leftAt: Int, _ rightAt: Int
) -> Int {
  for word in 0..<4 {
    let left = revocationWireLe64(bytes, leftAt + word * 8)
    let right = revocationWireLe64(bytes, rightAt + word * 8)
    if left < right { return -1 }
    if left > right { return 1 }
  }
  return 0
}

private func revocationWireCompareBuildCandidate(
  _ bytes: UnsafeRawBufferPointer, _ entryAt: Int, _ candidate: UnsafeRawBufferPointer
) -> Int {
  for word in 0..<4 {
    let left = revocationWireLe64(bytes, entryAt + word * 8)
    let right = revocationWireLe64(candidate, word * 8)
    if left < right { return -1 }
    if left > right { return 1 }
  }
  return 0
}

private func revocationWireCompareSerialFields(
  leftRole: UInt8, leftLength: Int, left: UnsafeRawBufferPointer, leftBytesAt: Int,
  rightRole: UInt8, rightLength: Int, right: UnsafeRawBufferPointer, rightBytesAt: Int
) -> Int {
  if leftRole != rightRole { return leftRole < rightRole ? -1 : 1 }
  if leftLength != rightLength { return leftLength < rightLength ? -1 : 1 }
  for index in 0..<leftLength {
    let a = left[leftBytesAt + index]
    let b = right[rightBytesAt + index]
    if a != b { return a < b ? -1 : 1 }
  }
  return 0
}

private func revocationWireCompareSerialEntries(
  _ bytes: UnsafeRawBufferPointer, _ leftAt: Int, _ rightAt: Int
) -> Int {
  revocationWireCompareSerialFields(
    leftRole: bytes[leftAt], leftLength: Int(bytes[leftAt + 1]), left: bytes, leftBytesAt: leftAt + 4,
    rightRole: bytes[rightAt], rightLength: Int(bytes[rightAt + 1]), right: bytes,
    rightBytesAt: rightAt + 4)
}

/// A validated immutable view of one train's canonical revocation member.
///
/// The caller owns the backing bytes and must keep them immutable and pinned
/// for the view's lifetime. They are authenticated as part of the signed
/// train before installation; this view establishes only their exact shape
/// and canonical order. Lookup never copies or allocates.
public struct RevocationWireList {
  /// Canonical format sizes shared by production readers that carry the
  /// same member in non-byte-addressable protected storage.
  public static let headerBytes = revocationWireHeaderBytes
  public static let buildIdentifierBytes = revocationWireBuildBytes
  public static let serialRecordBytes = revocationWireSerialBytes

  fileprivate let bytes: UnsafeRawBufferPointer
  public let train: TarwinTrainVersion
  public let buildIdentifierCount: Int
  public let serialCount: Int
  fileprivate let serialsStart: Int

  public init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count >= revocationWireHeaderBytes,
      bytes[0] == revocationWireMagic0, bytes[1] == revocationWireMagic1,
      bytes[2] == revocationWireMagic2, bytes[3] == revocationWireMagic3,
      bytes[7] == 0,
      revocationWireLe32(bytes, 16) == 0,
      let train = TarwinTrainVersion(year: bytes[4], month: bytes[5], week: bytes[6])
    else { return nil }
    let buildCount = Int(revocationWireLe32(bytes, 8))
    let serialCount = Int(revocationWireLe32(bytes, 12))
    let (buildBytes, buildOverflow) = buildCount.multipliedReportingOverflow(
      by: revocationWireBuildBytes)
    let (serialBytes, serialOverflow) = serialCount.multipliedReportingOverflow(
      by: revocationWireSerialBytes)
    guard !buildOverflow, !serialOverflow else { return nil }
    let (buildsEnd, endOverflow) = revocationWireHeaderBytes.addingReportingOverflow(buildBytes)
    let (total, totalOverflow) = buildsEnd.addingReportingOverflow(serialBytes)
    guard !endOverflow, !totalOverflow, total == bytes.count else { return nil }

    for index in 0..<buildCount {
      let at = revocationWireHeaderBytes + index * revocationWireBuildBytes
      if index != 0 {
        let previous = at - revocationWireBuildBytes
        guard revocationWireCompareBuild(bytes, previous, at) < 0 else { return nil }
      }
    }

    for index in 0..<serialCount {
      let at = buildsEnd + index * revocationWireSerialBytes
      let length = Int(bytes[at + 1])
      guard revocationWireSigningRole(bytes[at]) != nil, (1...20).contains(length),
        bytes[at + 2] == 0, bytes[at + 3] == 0
      else { return nil }
      for padding in (at + 4 + length)..<(at + revocationWireSerialBytes)
      where bytes[padding] != 0 {
        return nil
      }
      if index != 0 {
        let previous = at - revocationWireSerialBytes
        guard revocationWireCompareSerialEntries(bytes, previous, at) < 0 else { return nil }
      }
    }

    self.bytes = bytes
    self.train = train
    self.buildIdentifierCount = buildCount
    self.serialCount = serialCount
    self.serialsStart = buildsEnd
  }

  private func buildEntryAt(_ index: Int) -> Int {
    revocationWireHeaderBytes + index * revocationWireBuildBytes
  }

  private func serialEntryAt(_ index: Int) -> Int {
    serialsStart + index * revocationWireSerialBytes
  }

  /// Binary-search the canonical build-identifier entries. `identifier` is
  /// the exact 32-byte note value; a malformed length is a negative answer
  /// rather than a partial comparison.
  public func buildIdentifierRevoked(_ identifier: UnsafeRawBufferPointer) -> Bool {
    guard identifier.count == revocationWireBuildBytes else { return false }
    var low = 0
    var high = buildIdentifierCount
    while low < high {
      let mid = low + (high - low) / 2
      let comparison = revocationWireCompareBuildCandidate(bytes, buildEntryAt(mid), identifier)
      if comparison < 0 {
        low = mid + 1
      } else if comparison > 0 {
        high = mid
      } else {
        return true
      }
    }
    return false
  }

  /// Binary-search one certificate serial in the externally established
  /// signer-role namespace. The serial is the certificate's exact positive
  /// serial content bytes (one through twenty bytes); no temporary fixed or
  /// heap copy is made.
  public func serialRevoked(role: SigningRole, serial: UnsafeRawBufferPointer) -> Bool {
    guard (1...20).contains(serial.count) else { return false }
    let wantedRole = revocationWireRole(role)
    var low = 0
    var high = serialCount
    while low < high {
      let mid = low + (high - low) / 2
      let at = serialEntryAt(mid)
      let comparison = revocationWireCompareSerialFields(
        leftRole: bytes[at], leftLength: Int(bytes[at + 1]), left: bytes, leftBytesAt: at + 4,
        rightRole: wantedRole, rightLength: serial.count, right: serial, rightBytesAt: 0)
      if comparison < 0 {
        low = mid + 1
      } else if comparison > 0 {
        high = mid
      } else {
        return true
      }
    }
    return false
  }

  /// The immutable 32-byte canonical build identifier at `index`, or nil
  /// outside the validated population. The bytes are a view of the member;
  /// copying them would only add a second custody boundary.
  public func buildIdentifierBytes(at index: Int) -> UnsafeRawBufferPointer? {
    guard index >= 0, index < buildIdentifierCount, let base = bytes.baseAddress else {
      return nil
    }
    return UnsafeRawBufferPointer(
      start: base + buildEntryAt(index), count: revocationWireBuildBytes)
  }

  /// The immutable signer role and exact serial content bytes at `index`,
  /// or nil outside the validated population. Padding never leaves the
  /// member: the returned byte string is the certificate-length content the
  /// canonical ordering compares.
  public func serialBytes(at index: Int) -> (role: SigningRole, bytes: UnsafeRawBufferPointer)? {
    guard index >= 0, index < serialCount, let base = bytes.baseAddress else { return nil }
    let at = serialEntryAt(index)
    guard let role = revocationWireSigningRole(bytes[at]) else { return nil }
    return (
      role,
      UnsafeRawBufferPointer(start: base + at + 4, count: Int(bytes[at + 1]))
    )
  }
}

/// The exact byte count of the canonical member for these entry populations,
/// or nil when a count is negative, too large for its 32-bit wire field or
/// the total no longer fits in memory.
public func revocationWireListByteCount(buildIdentifierCount: Int, serialCount: Int) -> Int? {
  guard buildIdentifierCount >= 0, serialCount >= 0,
    buildIdentifierCount <= Int(UInt32.max), serialCount <= Int(UInt32.max)
  else { return nil }
  let (buildBytes, buildOverflow) = buildIdentifierCount.multipliedReportingOverflow(
    by: revocationWireBuildBytes)
  let (serialBytes, serialOverflow) = serialCount.multipliedReportingOverflow(
    by: revocationWireSerialBytes)
  guard !buildOverflow, !serialOverflow else { return nil }
  let (buildsEnd, endOverflow) = revocationWireHeaderBytes.addingReportingOverflow(buildBytes)
  let (total, totalOverflow) = buildsEnd.addingReportingOverflow(serialBytes)
  guard !endOverflow, !totalOverflow else { return nil }
  return total
}

/// Write one canonical revocation member.
///
/// `buildIdentifiers` is the concatenation of the member's 32-byte build
/// identifiers and `serialRecords` the concatenation of its 24-byte serial
/// records, both already in the wire format's strictly increasing canonical
/// order: the writer is the production boundary of the bytes the kernel will
/// binary-search, so an input that is not already the canonical member's
/// exact body is a refusal, never a silently reordered or repaired one. Each
/// serial record is the wire shape itself: role byte, length byte, two zero
/// reserved bytes, then the serial content bytes zero-padded to twenty.
///
/// Every input proof runs before the first output byte: exact input record
/// multiples, entry shape and canonical order, the exact output length and
/// disjointness of both inputs from the whole output. False writes nothing.
/// Intervals that merely touch end to start remain valid.
public func writeRevocationWireList(
  train: TarwinTrainVersion,
  buildIdentifiers: UnsafeRawBufferPointer,
  serialRecords: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard buildIdentifiers.count % revocationWireBuildBytes == 0,
    serialRecords.count % revocationWireSerialBytes == 0
  else { return false }
  let buildCount = buildIdentifiers.count / revocationWireBuildBytes
  let serialCount = serialRecords.count / revocationWireSerialBytes
  guard let needed = revocationWireListByteCount(
    buildIdentifierCount: buildCount, serialCount: serialCount),
    output.count == needed,
    outputDisjoint(from: buildIdentifiers, into: output),
    outputDisjoint(from: serialRecords, into: output)
  else { return false }

  // Whole-input proofs before the first byte written: canonical strict
  // increase of both populations and exact serial record shape. These are
  // the same facts the installation-time validator establishes, so bytes
  // this writer produces always validate.
  for index in 0..<buildCount where index != 0 {
    let at = index * revocationWireBuildBytes
    guard revocationWireCompareBuild(buildIdentifiers, at - revocationWireBuildBytes, at) < 0
    else { return false }
  }
  for index in 0..<serialCount {
    let at = index * revocationWireSerialBytes
    let length = Int(serialRecords[at + 1])
    guard revocationWireSigningRole(serialRecords[at]) != nil, (1...20).contains(length),
      serialRecords[at + 2] == 0, serialRecords[at + 3] == 0
    else { return false }
    for padding in (at + 4 + length)..<(at + revocationWireSerialBytes)
    where serialRecords[padding] != 0 {
      return false
    }
    if index != 0 {
      guard revocationWireCompareSerialEntries(
        serialRecords, at - revocationWireSerialBytes, at) < 0
      else { return false }
    }
  }

  output[0] = revocationWireMagic0
  output[1] = revocationWireMagic1
  output[2] = revocationWireMagic2
  output[3] = revocationWireMagic3
  output[4] = train.year
  output[5] = train.month
  output[6] = train.week
  output[7] = 0
  for byte in 0..<4 {
    output[8 + byte] = UInt8(truncatingIfNeeded: UInt32(buildCount) >> UInt32(byte * 8))
    output[12 + byte] = UInt8(truncatingIfNeeded: UInt32(serialCount) >> UInt32(byte * 8))
    output[16 + byte] = 0
  }
  for index in 0..<buildIdentifiers.count {
    output[revocationWireHeaderBytes + index] = buildIdentifiers[index]
  }
  let serialsStart = revocationWireHeaderBytes + buildIdentifiers.count
  for index in 0..<serialRecords.count {
    output[serialsStart + index] = serialRecords[index]
  }
  return true
}

/// The train-update rule for canonical revocation members: same-or-later
/// train and a monotone superset of both entry sets. Validation of both wire
/// members happened before their views existed, so every missing current
/// entry can be disproved by the update's canonical binary search.
public func revocationWireUpdatePermitted(
  current: RevocationWireList, update: RevocationWireList
) -> Bool {
  guard update.train >= current.train else { return false }
  for index in 0..<current.buildIdentifierCount {
    let start = revocationWireHeaderBytes + index * revocationWireBuildBytes
    let entry = UnsafeRawBufferPointer(
      start: current.bytes.baseAddress.map { $0 + start }, count: revocationWireBuildBytes)
    if !update.buildIdentifierRevoked(entry) { return false }
  }
  for index in 0..<current.serialCount {
    let start = current.serialsStart + index * revocationWireSerialBytes
    guard let role = revocationWireSigningRole(current.bytes[start]) else { return false }
    let length = Int(current.bytes[start + 1])
    let serial = UnsafeRawBufferPointer(
      start: current.bytes.baseAddress.map { $0 + start + 4 }, count: length)
    if !update.serialRevoked(role: role, serial: serial) { return false }
  }
  return true
}
