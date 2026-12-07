import Synchronization

// §28.2 and LibTessera §20.1: whether a user trace category is recorded is a
// bit of a shared page, so a disabled category costs the writing thread one
// load and no kernel entry. The trace service is the bitmap's only writer;
// the page is mapped read-only to the threads whose LibTessera rings consult
// it. The bit hash is the canonical wire rule both sides use.
public enum UserTraceEnableLayout {
  /// Whether `bytes` is a valid bitmap size: a power of two from 8 to
  /// 16,384 bytes (64 to 131,072 bits).
  public static func validBitmapBytes(_ bytes: UInt64) -> Bool {
    bytes >= 8 && bytes <= 16_384 && bytes & (bytes - 1) == 0
  }

  /// 64-bit FNV-1a over a category's bytes. Nil for a category LibTessera
  /// cannot spell: empty or longer than a user trace record's category.
  public static func categoryHash(
    bytes count: UInt64, byte: (UInt64) -> UInt8
  ) -> UInt64? {
    guard count >= 1, count <= UserTraceLayout.maxCategory else { return nil }
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    var index: UInt64 = 0
    while index < count {
      hash ^= UInt64(byte(index))
      hash = hash &* 0x0000_0100_0000_01b3
      index += 1
    }
    return hash
  }

  /// The bit of `hash` in a bitmap of `bitCount` bits, a power of two.
  /// Collisions may enable a category nobody asked for, which LibTessera and
  /// the trace service both permit; they must never disable one that is asked
  /// for, which the service-side reference counts below prevent.
  @inlinable @inline(__always)
  public static func bit(hash: UInt64, bitCount: UInt64) -> UInt64 {
    (hash ^ (hash >> 32)) & (bitCount - 1)
  }
}

/// The trace service's writing end of one shared category-enable bitmap.
/// `references` is service-private fixed storage, one `UInt16` count per bit;
/// it makes overlapping category hashes safe when several recordings enable
/// categories that collide. The service serializes calls to this value (one
/// writer); readers in user threads use atomic word loads.
///
/// The shared bitmap must already have been initialized exactly once, normally
/// by `UserTraceEnableMemory` before the Memory object is mapped. Initialization
/// here zeroes only the service-private references. Enabling a bit already
/// enabled by another recording still counts the new recording, and only the
/// last disable clears the shared bit. Enable fails when a bit's fixed
/// reference count is full rather than wrapping into a false disable.
public struct UserTraceEnableBitmap {
  private let words: UnsafeMutablePointer<Atomic<UInt64>>
  private let references: UnsafeMutableBufferPointer<UInt16>
  public let bitCount: UInt64

  public init?(
    bitmap: UnsafeMutableRawBufferPointer,
    references: UnsafeMutableBufferPointer<UInt16>
  ) {
    guard let base = bitmap.baseAddress,
      UserTraceEnableLayout.validBitmapBytes(UInt64(bitmap.count)),
      UInt(bitPattern: base) % 8 == 0,
      UInt64(references.count) == UInt64(bitmap.count) * 8,
      references.baseAddress != nil
    else { return nil }
    // Invariant: `bitmap` was initialized exactly once before sharing, normally
    // by `UserTraceEnableMemory`; this service value only binds those atomic
    // words. Reinitializing them here would erase bits another composition
    // already published through the canonical object initialization order.
    words = base.assumingMemoryBound(to: Atomic<UInt64>.self)
    var index = 0
    while index < references.count {
      references[index] = 0
      index += 1
    }
    bitCount = UInt64(bitmap.count) * 8
    self.references = references
  }

  /// Whether `hash`'s bit is currently published to user threads.
  public func enabled(hash: UInt64) -> Bool {
    let bit = UserTraceEnableLayout.bit(hash: hash, bitCount: bitCount)
    return (words + Int(bit >> 6)).pointee.load(ordering: .acquiring)
      & (UInt64(1) << (bit & 63)) != 0
  }

  /// Add one recording's reference to `hash`'s category bit.
  public mutating func enable(hash: UInt64) -> Bool {
    let bit = UserTraceEnableLayout.bit(hash: hash, bitCount: bitCount)
    let index = Int(bit)
    guard references[index] < UInt16.max else { return false }
    references[index] += 1
    guard references[index] == 1 else { return true }
    let word = words + Int(bit >> 6)
    let mask = UInt64(1) << (bit & 63)
    let old = word.pointee.load(ordering: .relaxed)
    word.pointee.store(old | mask, ordering: .releasing)
    return true
  }

  /// Remove one recording's reference. False when the bit had no reference;
  /// the shared bitmap is unchanged in that case.
  public mutating func disable(hash: UInt64) -> Bool {
    let bit = UserTraceEnableLayout.bit(hash: hash, bitCount: bitCount)
    let index = Int(bit)
    guard references[index] != 0 else { return false }
    references[index] -= 1
    guard references[index] == 0 else { return true }
    let word = words + Int(bit >> 6)
    let mask = UInt64(1) << (bit & 63)
    let old = word.pointee.load(ordering: .relaxed)
    word.pointee.store(old & ~mask, ordering: .releasing)
    return true
  }
}

/// The zero-system-call reading end of one shared category-enable bitmap.
///
/// LibTessera or a thread runtime binds this value after the kernel maps the
/// enable Memory object read-only into its process. It never initializes or
/// mutates the shared bytes: every probe is one folded-hash bit calculation,
/// one acquire word load and one compare. Hash collisions may enable an extra
/// category by design; they can never disable a category the service still
/// has referenced. The caller keeps the mapping alive for the lifetime of the
/// value.
public struct UserTraceEnableReader: @unchecked Sendable {
  private let words: UnsafePointer<Atomic<UInt64>>
  public let bitCount: UInt64

  /// Bind an already initialized bitmap prefix. Nil when its length is not a
  /// canonical bitmap size or its base is not 64-bit aligned.
  // Invariant: `bitmap` is the exact initialized shared bitmap prefix of a
  // live mapping, initialized by `UserTraceEnableMemory` or an equivalent
  // kernel composition before userspace first reads it.
  public init?(bitmap: UnsafeRawBufferPointer) {
    guard let base = bitmap.baseAddress,
      UserTraceEnableLayout.validBitmapBytes(UInt64(bitmap.count)),
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    words = base.assumingMemoryBound(to: Atomic<UInt64>.self)
    bitCount = UInt64(bitmap.count) * 8
  }

  /// Whether the category hash's folded bit is currently enabled.
  public func enabled(hash: UInt64) -> Bool {
    let bit = UserTraceEnableLayout.bit(hash: hash, bitCount: bitCount)
    return (words + Int(bit >> 6)).pointee.load(ordering: .acquiring)
      & (UInt64(1) << (bit & 63)) != 0
  }

  /// Whether a category byte string is enabled. Malformed categories are not
  /// enabled; this is a producer-side admission result, never transport loss.
  public func categoryEnabled(bytes count: UInt64, byte: (UInt64) -> UInt8) -> Bool {
    guard let hash = UserTraceEnableLayout.categoryHash(bytes: count, byte: byte) else {
      return false
    }
    return enabled(hash: hash)
  }
}
