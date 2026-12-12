#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import TarwinSyncAdvanced

/// Result of publishing through the calling host thread's bound singular
/// producer role. `.unbound` means the thread does not own that role; full
/// and enqueued are the primitive's exact non-destructive outcomes.
public enum HostedRingCurrentEnqueueResult: Equatable, Sendable {
  case enqueued
  case full
  case unbound
}

/// Result of consuming through the calling host thread's bound singular
/// consumer role. `.unbound` means the thread does not own that role.
public enum HostedRingCurrentDequeueResult: Equatable, Sendable {
  case value(UInt64)
  case empty
  case unbound
}

/// Result of a producer batch through the calling host thread's bound role.
/// The primitive report remains intact so accepted-prefix evidence is not
/// reinterpreted by the hosted binding convenience.
public enum HostedRingCurrentEnqueueBatchResult: Equatable, Sendable {
  case report(KernelRingEnqueueBatchReport)
  case unbound
}

/// Result of a consumer batch through the calling host thread's bound role.
public enum HostedRingCurrentDequeueBatchResult: Equatable, Sendable {
  case report(KernelRingDequeueBatchReport)
  case unbound
}

/// Result of a scoped producer single-word section through the calling host
/// thread's bound singular role. `.enqueued` and `.full` preserve the
/// advanced composition's exact body/outcome pairing; `.unbound` means the
/// thread does not own the role and neither the body nor ring state was
/// touched.
public enum HostedRingScopedPublicationResult<R: ~Copyable>: ~Copyable {
  case enqueued(R)
  case full(R)
  case unbound
}

/// Result of a scoped consumer single-word section through the calling host
/// thread's bound singular role. `.value` preserves the advanced
/// composition's exact body/word pairing after the removal edge; `.empty`
/// is the primitive's exact empty edge and runs no body; `.unbound` means
/// the thread does not own the role and neither the body nor ring state was
/// touched.
public enum HostedRingScopedConsumptionResult<R: ~Copyable>: ~Copyable {
  case value(R, word: UInt64)
  case empty
  case unbound
}

/// Result of a scoped producer batch through the calling host thread's
/// bound singular role. `.published` preserves the advanced composition's
/// exact body/report pairing; `.unbound` means the thread does not own the
/// role and neither the body nor ring state was touched.
public enum HostedRingScopedBatchPublicationResult<R: ~Copyable>: ~Copyable {
  case published(R, report: KernelRingEnqueueBatchReport)
  case unbound
}

/// Result of a scoped consumer batch through the calling host thread's
/// bound singular role. `.consumed` preserves the advanced composition's
/// exact body/report pairing after the removal edge; `.unbound` means the
/// thread does not own the role and neither the body nor ring state was
/// touched.
public enum HostedRingScopedBatchConsumptionResult<R: ~Copyable>: ~Copyable {
  case consumed(R, report: KernelRingDequeueBatchReport)
  case unbound
}

/// Minimal pthread mutex used to serialize hosted ring role ownership. The
/// ring protocol itself remains lock-free; this mutex only protects the
/// hosted composition's host-thread role tables.
private final class HostedRingBindingMonitor: @unchecked Sendable {
  private let mutex: UnsafeMutablePointer<pthread_mutex_t>

  init() {
    mutex = .allocate(capacity: 1)
    mutex.initialize(to: pthread_mutex_t())
    precondition(pthread_mutex_init(mutex, nil) == 0, "hosted ring binding mutex")
  }

  deinit {
    pthread_mutex_destroy(mutex)
    mutex.deallocate()
  }

  func lock() { pthread_mutex_lock(mutex) }
  func unlock() { pthread_mutex_unlock(mutex) }
}

/// Binding ownership of one host thread. The thread-local record keeps every
/// hosted ring owner whose singular role belongs to the thread alive until
/// unbind or normal host-thread exit. The destructor is execution-context
/// lifecycle evidence: POSIX may reuse the dead thread's numeric identifier,
/// and a successor must not inherit the singular producer or consumer role.
private final class HostedRingBindingRecord {
  var spscOwners: [ObjectIdentifier: HostedSpscWordRing] = [:]
  var mpscOwners: [ObjectIdentifier: HostedMpscWordRing] = [:]
}

