import TarwinNetIPv6

/// A fixed-memory batch of pinned span lists for one datagram operation
/// (decision NET-081). Each message's spans are one `NetScatter`; the batch
/// only arranges those immutable kernel snapshots in owner memory so a
/// sendmany or receivemany operation does not need one Swift object per
/// message. A span address is evidence already pinned by the caller's I/O
/// admission: this type never pins, copies or independently retains user
/// memory.
///
/// All state lives in words the owner supplies, sized by
/// `storageWords(messages:vectors:)`. `messages` is the fixed message-slot
/// geometry and `vectors` the fixed total span geometry across every
/// message. Per-message scatter headers occupy their own fixed words, so a
/// batch of many small messages honestly costs more than one message using
/// the same number of spans. A full message or span geometry refuses the
/// message and changes nothing.
///
/// Copies of this value name the same storage. The owning serialized worker
/// mutates it; readers copy independent `NetScatter` cursors over the same
/// immutable spans.
///
/// Word layout:
///   0 messages added, 1 message limit, 2 total span limit,
///   3 payload words used, 4 span slots used, 5 format mark,
///   6...7 unused,
///   then one index word per message slot, holding that message's offset
///   in payload words,
///   then the payload words. Each message is one self-contained
///   `NetScatter` image: two header words followed by two words a span.
public struct DatagramScatterBatch {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 8
  private static let hCount = 0
  private static let hMessages = 1
  private static let hVectors = 2
  private static let hPayloadUsed = 3
  private static let hSpansUsed = 4
  private static let hMark = 5
  private static let mark: UInt64 = 0x4467_5363_6174_4231

  /// The largest message or total-span geometry one batch can represent.
  /// This is a representation limit, not endpoint policy: the composition
  /// chooses smaller fixed limits from the endpoint surface it implements.
  public static var geometryLimit: Int { 1 << 24 }

  private static func payloadWords(messages: Int, vectors: Int) -> Int? {
    guard messages <= (Int.max / 2), vectors <= (Int.max / 2),
      messages + vectors <= Int.max / 2
    else { return nil }
    return 2 * (messages + vectors)
  }

  /// Words of storage for `messages` message slots and `vectors` total
  /// spans. Nil when either geometry is zero or outside the representation
  /// limit. Both counts are explicit memory geometry; a message always has
  /// at least one span in the operations this storage serves.
  public static func storageWords(messages: Int, vectors: Int) -> Int? {
    guard messages >= 1, messages <= geometryLimit,
      vectors >= 1, vectors <= geometryLimit,
      let payload = payloadWords(messages: messages, vectors: vectors)
    else { return nil }
    guard messages <= Int.max - header - payload else { return nil }
    return header + messages + payload
  }

  private static func payloadCapacity(messages: Int, vectors: Int) -> Int {
    // Invariant: every caller reaches this only after storageWords proved
    // the arithmetic exact.
    2 * (messages + vectors)
  }

  private static func payloadBase(messageLimit: Int) -> Int {
    header + messageLimit
  }

