/// Advisory byte-range locks owned by a kernel File handle. The table uses
/// caller-supplied fixed storage: no lock operation allocates, and owners,
/// waiters or byte ranges are never entrusted to user-supplied object names.
///
/// Ranges are start-inclusive/end-exclusive. As in LibTessera, length zero
/// means through end-of-file and is represented by end == UInt64.max. A lock
/// operation overlays the owner's existing locks on that byte range (splitting
/// at range edges and replacing their mode), so overlapping locks of the same
/// File handle do not conflict and repeated locking is idempotent. Unlocking
/// overlays absence. This is the byte-range composition the Namespace/File
/// syscall layer can expose without depending on process identity.
public enum TrfsFileLockMode: UInt32 {
  case shared = 0
  case exclusive = 1

  /// Nonzero fixed-slab encoding; zero in a segment means absence.
  fileprivate var stored: UInt8 { UInt8(rawValue) + 1 }
}
public enum TrfsLockBegin: Equatable {
  case invalid
  case full
  case acquired
  case waiting(UInt64)
}
public enum TrfsLockPoll: Equatable {
  case invalid
  case waiting
  case acquired
}
public enum TrfsLockUnlock: Equatable {
  case invalid
  case full
  case ok
}

/// Fixed slab element for TrfsFileLockTable. Zero is empty; callers initialize
/// the slab once and must not interpret or edit live elements directly.
public struct TrfsLockSegment {
  var file: UInt64 = 0, start: UInt64 = 0, end: UInt64 = 0, mode: UInt8 = 0
  public init() {}
  init(file: UInt64, start: UInt64, end: UInt64, mode: UInt8) {
    self.file = file
    self.start = start
    self.end = end
    self.mode = mode
  }
}
/// Fixed waiter slab element for TrfsFileLockTable. Zero ticket is empty.
public struct TrfsLockWaiter {
  var ticket: UInt64 = 0, file: UInt64 = 0, start: UInt64 = 0, end: UInt64 = 0
  var mode: UInt8 = 0, acquired = false
  public init() {}
  init(
    ticket: UInt64, file: UInt64, start: UInt64, end: UInt64, mode: UInt8,
    acquired: Bool = false
  ) {
    self.ticket = ticket
    self.file = file
    self.start = start
    self.end = end
    self.mode = mode
    self.acquired = acquired
  }
}

public struct TrfsFileLockTable {
  private let segments: UnsafeMutableBufferPointer<TrfsLockSegment>
  private let waiters: UnsafeMutableBufferPointer<TrfsLockWaiter>
  private var segmentCount = 0, nextTicket: UInt64 = 1

  public init?(
    segments: UnsafeMutableBufferPointer<TrfsLockSegment>,
    waiters: UnsafeMutableBufferPointer<TrfsLockWaiter>
  ) {
    guard !segments.isEmpty, !waiters.isEmpty else { return nil }
    self.segments = segments
    self.waiters = waiters
  }

  private func range(_ offset: UInt64, _ length: UInt64) -> (UInt64, UInt64)? {
    let end: UInt64
    if length == 0 {
      end = .max
    } else {
      let (e, overflow) = offset.addingReportingOverflow(length)
      guard !overflow else { return nil }
      end = e
    }
    guard offset < end else { return nil }
    return (offset, end)
  }
  private func overlaps(_ a: TrfsLockSegment, _ start: UInt64, _ end: UInt64) -> Bool {
    a.start < end && start < a.end
  }
  private mutating func removeSegment(_ at: Int) {
    for i in (at + 1)..<segmentCount { segments[i - 1] = segments[i] }
    segmentCount -= 1
    segments[segmentCount] = TrfsLockSegment()
  }
  private mutating func insertSegment(_ segment: TrfsLockSegment) -> Bool {
    guard segmentCount < segments.count else { return false }
    segments[segmentCount] = segment
    segmentCount += 1
    return true
  }

  private func ownerSegmentCount(_ file: UInt64) -> Int {
    var result = 0
    for index in 0..<segmentCount where segments[index].file == file { result += 1 }
    return result
  }

