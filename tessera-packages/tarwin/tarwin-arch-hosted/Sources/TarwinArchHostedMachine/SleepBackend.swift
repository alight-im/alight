import KCore

/// One blocked host thread in the parking lot.
final class HostedWaiter {
  let monitor = HostMonitor()
  var woken = false
  var next: HostedWaiter?
}

/// First-in, first-out waiters of one word.
struct HostedWaitQueue {
  var head: HostedWaiter?
  var tail: HostedWaiter?
  var count = 0
}

/// Who holds one reader-writer lock, as registered by kcore.
struct HostedRwOwners {
  var exclusive: [UInt32: Int] = [:]
  var shared: [UInt32: Int] = [:]
}

final class HostedLotBucket {
  let monitor = HostMonitor()
  var queues: [UInt: HostedWaitQueue] = [:]
  var owners: [UInt: HostedRwOwners] = [:]
}

/// Owner tokens of live host threads and whether each is parked. Tokens are
/// dense and reused, so the run-state table stays as large as the largest
/// number of threads alive at once, and reading a state takes no lock.
final class HostedOwnerTokens: @unchecked Sendable {
  static let shared = HostedOwnerTokens()
  private static let segmentShift = 10
  private static let segmentSize = 1 << segmentShift
  private static let directorySize = 1 << 12
  static let free: UInt32 = 0
  static let running: UInt32 = 1
  static let parked: UInt32 = 2

  private let monitor = HostMonitor()
  private var reusable: [UInt32] = []
  private var next: UInt32 = 1
  private let directory: UnsafeMutablePointer<KernelAtomicUInt64>

  private init() {
    directory = .allocate(capacity: Self.directorySize)
    for index in 0..<Self.directorySize { (directory + index).initialize(to: KernelAtomicUInt64(0)) }
  }

  private func slot(_ token: UInt32) -> UnsafeMutablePointer<KernelAtomicUInt32>? {
    let index = Int(token) >> Self.segmentShift
    guard token != 0, index < Self.directorySize else { return nil }
    let address = directory[index].loadAcquire()
    guard let segment = UnsafeMutablePointer<KernelAtomicUInt32>(bitPattern: UInt(address)) else {
      return nil
    }
    return segment + (Int(token) & (Self.segmentSize - 1))
  }

  /// A token no other live thread holds, or nil when every representable
  /// token is in use.
  func allocate() -> UInt32? {
    monitor.lock()
    defer { monitor.unlock() }
    let token: UInt32
    if let reused = reusable.popLast() {
      token = reused
    } else {
      guard Int(next) < Self.directorySize << Self.segmentShift else { return nil }
      token = next
      next += 1
      let index = Int(token) >> Self.segmentShift
      if directory[index].loadAcquire() == 0 {
        let segment = UnsafeMutablePointer<KernelAtomicUInt32>.allocate(capacity: Self.segmentSize)
        for offset in 0..<Self.segmentSize { (segment + offset).initialize(to: KernelAtomicUInt32(0)) }
        directory[index].storeRelease(UInt64(UInt(bitPattern: segment)))
      }
    }
    slot(token)?.pointee.storeRelease(Self.running)
    return token
  }

  func release(_ token: UInt32) {
    slot(token)?.pointee.storeRelease(Self.free)
    monitor.lock()
    reusable.append(token)
    monitor.unlock()
  }

  func set(_ token: UInt32, _ state: UInt32) { slot(token)?.pointee.storeRelease(state) }
  func state(_ token: UInt32) -> UInt32 { slot(token)?.pointee.loadAcquire() ?? Self.free }
}

/// The hosted parking lot behind kcore's sleeping locks: host threads block
/// on the address of a lock word and are woken first-in, first-out.
///
/// A wait finds its queue by hashing the word address into a fixed bucket
/// array and then by key, so waiting and waking cost the same however many
/// words have waiters. Nothing is kept for a word without waiters.
public final class HostedParkingLot: @unchecked Sendable {
  private static let bucketCount = 256
  private let buckets: [HostedLotBucket]

  public init() {
    buckets = (0..<Self.bucketCount).map { _ in HostedLotBucket() }
  }

  private func bucket(_ address: UInt) -> HostedLotBucket {
    // Fibonacci hashing: lock words are aligned, so their low bits carry
    // nothing and the product's high bits spread them.
    let hashed = UInt64(address) &* 0x9E37_79B9_7F4A_7C15
    return buckets[Int(hashed >> 56) & (Self.bucketCount - 1)]
  }

  func wait(address: UInt, stillExpected: () -> Bool) -> Bool {
    let bucket = bucket(address)
    let record = hostedThreadRecord()
    let waiter = HostedWaiter()
    bucket.monitor.lock()
    guard stillExpected() else {
      bucket.monitor.unlock()
      return false
    }
    var queue = bucket.queues[address] ?? HostedWaitQueue()
    if let tail = queue.tail { tail.next = waiter } else { queue.head = waiter }
    queue.tail = waiter
    queue.count += 1
    bucket.queues[address] = queue
    if record.ownerToken != 0 { HostedOwnerTokens.shared.set(record.ownerToken, HostedOwnerTokens.parked) }
    bucket.monitor.unlock()

    waiter.monitor.lock()
    while !waiter.woken { waiter.monitor.wait() }
    waiter.monitor.unlock()
    if record.ownerToken != 0 { HostedOwnerTokens.shared.set(record.ownerToken, HostedOwnerTokens.running) }
    return true
  }

