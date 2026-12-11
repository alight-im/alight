import Dispatch
import Foundation
import TarwinSync
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

/// Reference-held fixed storage mirrors the pinned layout a composition uses
/// while allowing concurrent host threads to reach the noncopyable primitive.
private final class MutexFixture: @unchecked Sendable {
  let waiters: UnsafeMutableBufferPointer<MutexWaiter>
  let state: UnsafeMutablePointer<MutexQueueState>
  let mutex: KernelMutex

  init?(capacity: Int = 4) {
    let waiters = UnsafeMutableBufferPointer<MutexWaiter>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<MutexQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: MutexWaiter())
    state.initialize(to: MutexQueueState())
    guard let mutex = KernelMutex(waiters: waiters, state: state) else {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      return nil
    }
    self.waiters = waiters
    self.state = state
    self.mutex = mutex
  }

  deinit {
    waiters.deinitialize()
    waiters.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
  }
}

private final class RwFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<RwLockState>
  let readers: UnsafeMutableBufferPointer<RwReader>
  let waiters: UnsafeMutableBufferPointer<RwWaiter>
  let lock: KernelRwLock

  init?(capacity: Int = 4) {
    let state = UnsafeMutablePointer<RwLockState>.allocate(capacity: 1)
    let readers = UnsafeMutableBufferPointer<RwReader>.allocate(capacity: capacity)
    let waiters = UnsafeMutableBufferPointer<RwWaiter>.allocate(capacity: capacity)
    state.initialize(to: RwLockState())
    readers.initialize(repeating: RwReader())
    waiters.initialize(repeating: RwWaiter())
    guard let lock = KernelRwLock(state: state, readers: readers, waiters: waiters) else {
      state.deinitialize(count: 1)
      state.deallocate()
      readers.deinitialize()
      readers.deallocate()
      waiters.deinitialize()
      waiters.deallocate()
      return nil
    }
    self.state = state
    self.readers = readers
    self.waiters = waiters
    self.lock = lock
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    readers.deinitialize()
    readers.deallocate()
    waiters.deinitialize()
    waiters.deallocate()
  }
}

private final class WaitFixture: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let queue: KernelWaitQueue

  init?(capacity: Int = 4) {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.queue = queue
  }

  deinit {
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class EdgeFixture: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<EdgeWaitSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let queue: KernelEdgeWaitQueue

  init?(capacity: Int = 4) {
    let sleepers = UnsafeMutableBufferPointer<EdgeWaitSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: EdgeWaitSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelEdgeWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.queue = queue
  }

  deinit {
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class ThreadParkerFixture: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<EdgeWaitSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let parker: ThreadParker

  init?(capacity: Int = 1) {
    let sleepers = UnsafeMutableBufferPointer<EdgeWaitSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: EdgeWaitSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelEdgeWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.parker = ThreadParker(queue: consume queue)
  }

  deinit {
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class OnceFixture: @unchecked Sendable {
  let waiters: UnsafeMutableBufferPointer<OnceWaiter>
  let state: UnsafeMutablePointer<OnceQueueState>
  let once: KernelOnce

  init?(capacity: Int = 4) {
    let waiters = UnsafeMutableBufferPointer<OnceWaiter>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<OnceQueueState>.allocate(capacity: 1)
    waiters.initialize(repeating: OnceWaiter())
    state.initialize(to: OnceQueueState())
    guard let once = KernelOnce(waiters: waiters, state: state) else {
      waiters.deinitialize()
      waiters.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      return nil
    }
    self.waiters = waiters
    self.state = state
    self.once = once
  }

  deinit {
    waiters.deinitialize()
    waiters.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
  }
}


/// Fixed storage for one hosted condition composition: the private wait
/// queue plus the caller-associated mutex remains in separate fixtures.
private final class ConditionFixture: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let condition: KernelCondition

  init?(capacity: Int = 4) {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail) else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.condition = KernelCondition(queue: consume queue)
  }

  deinit {
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class LatchFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelLatchState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let latch: KernelLatch

  init?(capacity: Int = 4, count: UInt64) {
    let state = UnsafeMutablePointer<KernelLatchState>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    state.initialize(to: KernelLatchState())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let latch = KernelLatch(state: state, queue: consume queue, count: count)
    else {
      state.deinitialize(count: 1)
      state.deallocate()
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.state = state
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.latch = latch
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class SemaphoreFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelSemaphoreState>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let semaphore: KernelSemaphore

  init?(capacity: Int = 4, initial: UInt64 = 0, maximum: UInt64 = 4) {
    let state = UnsafeMutablePointer<KernelSemaphoreState>.allocate(capacity: 1)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    state.initialize(to: KernelSemaphoreState())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let semaphore = KernelSemaphore(
        state: state, queue: consume queue,
        initialPermits: initial, maximumPermits: maximum)
    else {
      state.deinitialize(count: 1)
      state.deallocate()
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.state = state
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.semaphore = semaphore
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class BoundedWordQueueFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelBoundedWordQueueState>
  let values: UnsafeMutableBufferPointer<UInt64>
  let producerValues: UnsafeMutableBufferPointer<UInt64>
  let producerPublications: UnsafeMutableBufferPointer<UInt8>
  let consumerPublications: UnsafeMutableBufferPointer<UInt8>
  let producerSleepers: UnsafeMutableBufferPointer<EdgeWaitSleeper>
  let producerHead: UnsafeMutablePointer<Int>
  let producerTail: UnsafeMutablePointer<Int>
  let consumerSleepers: UnsafeMutableBufferPointer<EdgeWaitSleeper>
  let consumerHead: UnsafeMutablePointer<Int>
  let consumerTail: UnsafeMutablePointer<Int>
  let queue: KernelBoundedWordQueue

  init?(capacity: Int, waiters: Int = 4) {
    let state = UnsafeMutablePointer<KernelBoundedWordQueueState>.allocate(capacity: 1)
    let values = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity)
    let producerValues = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: waiters)
    let producerPublications = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: waiters)
    let consumerPublications = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: waiters)
    let producerSleepers = UnsafeMutableBufferPointer<EdgeWaitSleeper>.allocate(capacity: waiters)
    let producerHead = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let producerTail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let consumerSleepers = UnsafeMutableBufferPointer<EdgeWaitSleeper>.allocate(capacity: waiters)
    let consumerHead = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let consumerTail = UnsafeMutablePointer<Int>.allocate(capacity: 1)

    state.initialize(to: KernelBoundedWordQueueState())
    values.initialize(repeating: 0)
    producerValues.initialize(repeating: 0)
    producerPublications.initialize(repeating: 0)
    consumerPublications.initialize(repeating: 0)
    if let base = producerSleepers.baseAddress {
      for index in 0..<waiters { base.advanced(by: index).initialize(to: EdgeWaitSleeper()) }
    }
    if let base = consumerSleepers.baseAddress {
      for index in 0..<waiters { base.advanced(by: index).initialize(to: EdgeWaitSleeper()) }
    }
    producerHead.initialize(to: -1)
    producerTail.initialize(to: -1)
    consumerHead.initialize(to: -1)
    consumerTail.initialize(to: -1)

    func releaseStorage() {
      state.deinitialize(count: 1)
      state.deallocate()
      values.deinitialize()
      values.deallocate()
      producerValues.deinitialize()
      producerValues.deallocate()
      producerPublications.deinitialize()
      producerPublications.deallocate()
      consumerPublications.deinitialize()
      consumerPublications.deallocate()
      if let base = producerSleepers.baseAddress {
        for index in 0..<waiters { base.advanced(by: index).deinitialize(count: 1) }
      }
      producerSleepers.deallocate()
      if let base = consumerSleepers.baseAddress {
        for index in 0..<waiters { base.advanced(by: index).deinitialize(count: 1) }
      }
      consumerSleepers.deallocate()
      producerHead.deinitialize(count: 1)
      producerHead.deallocate()
      producerTail.deinitialize(count: 1)
      producerTail.deallocate()
      consumerHead.deinitialize(count: 1)
      consumerHead.deallocate()
      consumerTail.deinitialize(count: 1)
      consumerTail.deallocate()
    }

    guard let producers = KernelEdgeWaitQueue(
      sleepers: producerSleepers, head: producerHead, tail: producerTail),
      let consumers = KernelEdgeWaitQueue(
        sleepers: consumerSleepers, head: consumerHead, tail: consumerTail),
      let queue = KernelBoundedWordQueue(
        state: state, values: values,
        producerValues: producerValues,
        producerPublications: producerPublications,
        consumerPublications: consumerPublications,
        producerQueue: consume producers,
        consumerQueue: consume consumers)
    else {
      releaseStorage()
      return nil
    }

    self.state = state
    self.values = values
    self.producerValues = producerValues
    self.producerPublications = producerPublications
    self.consumerPublications = consumerPublications
    self.producerSleepers = producerSleepers
    self.producerHead = producerHead
    self.producerTail = producerTail
    self.consumerSleepers = consumerSleepers
    self.consumerHead = consumerHead
    self.consumerTail = consumerTail
    self.queue = queue
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    values.deinitialize()
    values.deallocate()
    producerValues.deinitialize()
    producerValues.deallocate()
    producerPublications.deinitialize()
    producerPublications.deallocate()
    consumerPublications.deinitialize()
    consumerPublications.deallocate()
    if let base = producerSleepers.baseAddress {
      for index in producerSleepers.indices { base.advanced(by: index).deinitialize(count: 1) }
    }
    producerSleepers.deallocate()
    if let base = consumerSleepers.baseAddress {
      for index in consumerSleepers.indices { base.advanced(by: index).deinitialize(count: 1) }
    }
    consumerSleepers.deallocate()
    producerHead.deinitialize(count: 1)
    producerHead.deallocate()
    producerTail.deinitialize(count: 1)
    producerTail.deallocate()
    consumerHead.deinitialize(count: 1)
    consumerHead.deallocate()
    consumerTail.deinitialize(count: 1)
    consumerTail.deallocate()
  }
}


private final class AddressQueueFixture: @unchecked Sendable {
  let buckets: UnsafeMutableBufferPointer<AddressBucket>
  let sleepers: UnsafeMutableBufferPointer<AddressSleeper>
  let queue: UnsafeMutablePointer<AddressQueue>

  init?(bucketCount: Int = 4, sleeperCount: Int = 4) {
    buckets = .allocate(capacity: bucketCount)
    sleepers = .allocate(capacity: sleeperCount)
    for index in buckets.indices {
      buckets.baseAddress!.advanced(by: index).initialize(to: AddressBucket())
    }
    for index in sleepers.indices {
      sleepers.baseAddress!.advanced(by: index).initialize(to: AddressSleeper())
    }
    queue = .allocate(capacity: 1)
    guard let value = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096) else {
      for index in buckets.indices { buckets.baseAddress!.advanced(by: index).deinitialize(count: 1) }
      for index in sleepers.indices { sleepers.baseAddress!.advanced(by: index).deinitialize(count: 1) }
      buckets.deallocate()
      sleepers.deallocate()
      queue.deallocate()
      return nil
    }
    queue.initialize(to: value)
  }

  deinit {
    queue.deinitialize(count: 1)
    queue.deallocate()
    for index in buckets.indices { buckets.baseAddress!.advanced(by: index).deinitialize(count: 1) }
    for index in sleepers.indices { sleepers.baseAddress!.advanced(by: index).deinitialize(count: 1) }
    buckets.deallocate()
    sleepers.deallocate()
  }
}


/// Fixed-storage owner for one reusable barrier and the embedded wait queue
/// it adopts. Barrier waiter capacity must cover every participant but the
/// final arriver, so the sleeper count tracks `parties - 1` exactly.
private final class BarrierFixture: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let state: UnsafeMutablePointer<KernelBarrierState>
  let barrier: KernelBarrier

  init?(parties: UInt64, capacity: Int = 4) {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let state = UnsafeMutablePointer<KernelBarrierState>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    state.initialize(to: KernelBarrierState())
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let barrier = KernelBarrier(state: state, queue: queue, parties: parties)
    else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      return nil
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.state = state
    self.barrier = barrier
  }

  deinit {
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
  }
}

