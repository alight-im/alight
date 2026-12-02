// Revocation lists (Tarwin.md section 25.3 item 4): revocation lists ship
// with every train and are enforced at load. The kernel keeps the current
// train's list; an image whose build identifier is listed, or whose
// certificate chain carries a listed serial for its signer's role, fails
// admission no matter how valid its signature is.

/// A 256-bit build identifier (BLAKE3-256 of the image without its
/// signature), the same value loader note type 1 carries.
public struct RevokedBuildIdentifier: Equatable, Comparable {
  public let w0: UInt64, w1: UInt64, w2: UInt64, w3: UInt64

  public init(w0: UInt64, w1: UInt64, w2: UInt64, w3: UInt64) {
    self.w0 = w0
    self.w1 = w1
    self.w2 = w2
    self.w3 = w3
  }

  public init?(bytes: UnsafeRawBufferPointer) {
    guard bytes.count == 32 else { return nil }
    func word(_ at: Int) -> UInt64 {
      var value = UInt64(0)
      for index in 0..<8 {
        value |= UInt64(bytes[at + index]) << UInt64(index * 8)
      }
      return value
    }
    // Canonical revocation ordering treats the opaque digest as four
    // little-endian u64 words on every host and target.
    w0 = word(0)
    w1 = word(8)
    w2 = word(16)
    w3 = word(24)
  }

  public static func < (a: RevokedBuildIdentifier, b: RevokedBuildIdentifier) -> Bool {
    if a.w0 != b.w0 { return a.w0 < b.w0 }
    if a.w1 != b.w1 { return a.w1 < b.w1 }
    if a.w2 != b.w2 { return a.w2 < b.w2 }
    return a.w3 < b.w3
  }
}

/// One revoked certificate serial in the namespace of one signer role.
/// X.509 serials are at most 20 bytes (RFC 5280); longer serials are not
/// certificates this kernel ever admits, so they are never listed.
public struct RevokedSerial: Equatable, Comparable {
  public let role: SigningRole
  public let bytes: [UInt8]

  public init?(role: SigningRole, bytes: [UInt8]) {
    guard !bytes.isEmpty, bytes.count <= 20 else { return nil }
    self.role = role
    self.bytes = bytes
  }

  public static func < (a: RevokedSerial, b: RevokedSerial) -> Bool {
    if a.role != b.role { return a.role.order < b.role.order }
    if a.bytes.count != b.bytes.count { return a.bytes.count < b.bytes.count }
    for i in a.bytes.indices where a.bytes[i] != b.bytes[i] {
      return a.bytes[i] < b.bytes[i]
    }
    return false
  }
}

extension SigningRole {
  /// A stable order for sorting and binary search; not a trust ranking.
  var order: Int {
    switch self {
    case .release: return 0
    case .device: return 1
    case .developer: return 2
    case .enrolledPlatform: return 3
    }
  }
}

/// The revocation list of one train. Both entry sets are sorted and free of
/// duplicates, so lookup is a binary search with no allocation. A list is
/// cumulative: the revocation of a build identifier or serial is permanent,
// and a list installed for a later train must contain every entry of the
/// list it replaces, so a train update can never silently un-revoke.
public struct RevocationList {
  public let train: TarwinTrainVersion
  public let buildIdentifiers: [RevokedBuildIdentifier]
  public let serials: [RevokedSerial]

  /// Construct only from sorted, duplicate-free input. Out-of-order or
  /// duplicated input is a malformed list and is rejected, because a
  /// binary search over an unsorted list can miss a revoked entry.
  public init?(train: TarwinTrainVersion, buildIdentifiers: [RevokedBuildIdentifier], serials: [RevokedSerial]) {
    for i in buildIdentifiers.indices.dropFirst() {
      guard buildIdentifiers[i - 1] < buildIdentifiers[i] else { return nil }
    }
    for i in serials.indices.dropFirst() {
      guard serials[i - 1] < serials[i] else { return nil }
    }
    self.train = train
    self.buildIdentifiers = buildIdentifiers
    self.serials = serials
  }

  public func buildIdentifierRevoked(_ id: RevokedBuildIdentifier) -> Bool {
    binarySearch(buildIdentifiers, id)
  }

  public func serialRevoked(_ serial: RevokedSerial) -> Bool {
    binarySearch(serials, serial)
  }

  /// Lookup one immutable certificate serial without copying it into a
  /// `RevokedSerial`. This is the kernel path: certificate bytes remain
  /// image-owned immutable input, and the comparison consumes list entries
  /// in place. A serial outside the X.509 profile has no canonical list
  /// entry; loader admission validates the certificate range separately and
  /// fails closed before relying on this lookup.
  public func serialRevoked(role: SigningRole, serialBytes: UnsafeRawBufferPointer) -> Bool {
    guard !serialBytes.isEmpty, serialBytes.count <= 20 else { return false }
    var low = 0
    var high = serials.count
    while low < high {
      let mid = (low + high) / 2
      let candidate = serials[mid]
      if candidate.role.order < role.order {
        low = mid + 1
        continue
      }
      if candidate.role.order > role.order {
        high = mid
        continue
      }
      if candidate.bytes.count < serialBytes.count {
        low = mid + 1
        continue
      }
      if candidate.bytes.count > serialBytes.count {
        high = mid
        continue
      }
      var less = false
      var greater = false
      for index in 0..<serialBytes.count {
        let left = candidate.bytes[index]
        let right = serialBytes[index]
        if left < right { less = true; break }
        if left > right { greater = true; break }
      }
      if less {
        low = mid + 1
      } else if greater {
        high = mid
      } else {
        return true
      }
    }
    return false
  }

  /// True when every entry of `self` also appears in `later`. Used when a
  /// train update installs a new list: revocation is monotone, so the new
  /// list must be a superset of the one it replaces.
  public func entriesAllPresent(in later: RevocationList) -> Bool {
    for id in buildIdentifiers where !later.buildIdentifierRevoked(id) { return false }
    for s in serials where !later.serialRevoked(s) { return false }
    return true
  }

  private func binarySearch<T: Comparable>(_ sorted: [T], _ needle: T) -> Bool {
    var low = 0
    var high = sorted.count
    while low < high {
      let mid = (low + high) / 2
      if sorted[mid] < needle {
        low = mid + 1
      } else {
        high = mid
      }
    }
    return low < sorted.count && sorted[low] == needle
  }
}

/// The kernel's installed revocation state. One list is current; a train
/// update replaces it only when the replacement is for the update's own
/// train or a later one, and only when revocation stays monotone.
public struct InstalledRevocations {
  public private(set) var current: RevocationList

  public init(initial: RevocationList) {
    current = initial
  }

  public mutating func install(update list: RevocationList) -> Bool {
    guard list.train >= current.train, current.entriesAllPresent(in: list) else { return false }
    current = list
    return true
  }
}

/// The load-time enforcement of section 25.3 item 4. The loader evaluates
/// this after signature verification and before admission: the image's own
/// build identifier, and the serial of every certificate in the signer's
/// chain, are looked up in the current train's list. Any hit revokes the
/// image regardless of signature validity.
public func admissionRevoked(
  buildIdentifier: RevokedBuildIdentifier,
  chainSerials: [RevokedSerial],
  revocations: RevocationList
) -> Bool {
  if revocations.buildIdentifierRevoked(buildIdentifier) { return true }
  for serial in chainSerials where revocations.serialRevoked(serial) { return true }
  return false
}
