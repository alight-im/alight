import Foundation
import KCore
import Testing

// The non-sleeping lock family is the mutual-exclusion base of every kernel
// subsystem that runs with interrupts masked. These proofs run the locks on
// real host threads standing in for contending processors: the hardware
// atomic ordering the locks are built from is the same ordering the kernel
// targets provide.

private final class RawSpinLockBox: @unchecked Sendable {
  let lock = RawSpinLock()
}

private final class TicketSpinLockBox: @unchecked Sendable {
  let lock = TicketSpinLock()
}

private final class SeqLockBox: @unchecked Sendable {
  let lock = KernelSeqLock()
}

/// Lock-protected shared test state for the host threads. The kernel locks
/// under test never guard this state; it is harness bookkeeping only.
private final class Shared: @unchecked Sendable {
  private let gate = NSLock()
  private var values: [Int]

  init(count: Int) { values = [Int](repeating: 0, count: count) }

  func increment(index: Int) {
    gate.lock()
    values[index] += 1
    gate.unlock()
  }

  func get(index: Int) -> Int {
    gate.lock()
    defer { gate.unlock() }
    return values[index]
  }

  func set(index: Int, to value: Int) {
    gate.lock()
    values[index] = value
    gate.unlock()
  }
}

@Test func rawSpinLockAdmitsExactlyOneOwnerUnderContention() {
  let box = RawSpinLockBox()
  // shared[0]: protected counter, shared[1]: occupants, shared[2]: overlaps
  let storage = UnsafeMutablePointer<UInt64>.allocate(capacity: 3)
  storage.initialize(repeating: 0, count: 3)
  defer { storage.deallocate() }
  nonisolated(unsafe) let shared = storage
  let threads = 4
  let iterations = 20_000
  let group = DispatchGroup()
  for _ in 0..<threads {
    group.enter()
    Thread.detachNewThread {
      for _ in 0..<iterations {
        box.lock.lock {}
        shared[1] += 1
        if shared[1] != 1 { shared[2] += 1 }
        shared[0] += 1
        shared[1] -= 1
        box.lock.unlock()
      }
      group.leave()
    }
  }
  group.wait()
  // Every critical section ran exactly once per call, and no section ever
  // overlapped another: the protected counter is exact and the occupancy
  // witness never saw a second owner.
  #expect(shared[0] == UInt64(threads * iterations))
  #expect(shared[2] == 0)
}

@Test func ticketSpinLockAdmitsExactlyOneOwnerUnderContention() {
  let box = TicketSpinLockBox()
  let storage = UnsafeMutablePointer<UInt64>.allocate(capacity: 3)
  storage.initialize(repeating: 0, count: 3)
  defer { storage.deallocate() }
  nonisolated(unsafe) let shared = storage
  let threads = 4
  let iterations = 20_000
  let group = DispatchGroup()
  for _ in 0..<threads {
    group.enter()
    Thread.detachNewThread {
      for _ in 0..<iterations {
        box.lock.lock {}
        shared[1] += 1
        if shared[1] != 1 { shared[2] += 1 }
        shared[0] += 1
        shared[1] -= 1
        box.lock.unlock()
      }
      group.leave()
    }
  }
  group.wait()
  #expect(shared[0] == UInt64(threads * iterations))
  #expect(shared[2] == 0)
}

@Test func ticketSpinLockAdmitsWaitersInExactTicketOrder() {
  let box = TicketSpinLockBox()
  // The holder owns the lock before any waiter arrives.
  box.lock.lock {}

  let waiterCount = 6
  let order = UnsafeMutablePointer<Int>.allocate(capacity: waiterCount)
  let admitted = UnsafeMutablePointer<Int>.allocate(capacity: 1)
  order.initialize(repeating: -1, count: waiterCount)
  admitted.initialize(to: 0)
  defer {
    order.deallocate()
    admitted.deallocate()
  }
  nonisolated(unsafe) let admissionOrder = order
  nonisolated(unsafe) let admissionCount = admitted

  // A waiter's pause runs only after it holds a ticket while the lock is
  // still owned, so the flag firing proves the ticket was taken. Staggering
  // the starts on those flags makes the ticket order exactly 0,1,2,...;
  // FIFO admission must then reproduce that order exactly.
  let spinning = Shared(count: waiterCount)
  let group = DispatchGroup()
  for index in 0..<waiterCount {
    group.enter()
    Thread.detachNewThread {
      var announced = false
      box.lock.lock {
        if !announced {
          announced = true
          spinning.set(index: index, to: 1)
        }
      }
      let position = admissionCount.pointee
      admissionCount.pointee = position + 1
      admissionOrder[position] = index
      box.lock.unlock()
      group.leave()
    }
    // Do not start the next waiter until this one provably holds its ticket.
    while spinning.get(index: index) == 0 {}
  }

  // Release the holder; every waiter is admitted exactly once.
  box.lock.unlock()
  group.wait()
  #expect(admissionCount.pointee == waiterCount)
  var observed: [Int] = []
  for position in 0..<waiterCount { observed.append(admissionOrder[position]) }
  #expect(observed == [Int](0..<waiterCount))
}