private let hostedRingBindingKey: pthread_key_t = {
  var key = pthread_key_t()
  #if canImport(Darwin)
    let result = pthread_key_create(&key) { raw in
      let record = Unmanaged<HostedRingBindingRecord>.fromOpaque(raw).takeRetainedValue()
      for owner in Array(record.spscOwners.values) {
        owner.unbindCurrentThreadRoles()
      }
      for owner in Array(record.mpscOwners.values) {
        owner.unbindCurrentThreadConsumerRole()
      }
    }
  #else
    let result = pthread_key_create(&key) { raw in
      if let raw {
        let record = Unmanaged<HostedRingBindingRecord>.fromOpaque(raw).takeRetainedValue()
        for owner in Array(record.spscOwners.values) {
          owner.unbindCurrentThreadRoles()
        }
        for owner in Array(record.mpscOwners.values) {
          owner.unbindCurrentThreadConsumerRole()
        }
      }
    }
  #endif
  precondition(result == 0, "hosted ring binding key")
  return key
}()

private func hostedRingBindingRecord() -> HostedRingBindingRecord {
  if let existing = pthread_getspecific(hostedRingBindingKey) {
    return Unmanaged<HostedRingBindingRecord>.fromOpaque(existing).takeUnretainedValue()
  }
  let record = HostedRingBindingRecord()
  pthread_setspecific(hostedRingBindingKey, Unmanaged.passRetained(record).toOpaque())
  return record
}

private func noteHostedRingBinding(_ owner: HostedSpscWordRing) {
  hostedRingBindingRecord().spscOwners[ObjectIdentifier(owner)] = owner
}

private func noteHostedRingBinding(_ owner: HostedMpscWordRing) {
  hostedRingBindingRecord().mpscOwners[ObjectIdentifier(owner)] = owner
}

private func dropHostedRingBinding(_ owner: HostedSpscWordRing) {
  guard let existing = pthread_getspecific(hostedRingBindingKey) else { return }
  Unmanaged<HostedRingBindingRecord>.fromOpaque(existing).takeUnretainedValue()
    .spscOwners[ObjectIdentifier(owner)] = nil
}

private func dropHostedRingBinding(_ owner: HostedMpscWordRing) {
  guard let existing = pthread_getspecific(hostedRingBindingKey) else { return }
  Unmanaged<HostedRingBindingRecord>.fromOpaque(existing).takeUnretainedValue()
    .mpscOwners[ObjectIdentifier(owner)] = nil
}

private func hostedRingCurrentHostThreadKey() -> UInt64 {
  #if os(Linux)
    return UInt64(pthread_self())
  #else
    var identifier: UInt64 = 0
    pthread_threadid_np(nil, &identifier)
    return identifier
  #endif
}

/// Initialized cell storage pinned by one hosted multi-producer ring owner.
/// Cells contain noncopyable atomics, so they are initialized one at a time
/// rather than through a repeating-value buffer initialization.
final class HostedRingCellStorage {
  let cells: UnsafeMutableBufferPointer<KernelMpmcCell>

  init(capacity: Int) {
    cells = .allocate(capacity: capacity)
    if let base = cells.baseAddress {
      for index in 0..<capacity {
        base.advanced(by: index).initialize(to: KernelMpmcCell())
      }
    }
  }

  deinit {
    if let base = cells.baseAddress {
      for index in cells.indices {
        base.advanced(by: index).deinitialize(count: 1)
      }
    }
    cells.deallocate()
  }
}

/// Hosted fixed-storage owner of one single-producer/single-consumer word
/// ring.
///
/// The primitive is wait-free fixed storage, but its value slab still has the
/// same caller-pinned lifetime rule as the blocking synchronization
/// primitives. This owner allocates and initializes that slab before adopting
/// it and keeps it pinned until the object is released. The upstream role
/// contract remains exact: at most one publication context and at most one
/// consumption context may use the ring, and neither role may still be inside
/// an operation when the owner is released.
public final class HostedSpscWordRing: @unchecked Sendable {
  public let capacity: Int
  private let values: HostedStorageBuffer<UInt64>
  public let ring: KernelSpscWordRing

  private let monitor = HostedRingBindingMonitor()
  private var producerHost: UInt64?
  private var consumerHost: UInt64?
  private var producerUseDepth = 0
  private var consumerUseDepth = 0

  /// Create a ring owner. `capacity` is the complete fixed value count and
  /// must be a power of two greater than one, exactly as the primitive's
  /// full/empty position encoding requires.
  public init?(capacity: Int) {
    guard Self.validCapacity(capacity) else { return nil }
    let values = HostedStorageBuffer(repeating: UInt64(0), capacity: capacity)
    guard let ring = KernelSpscWordRing(values: values.buffer) else { return nil }
    self.capacity = capacity
    self.values = values
    self.ring = ring
  }

