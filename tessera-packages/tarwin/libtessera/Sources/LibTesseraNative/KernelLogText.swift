import Synchronization

// LibTessera.md section 20.1 `Log.kernelText`. On Tarwin the logger service
// reaches the kernel's log through the canonical shared ring of Tarwin.md
// section 28.1 rather than through a second system call. This is the
// allocation-free reading composition over that ring. The kernel side owns
// the writer; this file owns the user-side text reader, with parity tests
// against the production writer rather than a dependency on kernel code in
// every program.

/// Geometry of the canonical kernel log ring (Tarwin.md section 28.1). All
/// fields are little-endian. Positions count fixed records without wrapping;
/// a record sequence's slot is the sequence modulo the power-of-two capacity.
public enum KernelLogTextRingLayout {
  public static let magic: UInt32 = 0x474C_4B54  // "TKLG"
  public static let version: UInt16 = 1
  public static let recordBytes: UInt64 = 288
  public static let payloadBytes = 256
  public static let pageBytes: UInt64 = 4096
  public static let headOffset = 64
  public static let tailOffset = 128
  public static let lostOffset = 192
  public static let recordsOffset: UInt64 = 4096

  /// Section 32's ring geometry: 64 through 65,536 records, a power of two.
  public static func validCapacity(_ capacity: UInt64) -> Bool {
    capacity >= 64 && capacity <= 65_536 && capacity & (capacity - 1) == 0
  }

  /// Whole pages a ring of `capacity` records occupies.
  public static func regionBytes(capacity: UInt64) -> UInt64? {
    guard validCapacity(capacity) else { return nil }
    let bytes = recordsOffset + capacity * recordBytes
    return (bytes + pageBytes - 1) & ~(pageBytes - 1)
  }
}

@inline(__always)
private func kernelLogTextRingWord(
  _ base: UnsafeMutableRawPointer, _ offset: Int
) -> UnsafeMutablePointer<Atomic<UInt64>> {
  (base + offset).assumingMemoryBound(to: Atomic<UInt64>.self)
}

/// The logger service's mapped view of the canonical kernel log ring. The
/// view copies nothing and owns nothing; the service keeps the backing Memory
/// object and mapping alive. Header geometry is validated once, while head,
/// tail and record bytes remain untrusted shared evidence on every read.
public struct KernelLogTextRing: @unchecked Sendable {
  private let base: UnsafeMutableRawPointer
  public let capacity: UInt64

  /// Nil unless `mapping` starts with a version-1 kernel-log header whose
  /// geometry fits inside the mapping.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let base = mapping.baseAddress,
      UInt64(mapping.count) >= KernelLogTextRingLayout.recordsOffset,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    var first: UInt64 = 0
    var second: UInt64 = 0
    for index in 0..<8 {
      first |= UInt64(base.load(fromByteOffset: index, as: UInt8.self)) << UInt64(index * 8)
      second |= UInt64(base.load(fromByteOffset: 8 + index, as: UInt8.self)) << UInt64(index * 8)
    }
    guard first & 0xffff_ffff == UInt64(KernelLogTextRingLayout.magic),
      (first >> 32) & 0xffff == UInt64(KernelLogTextRingLayout.version),
      first >> 48 == KernelLogTextRingLayout.recordBytes,
      second >> 32 == 0,
      let bytes = KernelLogTextRingLayout.regionBytes(capacity: second),
      UInt64(mapping.count) >= bytes
    else { return nil }
    self.base = base
    capacity = second
  }

  /// Records the kernel has published.
  public func head() -> UInt64 {
    kernelLogTextRingWord(base, KernelLogTextRingLayout.headOffset).pointee.load(
      ordering: .acquiring)
  }

  /// Records already taken from the ring. This reader never changes it.
  public func tail() -> UInt64 {
    kernelLogTextRingWord(base, KernelLogTextRingLayout.tailOffset).pointee.load(
      ordering: .acquiring)
  }

  /// Byte `index` of record slot `slot`; nil outside the ring.
  public func copyByte(_ slot: UInt64, _ index: UInt64) -> UInt8? {
    guard slot < capacity, index < KernelLogTextRingLayout.recordBytes else { return nil }
    return base.load(
      fromByteOffset: Int(
        KernelLogTextRingLayout.recordsOffset + slot * KernelLogTextRingLayout.recordBytes + index),
      as: UInt8.self)
  }
}

/// One fixed canonical kernel-log record copied out of shared memory. The
/// payload is inline storage because the reading profile forbids allocation.
private struct KernelLogTextRecord {
  var monotonicNanos: UInt64
  var level: UInt8
  var length: Int
  var bytes: InlineArray<256, UInt8>
}