  /// Format `storage` as an empty batch. Nil when the geometry is invalid
  /// or the storage is shorter than `storageWords(messages:vectors:)`.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, messages: Int, vectors: Int
  ) {
    guard let needed = Self.storageWords(messages: messages, vectors: vectors),
      storage.count >= needed
    else { return nil }
    words = storage
    for index in 0..<needed { words[index] = 0 }
    words[Self.hMessages] = UInt64(messages)
    words[Self.hVectors] = UInt64(vectors)
    words[Self.hMark] = Self.mark
  }

  /// Use storage already formatted as a batch. Nil when the header, index
  /// or variable-size scatter layout is inconsistent with the geometry the
  /// header claims. This validation is owner-memory evidence, not a trust
  /// boundary: after attachment the same serialization and ownership rules
  /// as every fixed table apply.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[Self.hMark] == Self.mark,
      storage[Self.hMessages] >= 1, storage[Self.hMessages] <= UInt64(Self.geometryLimit),
      storage[Self.hVectors] >= 1, storage[Self.hVectors] <= UInt64(Self.geometryLimit)
    else { return nil }
    let messages = Int(storage[Self.hMessages])
    let vectors = Int(storage[Self.hVectors])
    guard let needed = Self.storageWords(messages: messages, vectors: vectors),
      storage.count >= needed,
      storage[Self.hCount] <= storage[Self.hMessages],
      storage[Self.hSpansUsed] <= storage[Self.hVectors]
    else { return nil }
    let payloadCapacity = Self.payloadCapacity(messages: messages, vectors: vectors)
    guard storage[Self.hPayloadUsed] <= UInt64(payloadCapacity) else { return nil }
    let count = Int(storage[Self.hCount])
    let payloadUsed = Int(storage[Self.hPayloadUsed])
    let spansUsed = Int(storage[Self.hSpansUsed])

    let base = Self.payloadBase(messageLimit: messages)
    var previousEnd = 0
    var measuredSpans = 0
    var index = 0
    while index < count {
      let rawOffset = storage[Self.header + index]
      guard rawOffset <= UInt64(payloadUsed) else { return nil }
      let offset = Int(rawOffset)
      guard offset >= previousEnd else { return nil }
      let end: Int
      if index + 1 < count {
        let rawEnd = storage[Self.header + index + 1]
        guard rawEnd <= UInt64(payloadUsed) else { return nil }
        end = Int(rawEnd)
      } else {
        end = payloadUsed
      }
      guard end > offset, end - offset >= 2, (end - offset) % 2 == 0 else { return nil }
      let spans = (end - offset - 2) / 2
      guard spans >= 1, spans <= vectors, measuredSpans <= vectors - spans else { return nil }
      let scatterStart = base + offset
      let scatterEnd = base + end
      guard scatterEnd <= storage.count,
        NetScatter(
          attaching: UnsafeMutableBufferPointer(rebasing: storage[scatterStart..<scatterEnd]))
          != nil
      else { return nil }
      measuredSpans += spans
      previousEnd = end
      index += 1
    }
    guard previousEnd == payloadUsed, measuredSpans == spansUsed else { return nil }
    words = storage
  }

  /// Messages currently in the batch.
  public var count: Int { Int(words[Self.hCount]) }
  /// Message slots the storage was formatted with.
  public var messageLimit: Int { Int(words[Self.hMessages]) }
  /// Total span slots the storage was formatted with.
  public var vectorLimit: Int { Int(words[Self.hVectors]) }
  /// Span slots already reserved by messages.
  public var spansUsed: Int { Int(words[Self.hSpansUsed]) }
  public var isEmpty: Bool { count == 0 }

  private func payloadBase() -> Int { Self.payloadBase(messageLimit: messageLimit) }

  private func payloadCapacity() -> Int {
    Self.payloadCapacity(messages: messageLimit, vectors: vectorLimit)
  }

  private func scatterRange(at message: Int) -> Range<Int>? {
    guard message >= 0, message < count else { return nil }
    let start = Int(words[Self.header + message])
    let end = message + 1 < count
      ? Int(words[Self.header + message + 1])
      : Int(words[Self.hPayloadUsed])
    guard end > start else { return nil }
    return start..<end
  }

  /// Begin a message with exactly `spans` span slots. The message becomes
  /// the newest complete entry immediately; its scatter starts empty and is
  /// filled with `add`. False, changing nothing, when no message slot or
  /// not enough total span geometry remains.
  @discardableResult
  public func beginMessage(spans: Int) -> Bool {
    guard count < messageLimit, spans >= 1, spans <= vectorLimit - spansUsed,
      let scatterWords = NetScatter.storageWords(spans: spans)
    else { return false }
    let used = Int(words[Self.hPayloadUsed])
    guard scatterWords <= payloadCapacity() - used else { return false }
    let message = count
    let start = payloadBase() + used
    let end = start + scatterWords
    // Invariant: `end` is inside the formatted storage because `used` and
    // `scatterWords` were checked against the payload capacity derived from
    // the same formatted geometry.
    guard
      NetScatter(
        formatting: UnsafeMutableBufferPointer(rebasing: words[start..<end]), spans: spans)
        != nil
    else { return false }
    words[Self.header + message] = UInt64(used)
    words[Self.hPayloadUsed] = UInt64(used + scatterWords)
    words[Self.hSpansUsed] = UInt64(spansUsed + spans)
    words[Self.hCount] = UInt64(message + 1)
    return true
  }

  /// The scatter of `message`, in insertion order. Its copy cursor is
  /// independent; the span list itself is immutable batch memory.
  public func scatter(at message: Int) -> NetScatter? {
    guard let range = scatterRange(at: message) else { return nil }
    let start = payloadBase() + range.lowerBound
    let end = payloadBase() + range.upperBound
    guard end <= words.count else { return nil }
    return NetScatter(attaching: UnsafeMutableBufferPointer(rebasing: words[start..<end]))
  }

  /// Add one pinned span to the newest message. False when the batch has no
  /// message, that message's reserved span slots are full, the span is
  /// nonempty without memory, or total byte capacity overflows. Empty spans
  /// are retained exactly as endpoint vector geometry presented them.
  @discardableResult
  public func add(_ buffer: UnsafeMutableRawBufferPointer) -> Bool {
    guard count > 0, let scatter = scatter(at: count - 1) else { return false }
    return scatter.add(buffer)
  }

  /// True when every span slot reserved by `message` has been filled.
  /// Operation admission uses this to make malformed construction impossible
  /// before the batch becomes user-visible evidence.
  public func complete(_ message: Int) -> Bool {
    guard let scatter = scatter(at: message) else { return false }
    return scatter.spanCount == scatter.spanLimit
  }

  /// Forget every message. The memory becomes available for another
  /// operation generation; stale span words are unreachable because the
  /// count and payload frontier are zero.
  public func removeAll() {
    words[Self.hCount] = 0
    words[Self.hPayloadUsed] = 0
    words[Self.hSpansUsed] = 0
  }
}
