import TarwinSync
import TarwinSyncAdvanced

/// One initialized heap cell pinned by a hosted primitive owner. The kernel
/// primitives deliberately take caller-pinned storage; in the hosted
/// composition the owner object is that caller and this cell's destruction is
/// tied to the owner's lifetime.
final class HostedStorageCell<Value> {
  let pointer: UnsafeMutablePointer<Value>

  init(_ value: Value) {
    pointer = .allocate(capacity: 1)
    pointer.initialize(to: value)
  }

  deinit {
    pointer.deinitialize(count: 1)
    pointer.deallocate()
  }
}

/// One initialized heap buffer pinned by a hosted primitive owner. Elements
/// are value-type fixed waiter or payload storage; the owner never exposes
/// mutable access outside the primitive that adopts the buffer.
final class HostedStorageBuffer<Element> {
  let buffer: UnsafeMutableBufferPointer<Element>

  init(repeating element: Element, capacity: Int) {
    buffer = .allocate(capacity: capacity)
    buffer.initialize(repeating: element)
  }

  deinit {
    buffer.deinitialize()
    buffer.deallocate()
  }
}

/// Fixed storage behind one hosted `KernelWaitQueue`. Adoption is one-shot
/// because two live primitive values must never alias the same intrusive
/// waiter storage.
final class HostedWaitQueueStorage {
  let sleepers: HostedStorageBuffer<WaitQueueSleeper>
  let head: HostedStorageCell<Int>
  let tail: HostedStorageCell<Int>
  private var adopted = false

  init?(capacity: Int) {
    guard capacity > 0 else { return nil }
    sleepers = HostedStorageBuffer(repeating: WaitQueueSleeper(), capacity: capacity)
    head = HostedStorageCell(-1)
    tail = HostedStorageCell(-1)
  }

  func adoptQueue() -> KernelWaitQueue? {
    guard !adopted else { return nil }
    adopted = true
    return KernelWaitQueue(
      sleepers: sleepers.buffer, head: head.pointer, tail: tail.pointer)
  }
}

/// Fixed storage behind one hosted `KernelEdgeWaitQueue`, with the same
/// one-adoption ownership rule as ordinary wait-queue storage.
final class HostedEdgeWaitQueueStorage {
  let sleepers: HostedStorageBuffer<EdgeWaitSleeper>
  let head: HostedStorageCell<Int>
  let tail: HostedStorageCell<Int>
  private var adopted = false

  init?(capacity: Int) {
    guard capacity > 0 else { return nil }
    sleepers = HostedStorageBuffer(repeating: EdgeWaitSleeper(), capacity: capacity)
    head = HostedStorageCell(-1)
    tail = HostedStorageCell(-1)
  }

  func adoptQueue() -> KernelEdgeWaitQueue? {
    guard !adopted else { return nil }
    adopted = true
    return KernelEdgeWaitQueue(
      sleepers: sleepers.buffer, head: head.pointer, tail: tail.pointer)
  }
}

/// Hosted fixed-storage owner of one `KernelMutex`.
///
/// The primitive is stored in the owner object and its waiter/state storage is
/// initialized before adoption and pinned until the owner is released. The
/// upstream destruction contract applies: no acquisition, cancellation,
/// inheritance publication or unlock may still be in flight when the owner is
/// released. `capacity` is the exact fixed waiter count admitted at
/// initialization; nil means zero capacity or primitive refusal.
public final class HostedMutex: @unchecked Sendable {
  public let capacity: Int
  private let waiters: HostedStorageBuffer<MutexWaiter>
  private let state: HostedStorageCell<MutexQueueState>
  public let mutex: KernelMutex

  public init?(capacity: Int = 4, class lockClass: LockClass = .none) {
    guard capacity > 0 else { return nil }
    let waiters = HostedStorageBuffer(repeating: MutexWaiter(), capacity: capacity)
    let state = HostedStorageCell(MutexQueueState())
    guard let mutex = KernelMutex(
      waiters: waiters.buffer, state: state.pointer, class: lockClass)
    else { return nil }
    self.capacity = capacity
    self.waiters = waiters
    self.state = state
    self.mutex = mutex
  }
}

