/// The payload on the private bootstrap channel, not a service or Linux
/// descriptor header. Flags and tags are metadata, never capability grants.
public struct StartupIdentity: Equatable {
  /// Revision-1 bootstrap flag bits encoded in the startup payload.
  ///
  /// Only the low three bits are defined by the wire format. The failable
  /// initializer rejects any higher bit so callers cannot accidentally attach
  /// unversioned meaning to reserved metadata.
  public let flags: UInt32
  /// Application, process and job identity words supplied by the launch
  /// environment.
  ///
  /// These are identity metadata only. They do not name capabilities and are
  /// never sufficient authority for an operation. `process` and `job` must be
  /// nonzero; `app` is carried opaquely and may be zero when the bootstrap did
  /// not assign one.
  public let app, process, job: UInt64

  /// Create an identity after applying the revision-1 structural invariants.
  ///
  /// The initializer returns nil when reserved flag bits are nonzero, or when
  /// `process` or `job` is zero. It performs no capability validation because
  /// identity words are metadata, not grants.
  public init?(flags: UInt32, app: UInt64, process: UInt64, job: UInt64) {
    guard flags & ~7 == 0, process != 0, job != 0 else { return nil }
    self.flags = flags
    self.app = app
    self.process = process
    self.job = job
  }

  private static func validTag(_ tag: UInt32) -> Bool {
    (1...16).contains(tag) || tag >= 4096
  }

  // Invariant: Every index into `tags` comes from its own `indices`, and every
  // write into `bytes` lies below `size`, which was compared with `bytes.count`
  // above.
  /// Encode the identity and startup tag table into the bootstrap payload.
  ///
  /// The payload is a little-endian byte protocol: a fixed 48-byte header
  /// followed by one eight-byte record per tag. Tags must be unique, belong to
  /// either the small reserved range or the user-assigned range at 4096 and
  /// above, and no more than 64 may be present. The output buffer is not
  /// touched until those constraints have been validated.
  ///
  /// - Parameters:
  ///   - tags: Startup tags in their intended output order.
  ///   - bytes: Writable backing storage at least `48 + 8 * tags.count` bytes.
  /// - Returns: Exactly the number of payload bytes to send, or nil when the
  ///   tag table or destination capacity is invalid.
  public func encode(tags: UnsafeBufferPointer<UInt32>, into bytes: UnsafeMutableRawBufferPointer)
    -> Int?
  {
    guard tags.count <= 64 else { return nil }
    let size = 48 + 8 * tags.count
    guard bytes.count >= size else { return nil }
    for i in tags.indices {
      guard unsafe Self.validTag(tags[i]) else { return nil }
      for j in 0..<i where unsafe tags[i] == tags[j] { return nil }
    }
    func put(_ value: UInt64, _ at: Int, _ width: Int) {
      for i in 0..<width { unsafe bytes[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(0x5453_5254, 0, 4)
    put(1, 4, 4)
    put(UInt64(tags.count), 8, 4)
    put(UInt64(flags), 12, 4)
    put(app, 16, 8)
    put(process, 24, 8)
    put(job, 32, 8)
    put(0, 40, 8)
    for i in tags.indices {
      unsafe put(UInt64(tags[i]), 48 + 8 * i, 4)
      put(UInt64(i), 52 + 8 * i, 4)
    }
    return size
  }

  // Invariant: `bytes` is exactly 48 + 8n bytes, `received` holds n names and
  // `output` at least n entries (the guard below); every offset read is below
  // 48 + 8n and every index is below n.
  /// Decode a bootstrap payload and install its validated tag-name pairs.
  ///
  /// On failure nothing is installed in `output`. The recipient still owns all
  /// handles from the read and must close them. The byte buffer and received
  /// names must stay immutable for the duration of the call.
  ///
  /// Validation requires an exact payload size, unique valid tags, unique
  /// nonzero received names, in-range record indices and no duplicate use of a
  /// received slot. The decoded identity has already passed the structural
  /// identity initializer; entries written to `output` retain the wire order.
  ///
  /// - Parameters:
  ///   - bytes: Exactly `48 + 8 * received.count` payload bytes.
  ///   - received: Handle names received out of band alongside the payload.
  ///   - output: Storage for at least `received.count` startup entries.
  /// - Returns: The validated identity, or nil when any structural invariant
  ///   fails.
  public static func decode(
    _ bytes: UnsafeRawBufferPointer, received: UnsafeBufferPointer<UInt64>,
    into output: UnsafeMutableBufferPointer<StartupEntry>
  ) -> Self? {
    let n = received.count
    guard n <= 64, output.count >= n, bytes.count == 48 + 8 * n else { return nil }
    func word(_ at: Int) -> UInt32 {
      unsafe UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self))
    }
    func wide(_ at: Int) -> UInt64 {
      unsafe UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self))
    }
    guard word(0) == 0x5453_5254, word(4) == 1, word(8) == UInt32(n), wide(40) == 0,
      let identity = Self(flags: word(12), app: wide(16), process: wide(24), job: wide(32))
    else { return nil }
    var used: UInt64 = 0
    for i in 0..<n {
      let tag = word(48 + 8 * i)
      let index = word(52 + 8 * i)
      guard validTag(tag), index < n, unsafe received[Int(index)] != 0 else { return nil }
      let bit = UInt64(1) << index
      guard used & bit == 0 else { return nil }
      used |= bit
      for j in 0..<i where unsafe word(48 + 8 * j) == tag || received[j] == received[i] { return nil }
    }
    for i in 0..<n {
      unsafe output[i] = StartupEntry(tag: word(48 + 8 * i), name: received[Int(word(52 + 8 * i))])
    }
    return identity
  }
}

/// One decoded startup handle binding.
///
/// The tag describes which startup role the entry occupies; `name` is the
/// received handle name bound to that role. Ownership of the handle remains
/// with the recipient exactly as it did before decoding: decoding associates
/// metadata and never duplicates or transfers the capability.
public struct StartupEntry {
  /// Startup role tag and its associated received handle name.
  public let tag: UInt32, name: UInt64

  /// Create one startup entry.
  ///
  /// The zero default exists so callers can allocate mutable output storage
  /// before `StartupIdentity.decode` validates and installs real entries.
  public init(tag: UInt32 = 0, name: UInt64 = 0) {
    self.tag = tag
    self.name = name
  }
}
