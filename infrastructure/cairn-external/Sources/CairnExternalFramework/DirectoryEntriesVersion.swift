//! Content fingerprints for a directory enumeration. A file system whose
//! kernel interface paginates directories needs a version that changes with
//! the entries themselves, so a later page cannot silently continue from a
//! different listing.

/// One visible directory entry reduced to the identity a directory listing
/// presents: its name and the inode the file system gives that name.
public struct DirectoryEntryIdentity: Equatable, Sendable {
  public var name: String
  public var inode: UInt64

  public init(name: String, inode: UInt64) {
    self.name = name
    self.inode = inode
  }
}

/// The FNV-1a mixing Cairn already uses for stable file names. The initial
/// value is the one the original client used; changing it would rename every
/// persisted snapshot cache, so it stays exactly as it is even though it is
/// not the standard constant.
enum Fingerprinting {
  static let offsetBasis: UInt64 = 1_469_598_103_934_665_603
  static let prime: UInt64 = 1_099_511_628_211

  static func mix(_ hash: inout UInt64, byte: UInt8) {
    hash = (hash ^ UInt64(byte)) &* prime
  }

  static func mix(_ hash: inout UInt64, text: String) {
    for byte in text.utf8 {
      mix(&hash, byte: byte)
    }
  }

  /// Integers are mixed big-endian so a fingerprint means the same thing on
  /// every machine and in every process.
  static func mix(_ hash: inout UInt64, integer: UInt64) {
    var ordered = integer.bigEndian
    withUnsafeBytes(of: &ordered) { bytes in
      for byte in bytes {
        mix(&hash, byte: byte)
      }
    }
  }
}

/// `fnv`: the same FNV-1a the Rust client hashes a workspace prefix with.
func fnvHash(_ text: String) -> UInt64 {
  var hash = Fingerprinting.offsetBasis
  Fingerprinting.mix(&hash, text: text)
  return hash
}

/// A nonzero fingerprint of one directory listing. Every name is length-
/// prefixed before its bytes, then followed by its inode, so two entry lists
/// cannot become one byte stream by splitting their names differently. The
/// cost is proportional to the listing being enumerated already; it does not
/// inspect the directory again.
public func directoryEntriesVersion(_ entries: [DirectoryEntryIdentity]) -> UInt64 {
  var hash = Fingerprinting.offsetBasis
  for entry in entries {
    Fingerprinting.mix(&hash, integer: UInt64(entry.name.utf8.count))
    Fingerprinting.mix(&hash, text: entry.name)
    Fingerprinting.mix(&hash, integer: entry.inode)
  }
  return hash == 0 ? 1 : hash
}
