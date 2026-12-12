import TarwinNetIPv6
/// What became of one ping echo request: its reply arrived and carries the
/// round-trip time, or its deadline passed and it timed out.
public enum PingOutcome: Equatable {
  case reply(sequence: UInt16, roundTrip: UInt64)
  case timeout(sequence: UInt16)
}

/// Outstanding ping echo requests and their completed outcomes, in
/// owner-supplied storage (decision NET-104). Requests chain in emission
/// order — deadlines are non-decreasing along the chain because the pump's
/// clock is monotonic and every deadline is its emission plus the same
/// timeout — so expiry is a prefix sweep that costs the number of expired
/// requests, never the number still waiting. A keyed index finds one
/// request by sequence at the same cost however many unrelated requests
/// are outstanding.
///
/// Allocation-free (decision NET-036). All state lives in words the owner
/// supplies, sized by `storageWords(capacity:)`. A full tracker refuses a
/// new request; the owner moves it into larger storage with `move(into:)`.
/// Copies of this value name the same storage.
///
/// The outcome ring holds at most `capacity` completions. Compositions
/// drain outcomes every serialized pass, so the ring only fills when the
/// owner stops draining; then the newest completion overwrites the oldest
/// undrained one, because the recent evidence is the useful evidence.
///
/// Storage layout, in 64-bit words:
///   0 outstanding count, 1 capacity, 2 oldest entry, 3 newest entry,
///   4 first free entry, 5 outcomes held, 6 oldest outcome slot,
///   7 last sequence issued,
///   then `capacity` entries of five words (sequence, sentAt, deadline,
///   the entries newer and older than it; a free entry keeps the next
///   free one in its first word), then `capacity` outcome slots of three
///   words (kind, sequence, round trip; kind 1 is a reply, 2 a timeout),
///   then the sequence index (`WordMap`: sequence to entry). An entry is
///   named by its number plus one; zero names none.
public struct PingTracker {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let bySequence: WordMap

  private static let header = 8
  private static let entryWords = 5
  private static let outcomeWords = 3

  /// The largest capacity one tracker can be formatted with.
  public static var capacityLimit: Int { 1 << 16 }