/// Hosted fixed-storage owner of one `KernelRwLock`. Reader and waiter tables
/// use the same admitted capacity, matching the intended exact storage shape
/// of the primitive while still accepting every waiter the active-owner table
/// can represent.
public final class HostedRwLock: @unchecked Sendable {
  public let capacity: Int
  private let state: HostedStorageCell<RwLockState>
  private let readers: HostedStorageBuffer<RwReader>
  private let waiters: HostedStorageBuffer<RwWaiter>
  public let lock: KernelRwLock

  public init?(capacity: Int = 4, class lockClass: LockClass = .none) {
    guard capacity > 0 else { return nil }
    let state = HostedStorageCell(RwLockState())
    let readers = HostedStorageBuffer(repeating: RwReader(), capacity: capacity)
    let waiters = HostedStorageBuffer(repeating: RwWaiter(), capacity: capacity)
    guard let lock = KernelRwLock(
      state: state.pointer, readers: readers.buffer, waiters: waiters.buffer,
      class: lockClass)
    else { return nil }
    self.capacity = capacity
    self.state = state
    self.readers = readers
    self.waiters = waiters
    self.lock = lock
  }
}

/// Hosted fixed-storage owner of one standalone `KernelWaitQueue`.
public final class HostedWaitQueue: @unchecked Sendable {
  public let capacity: Int
  private let storage: HostedWaitQueueStorage
  public let queue: KernelWaitQueue

  public init?(capacity: Int = 4) {
    guard let storage = HostedWaitQueueStorage(capacity: capacity),
      let queue = storage.adoptQueue()
    else { return nil }
    self.capacity = capacity
    self.storage = storage
    self.queue = queue
  }
}

/// Hosted fixed-storage owner of one permanent `KernelCompletion` and its
/// private FIFO wait queue.
public final class HostedCompletion: @unchecked Sendable {
  public let capacity: Int
  private let storage: HostedWaitQueueStorage
  public let completion: KernelCompletion

  public init?(capacity: Int = 4) {
    guard let storage = HostedWaitQueueStorage(capacity: capacity),
      let queue = storage.adoptQueue()
    else { return nil }
    self.capacity = capacity
    self.storage = storage
    self.completion = KernelCompletion(queue: consume queue)
  }
}

/// Hosted fixed-storage owner of one standalone `KernelEdgeWaitQueue`.
public final class HostedEdgeWaitQueue: @unchecked Sendable {
  public let capacity: Int
  private let storage: HostedEdgeWaitQueueStorage
  public let queue: KernelEdgeWaitQueue

  public init?(capacity: Int = 4) {
    guard let storage = HostedEdgeWaitQueueStorage(capacity: capacity),
      let queue = storage.adoptQueue()
    else { return nil }
    self.capacity = capacity
    self.storage = storage
    self.queue = queue
  }
}

/// Hosted fixed-storage owner of one `ThreadParker` and its private edge
/// queue. The default single sleeper is the parker's intended exact shape:
/// one thread owns one parker at a time, while larger storage remains legal
/// for hosted composition experiments.
public final class HostedThreadParker: @unchecked Sendable {
  public let capacity: Int
  private let storage: HostedEdgeWaitQueueStorage
  public let parker: ThreadParker

  public init?(capacity: Int = 1) {
    guard let storage = HostedEdgeWaitQueueStorage(capacity: capacity),
      let queue = storage.adoptQueue()
    else { return nil }
    self.capacity = capacity
    self.storage = storage
    self.parker = ThreadParker(queue: consume queue)
  }
}

/// Hosted fixed-storage owner of one `KernelOnce` execution cell.
public final class HostedOnce: @unchecked Sendable {
  public let capacity: Int
  private let waiters: HostedStorageBuffer<OnceWaiter>
  private let state: HostedStorageCell<OnceQueueState>
  public let once: KernelOnce

  public init?(capacity: Int = 4) {
    guard capacity > 0 else { return nil }
    let waiters = HostedStorageBuffer(repeating: OnceWaiter(), capacity: capacity)
    let state = HostedStorageCell(OnceQueueState())
    guard let once = KernelOnce(waiters: waiters.buffer, state: state.pointer)
    else { return nil }
    self.capacity = capacity
    self.waiters = waiters
    self.state = state
    self.once = once
  }
}