  func wake(address: UInt, count: UInt32) -> UInt32 {
    guard count != 0 else { return 0 }
    let bucket = bucket(address)
    bucket.monitor.lock()
    guard var queue = bucket.queues[address] else {
      bucket.monitor.unlock()
      return 0
    }
    var first: HostedWaiter?
    var last: HostedWaiter?
    var woken: UInt32 = 0
    while woken < count, let waiter = queue.head {
      queue.head = waiter.next
      waiter.next = nil
      if first == nil { first = waiter } else { last?.next = waiter }
      last = waiter
      woken += 1
    }
    queue.count -= Int(woken)
    if queue.head == nil {
      bucket.queues[address] = nil
    } else {
      bucket.queues[address] = queue
    }
    bucket.monitor.unlock()
    // Woken outside the bucket so a woken thread never runs into its lock.
    var cursor = first
    while let waiter = cursor {
      cursor = waiter.next
      waiter.next = nil
      waiter.monitor.lock()
      waiter.woken = true
      waiter.monitor.signal()
      waiter.monitor.unlock()
    }
    return woken
  }

  /// Host threads currently blocked on the word.
  public func waiterCount(wordAddress: UInt) -> Int {
    let bucket = bucket(wordAddress)
    return bucket.monitor.withLock { bucket.queues[wordAddress]?.count ?? 0 }
  }

  // kcore registers an acquisition after the lock word changed and a
  // release after it changed back, so for a moment a lock can show the
  // leaving owner beside the arriving one. Only a release by a thread that
  // registered no such ownership is certain misuse.
  func didAcquire(lock: UInt, token: UInt32, shared: Bool) {
    let bucket = bucket(lock)
    bucket.monitor.lock()
    defer { bucket.monitor.unlock() }
    var owners = bucket.owners[lock] ?? HostedRwOwners()
    if shared { owners.shared[token, default: 0] += 1 } else { owners.exclusive[token, default: 0] += 1 }
    bucket.owners[lock] = owners
  }

  func didRelease(lock: UInt, token: UInt32, shared: Bool) {
    let bucket = bucket(lock)
    bucket.monitor.lock()
    defer { bucket.monitor.unlock() }
    guard var owners = bucket.owners[lock] else { fatalError("hosted rwlock: release of an unowned lock") }
    if shared {
      guard let held = owners.shared[token] else {
        fatalError("hosted rwlock: shared release by a thread that holds none")
      }
      owners.shared[token] = held == 1 ? nil : held - 1
    } else {
      guard let held = owners.exclusive[token] else {
        fatalError("hosted rwlock: exclusive release by a thread that is not the writer")
      }
      owners.exclusive[token] = held == 1 ? nil : held - 1
    }
    bucket.owners[lock] = owners.exclusive.isEmpty && owners.shared.isEmpty ? nil : owners
  }

  /// Reader-writer locks that currently have a registered owner.
  public var ownedLockCount: Int {
    buckets.reduce(0) { total, bucket in total + bucket.monitor.withLock { bucket.owners.count } }
  }

  /// True while the thread with `token` is registered as an owner of the
  /// kind asked for.
  public func isOwner(lockAddress: UInt, token: UInt32, shared: Bool) -> Bool {
    let bucket = bucket(lockAddress)
    return bucket.monitor.withLock {
      guard let owners = bucket.owners[lockAddress] else { return false }
      return (shared ? owners.shared[token] : owners.exclusive[token]) != nil
    }
  }
}

/// The calling host thread's owner token, assigned on first use and
/// returned for reuse when the thread exits.
public func hostedCurrentOwnerToken() -> UInt32? {
  let record = hostedThreadRecord()
  if record.ownerToken != 0 { return record.ownerToken }
  guard let token = HostedOwnerTokens.shared.allocate() else { return nil }
  record.ownerToken = token
  return token
}

/// kcore's sleeping-lock boundary over host threads, for kernel packages
/// whose tests run below the scheduler. Every host thread is a kernel
/// thread with its own owner token; a blocked thread blocks its host
/// thread. Scheduling priority belongs to the host (TarwinHosted HS-010),
/// so no priority is propagated; reader-writer ownership is still
/// registered, and misuse of it stops the process.
public struct HostedSleepBackend: KernelRwLockBackend, Sendable {
  public let lot: HostedParkingLot

  public init(lot: HostedParkingLot = HostedParkingLot()) { self.lot = lot }

  public func currentOwnerToken() -> UInt32? { hostedCurrentOwnerToken() }

  /// True while the owner's thread is alive and not blocked in this port.
  public func ownerCanSpin(_ ownerToken: UInt32) -> Bool {
    HostedOwnerTokens.shared.state(ownerToken & 0x7fff_ffff) == HostedOwnerTokens.running
  }

  public func spinPause() { hostedSpinPause() }

  public func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool {
    guard let word = UnsafePointer<KernelAtomicUInt32>(bitPattern: wordAddress) else { return false }
    return lot.wait(address: wordAddress) { word.pointee.loadSeqCst() == expected }
  }

  public func wait64(wordAddress: UInt, expected: UInt64) -> Bool {
    guard let word = UnsafePointer<KernelAtomicUInt64>(bitPattern: wordAddress) else { return false }
    return lot.wait(address: wordAddress) { word.pointee.loadSeqCst() == expected }
  }

  public func wake(wordAddress: UInt, count: UInt32) -> UInt32 {
    lot.wake(address: wordAddress, count: count)
  }

  public func rwLockDidAcquire(lockAddress: UInt, ownerToken: UInt32, shared: Bool) {
    lot.didAcquire(lock: lockAddress, token: ownerToken, shared: shared)
  }

  public func rwLockDidRelease(lockAddress: UInt, ownerToken: UInt32, shared: Bool) {
    lot.didRelease(lock: lockAddress, token: ownerToken, shared: shared)
  }

  public func waitRW(lockAddress: UInt, wordAddress: UInt, expected: UInt64) -> Bool {
    wait64(wordAddress: wordAddress, expected: expected)
  }
}