  /// Words of storage a tracker of `capacity` outstanding requests needs;
  /// nil for a capacity outside 1...capacityLimit.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit,
      let index = WordMap.storageWords(capacity: capacity, valueWords: 1)
    else { return nil }
    return header + capacity * entryWords + capacity * outcomeWords + index
  }

  private static func entriesEnd(_ capacity: Int) -> Int {
    header + capacity * entryWords
  }

  private static func outcomesEnd(_ capacity: Int) -> Int {
    entriesEnd(capacity) + capacity * outcomeWords
  }

  /// Format `storage` as an empty tracker. Nil when the storage is shorter
  /// than `storageWords(capacity:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed
    else { return nil }
    let indexAt = Self.outcomesEnd(capacity)
    // Invariant: the index range lies inside `needed <= storage.count`.
    guard
      let bySequence = WordMap(
        formatting: UnsafeMutableBufferPointer(rebasing: storage[indexAt..<needed]),
        capacity: capacity, valueWords: 1)
    else { return nil }
    words = storage
    self.bySequence = bySequence
    for i in 0..<Self.header { words[i] = 0 }
    words[1] = UInt64(capacity)
    // Thread every entry onto the free list, lowest first.
    for index in 0..<capacity {
      let e = Self.header + index * Self.entryWords
      for i in 0..<Self.entryWords { words[e + i] = 0 }
      words[e] = index + 1 < capacity ? UInt64(index + 2) : 0
    }
    words[4] = 1
  }

  /// Use `storage` a tracker was formatted in. Nil when its header does
  /// not describe a tracker that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] >= 1, storage[1] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[1])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      storage[0] <= storage[1], storage[2] <= storage[1], storage[3] <= storage[1],
      storage[4] <= storage[1], storage[5] <= storage[1], storage[6] < storage[1]
    else { return nil }
    let indexAt = Self.outcomesEnd(capacity)
    guard
      let bySequence = WordMap(
        attaching: UnsafeMutableBufferPointer(rebasing: storage[indexAt..<needed])),
      bySequence.valueWords == 1, bySequence.capacity == capacity
    else { return nil }
    words = storage
    self.bySequence = bySequence
  }

  /// Outstanding requests.
  public var count: Int { Int(words[0]) }
  public var capacity: Int { Int(words[1]) }
  /// Completions not yet drained.
  public var outcomesHeld: Int { Int(words[5]) }

  /// Whether `sequence` currently tracks an outstanding request. The owner
  /// uses this when the sixteen-bit echo field wraps: re-emission replaces
  /// that request's tracking instead of needing a second entry.
  public func tracks(_ sequence: UInt16) -> Bool {
    bySequence.contains(UInt64(sequence))
  }

  // Invariant for the accessors below: an entry name is 1...capacity and
  // both initializers proved the storage holds `capacity` entries and
  // `capacity` outcome slots after the header.
  private func entry(_ name: UInt64) -> Int {
    precondition(name >= 1 && name <= words[1])
    return Self.header + (Int(name) - 1) * Self.entryWords
  }

  private func outcomeSlot(_ slot: Int) -> Int {
    Self.entriesEnd(capacity) + slot * Self.outcomeWords
  }

  /// The next sequence a request is emitted with. Wraps in sixteen bits,
  /// exactly as the echo-request field does.
  public func nextSequence() -> UInt16 {
    let sequence = UInt16(truncatingIfNeeded: words[7] &+ 1)
    words[7] = UInt64(sequence)
    return sequence
  }

  /// Track one emitted request. False, changing nothing, means the tracker
  /// is full. A sequence already held — possible only after the sixteen-bit
  /// field wraps inside one timeout window — is re-emitted afresh: its
  /// first tracking ends where it was and the request chains newest.
  @discardableResult
  public func record(sequence: UInt16, sentAt: UInt64, deadline: UInt64) -> Bool {
    let key = UInt64(sequence)
    if let held = bySequence.position(of: key) {
      unlink(UInt64(bySequence[held, 0]))
      _ = bySequence.remove(key)
      words[0] &-= 1
    }
    guard count < capacity, words[4] != 0 else { return false }
    let name = words[4]
    let e = entry(name)
    words[4] = words[e]
    words[e] = key
    words[e + 1] = sentAt
    words[e + 2] = deadline
    words[e + 3] = 0
    let newest = words[3]
    words[e + 4] = newest
    if newest != 0 {
      words[entry(newest) + 3] = name
    } else {
      words[2] = name
    }
    words[3] = name
    words[0] &+= 1
    guard let position = bySequence.insert(key) else {
      preconditionFailure()
    }
    bySequence[position, 0] = name
    return true
  }

  /// Cut `name` out of the emission chain without touching the index.
  private func unlink(_ name: UInt64) {
    let e = entry(name)
    let newer = words[e + 3], older = words[e + 4]
    if newer != 0 {
      words[entry(newer) + 4] = older
    } else {
      words[3] = older
    }
    if older != 0 {
      words[entry(older) + 3] = newer
    } else {
      words[2] = newer
    }
    words[e] = words[4]
    words[4] = name
  }

  /// Append one completion, overwriting the oldest undrained one when the
  /// ring is full.
  private func complete(kind: UInt64, sequence: UInt16, roundTrip: UInt64) {
    let held = Int(words[5])
    var slot: Int
    if held < capacity {
      slot = (Int(words[6]) + held) % capacity
      words[5] = UInt64(held + 1)
    } else {
      slot = Int(words[6])
      words[6] = UInt64((slot + 1) % capacity)
    }
    let o = outcomeSlot(slot)
    words[o] = kind
    words[o + 1] = UInt64(sequence)
    words[o + 2] = roundTrip
  }

  /// A reply arrived for `sequence`: its tracking ends and a reply outcome
  /// carrying the round-trip time is queued. False when nothing was
  /// outstanding under that sequence — a foreign, duplicate or late reply,
  /// which ping semantics drop silently.
  @discardableResult
  public func reply(sequence: UInt16, at now: UInt64) -> Bool {
    let key = UInt64(sequence)
    guard let position = bySequence.position(of: key) else { return false }
    let name = UInt64(bySequence[position, 0])
    let sentAt = words[entry(name) + 1]
    unlink(name)
    _ = bySequence.remove(key)
    words[0] &-= 1
    complete(kind: 1, sequence: sequence, roundTrip: now &- sentAt)
    return true
  }

  /// Expire outstanding requests whose deadline has passed. Expired
  /// requests are a prefix of the emission chain, so this costs the number
  /// expired plus one probe, whatever remains outstanding.
  public func sweep(at now: UInt64) {
    while words[2] != 0 {
      let oldest = words[2]
      let e = entry(oldest)
      guard now >= words[e + 2] else { return }
      let sequence = UInt16(truncatingIfNeeded: words[e])
      unlink(oldest)
      _ = bySequence.remove(UInt64(sequence))
      words[0] &-= 1
      complete(kind: 2, sequence: sequence, roundTrip: 0)
    }
  }

  /// The oldest undrained completion; nil when none is held.
  public var firstOutcome: PingOutcome? {
    guard words[5] != 0 else { return nil }
    let o = outcomeSlot(Int(words[6]))
    let sequence = UInt16(truncatingIfNeeded: words[o + 1])
    switch words[o] {
    case 1: return .reply(sequence: sequence, roundTrip: words[o + 2])
    case 2: return .timeout(sequence: sequence)
    default: return nil
    }
  }

  /// Drop the oldest undrained completion. False when none is held.
  @discardableResult
  public func removeFirstOutcome() -> Bool {
    guard words[5] != 0 else { return false }
    words[6] = UInt64((Int(words[6]) + 1) % capacity)
    words[5] &-= 1
    return true
  }

  /// Move every request and outcome into `other`, which must be empty and
  /// hold at least `count`; false, changing nothing, otherwise. This
  /// tracker is empty afterwards except for the sequence counter, which
  /// moves too so re-emission never reuses a sequence its successor may
  /// still track.
  public func move(into other: PingTracker) -> Bool {
    guard other.count == 0, other.outcomesHeld == 0, other.capacity >= count,
      other.capacity >= outcomesHeld
    else { return false }
    var current = words[2]
    while current != 0 {
      let e = entry(current)
      let sequence = UInt16(truncatingIfNeeded: words[e])
      let sentAt = words[e + 1], deadline = words[e + 2]
      current = words[e + 3]
      guard other.record(sequence: sequence, sentAt: sentAt, deadline: deadline) else {
        preconditionFailure()
      }
    }
    while let outcome = firstOutcome {
      switch outcome {
      case .reply(let sequence, let roundTrip):
        other.complete(kind: 1, sequence: sequence, roundTrip: roundTrip)
      case .timeout(let sequence):
        other.complete(kind: 2, sequence: sequence, roundTrip: 0)
      }
      _ = removeFirstOutcome()
    }
    other.words[7] = words[7]
    // Emptying this storage is reformatting it: every region is written
    // whole, so nothing of the moved requests or outcomes survives.
    _ = PingTracker(formatting: words, capacity: capacity)
    return true
  }
}