/// Parse the canonical 288-byte record through byte reads. Byte zero is the
/// record version, byte one the kernel category, byte two the level, byte
/// three truncation, bytes four and five length, bytes six and seven zero,
/// bytes eight through fifteen Monotonic nanoseconds, bytes sixteen through
/// thirty-one zero, and bytes thirty-two onward the zero-padded payload.
private func parseKernelLogTextRecord(
  slot: UInt64, view: KernelLogTextRing
) -> KernelLogTextRecord? {
  func byte(_ index: UInt64) -> UInt8 { view.copyByte(slot, index) ?? 0 }
  guard byte(0) == 1, byte(1) <= 16, byte(2) <= 6, byte(3) <= 1 else { return nil }
  let length = Int(byte(4)) | Int(byte(5)) << 8
  guard length <= KernelLogTextRingLayout.payloadBytes else { return nil }
  for index in 6..<8 where byte(UInt64(index)) != 0 { return nil }
  var monotonic: UInt64 = 0
  for index in 0..<8 { monotonic |= UInt64(byte(UInt64(8 + index))) << UInt64(index * 8) }
  for index in 16..<32 where byte(UInt64(index)) != 0 { return nil }
  var record = KernelLogTextRecord(
    monotonicNanos: monotonic, level: byte(2), length: length,
    bytes: InlineArray<256, UInt8>(repeating: 0))
  for index in 0..<KernelLogTextRingLayout.payloadBytes {
    let value = byte(UInt64(32 + index))
    guard index < length || value == 0 else { return nil }
    record.bytes[index] = value
  }
  return record
}

/// The non-destructive reader behind `Log.kernelText` on Tarwin.
///
/// The value borrows the mapped kernel log ring; the service keeps the Memory
/// object and mapping alive for exactly as long as it uses the reader. Reading
/// never advances the ring's consumer tail: the logger service's ordinary
/// drain remains the only owner of consumption. A ring whose self-describing
/// header or geometry is not the version-1 kernel log ring has no reader.
///
/// Text production is bounded by the requested byte limit, not by the number
/// of entries or the age of the ring. The reader walks backwards only until it
/// has enough complete newest lines, then formats those lines forwards. This
/// keeps a read constant-cost as boot history and ring capacity grow.
public struct KernelLogTextReader: @unchecked Sendable {
  public let view: KernelLogTextRing

  /// Bounded publication races retried before the caller is asked to retry.
  /// One retry means the consumer tail moved while records were being copied;
  /// in an unattended ring that is the overwrite boundary the writer publishes
  /// before reusing a slot.
  public static let raceAttempts = 8

  /// The longest line one ring record can produce: a twenty-digit seconds
  /// field, the fixed level and timestamp punctuation, the 256-byte payload
  /// and the terminating newline.
  public static let maximumLineBytes = 20 + 256 + 14