/// Hosted fixed-storage owner of one `KernelCondition` and its private wait
/// queue. The mutex whose custody is transferred by condition waits remains a
/// separate object, exactly as in the primitive contract.
public final class HostedCondition: @unchecked Sendable {
  public let capacity: Int
  private let storage: HostedWaitQueueStorage
  public let condition: KernelCondition

  public init?(capacity: Int = 4) {
    guard let storage = HostedWaitQueueStorage(capacity: capacity),
      let queue = storage.adoptQueue()
    else { return nil }
    self.capacity = capacity
    self.storage = storage
    self.condition = KernelCondition(queue: consume queue)
  }
}

/// Hosted fixed-storage owner of one countdown latch and its private FIFO
/// wait queue. `count` is the primitive's exact one-use fan-in count.
public final class HostedLatch: @unchecked Sendable {
  public let capacity: Int
  public let count: UInt64
  private let state: HostedStorageCell<KernelLatchState>
  private let storage: HostedWaitQueueStorage
  public let latch: KernelLatch

  public init?(capacity: Int = 4, count: UInt64) {
    guard count != 0, let storage = HostedWaitQueueStorage(capacity: capacity),
      let queue = storage.adoptQueue()
    else { return nil }
    let state = HostedStorageCell(KernelLatchState())
    guard let latch = KernelLatch(state: state.pointer, queue: consume queue, count: count)
    else { return nil }
    self.capacity = capacity
    self.count = count
    self.state = state
    self.storage = storage
    self.latch = latch
  }
}

/// Hosted fixed-storage owner of one counting semaphore and its private FIFO
/// wait queue. Permit accounting and capacity validation are the primitive's;
/// the owner supplies only pinned storage and object lifetime.
public final class HostedSemaphore: @unchecked Sendable {
  public let capacity: Int
  private let state: HostedStorageCell<KernelSemaphoreState>
  private let storage: HostedWaitQueueStorage
  public let semaphore: KernelSemaphore

  public init?(capacity: Int = 4, initialPermits: UInt64 = 0, maximumPermits: UInt64) {
    guard let storage = HostedWaitQueueStorage(capacity: capacity),
      let queue = storage.adoptQueue()
    else { return nil }
    let state = HostedStorageCell(KernelSemaphoreState())
    guard let semaphore = KernelSemaphore(
      state: state.pointer, queue: consume queue,
      initialPermits: initialPermits, maximumPermits: maximumPermits)
    else { return nil }
    self.capacity = capacity
    self.state = state
    self.storage = storage
    self.semaphore = semaphore
  }
}

/// Hosted fixed-storage owner of one reusable fixed-party barrier. Sleeper
/// capacity defaults to the exact minimum `parties - 1`; explicitly larger
/// storage remains legal primitive storage.
public final class HostedBarrier: @unchecked Sendable {
  public let parties: UInt64
  public let capacity: Int
  private let state: HostedStorageCell<KernelBarrierState>
  private let storage: HostedWaitQueueStorage
  public let barrier: KernelBarrier

  public init?(parties: UInt64, capacity: Int? = nil) {
    guard parties != 0, parties <= UInt64(Int.max) + 1 else { return nil }
    let required = Int(parties - 1)
    // Even a one-party barrier needs one initialized queue cell because the
    // primitive's pinned slab representation has no empty storage form.
    let minimumStorage = max(1, required)
    let sleeperCapacity = capacity ?? minimumStorage
    guard sleeperCapacity >= minimumStorage,
      let storage = HostedWaitQueueStorage(capacity: sleeperCapacity),
      let queue = storage.adoptQueue()
    else { return nil }
    let state = HostedStorageCell(KernelBarrierState())
    guard let barrier = KernelBarrier(
      state: state.pointer, queue: consume queue, parties: parties)
    else { return nil }
    self.parties = parties
    self.capacity = sleeperCapacity
    self.state = state
    self.storage = storage
    self.barrier = barrier
  }
}

/// Hosted fixed-storage owner of one manual-reset or auto-reset event and its
/// private FIFO wait queue.
public final class HostedEvent: @unchecked Sendable {
  public let capacity: Int
  private let state: HostedStorageCell<KernelEventState>
  private let storage: HostedWaitQueueStorage
  public let event: KernelEvent

