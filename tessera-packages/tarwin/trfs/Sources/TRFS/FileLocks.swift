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

@safe
public struct TrfsFileLockTable {
  private let segments: UnsafeMutableBufferPointer<TrfsLockSegment>
  private let waiters: UnsafeMutableBufferPointer<TrfsLockWaiter>
  private var segmentCount = 0, nextTicket: UInt64 = 1

  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  @unsafe public init?(
    segments: UnsafeMutableBufferPointer<TrfsLockSegment>,
    waiters: UnsafeMutableBufferPointer<TrfsLockWaiter>
  ) {
    guard !segments.isEmpty, !waiters.isEmpty else { return nil }
    unsafe self.segments = segments
    unsafe self.waiters = waiters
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
  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  private mutating func removeSegment(_ at: Int) {
    for i in (at + 1)..<segmentCount { unsafe segments[i - 1] = segments[i] }
    segmentCount -= 1
    unsafe segments[segmentCount] = TrfsLockSegment()
  }
  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  private mutating func insertSegment(_ segment: TrfsLockSegment) -> Bool {
    guard unsafe segmentCount < segments.count else { return false }
    unsafe segments[segmentCount] = segment
    segmentCount += 1
    return true
  }

  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  private func ownerSegmentCount(_ file: UInt64) -> Int {
    var result = 0
    for index in 0..<segmentCount where unsafe segments[index].file == file { result += 1 }
    return result
  }

  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  private func freeWaiterIndex() -> Int? {
    for index in unsafe waiters.indices where unsafe waiters[index].ticket == 0 { return index }
    return nil
  }

  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  private func waiterIndex(ticket: UInt64, waitingOnly: Bool) -> Int? {
    for index in unsafe waiters.indices
      where unsafe waiters[index].ticket == ticket && (!waitingOnly || !waiters[index].acquired)
    {
      return index
    }
    return nil
  }

  /// The continuous interval that one inserted mode occupies after absorbing
  /// touching or overlapping same-owner segments of that same mode. Unlocking
  /// inserts absence and therefore has no coalesced interval. Because the table
  /// invariant already forbids adjacent same-owner/same-mode segments, every
  /// segment in the final connected run touches or overlaps the inserted range
  /// itself: reaching a farther same-mode segment would require either an
  /// already-coalesced same-mode neighbor or a different mode that the inserted
  /// range does not completely replace. One bounded slab pass is therefore exact.
  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  private func mergedRange(
    file: UInt64, start: UInt64, end: UInt64, mode: UInt8
  ) -> (UInt64, UInt64) {
    guard mode != 0 else { return (start, end) }
    var mergedStart = start, mergedEnd = end
    for i in 0..<segmentCount {
      let s = unsafe segments[i]
      guard s.file == file, s.mode == mode else { continue }
      let overlapping = s.start < end && start < s.end
      let touching = s.end == start || s.start == end
      guard overlapping || touching else { continue }
      mergedStart = min(mergedStart, s.start)
      mergedEnd = max(mergedEnd, s.end)
    }
    return (mergedStart, mergedEnd)
  }

  /// Exact number of canonical owner segments after overlaying [start,end).
  /// Fully covered segments disappear, partially overlapped different-mode
  /// segments contribute only their outside pieces, and same-mode coverage is
  /// part of the one coalesced inserted interval computed by `mergedRange`.
  /// Capacity admission uses this final representation rather than a larger
  /// transient split representation.
  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  private func projectedSegments(
    file: UInt64, start: UInt64, end: UInt64, inserting: Bool, mode: UInt8
  ) -> Int {
    let (overlayStart, overlayEnd) = inserting
      ? mergedRange(file: file, start: start, end: end, mode: mode) : (start, end)
    var result = inserting ? 1 : 0
    for i in 0..<segmentCount {
      let s = unsafe segments[i]
      guard s.file == file else { continue }
      if s.start >= overlayStart, s.end <= overlayEnd { continue }
      if overlaps(s, overlayStart, overlayEnd) {
        if s.start < overlayStart { result += 1 }
        if s.end > overlayEnd { result += 1 }
      } else {
        result += 1
      }
    }
    return result
  }

  /// Overlay one owner's mode. The caller has already proved that the exact
  /// final canonical representation fits in the fixed slab. Completely covered
  /// and same-mode-coalesced segments are removed before partial different-mode
  /// segments split, so the mutation never needs a transient slot that the
  /// final representation does not need. Insertion still checks capacity
  /// rather than discarding a segment silently if this invariant is broken.
  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  private mutating func overlay(file: UInt64, start: UInt64, end: UInt64, mode: UInt8) {
    let (overlayStart, overlayEnd) = mode != 0
      ? mergedRange(file: file, start: start, end: end, mode: mode) : (start, end)

    var i = 0
    while i < segmentCount {
      let s = unsafe segments[i]
      if s.file == file, s.start >= overlayStart, s.end <= overlayEnd {
        removeSegment(i)
      } else {
        i += 1
      }
    }

    i = 0
    while i < segmentCount {
      let s = unsafe segments[i]
      if s.file != file || !overlaps(s, overlayStart, overlayEnd) {
        i += 1
        continue
      }
      let left = s.start < overlayStart
        ? TrfsLockSegment(file: file, start: s.start, end: overlayStart, mode: s.mode) : nil
      let right = s.end > overlayEnd
        ? TrfsLockSegment(file: file, start: overlayEnd, end: s.end, mode: s.mode) : nil
      if let left {
        unsafe segments[i] = left
        if let right {
          // A different-mode partial segment is split in place. Exact capacity
          // projection accounts for both surviving pieces; failure here would
          // mean the caller and projection disagreed, so do not silently drop it.
          precondition(insertSegment(right), "lock segment projection underestimated fixed storage")
        }
        i += 1
      } else if let right {
        unsafe segments[i] = right
        i += 1
      } else {
        removeSegment(i)
      }
    }

    if mode != 0 {
      precondition(
        insertSegment(
          TrfsLockSegment(file: file, start: overlayStart, end: overlayEnd, mode: mode)),
        "lock segment projection underestimated fixed storage")
    }
  }

  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  private func conflicts(file: UInt64, start: UInt64, end: UInt64, mode: UInt8) -> Bool {
    for i in 0..<segmentCount {
      let s = unsafe segments[i]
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
  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  public mutating func lock(
    file: UInt64, offset: UInt64, length: UInt64, mode: TrfsFileLockMode
  ) -> TrfsLockBegin {
    guard file != 0, let (start, end) = range(offset, length) else { return .invalid }
    if conflicts(file: file, start: start, end: end, mode: mode.stored) {
      guard nextTicket != 0 && nextTicket != .max, let free = freeWaiterIndex()
      else { return .full }
      let ticket = nextTicket
      nextTicket += 1
      unsafe waiters[free] = TrfsLockWaiter(
        ticket: ticket, file: file, start: start, end: end, mode: mode.stored)
      return .waiting(ticket)
    }
    let projected = projectedSegments(
      file: file, start: start, end: end, inserting: true, mode: mode.stored)
    let otherOwners = segmentCount - ownerSegmentCount(file)
    guard unsafe otherOwners + projected <= segments.count else { return .full }
    overlay(file: file, start: start, end: end, mode: mode.stored)
    return .acquired
  }

  /// Remove the owner's lock coverage in exactly the requested byte range.
  /// Resource exhaustion leaves every existing segment unchanged rather than
  /// unlocking a wider range than requested.
  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  public mutating func unlock(file: UInt64, offset: UInt64, length: UInt64) -> TrfsLockUnlock {
    guard file != 0, let (start, end) = range(offset, length) else { return .invalid }
    let projected = projectedSegments(file: file, start: start, end: end, inserting: false, mode: 0)
    let otherOwners = segmentCount - ownerSegmentCount(file)
    guard unsafe otherOwners + projected <= segments.count else { return .full }
    overlay(file: file, start: start, end: end, mode: 0)
    promoteWaiters()
    return .ok
  }

  /// Closing the File handle releases every lock it owns. Pending requests by
  /// that object are cancelled; waiters of other owners are then retried in
  /// ticket order as far as the fixed conflict graph allows.
  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  public mutating func close(file: UInt64) {
    var i = 0
    while i < segmentCount {
      if unsafe segments[i].file == file { removeSegment(i) } else { i += 1 }
    }
    for w in unsafe waiters.indices where unsafe waiters[w].file == file {
      unsafe waiters[w] = TrfsLockWaiter()
    }
    promoteWaiters()
  }

  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  private mutating func promoteWaiters() {
    // Retry in ticket order. Acquiring a later nonconflicting range cannot make
    // an earlier skipped range more available, so one ordered pass per unlock or
    // close is sufficient; the fixed slab keeps the scan allocation-free.
    var lastTicket: UInt64 = 0
    while true {
      var candidate: Int? = nil
      for i in unsafe waiters.indices where unsafe waiters[i].ticket > lastTicket && !waiters[i].acquired {
        if unsafe candidate == nil || waiters[i].ticket < waiters[candidate!].ticket { candidate = i }
      }
      guard let w = candidate else { return }
      let waiter = unsafe waiters[w]
      lastTicket = waiter.ticket
      guard !conflicts(file: waiter.file, start: waiter.start, end: waiter.end, mode: waiter.mode)
      else { continue }
      let projected = projectedSegments(
        file: waiter.file, start: waiter.start, end: waiter.end, inserting: true,
        mode: waiter.mode)
      let ownerCount = ownerSegmentCount(waiter.file)
      guard unsafe segmentCount - ownerCount + projected <= segments.count else { continue }
      overlay(file: waiter.file, start: waiter.start, end: waiter.end, mode: waiter.mode)
      unsafe waiters[w].acquired = true
    }
  }

  /// Cancel a still-waiting ticket. Cancelling an already acquired ticket is
  /// intentionally not an unlock: ownership has transferred to the File handle
  /// and only File.unlock or close can release those bytes.
  @discardableResult
  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  public mutating func cancel(_ ticket: UInt64) -> Bool {
    guard ticket != 0, let i = waiterIndex(ticket: ticket, waitingOnly: true)
    else { return false }
    unsafe waiters[i] = TrfsLockWaiter()
    return true
  }

  /// Poll and consume a successful waiter ticket. The acquired byte range is
  /// already represented in the lock table, so a lost wakeup cannot lose the
  /// lock itself; the synchronization layer may retry polling after requeueing.
  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  public mutating func poll(_ ticket: UInt64) -> TrfsLockPoll {
    guard ticket != 0, let i = waiterIndex(ticket: ticket, waitingOnly: false)
    else { return .invalid }
    if unsafe !waiters[i].acquired { return .waiting }
    unsafe waiters[i] = TrfsLockWaiter()
    return .acquired
  }

  /// No owner holds or awaits a range: the table's storage may serve
  /// another file.
  // Invariant: lock slabs are pinned and live; indexes are checked or come from table links.
  public var isEmpty: Bool {
    guard segmentCount == 0 else { return false }
    var waiterIterator = unsafe waiters.makeIterator()
    while let waiter = unsafe waiterIterator.next() {
      if waiter.ticket != 0 { return false }
    }
    return true
  }

  public func locked(file: UInt64, offset: UInt64, length: UInt64, mode: TrfsFileLockMode) -> Bool {
    guard file != 0, let (start, end) = range(offset, length) else { return false }
    return conflicts(file: file, start: start, end: end, mode: mode.stored)
  }
}