  private static func validCapacity(_ capacity: Int) -> Bool {
    capacity > 1 && (capacity & (capacity - 1)) == 0
  }

  /// Give the calling host thread the ring's singular producer role. Binding
  /// is idempotent for the same thread and fails while another live thread
  /// owns the role. One thread may own both singular roles when a hosted
  /// composition deliberately uses the ring from one execution context; the
  /// role-count contract remains singular rather than requiring distinct
  /// thread identities.
  @discardableResult
  public func bindCurrentThreadAsProducer() -> Bool {
    let host = hostedRingCurrentHostThreadKey()
    monitor.lock()
    let available = producerHost == nil || producerHost == host
    if available { producerHost = host }
    monitor.unlock()
    guard available else { return false }
    noteHostedRingBinding(self)
    return true
  }

  /// Give the calling host thread the ring's singular consumer role.
  @discardableResult
  public func bindCurrentThreadAsConsumer() -> Bool {
    let host = hostedRingCurrentHostThreadKey()
    monitor.lock()
    let available = consumerHost == nil || consumerHost == host
    if available { consumerHost = host }
    monitor.unlock()
    guard available else { return false }
    noteHostedRingBinding(self)
    return true
  }

  private func beginScopedProducerUse(host: UInt64) -> Bool {
    monitor.lock()
    guard producerHost == host else {
      monitor.unlock()
      return false
    }
    producerUseDepth += 1
    monitor.unlock()
    return true
  }

  private func endScopedProducerUse(host: UInt64) {
    monitor.lock()
    precondition(
      producerHost == host && producerUseDepth > 0,
      "scoped ring producer use ended without its live role")
    producerUseDepth -= 1
    monitor.unlock()
  }

  private func beginScopedConsumerUse(host: UInt64) -> Bool {
    monitor.lock()
    guard consumerHost == host else {
      monitor.unlock()
      return false
    }
    consumerUseDepth += 1
    monitor.unlock()
    return true
  }

  private func endScopedConsumerUse(host: UInt64) {
    monitor.lock()
    precondition(
      consumerHost == host && consumerUseDepth > 0,
      "scoped ring consumer use ended without its live role")
    consumerUseDepth -= 1
    monitor.unlock()
  }

  /// End the calling thread's producer role. False means the role belongs
  /// to another live thread, was never bound here, or is inside a scoped
  /// batch section. Ring operations leave no live ticket behind, so a
  /// successful unbind is complete role ownership retirement rather than
  /// cancellation of data transfer.
  @discardableResult
  public func unbindCurrentThreadAsProducer() -> Bool {
    let host = hostedRingCurrentHostThreadKey()
    monitor.lock()
    guard producerHost == host, producerUseDepth == 0 else {
      monitor.unlock()
      return false
    }
    producerHost = nil
    let consumerStillBound = consumerHost == host
    monitor.unlock()
    if !consumerStillBound { dropHostedRingBinding(self) }
    return true
  }

  /// End the calling thread's consumer role.
  @discardableResult
  public func unbindCurrentThreadAsConsumer() -> Bool {
    let host = hostedRingCurrentHostThreadKey()
    monitor.lock()
    guard consumerHost == host, consumerUseDepth == 0 else {
      monitor.unlock()
      return false
    }
    consumerHost = nil
    let producerStillBound = producerHost == host
    monitor.unlock()
    if !producerStillBound { dropHostedRingBinding(self) }
    return true
  }

  /// Whether the calling thread currently owns the singular producer role.
  public func currentThreadIsProducer() -> Bool {
    let host = hostedRingCurrentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    return producerHost == host
  }

  /// Whether the calling thread currently owns the singular consumer role.
  public func currentThreadIsConsumer() -> Bool {
    let host = hostedRingCurrentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    return consumerHost == host
  }

  /// Publish through the calling thread's bound producer role. `.unbound`
  /// is answered before touching ring state, so a thread without role
  /// ownership cannot accidentally become a second producer.
  public func enqueueCurrentThread(_ value: UInt64) -> HostedRingCurrentEnqueueResult {
    guard currentThreadIsProducer() else { return .unbound }
    switch ring.enqueue(value) {
    case .enqueued: return .enqueued
    case .full: return .full
    }
  }