  public init?(
    capacity: Int = 4, mode: KernelEventMode, initiallySignaled: Bool = false
  ) {
    guard let storage = HostedWaitQueueStorage(capacity: capacity),
      let queue = storage.adoptQueue()
    else { return nil }
    let state = HostedStorageCell(KernelEventState())
    guard let event = KernelEvent(
      state: state.pointer, queue: consume queue,
      mode: mode, initiallySignaled: initiallySignaled)
    else { return nil }
    self.capacity = capacity
    self.state = state
    self.storage = storage
    self.event = event
  }
}

/// Hosted fixed-storage owner of one dynamically registered phase barrier.
/// `partyCapacity` bounds simultaneous registrations; sleeper capacity
/// defaults to the exact intended `partyCapacity - 1` waiter count, except
/// that even one registration needs one initialized cell because pinned slabs
/// have no empty representation.
public final class HostedPhaser: @unchecked Sendable {
  public let partyCapacity: Int
  public let capacity: Int
  private let state: HostedStorageCell<KernelPhaserState>
  private let parties: HostedStorageBuffer<KernelPhaserParty>
  private let storage: HostedWaitQueueStorage
  public let phaser: KernelPhaser

  public init?(partyCapacity: Int = 4, capacity: Int? = nil) {
    guard partyCapacity > 0 else { return nil }
    let sleeperCapacity = capacity ?? max(1, partyCapacity - 1)
    guard sleeperCapacity >= partyCapacity - 1,
      let storage = HostedWaitQueueStorage(capacity: sleeperCapacity),
      let queue = storage.adoptQueue()
    else { return nil }
    let state = HostedStorageCell(KernelPhaserState())
    let parties = HostedStorageBuffer(
      repeating: KernelPhaserParty(), capacity: partyCapacity)
    guard let phaser = KernelPhaser(
      state: state.pointer, parties: parties.buffer, queue: consume queue)
    else { return nil }
    self.partyCapacity = partyCapacity
    self.capacity = sleeperCapacity
    self.state = state
    self.parties = parties
    self.storage = storage
    self.phaser = phaser
  }
}

/// Hosted fixed-storage owner of one dynamically counted work group and its
/// private FIFO drain queue.
public final class HostedWorkGroup: @unchecked Sendable {
  public let capacity: Int
  private let state: HostedStorageCell<KernelWorkGroupState>
  private let storage: HostedWaitQueueStorage
  public let group: KernelWorkGroup

  public init?(
    capacity: Int = 4, initialActive: UInt64 = 0, maximumActive: UInt64
  ) {
    guard let storage = HostedWaitQueueStorage(capacity: capacity),
      let queue = storage.adoptQueue()
    else { return nil }
    let state = HostedStorageCell(KernelWorkGroupState())
    guard let group = KernelWorkGroup(
      state: state.pointer, queue: consume queue,
      initialActive: initialActive, maximumActive: maximumActive)
    else { return nil }
    self.capacity = capacity
    self.state = state
    self.storage = storage
    self.group = group
  }
}

/// Hosted fixed-storage owner of one bounded word queue. Circular payload
/// storage, producer retention storage, publication bytes and both edge-wait
/// queues share the object's lifetime; producer and consumer waiter tables
/// use the same admitted capacity, matching the hosted composition's fixed
/// symmetric shape.
public final class HostedBoundedWordQueue: @unchecked Sendable {
  public let capacity: Int
  public let waiterCapacity: Int
  private let state: HostedStorageCell<KernelBoundedWordQueueState>
  private let values: HostedStorageBuffer<UInt64>
  private let producerValues: HostedStorageBuffer<UInt64>
  private let producerPublications: HostedStorageBuffer<UInt8>
  private let consumerPublications: HostedStorageBuffer<UInt8>
  private let producerStorage: HostedEdgeWaitQueueStorage
  private let consumerStorage: HostedEdgeWaitQueueStorage
  public let queue: KernelBoundedWordQueue