  /// Take `mapping` as the canonical kernel log ring. Nil when its header or
  /// geometry is not the ring the kernel publishes.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let view = KernelLogTextRing(mapping: mapping) else { return nil }
    self.view = view
  }

  @inline(__always)
  private static func decimalDigits(_ value: UInt64) -> Int {
    var value = value
    var digits = 1
    while value >= 10 {
      value /= 10
      digits += 1
    }
    return digits
  }

  @inline(__always)
  private static func timestampWidth(_ nanoseconds: UInt64) -> Int {
    max(5, decimalDigits(nanoseconds / 1_000_000_000))
  }

  /// Bytes in one complete dmesg-form line. The integer seconds field is at
  /// least five columns wide, as a kernel log timestamp is printed, and the
  /// fraction is microseconds because the record carries nanoseconds.
  private static func lineBytes(_ entry: KernelLogTextRecord) -> Int {
    timestampWidth(entry.monotonicNanos) + entry.length + 14
  }

  private static func putDecimal(
    _ value: UInt64, into line: UnsafeMutableRawBufferPointer, at index: inout Int
  ) {
    let digits = decimalDigits(value)
    var divisor: UInt64 = 1
    for _ in 1..<digits { divisor *= 10 }
    var rest = value
    while true {
      line[index] = UInt8(48 + rest / divisor)
      index += 1
      rest %= divisor
      if divisor == 1 { break }
      divisor /= 10
    }
  }

  /// Format one validated entry into `line`, which is always large enough
  /// because `maximumLineBytes` covers the largest timestamp and payload.
  private static func format(
    _ entry: KernelLogTextRecord, into line: UnsafeMutableRawBufferPointer
  ) -> Int {
    var index = 0
    line[index] = 60  // <
    index += 1
    line[index] = 48 + entry.level
    index += 1
    line[index] = 62  // >
    index += 1
    line[index] = 91  // [
    index += 1
    let seconds = entry.monotonicNanos / 1_000_000_000
    let digits = decimalDigits(seconds)
    for _ in digits..<5 {
      line[index] = 32
      index += 1
    }
    putDecimal(seconds, into: line, at: &index)
    line[index] = 46  // .
    index += 1
    var divisor: UInt64 = 100_000
    let microseconds = (entry.monotonicNanos % 1_000_000_000) / 1_000
    while true {
      line[index] = UInt8(48 + microseconds / divisor % 10)
      index += 1
      if divisor == 1 { break }
      divisor /= 10
    }
    line[index] = 93  // ]
    index += 1
    line[index] = 32
    index += 1
    for payload in 0..<entry.length {
      line[index] = entry.bytes[payload]
      index += 1
    }
    line[index] = 10
    index += 1
    return index
  }

  /// Read one record sequence after checking that it is inside the ring's
  /// retained publication snapshot. Fixed kernel records are copied and
  /// validated as a whole; malformed reserved bytes, enumerants, lengths or
  /// payload padding are bad shared evidence rather than printable text.
  private func entry(
    _ sequence: UInt64, oldest: UInt64, head: UInt64
  ) -> KernelLogTextRecord? {
    guard sequence >= oldest, sequence < head else { return nil }
    let slot = sequence & (view.capacity - 1)
    return parseKernelLogTextRecord(slot: slot, view: view)
  }

  /// Copy the newest `limit` bytes of the kernel log into `out` without
  /// consuming the ring. The answer ends immediately after the newest complete
  /// line. When the retained text is longer than `limit`, exactly `limit`
  /// bytes are returned and the first line may therefore begin part-way through
  /// it; otherwise the first line is complete too.
  ///
  /// `out` must have room for every requested byte. A short output throws
  /// `bufferTooSmall` with `limit` in its detail word before any byte is
  /// written. A zero limit is `invalidArgument`, exactly as the contract's
  /// zero-length kernel-text request is impossible to interpret. Malformed
  /// ring evidence is `badState`; a consumer tail that keeps moving through
  /// every bounded copy attempt is `shouldWait`. Geometry failures write
  /// nothing; failures after validation zero the requested output rather than
  /// leaving it partially printable.
  public func read(limit: Int, into out: UnsafeMutableRawBufferPointer) throws(TesseraError)
    -> Int
  {
    guard limit > 0 else { throw TesseraError(.invalidArgument) }
    guard out.count >= limit else {
      throw TesseraError(.bufferTooSmall, detail: UInt64(limit))
    }
    do throws(TesseraError) {
      return try readUnchecked(limit: limit, into: out)
    } catch {
      for index in 0..<min(limit, out.count) { out[index] = 0 }
      throw error
    }
  }

  private func readUnchecked(limit: Int, into out: UnsafeMutableRawBufferPointer)
    throws(TesseraError) -> Int
  {
    for _ in 0..<Self.raceAttempts {
      let head = view.head()
      let tail = view.tail()
      guard tail <= head else { throw TesseraError(.badState) }
      let oldest = max(tail, head > view.capacity ? head - view.capacity : 0)
      var total = 0
      var first = head
      var sequence = head
      while sequence > oldest {
        sequence -= 1
        guard let record = entry(sequence, oldest: oldest, head: head) else {
          throw TesseraError(.badState)
        }
        total += Self.lineBytes(record)
        first = sequence
        if total >= limit { break }
      }
      if first == head {
        if view.tail() == tail { return 0 }
        continue
      }

      // The first line contributes only its suffix when the retained text is
      // longer than the requested byte window. Later lines are complete.
      let leadingBytesToSkip = total > limit ? total - limit : 0
      var written = 0
      sequence = first
      while sequence < head {
        guard let record = entry(sequence, oldest: oldest, head: head) else {
          throw TesseraError(.badState)
        }
        var storage = InlineArray<320, UInt8>(repeating: 0)
        let lineLength = withUnsafeMutableBytes(of: &storage) { raw in
          Self.format(record, into: raw)
        }
        let skip = sequence == first ? leadingBytesToSkip : 0
        let count = lineLength - skip
        guard count >= 0, written + count <= limit else { throw TesseraError(.badState) }
        withUnsafeBytes(of: &storage) { raw in
          UnsafeMutableRawBufferPointer(rebasing: out[written..<(written + count)])
            .copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[skip..<lineLength]))
        }
        written += count
        sequence += 1
      }

      // A head-only change is safe: in an attended ring an unpublished record
      // cannot overwrite entries before the old head, while an unattended
      // overwrite publishes the tail movement that this check catches. A
      // changed tail means one of the copied slots may have been reused, so
      // the whole snapshot is discarded and retried rather than repaired.
      if view.tail() == tail { return written }
    }
    throw TesseraError(.shouldWait)
  }
}

extension LibTessera {
  /// `Log.kernelText` over Tarwin's shared kernel-log ring.
  ///
  /// This composition never enters the kernel: authority is already the
  /// logger service's possession of the ring Memory object. It consumes no
  /// entries, so ordinary log draining and panic evidence are unchanged.
  /// `ring` borrows its mapping; the answer is the exact byte count written
  /// to `out` and follows `KernelLogTextReader.read`'s newest-complete-line
  /// contract.
  public func logKernelText(
    ring: KernelLogTextReader, limit: Int, out: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    try ring.read(limit: limit, into: out)
  }
}