  /// Publish a prefix batch through the calling thread's bound producer
  /// role. The primitive's exact accepted/stop report is preserved.
  public func enqueueBatchCurrentThread(
    _ input: UnsafeBufferPointer<UInt64>
  ) -> HostedRingCurrentEnqueueBatchResult {
    guard currentThreadIsProducer() else { return .unbound }
    return .report(ring.enqueueBatch(input))
  }

  /// Consume through the calling thread's bound consumer role.
  public func dequeueCurrentThread() -> HostedRingCurrentDequeueResult {
    guard currentThreadIsConsumer() else { return .unbound }
    switch ring.dequeue() {
    case .value(let value): return .value(value)
    case .empty: return .empty
    }
  }

  /// Drain a batch through the calling thread's bound consumer role.
  public func dequeueBatchCurrentThread(
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> HostedRingCurrentDequeueBatchResult {
    guard currentThreadIsConsumer() else { return .unbound }
    return .report(ring.dequeueBatch(into: output))
  }

  /// Run `body` as the producer-side work whose end publishes `word`,
  /// through the calling thread's bound singular producer role. Role proof
  /// happens once at entry, then scoped use-depth keeps that role bound until
  /// the body and deferred publication edge have completed; an unbind
  /// attempted inside the body fails instead of opening a second-producer
  /// window. `.unbound` runs neither body nor publication. Normal or throwing
  /// body exit performs the advanced scope's unchanged exactly-one edge.
  public func withPublicationCurrentThread<R: ~Copyable>(
    _ word: UInt64,
    _ body: () throws -> R
  ) rethrows -> HostedRingScopedPublicationResult<R> {
    let host = hostedRingCurrentHostThreadKey()
    guard beginScopedProducerUse(host: host) else { return .unbound }
    defer { endScopedProducerUse(host: host) }
    switch try ring.withPublication(word, body) {
    case .enqueued(let value):
      return .enqueued(value)
    case .full(let value):
      return .full(value)
    }
  }

  /// Consume one word through the calling thread's bound singular consumer
  /// role and run `body` once with it as input. Scoped use-depth keeps the
  /// role bound through removal and body; an unbind attempted inside the
  /// body fails. `.unbound` runs neither removal nor body, while `.empty` is
  /// the advanced scope's exact empty edge and also runs no body.
  public func withConsumptionCurrentThread<R: ~Copyable>(
    _ body: (UInt64) throws -> R
  ) rethrows -> HostedRingScopedConsumptionResult<R> {
    let host = hostedRingCurrentHostThreadKey()
    guard beginScopedConsumerUse(host: host) else { return .unbound }
    defer { endScopedConsumerUse(host: host) }
    switch try ring.withConsumption(body) {
    case .value(let value, word: let word):
      return .value(value, word: word)
    case .empty:
      return .empty
    }
  }

  /// Run `body` as the producer-side work whose end publishes `input`,
  /// through the calling thread's bound singular producer role. Role proof
  /// happens once at entry, then a scoped use-depth keeps that role bound
  /// until the body and deferred publication edge have completed; an unbind
  /// attempted inside the body fails instead of opening a second-producer
  /// window. `.unbound` runs neither body nor publication. Normal or
  /// throwing body exit performs the advanced scope's unchanged exactly-one
  /// batch edge.
  public func withPublicationBatchCurrentThread<R: ~Copyable>(
    words input: UnsafeBufferPointer<UInt64>,
    _ body: () throws -> R
  ) rethrows -> HostedRingScopedBatchPublicationResult<R> {
    let host = hostedRingCurrentHostThreadKey()
    guard beginScopedProducerUse(host: host) else { return .unbound }
    defer { endScopedProducerUse(host: host) }
    switch try ring.withPublicationBatch(words: input, body) {
    case .published(let value, report: let report):
      return .published(value, report: report)
    }
  }

  /// Consume one batch through the calling thread's bound singular consumer
  /// role and run `body` once with its exact FIFO prefix. Scoped use-depth
  /// keeps the role bound through removal and body; an unbind attempted
  /// inside the body fails. `.unbound` runs neither removal nor body.
  /// Consumption ownership, exact prefix evidence and throwing
  /// non-reinsertion are the advanced scope's unchanged.
  public func withConsumptionBatchCurrentThread<R: ~Copyable>(
    into output: UnsafeMutableBufferPointer<UInt64>,
    _ body: (UnsafeBufferPointer<UInt64>) throws -> R
  ) rethrows -> HostedRingScopedBatchConsumptionResult<R> {
    let host = hostedRingCurrentHostThreadKey()
    guard beginScopedConsumerUse(host: host) else { return .unbound }
    defer { endScopedConsumerUse(host: host) }
    switch try ring.withConsumptionBatch(into: output, body) {
    case .consumed(let value, report: let report):
      return .consumed(value, report: report)
    }
  }

  /// Release every SPSC role belonging to the calling thread. This is the
  /// pthread-teardown edge; because neither role has a live ticket object,
  /// normal thread exit proves that this thread is no longer inside either
  /// singular position-writing operation.
  func unbindCurrentThreadRoles() {
    let host = hostedRingCurrentHostThreadKey()
    monitor.lock()
    var released = false
    if producerHost == host {
      producerHost = nil
      released = true
    }
    if consumerHost == host {
      consumerHost = nil
      released = true
    }
    let stillBound = producerHost == host || consumerHost == host
    monitor.unlock()
    if released, !stillBound { dropHostedRingBinding(self) }
  }
}

/// Hosted fixed-storage owner of one multi-producer/single-consumer word
/// ring.
///
/// Cell storage is initialized once, pinned for exactly this object's
/// lifetime and never exposed for mutable access outside the primitive. The
/// owner does not weaken the ring's role contract: any number of producers
/// may publish, but exactly one consumption context may dequeue or drain.
/// Destruction follows the upstream rule that no publication or consumption
/// operation is still in flight.
public final class HostedMpscWordRing: @unchecked Sendable {
  public let capacity: Int
  private let storage: HostedRingCellStorage
  public let ring: KernelMpscWordRing