  public init?(capacity: Int, waiterCapacity: Int = 4) {
    guard capacity > 0, waiterCapacity > 0,
      let producerStorage = HostedEdgeWaitQueueStorage(capacity: waiterCapacity),
      let consumerStorage = HostedEdgeWaitQueueStorage(capacity: waiterCapacity),
      let producerQueue = producerStorage.adoptQueue(),
      let consumerQueue = consumerStorage.adoptQueue()
    else { return nil }
    let state = HostedStorageCell(KernelBoundedWordQueueState())
    let values = HostedStorageBuffer(repeating: UInt64(0), capacity: capacity)
    let producerValues = HostedStorageBuffer(repeating: UInt64(0), capacity: waiterCapacity)
    let producerPublications = HostedStorageBuffer(repeating: UInt8(0), capacity: waiterCapacity)
    let consumerPublications = HostedStorageBuffer(repeating: UInt8(0), capacity: waiterCapacity)
    guard let queue = KernelBoundedWordQueue(
      state: state.pointer,
      values: values.buffer,
      producerValues: producerValues.buffer,
      producerPublications: producerPublications.buffer,
      consumerPublications: consumerPublications.buffer,
      producerQueue: consume producerQueue,
      consumerQueue: consume consumerQueue)
    else { return nil }
    self.capacity = capacity
    self.waiterCapacity = waiterCapacity
    self.state = state
    self.values = values
    self.producerValues = producerValues
    self.producerPublications = producerPublications
    self.consumerPublications = consumerPublications
    self.producerStorage = producerStorage
    self.consumerStorage = consumerStorage
    self.queue = queue
  }
}

/// Hosted fixed-storage owner of one physical-address wait table.
///
/// Bucket identity is the pinned bucket storage address exactly as in the
/// primitive; because that storage never moves for the owner's lifetime,
/// `SleepTicket` table identity remains stable across every object operation.
/// Sleeper slots can additionally be owned through host-thread-lifetime
/// binding, with current-thread blocking forms using the exact bound slot.
/// Destruction follows the upstream rule that every sleeper has finished and
/// no wake, requeue or cancellation is still in flight.
public final class HostedAddressQueue: @unchecked Sendable {
  public let bucketCount: Int
  public let sleeperCount: Int
  private let buckets: UnsafeMutableBufferPointer<AddressBucket>
  private let sleepers: UnsafeMutableBufferPointer<AddressSleeper>
  private let queueStorage: UnsafeMutablePointer<AddressQueue>
  let slotState: HostedAddressSlotState

  public init?(bucketCount: Int = 4, sleeperCount: Int = 4, pageBytes: UInt32 = 4096) {
    guard bucketCount > 0, sleeperCount > 0 else { return nil }
    let buckets = UnsafeMutableBufferPointer<AddressBucket>.allocate(capacity: bucketCount)
    let sleepers = UnsafeMutableBufferPointer<AddressSleeper>.allocate(capacity: sleeperCount)
    if let base = buckets.baseAddress {
      for index in 0..<bucketCount { base.advanced(by: index).initialize(to: AddressBucket()) }
    }
    if let base = sleepers.baseAddress {
      for index in 0..<sleeperCount { base.advanced(by: index).initialize(to: AddressSleeper()) }
    }
    guard let queue = AddressQueue(
      buckets: buckets, sleepers: sleepers, pageBytes: pageBytes)
    else {
      if let base = buckets.baseAddress {
        for index in 0..<bucketCount { base.advanced(by: index).deinitialize(count: 1) }
      }
      if let base = sleepers.baseAddress {
        for index in 0..<sleeperCount { base.advanced(by: index).deinitialize(count: 1) }
      }
      buckets.deallocate()
      sleepers.deallocate()
      return nil
    }
    let storage = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
    storage.initialize(to: consume queue)
    self.bucketCount = bucketCount
    self.sleeperCount = sleeperCount
    self.buckets = buckets
    self.sleepers = sleepers
    self.queueStorage = storage
    self.slotState = HostedAddressSlotState(sleeperCount: sleeperCount)
  }

  deinit {
    queueStorage.deinitialize(count: 1)
    queueStorage.deallocate()
    if let base = buckets.baseAddress {
      for index in 0..<bucketCount { base.advanced(by: index).deinitialize(count: 1) }
    }
    if let base = sleepers.baseAddress {
      for index in 0..<sleeperCount { base.advanced(by: index).deinitialize(count: 1) }
    }
    buckets.deallocate()
    sleepers.deallocate()
  }

  /// Access the pinned primitive. The pointer is stable for the owner's
  /// lifetime and names the exact wait table whose tickets carry this hosted
  /// bucket-storage identity.
  public var queue: UnsafeMutablePointer<AddressQueue> { queueStorage }
}