  private func freeWaiterIndex() -> Int? {
    for index in waiters.indices where waiters[index].ticket == 0 { return index }
    return nil
  }

  private func waiterIndex(ticket: UInt64, waitingOnly: Bool) -> Int? {
    for index in waiters.indices
      where waiters[index].ticket == ticket && (!waitingOnly || !waiters[index].acquired)
    {
      return index
    }
    return nil
  }

  /// Number of canonical owner segments after overlaying [start,end). Because
  /// the table invariant forbids overlapping same-owner segments, only the two
  /// outside pieces of edge-overlapped segments survive; interior overlapped
  /// segments are replaced. Merging can only reduce this projection.
  private func projectedSegments(
    file: UInt64, start: UInt64, end: UInt64, inserting: Bool
  ) -> Int {
    var result = inserting ? 1 : 0
    for i in 0..<segmentCount {
      let s = segments[i]
      guard s.file == file else { continue }
      if !overlaps(s, start, end) {
        result += 1
      } else {
        if s.start < start { result += 1 }
        if s.end > end { result += 1 }
      }
    }
    return result
  }

  /// Overlay one owner's mode. The caller has already proved that the projected
  /// canonical representation fits in the fixed slab.
  private mutating func overlay(file: UInt64, start: UInt64, end: UInt64, mode: UInt8) {
    // Remove completely covered segments first. Their slots are then available
    // while edge-overlapped segments split, so a projected fit is also a fit at
    // every intermediate step of the mutation.
    var i = 0
    while i < segmentCount {
      let s = segments[i]
      if s.file == file, s.start >= start, s.end <= end {
        removeSegment(i)
      } else {
        i += 1
      }
    }
    i = 0
    while i < segmentCount {
      let s = segments[i]
      if s.file != file || !overlaps(s, start, end) {
        i += 1
        continue
      }
      let left = s.start < start
        ? TrfsLockSegment(file: file, start: s.start, end: start, mode: s.mode) : nil
      let right = s.end > end
        ? TrfsLockSegment(file: file, start: end, end: s.end, mode: s.mode) : nil
      if let left {
        segments[i] = left
        if let right { _ = insertSegment(right) }
        i += 1
      } else if let right {
        segments[i] = right
        i += 1
      } else {
        removeSegment(i)
      }
    }
    if mode != 0 {
      // Overlaying removed every overlap, so only ranges touching the two new
      // edges can merge. Absorb those edges in one linear pass before insertion.
      var mergedStart = start, mergedEnd = end
      var scan = 0
      while scan < segmentCount {
        let s = segments[scan]
        if s.file == file, s.mode == mode, s.end == mergedStart {
          mergedStart = s.start
          removeSegment(scan)
        } else if s.file == file, s.mode == mode, s.start == mergedEnd {
          mergedEnd = s.end
          removeSegment(scan)
        } else {
          scan += 1
        }
      }
      _ = insertSegment(
        TrfsLockSegment(file: file, start: mergedStart, end: mergedEnd, mode: mode))
    }
  }

  private func conflicts(file: UInt64, start: UInt64, end: UInt64, mode: UInt8) -> Bool {
    for i in 0..<segmentCount {
      let s = segments[i]
      guard s.file != file, overlaps(s, start, end) else { continue }
      if s.mode == TrfsFileLockMode.exclusive.stored || mode == TrfsFileLockMode.exclusive.stored {
        return true
      }
    }
    return false
  }

  /// Acquire or queue a byte-range lock. A waiting ticket is private to the
  /// caller's synchronization layer; cancellation uses cancel(ticket), while
  /// poll(ticket) consumes a successful acquisition exactly once.
  public mutating func lock(
    file: UInt64, offset: UInt64, length: UInt64, mode: TrfsFileLockMode
  ) -> TrfsLockBegin {
    guard file != 0, let (start, end) = range(offset, length) else { return .invalid }
    if conflicts(file: file, start: start, end: end, mode: mode.stored) {
      guard nextTicket != 0 && nextTicket != .max, let free = freeWaiterIndex()
      else { return .full }
      let ticket = nextTicket
      nextTicket += 1
      waiters[free] = TrfsLockWaiter(
        ticket: ticket, file: file, start: start, end: end, mode: mode.stored)
      return .waiting(ticket)
    }
    let projected = projectedSegments(file: file, start: start, end: end, inserting: true)
    let otherOwners = segmentCount - ownerSegmentCount(file)
    guard otherOwners + projected <= segments.count else { return .full }
    overlay(file: file, start: start, end: end, mode: mode.stored)
    return .acquired
  }