/// Fixed-storage owner for one event and the embedded wait queue it adopts.
private final class EventFixture: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let state: UnsafeMutablePointer<KernelEventState>
  let event: KernelEvent

  init?(mode: KernelEventMode, initiallySignaled: Bool = false, capacity: Int = 4) {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let state = UnsafeMutablePointer<KernelEventState>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    state.initialize(to: KernelEventState())
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let event = KernelEvent(
        state: state, queue: queue, mode: mode, initiallySignaled: initiallySignaled)
    else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      return nil
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.state = state
    self.event = event
  }

  deinit {
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
  }
}

/// Fixed-storage owner for one dynamic phaser, its registration records and
/// the embedded wait queue it adopts.
private final class PhaserFixture: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let state: UnsafeMutablePointer<KernelPhaserState>
  let parties: UnsafeMutableBufferPointer<KernelPhaserParty>
  let phaser: KernelPhaser

  init?(partyCapacity: Int = 4, capacity: Int = 4) {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let state = UnsafeMutablePointer<KernelPhaserState>.allocate(capacity: 1)
    let parties = UnsafeMutableBufferPointer<KernelPhaserParty>.allocate(capacity: partyCapacity)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    state.initialize(to: KernelPhaserState())
    parties.initialize(repeating: KernelPhaserParty())
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let phaser = KernelPhaser(state: state, parties: parties, queue: queue)
    else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      parties.deinitialize()
      parties.deallocate()
      return nil
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.state = state
    self.parties = parties
    self.phaser = phaser
  }

  deinit {
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
    parties.deinitialize()
    parties.deallocate()
  }
}

/// Fixed-storage owner for one counted work group and the embedded wait
/// queue it adopts.
private final class WorkGroupFixture: @unchecked Sendable {
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let state: UnsafeMutablePointer<KernelWorkGroupState>
  let group: KernelWorkGroup

  init?(initialActive: UInt64 = 0, maximumActive: UInt64 = 8, capacity: Int = 4) {
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: capacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let state = UnsafeMutablePointer<KernelWorkGroupState>.allocate(capacity: 1)
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    state.initialize(to: KernelWorkGroupState())
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let group = KernelWorkGroup(
        state: state, queue: queue, initialActive: initialActive, maximumActive: maximumActive)
    else {
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      return nil
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.state = state
    self.group = group
  }

  deinit {
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
  }
}

private final class ResultBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value?

  func store(_ value: Value) {
    lock.lock()
    stored = value
    lock.unlock()
  }

