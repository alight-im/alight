import TarwinNetIPv6

/// Fixed-memory snapshot of one LibTessera buffer vector (decision
/// NET-036). An entry is the caller virtual address and exact byte length
/// of one span; the table copies no payload and pins nothing by itself.
/// Endpoint admission owns those operations. What this type removes from
/// the hot operation object is the variable Swift array of span records:
/// once admitted, every pass reads the same inline words.
///
/// The validation is the buffer-vector contract already implemented for
/// Endpoint calls: a nonzero length requires a nonzero address, one length
/// is at most 2^30 bytes, and one logical vector is at most 2^31 bytes.
/// Empty spans are retained because they are exact vector geometry even
/// though copy loops skip them. `appendEncoded` validates each message
/// vector independently, so a table used by a batched operation may hold
/// several vectors whose concatenated aggregate is larger than one vector's
/// limit; every message boundary remains explicit in the caller's indexes.
///
/// All state lives in words the owner supplies. Copies of this value name
/// the same storage. Layout:
///   0 entries held, 1 entry capacity, 2 total payload bytes, 3 format
///   mark, 4...7 unused, then two words an entry: address and length.
public struct EndpointVectorTable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 8
  private static let hCount = 0
  private static let hCapacity = 1
  private static let hBytes = 2
  private static let hMark = 3
  private static let mark: UInt64 = 0x4570_5665_6374_3031

  /// Representation limit of one table. Endpoint surfaces choose smaller
  /// explicit vector limits; this only keeps index arithmetic exact.
  public static var capacityLimit: Int { 1 << 24 }
  /// The most bytes one span and one logical vector may name under the
  /// endpoint buffer contract.
  public static var spanByteLimit: UInt64 { 1 << 30 }
  public static var totalByteLimit: UInt64 { 1 << 31 }

  /// Words of storage for `capacity` vector entries; nil outside
  /// 1...capacityLimit.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit,
      capacity <= (Int.max - header) / 2
    else { return nil }
    return header + capacity * 2
  }

  /// Format `storage` as an empty vector table. Nil when the capacity is
  /// invalid or the storage is shorter than `storageWords(capacity:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed
    else { return nil }
    words = storage
    for index in 0..<needed { words[index] = 0 }
    words[Self.hCapacity] = UInt64(capacity)
    words[Self.hMark] = Self.mark
  }

  /// Use storage already formatted as a vector table. Nil when its header,
  /// entry lengths or aggregate byte count violate the vector contract.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[Self.hMark] == Self.mark,
      storage[Self.hCapacity] >= 1, storage[Self.hCapacity] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[Self.hCapacity])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      storage[Self.hCount] <= storage[Self.hCapacity]
    else { return nil }
    let count = Int(storage[Self.hCount])
    var total: UInt64 = 0
    var index = 0
    while index < count {
      let at = Self.header + index * 2
      let address = storage[at]
      let length = storage[at + 1]
      guard length <= Self.spanByteLimit, length == 0 || address != 0
      else { return nil }
      // count and length are representation-bounded, so this exact sum
      // cannot overflow: at most 2^24 entries of at most 2^30 bytes.
      total += length
      index += 1
    }
    guard total == storage[Self.hBytes] else { return nil }
    words = storage
  }

  /// Entries admitted into the table.
  public var count: Int { Int(words[Self.hCount]) }
  /// Entries the storage was formatted to hold.
  public var capacity: Int { Int(words[Self.hCapacity]) }
  /// Total bytes in the logical concatenation.
  public var bytes: UInt64 { words[Self.hBytes] }
  public var isEmpty: Bool { count == 0 }

  private static func valid(address: UInt64, length: UInt64, total: UInt64) -> Bool {
    length <= spanByteLimit && (length == 0 || address != 0)
      && total <= totalByteLimit - length
  }

  /// Append one already validated span. False, changing nothing, when the
  /// table is full or the span would violate the byte or address contract.
  @discardableResult
  public func append(address: UInt64, length: Int) -> Bool {
    guard length >= 0, count < capacity else { return false }
    let lengthWord = UInt64(length)
    let total = words[Self.hBytes]
    guard Self.valid(address: address, length: lengthWord, total: total) else { return false }
    let at = Self.header + count * 2
    words[at] = address
    words[at + 1] = lengthWord
    words[Self.hBytes] = total + lengthWord
    words[Self.hCount] = UInt64(count + 1)
    return true
  }

  /// The span `index` entries after the first, or nil outside the live
  /// entries. The returned length is exactly the encoded little-endian
  /// caller contract validated at admission.
  public func entry(at index: Int) -> (address: UInt64, length: Int)? {
    guard index >= 0, index < count else { return nil }
    let at = Self.header + index * 2
    return (words[at], Int(words[at + 1]))
  }

  /// Read one little-endian unsigned word of `width` bytes at `offset`.
  /// The caller proves the range is inside the packet.
  private static func littleEndian(_ packet: PacketBytes, at offset: Int, width: Int) -> UInt64 {
    var value: UInt64 = 0
    var index = 0
    while index < width {
      value |= UInt64(packet[offset + index]) << UInt64(index * 8)
      index += 1
    }
    return value
  }

  /// Validate one encoded logical vector in one pass. Batch admission
  /// calls this once per message, so the 2^31 aggregate limit applies to
  /// that message rather than to every message in the table together.
  private func validEncoded(_ packet: PacketBytes, count: Int) -> Bool {
    guard count >= 0, count <= packet.count / 16 else { return false }
    var total: UInt64 = 0
    var index = 0
    while index < count {
      let at = index * 16
      let address = Self.littleEndian(packet, at: at, width: 8)
      let length = Self.littleEndian(packet, at: at + 8, width: 8)
      guard Self.valid(address: address, length: length, total: total) else { return false }
      total += length
      index += 1
    }
    return true
  }

  /// Install entries whose full vector has already been validated. Doing
  /// this as a second pass is what makes malformed input leave the table
  /// untouched. This does not use `append`: that public operation builds
  /// one logical vector and therefore applies the one-vector byte limit,
  /// while an encoded batch entry has already had that limit applied to
  /// its own message. The representation-wide capacity and span bounds
  /// still make the aggregate byte sum exact.
  private func installEncoded(_ packet: PacketBytes, count: Int) {
    var index = 0
    while index < count {
      let at = index * 16
      let address = Self.littleEndian(packet, at: at, width: 8)
      let length = Self.littleEndian(packet, at: at + 8, width: 8)
      let entry = Self.header + self.count * 2
      words[entry] = address
      words[entry + 1] = length
      words[Self.hBytes] += length
      words[Self.hCount] = UInt64(self.count + 1)
      index += 1
    }
  }

  /// Replace the table with the first `count` encoded LibTessera buffer
  /// entries in `packet` (16 bytes each: little-endian address, then
  /// little-endian length). The whole vector is validated before the first
  /// entry is installed, so a malformed vector leaves the prior table
  /// unchanged rather than exposing a valid-looking prefix.
  @discardableResult
  public func decode(_ packet: PacketBytes, count: Int) -> Bool {
    guard count >= 0, count <= capacity,
      validEncoded(packet, count: count)
    else { return false }
    removeAll()
    installEncoded(packet, count: count)
    return true
  }

  /// Append one encoded vector after the entries already held, preserving
  /// message boundaries for a batched endpoint operation. The whole vector
  /// is validated before the first entry is installed: a false result adds
  /// no prefix and leaves both the count and aggregate byte total unchanged.
  @discardableResult
  public func appendEncoded(_ packet: PacketBytes, count: Int) -> Bool {
    guard count >= 0, count <= capacity - self.count,
      validEncoded(packet, count: count)
    else { return false }
    installEncoded(packet, count: count)
    return true
  }

  /// Forget every entry. Span words become unreachable because the count
  /// and byte total are zero.
  public func removeAll() {
    words[Self.hCount] = 0
    words[Self.hBytes] = 0
  }

  /// An independent read cursor over one table. Copies of the cursor share
  /// only the immutable table memory; each keeps its own position.
  public struct Cursor {
    public let table: EndpointVectorTable
    public private(set) var index = 0

    public init(table: EndpointVectorTable) { self.table = table }

    /// The next entry in vector order, including zero-length entries.
    public mutating func next() -> (address: UInt64, length: Int)? {
      guard let entry = table.entry(at: index) else { return nil }
      index += 1
      return entry
    }
  }

  /// A cursor at the first entry.
  public var cursor: Cursor { Cursor(table: self) }
}