@Test func seqLockReadersNeverObserveTornPublicationUnderConcurrentWriter() {
  let box = SeqLockBox()
  let pair = UnsafeMutablePointer<UInt64>.allocate(capacity: 2)
  pair.initialize(repeating: 0, count: 2)
  defer { pair.deallocate() }
  nonisolated(unsafe) let protected = pair

  let failures = Shared(count: 1)
  let publications = 30_000
  let group = DispatchGroup()

  // One writer publishes coupled values in steps. The two stores are
  // separated by a delay loop so an unsynchronized reader would almost
  // always tear the pair; the sequence protocol is what makes tearing
  // unobservable.
  group.enter()
  Thread.detachNewThread {
    for step in 1...publications {
      box.lock.writeLock {}
      protected[0] = UInt64(step)
      for spin in 0..<50 { _ = spin &* 2_654_435_761 }
      protected[1] = UInt64(step)
      box.lock.writeUnlock()
    }
    group.leave()
  }

  // Readers copy both halves inside one read transaction. A transaction
  // that validates must present one publication's pair exactly: the two
  // halves are equal in every publication the writer makes.
  let readers = 3
  let completedReads = Shared(count: 1)
  for _ in 0..<readers {
    group.enter()
    Thread.detachNewThread {
      while true {
        let snapshot = box.lock.withRead(pause: {}) {
          (protected[0], protected[1])
        }
        if snapshot.0 != snapshot.1 {
          failures.increment(index: 0)
        }
        completedReads.increment(index: 0)
        // Stop once the final publication is visible: it is published once
        // and never overwritten, so every reader reaches it.
        if snapshot.0 == UInt64(publications) { break }
      }
      group.leave()
    }
  }
  group.wait()
  #expect(failures.get(index: 0) == 0)
  #expect(completedReads.get(index: 0) > 0)

  // After the writer is done a fresh reader validates against the final
  // even sequence, and the pair it reads is the last publication exactly.
  let final = box.lock.withRead(pause: {}) { (protected[0], protected[1]) }
  #expect(final.0 == UInt64(publications))
  #expect(final.1 == UInt64(publications))
}

@Test func seqLockReadersObserveOnlyWholePublicationsAcrossInterleavedWriters() {
  let box = SeqLockBox()
  // Three coupled words; the invariant readers check is word[0] + word[1]
  // == word[2], maintained inside every write critical section.
  let triple = UnsafeMutablePointer<UInt64>.allocate(capacity: 3)
  triple.initialize(repeating: 0, count: 3)
  defer { triple.deallocate() }
  nonisolated(unsafe) let protected = triple

  let failures = Shared(count: 1)
  let stop = Shared(count: 1)
  let rounds = 5_000
  let writers = DispatchGroup()
  let readers = DispatchGroup()

  // Two concurrent writers: the lock must serialize them, and every visible
  // state must keep the invariant no matter how publications interleave.
  for _ in 0..<2 {
    writers.enter()
    Thread.detachNewThread {
      var random = SystemRandomNumberGenerator()
      for _ in 0..<rounds {
        let delta = UInt64.random(in: 1...9, using: &random)
        box.lock.writeLock {}
        protected[0] &+= delta
        for spin in 0..<30 { _ = spin &* 2_246_822_519 }
        protected[1] &+= delta &* 3
        protected[2] = protected[0] &+ protected[1]
        box.lock.writeUnlock()
      }
      writers.leave()
    }
  }

  for _ in 0..<3 {
    readers.enter()
    Thread.detachNewThread {
      while stop.get(index: 0) == 0 {
        let snapshot = box.lock.withRead(pause: {}) {
          (protected[0], protected[1], protected[2])
        }
        if snapshot.0 &+ snapshot.1 != snapshot.2 {
          failures.increment(index: 0)
        }
      }
      readers.leave()
    }
  }

  // Readers may validate against either writer's publications, never a mix.
  // Once both writers are done the readers are released and the invariant
  // must never have been broken.
  writers.wait()
  stop.set(index: 0, to: 1)
  readers.wait()
  #expect(failures.get(index: 0) == 0)
}