  /// Remove the owner's lock coverage in exactly the requested byte range.
  /// Resource exhaustion leaves every existing segment unchanged rather than
  /// unlocking a wider range than requested.
  public mutating func unlock(file: UInt64, offset: UInt64, length: UInt64) -> TrfsLockUnlock {
    guard file != 0, let (start, end) = range(offset, length) else { return .invalid }
    let projected = projectedSegments(file: file, start: start, end: end, inserting: false)
    let otherOwners = segmentCount - ownerSegmentCount(file)
    guard otherOwners + projected <= segments.count else { return .full }
    overlay(file: file, start: start, end: end, mode: 0)
    promoteWaiters()
    return .ok
  }

  /// Closing the File handle releases every lock it owns. Pending requests by
  /// that object are cancelled; waiters of other owners are then retried in
  /// ticket order as far as the fixed conflict graph allows.
  public mutating func close(file: UInt64) {
    var i = 0
    while i < segmentCount {
      if segments[i].file == file { removeSegment(i) } else { i += 1 }
    }
    for w in waiters.indices where waiters[w].file == file {
      waiters[w] = TrfsLockWaiter()
    }
    promoteWaiters()
  }

  private mutating func promoteWaiters() {
    // Retry in ticket order. Acquiring a later nonconflicting range cannot make
    // an earlier skipped range more available, so one ordered pass per unlock or
    // close is sufficient; the fixed slab keeps the scan allocation-free.
    var lastTicket: UInt64 = 0
    while true {
      var candidate: Int? = nil
      for i in waiters.indices where waiters[i].ticket > lastTicket && !waiters[i].acquired {
        if candidate == nil || waiters[i].ticket < waiters[candidate!].ticket { candidate = i }
      }
      guard let w = candidate else { return }
      let waiter = waiters[w]
      lastTicket = waiter.ticket
      guard !conflicts(file: waiter.file, start: waiter.start, end: waiter.end, mode: waiter.mode)
      else { continue }
      let projected = projectedSegments(
        file: waiter.file, start: waiter.start, end: waiter.end, inserting: true)
      let ownerCount = ownerSegmentCount(waiter.file)
      guard segmentCount - ownerCount + projected <= segments.count else { continue }
      overlay(file: waiter.file, start: waiter.start, end: waiter.end, mode: waiter.mode)
      waiters[w].acquired = true
    }
  }

  /// Cancel a still-waiting ticket. Cancelling an already acquired ticket is
  /// intentionally not an unlock: ownership has transferred to the File handle
  /// and only File.unlock or close can release those bytes.
  @discardableResult
  public mutating func cancel(_ ticket: UInt64) -> Bool {
    guard ticket != 0, let i = waiterIndex(ticket: ticket, waitingOnly: true)
    else { return false }
    waiters[i] = TrfsLockWaiter()
    return true
  }

  /// Poll and consume a successful waiter ticket. The acquired byte range is
  /// already represented in the lock table, so a lost wakeup cannot lose the
  /// lock itself; the synchronization layer may retry polling after requeueing.
  public mutating func poll(_ ticket: UInt64) -> TrfsLockPoll {
    guard ticket != 0, let i = waiterIndex(ticket: ticket, waitingOnly: false)
    else { return .invalid }
    if !waiters[i].acquired { return .waiting }
    waiters[i] = TrfsLockWaiter()
    return .acquired
  }

  public func locked(file: UInt64, offset: UInt64, length: UInt64, mode: TrfsFileLockMode) -> Bool {
    guard file != 0, let (start, end) = range(offset, length) else { return false }
    return conflicts(file: file, start: start, end: end, mode: mode.stored)
  }
}