  private let monitor = HostedRingBindingMonitor()
  private var consumerHost: UInt64?
  private var consumerUseDepth = 0

  /// Create a ring owner. `capacity` is the complete fixed cell count and
  /// must be a power of two greater than one.
  public init?(capacity: Int) {
    guard Self.validCapacity(capacity) else { return nil }
    let storage = HostedRingCellStorage(capacity: capacity)
    guard let ring = KernelMpscWordRing(cells: storage.cells) else { return nil }
    self.capacity = capacity
    self.storage = storage
    self.ring = ring
  }

  private static func validCapacity(_ capacity: Int) -> Bool {
    capacity > 1 && (capacity & (capacity - 1)) == 0
  }

  /// Give the calling host thread the ring's singular consumer role. Binding
  /// is idempotent for the same thread and fails while another live thread
  /// owns the role. Producers deliberately have no binding surface: the MPSC
  /// protocol admits any number of publication contexts, so producer identity
  /// is not ownership evidence the hosted composition needs to allocate.
  @discardableResult
  public func bindCurrentThreadAsConsumer() -> Bool {
    let host = hostedRingCurrentHostThreadKey()
    monitor.lock()
    let available = consumerHost == nil || consumerHost == host
    if available { consumerHost = host }
    monitor.unlock()
    guard available else { return false }
    noteHostedRingBinding(self)
    return true
  }

  private func beginScopedConsumerUse(host: UInt64) -> Bool {
    monitor.lock()
    guard consumerHost == host else {
      monitor.unlock()
      return false
    }
    consumerUseDepth += 1
    monitor.unlock()
    return true
  }

  private func endScopedConsumerUse(host: UInt64) {
    monitor.lock()
    precondition(
      consumerHost == host && consumerUseDepth > 0,
      "scoped MPSC ring consumer use ended without its live role")
    consumerUseDepth -= 1
    monitor.unlock()
  }

  /// End the calling thread's consumer role. False means the role belongs
  /// to another live thread, was never bound here, or is inside a scoped
  /// batch section.
  @discardableResult
  public func unbindCurrentThreadAsConsumer() -> Bool {
    let host = hostedRingCurrentHostThreadKey()
    monitor.lock()
    guard consumerHost == host, consumerUseDepth == 0 else {
      monitor.unlock()
      return false
    }
    consumerHost = nil
    monitor.unlock()
    dropHostedRingBinding(self)
    return true
  }

  /// Whether the calling thread currently owns the singular consumer role.
  public func currentThreadIsConsumer() -> Bool {
    let host = hostedRingCurrentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    return consumerHost == host
  }