  func load() -> Value? {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

private final class AsyncResult<Value>: @unchecked Sendable {
  let box = ResultBox<Value>()
  let done = DispatchSemaphore(value: 0)
}

private func runAsync<Value: Sendable>(
  _ body: @escaping @Sendable () -> Value
) -> AsyncResult<Value> {
  let result = AsyncResult<Value>()
  DispatchQueue.global().async {
    result.box.store(body())
    result.done.signal()
  }
  return result
}

private func waitFor(_ condition: () -> Bool, nanoseconds: UInt64 = 1_000_000_000) -> Bool {
  let end = HostedBlockingMachine.monotonicNow() + nanoseconds
  while HostedBlockingMachine.monotonicNow() < end {
    if condition() { return true }
    Thread.sleep(forTimeInterval: 0.0001)
  }
  return condition()
}

private func finish<Value>(_ result: AsyncResult<Value>, file: StaticString = #filePath, line: UInt = #line) -> Value? {
  guard result.done.wait(timeout: .now() + 2) == .success else {
    XCTFail("host thread did not finish", file: file, line: line)
    return nil
  }
  return result.box.load()
}

final class HostedBlockingMachineTests: XCTestCase {
  /// Two independent mutexes can use the same hosted machine even though
  /// their fixed waiter slot numbers coincide. Wake matching uses the kernel
  /// thread in the handoff beside the exact ticket, so the first handoff
  /// wakes only the waiter of that mutex.
  func testIndependentMutexesShareMachineWithoutTicketConfusion() throws {
    let first = try XCTUnwrap(MutexFixture(capacity: 2))
    let second = try XCTUnwrap(MutexFixture(capacity: 2))
    let machine = HostedBlockingMachine()

    XCTAssertEqual(
      first.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false), .acquired)
    XCTAssertEqual(
      second.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false), .acquired)

    let firstWaiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = first.mutex.lockBlocking(
        thread: 2, context: 21, precedence: 8, ownerRunning: false, machine: &machine)
      if end == .acquired { _ = first.mutex.unlock(thread: 2) }
      return end
    }
    let secondWaiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(3))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = second.mutex.lockBlocking(
        thread: 3, context: 31, precedence: 7, ownerRunning: false, machine: &machine)
      if end == .acquired { _ = second.mutex.unlock(thread: 3) }
      return end
    }

    XCTAssertTrue(waitFor { machine.parkedThreadCount == 2 })
    var mainMachine = machine
    guard case .handedOff = first.mutex.unlockBlocking(thread: 1, machine: &mainMachine) else {
      return XCTFail("first mutex did not hand ownership to its waiter")
    }
    XCTAssertEqual(finish(firstWaiter), .acquired)
    XCTAssertTrue(machine.isParked(thread: 3))

    guard case .handedOff = second.mutex.unlockBlocking(thread: 1, machine: &mainMachine) else {
      return XCTFail("second mutex did not hand ownership to its waiter")
    }
    XCTAssertEqual(finish(secondWaiter), .acquired)
    XCTAssertEqual(machine.parkedThreadCount, 0)

    let events = machine.events()
    XCTAssertEqual(
      events.filter { event in
        if case .mutexDonation = event { return true }
        return false
      }.count,
      2)
    XCTAssertEqual(
      events.filter { event in
        if case .mutexWake = event { return true }
        return false
      }.count,
      2)
  }

  /// Primitive ownership transfer is allowed to win before the admitted
  /// thread reaches its scheduler park. The machine retains that exact
  /// handoff as early evidence, so the later park completes as woken rather
  /// than waiting for a timeout that would invert the primitive race. A
  /// cancellation published after that grant loses in publication order and
  /// is consumed with the same park.
  func testMutexHandoffBeforeParkIsExactEarlyEvidence() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false), .acquired)

    let admission = fixture.mutex.lock(
      thread: 2, context: 21, precedence: 8, ownerRunning: false)
    guard case .queued(let ticket, donation: _) = admission else {
      return XCTFail("contended admission did not queue: \(admission)")
    }

    var mainMachine = machine
    guard case .handedOff = fixture.mutex.unlockBlocking(thread: 1, machine: &mainMachine) else {
      return XCTFail("queued admission was not handed ownership")
    }
    XCTAssertEqual(machine.parkedThreadCount, 0)
    machine.cancelPark(thread: 2)

    XCTAssertTrue(machine.bindCurrentThread(2))
    XCTAssertEqual(machine.parkMutex(ticket, deadline: .max), .woken)
    XCTAssertTrue(machine.unbindCurrentThread())
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  /// Cancellation that reaches the scheduler before handoff evidence wins
  /// the machine race even if primitive publication still reaches the park
  /// table first. The primitive nevertheless remains authoritative for
  /// ownership: its cancellation loses because ownership was transferred.
  func testCancellationBeforeHandoffWinsSchedulerRaceButNotPrimitiveGrant() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false), .acquired)

    let admission = fixture.mutex.lock(
      thread: 2, context: 21, precedence: 8, ownerRunning: false)
    guard case .queued(let ticket, donation: _) = admission else {
      return XCTFail("contended admission did not queue: \(admission)")
    }
    machine.cancelPark(thread: 2)

    var mainMachine = machine
    guard case .handedOff = fixture.mutex.unlockBlocking(thread: 1, machine: &mainMachine) else {
      return XCTFail("queued admission was not handed ownership")
    }
    XCTAssertTrue(machine.bindCurrentThread(2))
    XCTAssertEqual(machine.parkMutex(ticket, deadline: .max), .cancelled)
    XCTAssertTrue(machine.unbindCurrentThread())
    XCTAssertFalse(fixture.mutex.cancel(ticket))
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  /// A monotonic deadline resumes the host thread, after which the adapter
  /// retracts the primitive ticket. The owner's later release therefore has
  /// no handoff to publish.
  func testMutexTimeoutRetractsPrimitiveTicket() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false), .acquired)

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.mutex.lockBlocking(
        thread: 2, context: 21, precedence: 6, ownerRunning: false,
        deadline: HostedBlockingMachine.monotonicNow() + 3_000_000,
        machine: &machine)
    }

    XCTAssertEqual(finish(waiter), .timeout)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    var mainMachine = machine
    XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 1, machine: &mainMachine), .unlocked)
  }

  /// Wake publication after an active park's absolute deadline loses the
  /// machine race even if the parking host thread has not yet resumed. The
  /// primitive still resolves the ownership transfer when cancellation is
  /// attempted afterwards.
  func testWakePublishedAfterDeadlineLosesActiveTimeoutRace() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false), .acquired)

    let admission = fixture.mutex.lock(
      thread: 2, context: 21, precedence: 8, ownerRunning: false)
    guard case .queued(let ticket, donation: _) = admission else {
      return XCTFail("contended admission did not queue: \(admission)")
    }
    let deadline = HostedBlockingMachine.monotonicNow() + 2_000_000
    let parked = runAsync {
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return machine.parkMutex(ticket, deadline: deadline)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 2) })
    while HostedBlockingMachine.monotonicNow() < deadline + 1_000_000 {
      Thread.sleep(forTimeInterval: 0.0001)
    }
    var mainMachine = machine
    guard case .handedOff = fixture.mutex.unlockBlocking(thread: 1, machine: &mainMachine) else {
      return XCTFail("queued admission was not handed ownership")
    }
    XCTAssertEqual(finish(parked), .timeout)
    XCTAssertFalse(fixture.mutex.cancel(ticket))
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)
  }

  /// Scheduler cancellation is only the machine edge. The blocking adapter
  /// still serializes cancellation against primitive handoff; here the edge
  /// wins before unlock, so the waiter is removed exactly.
  func testMutexCancellationRetractsPrimitiveTicket() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false), .acquired)

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(2))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.mutex.lockBlocking(
        thread: 2, context: 21, precedence: 6, ownerRunning: false, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 2) })
    machine.cancelPark(thread: 2)
    XCTAssertEqual(finish(waiter), .cancelled)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    var mainMachine = machine
    XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 1, machine: &mainMachine), .unlocked)
  }

  /// Cancellation before the scheduler park is retained as the same edge,
  /// rather than being lost in the admission-versus-park window.
  func testCancellationBeforeParkIsConsumedByThatPark() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false), .acquired)
    machine.cancelPark(thread: 4)

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(4))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.mutex.lockBlocking(
        thread: 4, context: 41, precedence: 6, ownerRunning: false, machine: &machine)
    }

    XCTAssertEqual(finish(waiter), .cancelled)
    var mainMachine = machine
    XCTAssertEqual(fixture.mutex.unlockBlocking(thread: 1, machine: &mainMachine), .unlocked)
  }

  /// Wait-queue publication is forwarded through the same exact-ticket host
  /// parking machine, giving a real sleeping thread the queue's FIFO wake.
  func testWaitQueueBlockingWakeUsesHostedParking() throws {
    let fixture = try XCTUnwrap(WaitFixture())
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(5))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.prepareBlocking(
        thread: 5, context: 51, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 5) })
    var mainMachine = machine
    XCTAssertEqual(fixture.queue.wakeBlocking(count: 1, machine: &mainMachine), 1)
    XCTAssertEqual(finish(waiter), .woken)
    XCTAssertTrue(machine.events().contains { event in
      if case .waitWake(let wake) = event { return wake.thread == 5 }
      return false
    })
  }

  /// A handoff that loses to a timeout at the scheduler boundary belongs to
  /// the primitive cancellation race. It must not remain behind as a grant
  /// that suppresses cancellation of the thread's next independent admission.
  func testWakeAfterTimeoutDoesNotSuppressCancellationOfSuccessorAdmission() throws {
    let fixture = try XCTUnwrap(MutexFixture())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false), .acquired)

    let firstAdmission = fixture.mutex.lock(
      thread: 2, context: 21, precedence: 8, ownerRunning: false)
    guard case .queued(let firstTicket, donation: _) = firstAdmission else {
      return XCTFail("contended admission did not queue: \(firstAdmission)")
    }
    XCTAssertTrue(machine.bindCurrentThread(2))
    XCTAssertEqual(
      machine.parkMutex(firstTicket, deadline: HostedBlockingMachine.monotonicNow()), .timeout)
    XCTAssertTrue(machine.unbindCurrentThread())

    var mainMachine = machine
    guard case .handedOff = fixture.mutex.unlockBlocking(thread: 1, machine: &mainMachine) else {
      return XCTFail("timed-out admission was not handed ownership")
    }
    XCTAssertFalse(fixture.mutex.cancel(firstTicket))
    XCTAssertEqual(fixture.mutex.unlock(thread: 2), .unlocked)

    XCTAssertEqual(
      fixture.mutex.lock(thread: 1, context: 12, precedence: 1, ownerRunning: false), .acquired)
    let secondAdmission = fixture.mutex.lock(
      thread: 2, context: 22, precedence: 8, ownerRunning: false)
    guard case .queued(let secondTicket, donation: _) = secondAdmission else {
      return XCTFail("second contended admission did not queue: \(secondAdmission)")
    }
    machine.cancelPark(thread: 2)
    XCTAssertTrue(machine.bindCurrentThread(2))
    XCTAssertEqual(machine.parkMutex(secondTicket, deadline: .max), .cancelled)
    XCTAssertTrue(machine.unbindCurrentThread())
    XCTAssertTrue(fixture.mutex.cancel(secondTicket))
    XCTAssertEqual(fixture.mutex.unlock(thread: 1), .unlocked)
  }

  /// Reader-writer handoff uses the same machine without confusion with the
  /// mutex tables. Donation is exact evidence while the hosted machine leaves
  /// actual host scheduling priority to the host.
  func testReaderBlockingWakeAndDonationEvidence() throws {
    let fixture = try XCTUnwrap(RwFixture())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(fixture.lock.writeLock(thread: 1, context: 11, precedence: 1), .acquired)

    let reader = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(6))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = fixture.lock.readLockBlocking(
        thread: 6, context: 61, precedence: 9, machine: &machine)
      if end == .acquired {
        var machine = machine
        _ = fixture.lock.unlockReadBlocking(thread: 6, machine: &machine)
      }
      return end
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 6) })
    var mainMachine = machine
    XCTAssertEqual(fixture.lock.unlockWriteBlocking(thread: 1, machine: &mainMachine), .handedOff)
    XCTAssertEqual(finish(reader), .acquired)
    XCTAssertTrue(machine.events().contains { event in
      if case .rwDonation(let donation) = event {
        return donation.context == 61 && donation.precedence == 9
      }
      return false
    })
    XCTAssertTrue(machine.events().contains { event in
      if case .rwWake(let wake) = event { return wake.thread == 6 && wake.kind == .read }
      return false
    })
  }

  /// Selector-matched edge publication reaches a real host-thread park and
  /// owner-side consumption inside the adapter returns the frozen snapshot.
  func testEdgeWaitBlockingWakeUsesHostedParking() throws {
    let fixture = try XCTUnwrap(EdgeFixture())
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(8))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.prepareBlocking(
        thread: 8, context: 81, selector: 1, machine: &machine
      ) { nil }
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 8) })
    var mainMachine = machine
    XCTAssertEqual(
      fixture.queue.wakeMatchingBlocking(
        count: 1, bits: 1, snapshot: 0xA5, machine: &mainMachine),
      1)
    XCTAssertEqual(finish(waiter), .satisfied(0xA5))
    XCTAssertTrue(machine.events().contains { event in
      if case .edgeWake(let wake) = event {
        return wake.thread == 8 && wake.snapshot == 0xA5
      }
      return false
    })
  }

  /// Once completion wakes a real parked initializer waiter. The machine
  /// carries the wake kind through the exact-ticket match so the primitive
  /// consumes completion rather than mistaking it for execution handoff.
  func testOnceCompletionWakesParkedWaiter() throws {
    let fixture = try XCTUnwrap(OnceFixture())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(fixture.once.begin(thread: 1, context: 11, precedence: 1), .execute)

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(7))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.once.beginBlocking(
        thread: 7, context: 71, precedence: 8, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 7) })
    var mainMachine = machine
    XCTAssertEqual(fixture.once.finishBlocking(thread: 1, machine: &mainMachine), .completed(woken: 1))
    XCTAssertEqual(finish(waiter), .complete)
    XCTAssertTrue(machine.events().contains { event in
      if case .onceWake(let wake) = event { return wake.thread == 7 && wake.kind == .complete }
      return false
    })
  }

  /// The fixed diagnostic ring is bounded and reports overwrite rather than
  /// allocating or losing count silently at capacity.
  func testDiagnosticEventRingIsBounded() {
    let machine = HostedBlockingMachine(eventCapacity: 2)
    machine.publishMutexInheritance(
      MutexOwnerState(
        thread: 1, context: 10, basePrecedence: 1, inheritedContext: 10, inheritedPrecedence: 2))
    machine.publishMutexInheritance(
      MutexOwnerState(
        thread: 1, context: 11, basePrecedence: 1, inheritedContext: 11, inheritedPrecedence: 3))
    machine.publishMutexInheritance(
      MutexOwnerState(
        thread: 1, context: 12, basePrecedence: 1, inheritedContext: 12, inheritedPrecedence: 4))

    XCTAssertEqual(machine.events(), [
      .mutexInheritance(
        MutexOwnerState(
          thread: 1, context: 11, basePrecedence: 1, inheritedContext: 11, inheritedPrecedence: 3)),
      .mutexInheritance(
        MutexOwnerState(
          thread: 1, context: 12, basePrecedence: 1, inheritedContext: 12, inheritedPrecedence: 4)),
    ])
    XCTAssertEqual(machine.droppedEventCount, 1)
  }

  /// The hosted machine's condition conformance runs the complete
  /// queue-before-release, signal, wake and mutex-reacquisition composition
  /// on a real parked host thread. The result is not merely queue readiness:
  /// the waiter returns only after owning the associated mutex again.
  func testConditionWaitSignalAndReacquireUseHostedParking() throws {
    let mutexFixture = try XCTUnwrap(MutexFixture())
    let conditionFixture = try XCTUnwrap(ConditionFixture())
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(9))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      XCTAssertEqual(
        mutexFixture.mutex.lock(thread: 9, context: 91, precedence: 7, ownerRunning: false),
        .acquired)
      let end = conditionFixture.condition.waitBlocking(
        mutex: mutexFixture.mutex,
        thread: 9, context: 91, precedence: 7,
        ownerRunning: false,
        machine: &machine)
      if case .complete = end {
        var machine = machine
        _ = mutexFixture.mutex.unlockBlocking(thread: 9, machine: &machine)
      }
      return end
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 9) })
    XCTAssertEqual(
      mutexFixture.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false),
      .acquired)
    var mainMachine = machine
    XCTAssertEqual(
      conditionFixture.condition.signalBlocking(
        mutex: mutexFixture.mutex, thread: 1, machine: &mainMachine),
      .woken(1))
    _ = mutexFixture.mutex.unlockBlocking(thread: 1, machine: &mainMachine)

    XCTAssertEqual(finish(waiter), .complete(.signalled))
    XCTAssertTrue(machine.events().contains { event in
      if case .waitWake(let wake) = event { return wake.thread == 9 }
      return false
    })
  }

  /// Batch fan-in uses the same exact host parking machine as single-event
  /// countdown. The batch consumes only the needed prefix and readies the
  /// parked waiter through the machine's exact wait ticket.
  func testLatchBatchBlockingWakesHostedWaiter() throws {
    let fixture = try XCTUnwrap(LatchFixture(capacity: 2, count: 3))
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(10))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.latch.waitBlocking(thread: 10, context: 101, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 10) })
    var mainMachine = machine
    XCTAssertEqual(
      fixture.latch.countDownBatchBlocking(count: 5, machine: &mainMachine),
      .opened(consumed: 3, releases: 1))
    XCTAssertEqual(finish(waiter), .open)
    XCTAssertTrue(machine.events().contains { event in
      if case .waitWake(let wake) = event { return wake.thread == 10 }
      return false
    })
  }

  /// A counting semaphore's direct FIFO grant reaches a real parked host
  /// thread. The permit is transferred before wake publication, so the woken
  /// waiter does not race later producers for it.
  func testSemaphoreBlockingGrantUsesHostedParking() throws {
    let fixture = try XCTUnwrap(SemaphoreFixture(initial: 0, maximum: 2))
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(11))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.semaphore.waitBlocking(thread: 11, context: 111, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 11) })
    var mainMachine = machine
    XCTAssertEqual(
      fixture.semaphore.signalBlocking(machine: &mainMachine),
      .signaled(grants: 1, freePermits: 0))
    XCTAssertEqual(finish(waiter), .acquired)
    XCTAssertEqual(fixture.semaphore.permitCount(), 0)
  }

  /// Direct bounded-queue publication wakes a real consumer with the word
  /// frozen in edge evidence. Owner-side consumption inside the blocking
  /// adapter returns exactly that word rather than resampling the queue.
  func testBoundedWordQueueDirectTransferUsesHostedParking() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 2))
    let machine = HostedBlockingMachine()

    let consumer = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(12))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.dequeueBlocking(thread: 12, context: 121, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 12) })
    var mainMachine = machine
    XCTAssertEqual(fixture.queue.tryEnqueueBlocking(61, machine: &mainMachine), .transferred)
    XCTAssertEqual(finish(consumer), .value(61))
    XCTAssertTrue(machine.events().contains { event in
      if case .edgeWake(let wake) = event {
        return wake.thread == 12 && wake.snapshot == 61
      }
      return false
    })
  }

  /// Close reaches a producer parked for space as exact terminal evidence.
  /// Its retained word is not published, while the already buffered word
  /// remains drainable after close.
  func testBoundedWordQueueCloseWakesHostedProducer() throws {
    let fixture = try XCTUnwrap(BoundedWordQueueFixture(capacity: 1))
    let machine = HostedBlockingMachine()
    var mainMachine = machine
    XCTAssertEqual(fixture.queue.tryEnqueueBlocking(71, machine: &mainMachine), .stored)

    let producer = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(13))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.enqueueBlocking(72, thread: 13, context: 131, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 13) })
    XCTAssertEqual(
      fixture.queue.closeBlocking(machine: &mainMachine),
      .closed(KernelBoundedWordQueueCloseReport(
        occupancy: 1, closedProducers: 1, closedConsumers: 0)))
    XCTAssertEqual(finish(producer), .closed)
    XCTAssertEqual(fixture.queue.tryDequeue(), .value(71))
    XCTAssertEqual(fixture.queue.tryDequeue(), .closed)
  }

  /// A parked thread is readied by unpark through exact opaque ticket
  /// evidence. The hosted machine never sees the edge ticket underneath the
  /// parker, while owner-side consumption in the blocking adapter releases
  /// the one-slot edge storage before the park operation returns.
  func testThreadParkerBlockingUnparkUsesHostedParking() throws {
    let fixture = try XCTUnwrap(ThreadParkerFixture())
    let machine = HostedBlockingMachine()

    let parked = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(14))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.parker.parkBlocking(thread: 14, context: 141, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 14) })
    var mainMachine = machine
    let outcome = fixture.parker.unparkBlocking(machine: &mainMachine)
    XCTAssertEqual(outcome.woken, 1)
    XCTAssertFalse(outcome.tokenWasPresent)
    XCTAssertEqual(finish(parked), .notified)
    XCTAssertEqual(fixture.parker.queuedCount(), 0)
    XCTAssertFalse(fixture.parker.hasToken())
    XCTAssertTrue(machine.events().contains { event in
      if case .parkWake(let wake) = event {
        return wake.thread == 14 && wake.context == 141 && wake.publicationGeneration == 1
      }
      return false
    })
  }

  /// Scheduler cancellation resumes the host thread, but only the primitive
  /// gate decides whether that cancellation retracted the ticket. A winning
  /// cancellation leaves no queued edge slot and no token behind.
  func testThreadParkerBlockingCancellationUsesHostedParking() throws {
    let fixture = try XCTUnwrap(ThreadParkerFixture())
    let machine = HostedBlockingMachine()

    let parked = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(15))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.parker.parkBlocking(thread: 15, context: 151, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 15) })
    machine.cancelPark(thread: 15)
    XCTAssertEqual(finish(parked), .cancelled)
    XCTAssertEqual(fixture.parker.queuedCount(), 0)
    XCTAssertFalse(fixture.parker.hasToken())
  }

  /// A committed timed park uses the host monotonic deadline after admission
  /// and retracts the exact primitive ticket before returning timeout.
  func testThreadParkerBlockingTimeoutUsesHostedParking() throws {
    let fixture = try XCTUnwrap(ThreadParkerFixture())
    let machine = HostedBlockingMachine()
    let deadline = HostedBlockingMachine.monotonicNow() + 20_000_000

    let parked = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(16))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.parker.parkTimedBlocking(
        thread: 16, context: 161, deadline: deadline, machine: &machine,
        now: { HostedBlockingMachine.monotonicNow() })
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 16) })
    XCTAssertEqual(finish(parked), .timeout)
    XCTAssertEqual(fixture.parker.queuedCount(), 0)
    XCTAssertFalse(fixture.parker.hasToken())
  }


  /// A physical-address wait uses the complete hosted scheduler boundary:
  /// admission publishes its exact ticket, the wake is matched to that ticket,
  /// and the parked thread observes `.woken` rather than timing out in the
  /// admission-versus-park window.
  func testAddressWaitBlockingWakeUsesExactSleepTicket() throws {
    let fixture = try XCTUnwrap(AddressQueueFixture())
    let machine = HostedBlockingMachine()
    let key = WaitAddress(frame: 41, offset: 0)

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(31))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.pointee.waitBlocking(
        slot: 0, key: key, width: 4, expected: 0x20, machine: &machine,
        load: { 0x20 }, now: { HostedBlockingMachine.monotonicNow() })
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 31) })
    var publisher = machine
    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(key, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finish(waiter), .woken)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    XCTAssertTrue(machine.events().contains { event in
      if case .addressChange(.ready(_, from: let changedKey, owner: 0, reason: .woken)) = event {
        return changedKey == key
      }
      return false
    })
  }

  /// A hosted timeout removes the exact primitive ticket after the scheduler
  /// edge wins; no stale sleeper remains to consume a later unrelated wake.
  func testAddressWaitBlockingTimeoutRetractsTicket() throws {
    let fixture = try XCTUnwrap(AddressQueueFixture())
    let machine = HostedBlockingMachine()
    let key = WaitAddress(frame: 42, offset: 0)
    let waiter = runAsync {
      var machine = machine
      let deadline = HostedBlockingMachine.monotonicNow() + 20_000_000
      XCTAssertTrue(machine.bindCurrentThread(32))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.pointee.waitBlocking(
        slot: 0, key: key, width: 4, expected: 7, deadline: deadline,
        machine: &machine, load: { 7 }, now: { HostedBlockingMachine.monotonicNow() })
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 32) })
    XCTAssertEqual(finish(waiter), .timeout)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    var publisher = machine
    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(key, count: 1, machine: &publisher), 0)
  }

  /// Scheduler cancellation is resolved by the queue after the machine
  /// resumes the thread, preserving exactly-once removal of the live ticket.
  func testAddressWaitBlockingCancellationRetractsTicket() throws {
    let fixture = try XCTUnwrap(AddressQueueFixture())
    let machine = HostedBlockingMachine()
    let key = WaitAddress(frame: 43, offset: 0)

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(33))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.pointee.waitBlocking(
        slot: 0, key: key, width: 4, expected: 9, machine: &machine,
        load: { 9 }, now: { HostedBlockingMachine.monotonicNow() })
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 33) })
    machine.cancelPark(thread: 33)
    XCTAssertEqual(finish(waiter), .cancelled)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    var publisher = machine
    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(key, count: 1, machine: &publisher), 0)
  }

  /// An object wait returns the complete signal word frozen by the exact
  /// publication, including bits outside the waiter mask and without sampling
  /// a later object state.
  func testObjectWaitBlockingReturnsFrozenPublicationSignals() throws {
    let fixture = try XCTUnwrap(AddressQueueFixture())
    let machine = HostedBlockingMachine()
    let key = WaitAddress(frame: 44, offset: 0)

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(34))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.pointee.objectWaitBlocking(
        slot: 0, key: key, objectMask: 0x4, machine: &machine,
        load: { 0 }, now: { HostedBlockingMachine.monotonicNow() })
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 34) })
    var publisher = machine
    XCTAssertEqual(
      fixture.queue.pointee.wakeObjectBlocking(key, signals: 0x1c, machine: &publisher), 1)
    XCTAssertEqual(finish(waiter), .signaled(0x1c))
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Level-triggered object admission completes immediately when the masked
  /// bit is already present and never commits a scheduler block edge.
  func testObjectWaitBlockingImmediateLevelDoesNotPark() throws {
    let fixture = try XCTUnwrap(AddressQueueFixture())
    var machine = HostedBlockingMachine()
    let key = WaitAddress(frame: 45, offset: 0)

    XCTAssertEqual(
      fixture.queue.pointee.objectWaitBlocking(
        slot: 0, key: key, objectMask: 0x4, machine: &machine,
        load: { 0xc }, now: { HostedBlockingMachine.monotonicNow() }),
      .signaled(0xc))
    XCTAssertEqual(machine.parkedThreadCount, 0)
    XCTAssertFalse(machine.events().contains { event in
      if case .addressChange(.block(_, key: _, owner: _)) = event { return true }
      return false
    })
  }

  /// Private sleeps use the same exact admission machinery but have no
  /// address wake; cancellation removes the ticket and ends the sleep.
  func testSleepBlockingCancellationRetractsPrivateTicket() throws {
    let fixture = try XCTUnwrap(AddressQueueFixture())
    let machine = HostedBlockingMachine()

    let sleeper = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(35))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.pointee.sleepBlocking(
        slot: 0, deadline: .max, machine: &machine,
        now: { HostedBlockingMachine.monotonicNow() })
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 35) })
    machine.cancelPark(thread: 35)
    XCTAssertEqual(finish(sleeper), .cancelled)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Requeue keeps the moved admission on its exact ticket while the woken
  /// leading admission completes. A target wake then releases the moved
  /// waiter without manufacturing a new ticket or losing FIFO order.
  func testAddressRequeueBlockingMovesExactTicketToTarget() throws {
    let fixture = try XCTUnwrap(AddressQueueFixture())
    let machine = HostedBlockingMachine()
    let source = WaitAddress(frame: 46, offset: 0)
    let target = WaitAddress(frame: 47, offset: 0)

    let first = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(36))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.pointee.waitBlocking(
        slot: 0, key: source, width: 4, expected: 1, machine: &machine,
        load: { 1 }, now: { HostedBlockingMachine.monotonicNow() })
    }
    XCTAssertTrue(waitFor { machine.isParked(thread: 36) })
    let second = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(37))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.queue.pointee.waitBlocking(
        slot: 1, key: source, width: 4, expected: 1, machine: &machine,
        load: { 1 }, now: { HostedBlockingMachine.monotonicNow() })
    }

    XCTAssertTrue(waitFor { machine.parkedThreadCount == 2 })
    var publisher = machine
    let requeueCounts = fixture.queue.pointee.requeueBlocking(
      from: source, wake: 1, to: target, move: 1, machine: &publisher)
    XCTAssertEqual(requeueCounts?.woken, 1)
    XCTAssertEqual(requeueCounts?.moved, 1)
    XCTAssertEqual(finish(first), .woken)
    XCTAssertTrue(machine.isParked(thread: 37))
    XCTAssertEqual(fixture.queue.pointee.wakeBlocking(target, count: 1, machine: &publisher), 1)
    XCTAssertEqual(finish(second), .woken)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    XCTAssertTrue(machine.events().contains { event in
      if case .addressChange(.move(_, from: let movedFrom, to: let movedTo, oldOwner: 0, newOwner: 0)) = event {
        return movedFrom == source && movedTo == target
      }
      return false
    })
  }

  /// A reusable barrier's final arrival releases every already parked host
  /// participant with exact FIFO wake evidence. The completing thread never
  /// parks: its own result is release without a machine edge of its own.
  func testBarrierFinalArrivalReleasesParkedHostParticipants() throws {
    let fixture = try XCTUnwrap(BarrierFixture(parties: 3))
    let machine = HostedBlockingMachine()

    let first = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(40))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.barrier.arriveBlocking(thread: 40, context: 400, machine: &machine)
    }
    let second = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(41))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.barrier.arriveBlocking(thread: 41, context: 410, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.parkedThreadCount == 2 })
    var mainMachine = machine
    XCTAssertEqual(
      fixture.barrier.arriveBlocking(thread: 1, context: 100, machine: &mainMachine), .released)
    XCTAssertEqual(finish(first), .released)
    XCTAssertEqual(finish(second), .released)
    let snapshot = fixture.barrier.snapshot()
    XCTAssertEqual(snapshot.generation, 1)
    XCTAssertEqual(snapshot.arrived, 0)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A timed-out barrier arrival retracts its count exactly: the generation
  /// does not carry a participant that is no longer waiting, so a later
  /// complete set of arrivals still needs every party.
  func testBarrierBlockingTimeoutRetractsArrival() throws {
    let fixture = try XCTUnwrap(BarrierFixture(parties: 2))
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(42))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.barrier.arriveBlocking(
        thread: 42, context: 420,
        deadline: HostedBlockingMachine.monotonicNow() + 3_000_000,
        machine: &machine)
    }

    XCTAssertEqual(finish(waiter), .timeout)
    let snapshot = fixture.barrier.snapshot()
    XCTAssertEqual(snapshot.arrived, 0)
    XCTAssertEqual(snapshot.queued, 0)
    XCTAssertEqual(snapshot.generation, 0)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A manual-reset event's signal transfer reaches a real parked host
  /// thread. The latched signal remains visible to later immediate waits
  /// because manual publication is not consumed by the transfer.
  func testEventManualSetBlockingWakesParkedHostWaiter() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .manualReset))
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(43))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.event.waitBlocking(thread: 43, context: 430, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 43) })
    var mainMachine = machine
    XCTAssertEqual(fixture.event.setBlocking(machine: &mainMachine), .set(grants: 1, latched: true))
    XCTAssertEqual(finish(waiter), .signaled)
    var immediateMachine = machine
    XCTAssertEqual(
      fixture.event.waitBlocking(thread: 1, context: 100, machine: &immediateMachine), .signaled)
    XCTAssertTrue(fixture.event.isSignaled())
  }

  /// An auto-reset event's latched signal is consumed by the first waiter
  /// without parking. A later waiter commits fixed storage and its winning
  /// deadline retracts exactly that wait, leaving no latched state.
  func testEventAutoResetConsumptionAndTimeoutRetraction() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .autoReset, initiallySignaled: true))
    let machine = HostedBlockingMachine()

    var immediateMachine = machine
    XCTAssertEqual(
      fixture.event.waitBlocking(thread: 1, context: 100, machine: &immediateMachine), .signaled)
    XCTAssertFalse(fixture.event.isSignaled())

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(44))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.event.waitBlocking(
        thread: 44, context: 440,
        deadline: HostedBlockingMachine.monotonicNow() + 3_000_000,
        machine: &machine)
    }

    XCTAssertEqual(finish(waiter), .timeout)
    XCTAssertEqual(fixture.event.queuedCount(), 0)
    XCTAssertFalse(fixture.event.isSignaled())
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A dynamic phaser's generation completes when the final registered party
  /// arrives: the completing thread never parks, and the exact parked host
  /// thread of an earlier arrival is released with generation evidence.
  func testDynamicPhaserGenerationCompletesThroughHostedParking() throws {
    let fixture = try XCTUnwrap(PhaserFixture())
    let machine = HostedBlockingMachine()
    guard case .registered(let first) = fixture.phaser.register(),
      case .registered(let second) = fixture.phaser.register()
    else {
      return XCTFail("registration did not admit two parties")
    }

    let parked = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(45))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.phaser.arriveBlocking(first, thread: 45, context: 450, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 45) })
    var mainMachine = machine
    XCTAssertEqual(
      fixture.phaser.arriveBlocking(second, thread: 1, context: 100, machine: &mainMachine),
      .released)
    XCTAssertEqual(finish(parked), .released)
    let snapshot = fixture.phaser.snapshot()
    XCTAssertEqual(snapshot.generation, 1)
    XCTAssertEqual(snapshot.arrived, 0)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Deregistering one not-yet-arrived party shrinks the generation
  /// denominator inside the primitive gate, so the one remaining arrival
  /// completes the generation and releases its own parked host thread.
  func testDynamicPhaserDeregisterBlockingCompletesGeneration() throws {
    let fixture = try XCTUnwrap(PhaserFixture())
    let machine = HostedBlockingMachine()
    guard case .registered(let first) = fixture.phaser.register(),
      case .registered(let second) = fixture.phaser.register()
    else {
      return XCTFail("registration did not admit two parties")
    }

    let parked = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(46))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.phaser.arriveBlocking(first, thread: 46, context: 460, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 46) })
    var mainMachine = machine
    guard case .completed(let generation, releases: let releases) =
      fixture.phaser.deregisterBlocking(second, machine: &mainMachine)
    else {
      return XCTFail("deregistration did not complete the generation")
    }
    XCTAssertEqual(generation, 0)
    XCTAssertEqual(releases, 1)
    XCTAssertEqual(finish(parked), .released)
    XCTAssertEqual(fixture.phaser.snapshot().registered, 1)
  }

  /// Work-group completion forward-wakes a real parked host thread exactly
  /// when the batch drains the active count to zero. The woken waiter's end
  /// is `.inactive`: the zero transition won before its resume edge.
  func testWorkGroupDrainReleasesParkedHostWaiter() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 2, maximumActive: 4))
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(47))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.group.waitBlocking(thread: 47, context: 470, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 47) })
    var mainMachine = machine
    XCTAssertEqual(fixture.group.doneBlocking(count: 1, machine: &mainMachine), .active(remaining: 1))
    XCTAssertTrue(machine.isParked(thread: 47))
    XCTAssertEqual(fixture.group.doneBlocking(count: 1, machine: &mainMachine), .inactive(releases: 1))
    XCTAssertEqual(finish(waiter), .inactive)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A timed-out work-group wait retracts only the wait. The producer-owned
  /// active count is producer evidence and cannot be consumed by scheduler
  /// timeout resolution.
  func testWorkGroupWaitTimeoutPreservesActiveCount() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 1, maximumActive: 4))
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(48))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.group.waitBlocking(
        thread: 48, context: 480,
        deadline: HostedBlockingMachine.monotonicNow() + 3_000_000,
        machine: &machine)
    }

    XCTAssertEqual(finish(waiter), .timeout)
    let snapshot = fixture.group.snapshot()
    XCTAssertEqual(snapshot.active, 1)
    XCTAssertEqual(snapshot.queued, 0)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Read-to-write conversion through the hosted boundary keeps continuous
  /// ownership: the converting reader parks as a writer-kind wait while its
  /// read ownership remains active, and the final peer release converts it
  /// with exact wake evidence rather than a fresh acquisition race.
  func testRwLockUpgradeConversionCompletesThroughHostedParking() throws {
    let fixture = try XCTUnwrap(RwFixture())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(fixture.lock.readLock(thread: 1, context: 100, precedence: 1), .acquired)
    XCTAssertEqual(fixture.lock.readLock(thread: 49, context: 490, precedence: 1), .acquired)

    let converting = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(49))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = fixture.lock.upgradeReadBlocking(thread: 49, machine: &machine)
      if end == .acquired {
        var machine = machine
        _ = fixture.lock.unlockWriteBlocking(thread: 49, machine: &machine)
      }
      return end
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 49) })
    var mainMachine = machine
    _ = fixture.lock.unlockReadBlocking(thread: 1, machine: &mainMachine)
    XCTAssertEqual(finish(converting), .acquired)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    XCTAssertTrue(machine.events().contains { event in
      if case .rwWake(let wake) = event { return wake.thread == 49 && wake.kind == .write }
      return false
    })
  }

  /// Scheduler cancellation of a barrier arrival is only the machine edge;
  /// the blocking adapter retracts the exact primitive arrival so the
  /// generation cannot count a participant that never returns.
  func testBarrierBlockingCancellationRetractsArrival() throws {
    let fixture = try XCTUnwrap(BarrierFixture(parties: 2))
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(50))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.barrier.arriveBlocking(thread: 50, context: 500, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 50) })
    machine.cancelPark(thread: 50)
    XCTAssertEqual(finish(waiter), .cancelled)
    let snapshot = fixture.barrier.snapshot()
    XCTAssertEqual(snapshot.arrived, 0)
    XCTAssertEqual(snapshot.queued, 0)
    XCTAssertEqual(snapshot.generation, 0)
  }

  /// Cancellation of a parked event wait retracts exactly that wait. The
  /// event's unpublished state is unchanged because no signal ever existed.
  func testEventBlockingCancellationRetractsWait() throws {
    let fixture = try XCTUnwrap(EventFixture(mode: .manualReset))
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(51))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.event.waitBlocking(thread: 51, context: 510, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 51) })
    machine.cancelPark(thread: 51)
    XCTAssertEqual(finish(waiter), .cancelled)
    XCTAssertEqual(fixture.event.queuedCount(), 0)
    XCTAssertFalse(fixture.event.isSignaled())
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Cancellation of a parked phaser arrival retracts the committed arrival:
  /// with a second party registered but never arrived, the generation
  /// numerator returns to zero and the generation cannot complete.
  func testPhaserBlockingCancellationRetractsArrival() throws {
    let fixture = try XCTUnwrap(PhaserFixture())
    let machine = HostedBlockingMachine()
    guard case .registered(let registration) = fixture.phaser.register(),
      case .registered = fixture.phaser.register()
    else {
      return XCTFail("registration did not admit two parties")
    }

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(52))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.phaser.arriveBlocking(registration, thread: 52, context: 520, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 52) })
    machine.cancelPark(thread: 52)
    XCTAssertEqual(finish(waiter), .cancelled)
    let snapshot = fixture.phaser.snapshot()
    XCTAssertEqual(snapshot.arrived, 0)
    XCTAssertEqual(snapshot.queued, 0)
    XCTAssertEqual(snapshot.generation, 0)
  }

  /// Cancellation of a parked work-group wait retracts only the wait; the
  /// producer-owned active count is unchanged producer evidence.
  func testWorkGroupWaitCancellationRetractsTicket() throws {
    let fixture = try XCTUnwrap(WorkGroupFixture(initialActive: 1, maximumActive: 4))
    let machine = HostedBlockingMachine()

    let waiter = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(53))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      return fixture.group.waitBlocking(thread: 53, context: 530, machine: &machine)
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 53) })
    machine.cancelPark(thread: 53)
    XCTAssertEqual(finish(waiter), .cancelled)
    let snapshot = fixture.group.snapshot()
    XCTAssertEqual(snapshot.active, 1)
    XCTAssertEqual(snapshot.queued, 0)
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// A mutex-validated broadcast releases every parked host waiter in one
  /// FIFO batch. Each woken waiter reacquires the associated mutex through
  /// the same hosted machine before completing, exactly as the condition
  /// composition requires.
  func testConditionBroadcastWakesEveryParkedHostWaiter() throws {
    let mutexFixture = try XCTUnwrap(MutexFixture())
    let conditionFixture = try XCTUnwrap(ConditionFixture())
    let machine = HostedBlockingMachine()

    func parkedWaiter(_ thread: UInt64, context: UInt64) -> AsyncResult<ConditionWaitEnd> {
      runAsync {
        var machine = machine
        XCTAssertTrue(machine.bindCurrentThread(thread))
        defer { XCTAssertTrue(machine.unbindCurrentThread()) }
        XCTAssertEqual(
          mutexFixture.mutex.lock(
            thread: thread, context: context, precedence: 7, ownerRunning: false),
          .acquired)
        let end = conditionFixture.condition.waitBlocking(
          mutex: mutexFixture.mutex,
          thread: thread, context: context, precedence: 7,
          ownerRunning: false,
          machine: &machine)
        if case .complete = end {
          var machine = machine
          _ = mutexFixture.mutex.unlockBlocking(thread: thread, machine: &machine)
        }
        return end
      }
    }

    let first = parkedWaiter(54, context: 540)
    let second = parkedWaiter(55, context: 550)
    XCTAssertTrue(waitFor { machine.parkedThreadCount == 2 })
    XCTAssertEqual(
      mutexFixture.mutex.lock(thread: 1, context: 11, precedence: 1, ownerRunning: false),
      .acquired)
    var mainMachine = machine
    XCTAssertEqual(
      conditionFixture.condition.broadcastBlocking(
        mutex: mutexFixture.mutex, thread: 1, machine: &mainMachine),
      .woken(2))
    _ = mutexFixture.mutex.unlockBlocking(thread: 1, machine: &mainMachine)

    XCTAssertEqual(finish(first), .complete(.signalled))
    XCTAssertEqual(finish(second), .complete(.signalled))
    XCTAssertEqual(machine.parkedThreadCount, 0)
  }

  /// Write-to-read downgrade through the hosted boundary admits the queued
  /// reader batch atomically with conversion: a real parked host reader is
  /// granted shared ownership by the downgrade edge rather than by a later
  /// release, and both owners then release shared ownership in order.
  func testRwLockDowngradeGrantsParkedReaderThroughHostedParking() throws {
    let fixture = try XCTUnwrap(RwFixture())
    let machine = HostedBlockingMachine()
    XCTAssertEqual(fixture.lock.writeLock(thread: 1, context: 11, precedence: 1), .acquired)

    let reader = runAsync {
      var machine = machine
      XCTAssertTrue(machine.bindCurrentThread(56))
      defer { XCTAssertTrue(machine.unbindCurrentThread()) }
      let end = fixture.lock.readLockBlocking(
        thread: 56, context: 560, precedence: 5, machine: &machine)
      if end == .acquired {
        var machine = machine
        _ = fixture.lock.unlockReadBlocking(thread: 56, machine: &machine)
      }
      return end
    }

    XCTAssertTrue(waitFor { machine.isParked(thread: 56) })
    var mainMachine = machine
    XCTAssertEqual(
      fixture.lock.downgradeWriteBlocking(thread: 1, machine: &mainMachine),
      .downgradedWithGrants)
    XCTAssertEqual(finish(reader), .acquired)
    XCTAssertEqual(fixture.lock.unlockRead(thread: 1), .unlocked)
    XCTAssertEqual(machine.parkedThreadCount, 0)
    XCTAssertTrue(machine.events().contains { event in
      if case .rwWake(let wake) = event { return wake.thread == 56 && wake.kind == .read }
      return false
    })
  }


}
