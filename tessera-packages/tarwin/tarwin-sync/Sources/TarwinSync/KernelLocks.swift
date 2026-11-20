import Synchronization

/// Normative diagnostic identifiers emitted by synchronization debug checks.
public enum TarwinSyncDiagnostic {
  // StaticString keeps the identifier in read-only image data: kernel text
  // must not allocate a Swift String merely to describe a debug panic.
  public static let lockOrderCycle: StaticString = "TARWIN-P0004"
}

/// A spinlock for short non-sleeping critical sections. The interrupt-masking
/// entry is explicit: the caller supplies the privileged mask operation and the
/// token consumed by its matching restore operation.
public struct KernelSpinLock: ~Copyable, Sendable {
  private let locked = Atomic<Bool>(false)

  public init() {}

  public borrowing func lock() {
    while !locked.compareExchange(expected: false, desired: true, ordering: .acquiring).exchanged {}
  }

  public borrowing func tryLock() -> Bool {
    locked.compareExchange(expected: false, desired: true, ordering: .acquiring).exchanged
  }

  public borrowing func unlock() {
    locked.store(false, ordering: .releasing)
  }

  public borrowing func lockInterrupts(mask: () -> UInt64) -> SpinInterruptTicket {
    let token = mask()
    lock()
    return SpinInterruptTicket(token: token)
  }

  public borrowing func unlockInterrupts(_ ticket: SpinInterruptTicket, restore: (UInt64) -> Void) {
    unlock()
    restore(ticket.token)
  }

  public borrowing func withLock<R: ~Copyable>(_ body: () throws -> R) rethrows -> R {
    lock()
    defer { unlock() }
    return try body()
  }
}

public struct SpinInterruptTicket: Equatable, Sendable {
  public let token: UInt64
}

/// Debug lock-order validation. Edges are outer lock class -> nested lock
/// class. Acquisition is atomic with validation: a cycle is not recorded and
/// the caller panics before entering the lock. Release is required in exact
/// reverse nesting order, the safest interpretation left open by the spec.
public struct LockOrderValidator: ~Copyable {
  private let gate = KernelSpinLock()
  private let edges: UnsafeMutableBufferPointer<UInt8>
  private let depths: UnsafeMutableBufferPointer<UInt8>
  private let stacks: UnsafeMutableBufferPointer<UInt8>
  public let classCount: Int
  public let threadCount: Int

  public init?(
    edges: UnsafeMutableBufferPointer<UInt8>,
    depths: UnsafeMutableBufferPointer<UInt8>,
    stacks: UnsafeMutableBufferPointer<UInt8>,
    classCount: Int,
    threadCount: Int
  ) {
    guard (1...16).contains(classCount), (1...64).contains(threadCount),
      edges.count == classCount * classCount,
      depths.count == threadCount,
      stacks.count == classCount * threadCount
    else { return nil }
    for i in edges.indices { edges[i] = 0 }
    for i in depths.indices { depths[i] = 0 }
    self.edges = edges
    self.depths = depths
    self.stacks = stacks
    self.classCount = classCount
    self.threadCount = threadCount
  }

  private func edgeIndex(_ outer: Int, _ nested: Int) -> Int {
    outer * classCount + nested
  }

  private func stackIndex(_ thread: Int, _ depth: Int) -> Int {
    thread * classCount + depth
  }

  private func reaches(_ from: Int, _ to: Int) -> Bool {
    // classCount is at most 16, so the search frontier fits in a bitmask and
    // validation never allocates inside a lock path.
    var seen: UInt32 = 0
    var frontier: UInt32 = UInt32(1) << from
    while frontier != 0 {
      let current = frontier.trailingZeroBitCount
      frontier &= frontier - 1
      if current == to { return true }
      if current >= classCount || seen & (UInt32(1) << current) != 0 { continue }
      seen |= UInt32(1) << current
      for next in 0..<classCount where edges[edgeIndex(current, next)] != 0 {
        frontier |= UInt32(1) << next
      }
    }
    return false
  }

  public borrowing func enter(thread: Int, class lockClass: Int) -> Bool {
    guard thread >= 0, thread < threadCount, lockClass >= 0, lockClass < classCount else {
      return false
    }
    gate.lock()
    defer { gate.unlock() }
    let depth = Int(depths[thread])
    guard depth < classCount else { return false }
    if depth != 0 {
      let outer = Int(stacks[stackIndex(thread, depth - 1)])
      if reaches(lockClass, outer) { return false }
      edges[edgeIndex(outer, lockClass)] = 1
    }
    stacks[stackIndex(thread, depth)] = UInt8(lockClass)
    depths[thread] = UInt8(depth + 1)
    return true
  }

  public borrowing func exit(thread: Int, class lockClass: Int) -> Bool {
    guard thread >= 0, thread < threadCount, lockClass >= 0, lockClass < classCount else {
      return false
    }
    gate.lock()
    defer { gate.unlock() }
    let depth = Int(depths[thread])
    guard depth != 0, Int(stacks[stackIndex(thread, depth - 1)]) == lockClass else {
      return false
    }
    depths[thread] = UInt8(depth - 1)
    return true
  }

  public borrowing func heldDepth(thread: Int) -> Int? {
    guard thread >= 0, thread < threadCount else { return nil }
    gate.lock()
    defer { gate.unlock() }
    return Int(depths[thread])
  }

  /// Debug-image acquisition entry. Lock-order violation is a kernel bug, so
  /// the image panics rather than entering a cycle-forming critical section.
  public borrowing func enterOrPanic(thread: Int, class lockClass: Int) {
    if !enter(thread: thread, class: lockClass) {
      // Interpolating the diagnostic here would instantiate the allocating
      // String runtime in a no-allocation kernel image. The panic report can
      // recover the trap site; the normative identifier remains exported above.
      preconditionFailure()
    }
  }
}