  /// Consume through the calling thread's bound consumer role. `.unbound`
  /// is answered before touching ring state, so a thread without ownership
  /// cannot accidentally become a second consumer.
  public func dequeueCurrentThread() -> HostedRingCurrentDequeueResult {
    guard currentThreadIsConsumer() else { return .unbound }
    switch ring.dequeue() {
    case .value(let value): return .value(value)
    case .empty: return .empty
    }
  }

  /// Drain a batch through the calling thread's bound consumer role. The
  /// exact contiguous-published-prefix report remains the primitive's.
  public func dequeueBatchCurrentThread(
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> HostedRingCurrentDequeueBatchResult {
    guard currentThreadIsConsumer() else { return .unbound }
    return .report(ring.dequeueBatch(into: output))
  }

  /// Consume one word through the calling thread's bound singular consumer
  /// role and run `body` once with it as input. Scoped use-depth keeps the
  /// role bound through removal and body; an unbind attempted inside the body
  /// fails. `.unbound` runs neither removal nor body, while `.empty` is the
  /// advanced scope's exact empty edge and also runs no body. Publication
  /// remains deliberately unbound because the MPSC protocol admits any number
  /// of producers; only the position-writing consumer role is machine-checked.
  public func withConsumptionCurrentThread<R: ~Copyable>(
    _ body: (UInt64) throws -> R
  ) rethrows -> HostedRingScopedConsumptionResult<R> {
    let host = hostedRingCurrentHostThreadKey()
    guard beginScopedConsumerUse(host: host) else { return .unbound }
    defer { endScopedConsumerUse(host: host) }
    switch try ring.withConsumption(body) {
    case .value(let value, word: let word):
      return .value(value, word: word)
    case .empty:
      return .empty
    }
  }

  /// Consume one batch through the calling thread's bound singular consumer
  /// role and run `body` once with its exact contiguous FIFO prefix. Scoped
  /// use-depth keeps the role bound through removal and body; an unbind
  /// attempted inside the body fails. `.unbound` runs neither removal nor
  /// body. Publication remains deliberately unbound because the MPSC
  /// protocol admits any number of producers; only the position-writing
  /// consumer role is machine-checked.
  public func withConsumptionBatchCurrentThread<R: ~Copyable>(
    into output: UnsafeMutableBufferPointer<UInt64>,
    _ body: (UnsafeBufferPointer<UInt64>) throws -> R
  ) rethrows -> HostedRingScopedBatchConsumptionResult<R> {
    let host = hostedRingCurrentHostThreadKey()
    guard beginScopedConsumerUse(host: host) else { return .unbound }
    defer { endScopedConsumerUse(host: host) }
    switch try ring.withConsumptionBatch(into: output, body) {
    case .consumed(let value, report: let report):
      return .consumed(value, report: report)
    }
  }

  /// Release the consumer role if it belongs to the calling thread. This is
  /// the pthread-teardown edge and needs no ticket cancellation because ring
  /// consumption has no persistent per-operation ownership after return.
  func unbindCurrentThreadConsumerRole() {
    let host = hostedRingCurrentHostThreadKey()
    monitor.lock()
    let released = consumerHost == host
    if released { consumerHost = nil }
    monitor.unlock()
    if released { dropHostedRingBinding(self) }
  }
}

/// Hosted fixed-storage owner of one multi-producer/multi-consumer word
/// ring.
///
/// The owner supplies exactly the missing pinned cell lifetime for the
/// lock-free primitive. It does not add fairness, blocking or retry policy:
/// producers and consumers still receive exact non-destructive full and empty
/// evidence, while contention retries remain lock-free position admission
/// inside the primitive. No operation may still be in flight when the owner
/// is released.
public final class HostedMpmcWordRing: @unchecked Sendable {
  public let capacity: Int
  private let storage: HostedRingCellStorage
  public let ring: KernelMpmcWordRing

  /// Create a ring owner. `capacity` is the complete fixed cell count and
  /// must be a power of two greater than one.
  public init?(capacity: Int) {
    guard Self.validCapacity(capacity) else { return nil }
    let storage = HostedRingCellStorage(capacity: capacity)
    guard let ring = KernelMpmcWordRing(cells: storage.cells) else { return nil }
    self.capacity = capacity
    self.storage = storage
    self.ring = ring
  }

  private static func validCapacity(_ capacity: Int) -> Bool {
    capacity > 1 && (capacity & (capacity - 1)) == 0
  }
}
