#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import TarwinSync

/// Result of acquiring an MCS spinlock through the calling host thread's
/// bound execution-context node. `.unbound` means no node belongs to the
/// thread; `.contextBusy` is the primitive's exact reentrant/overlapping-use
/// evidence and nothing was queued.
public enum HostedMcsCurrentAcquireResult: Equatable, Sendable {
  case acquired(KernelMcsTicket)
  case contextBusy
  case unbound
}

/// Result of a nonblocking acquisition through the calling host thread's
/// bound execution-context node.
public enum HostedMcsCurrentTryAcquireResult: Equatable, Sendable {
  case acquired(KernelMcsTicket)
  case contended
  case contextBusy
  case unbound
}

/// Result of interrupt-safe acquisition through the calling host thread's
/// bound execution-context node. Failure forms other than `.unbound` have
/// already restored the exact interrupt token inside the primitive;
/// `.unbound` performs no mask operation at all.
public enum HostedMcsCurrentInterruptAcquireResult: Equatable, Sendable {
  case acquired(KernelMcsInterruptTicket)
  case contextBusy
  case unbound
}

/// Result of interrupt-safe nonblocking acquisition through the calling host
/// thread's bound execution-context node.
public enum HostedMcsCurrentInterruptTryAcquireResult: Equatable, Sendable {
  case acquired(KernelMcsInterruptTicket)
  case contended
  case contextBusy
  case unbound
}

/// Result of a scoped blocking-form critical section through the calling
/// host thread's bound MCS node. `.completed` means the convenience ticket
/// was live for exactly the body and was released before the result returned,
/// including a throwing body. `.unbound` performs no acquisition.
public enum HostedMcsCurrentScopedLockResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case contextBusy
  case unbound
}

/// Result of a scoped nonblocking critical section through the calling host
/// thread's bound MCS node. Every refusal runs no body and leaves no live
/// convenience-ticket evidence behind.
public enum HostedMcsCurrentScopedTryLockResult<R: ~Copyable>: ~Copyable {
  case completed(R)
  case contended
  case contextBusy
  case unbound
}

/// Initialized execution-context node storage pinned by one hosted MCS
/// spinlock owner. Nodes contain noncopyable atomics, so they are initialized
/// one at a time rather than through a repeating-value buffer initialization.
final class HostedMcsNodeStorage {
  let nodes: UnsafeMutableBufferPointer<KernelMcsNode>

  init(capacity: Int) {
    nodes = .allocate(capacity: capacity)
    if let base = nodes.baseAddress {
      for index in 0..<capacity {
        base.advanced(by: index).initialize(to: KernelMcsNode())
      }
    }
  }

  deinit {
    if let base = nodes.baseAddress {
      for index in nodes.indices {
        base.advanced(by: index).deinitialize(count: 1)
      }
    }
    nodes.deallocate()
  }
}

/// Minimal pthread mutex used to serialize hosted MCS binding ownership. The
/// lock protocol itself remains the noncopyable kernel primitive; this mutex
/// only protects the hosted composition's host-thread ownership tables.
private final class HostedMcsBindingMonitor: @unchecked Sendable {
  private let mutex: UnsafeMutablePointer<pthread_mutex_t>

  init() {
    mutex = .allocate(capacity: 1)
    mutex.initialize(to: pthread_mutex_t())
    precondition(pthread_mutex_init(mutex, nil) == 0, "hosted MCS binding mutex")
  }

  deinit {
    pthread_mutex_destroy(mutex)
    mutex.deallocate()
  }

  func lock() { pthread_mutex_lock(mutex) }
  func unlock() { pthread_mutex_unlock(mutex) }
}

/// Binding ownership of one host thread. The thread-local record keeps every
/// hosted MCS owner it is bound to alive until unbind or normal host-thread
/// exit. The destructor is execution-context lifecycle evidence: POSIX may
/// reuse the dead thread's numeric identifier, and a successor must not
/// inherit an MCS node whose queue serial belonged to the old context.
private final class HostedMcsBindingRecord {
  var owners: [ObjectIdentifier: HostedMcsSpinLock] = [:]
}

private let hostedMcsBindingKey: pthread_key_t = {
  var key = pthread_key_t()
  #if canImport(Darwin)
    let result = pthread_key_create(&key) { raw in
      let record = Unmanaged<HostedMcsBindingRecord>.fromOpaque(raw).takeRetainedValue()
      for owner in Array(record.owners.values) {
        _ = owner.unbindCurrentThread()
      }
    }
  #else
    let result = pthread_key_create(&key) { raw in
      if let raw {
        let record = Unmanaged<HostedMcsBindingRecord>.fromOpaque(raw).takeRetainedValue()
        for owner in Array(record.owners.values) {
          _ = owner.unbindCurrentThread()
        }
      }
    }
  #endif
  precondition(result == 0, "hosted MCS binding key")
  return key
}()

private func hostedMcsBindingRecord() -> HostedMcsBindingRecord {
  if let existing = pthread_getspecific(hostedMcsBindingKey) {
    return Unmanaged<HostedMcsBindingRecord>.fromOpaque(existing).takeUnretainedValue()
  }
  let record = HostedMcsBindingRecord()
  pthread_setspecific(hostedMcsBindingKey, Unmanaged.passRetained(record).toOpaque())
  return record
}

private func noteHostedMcsBinding(_ owner: HostedMcsSpinLock) {
  hostedMcsBindingRecord().owners[ObjectIdentifier(owner)] = owner
}

private func dropHostedMcsBinding(_ owner: HostedMcsSpinLock) {
  guard let existing = pthread_getspecific(hostedMcsBindingKey) else { return }
  Unmanaged<HostedMcsBindingRecord>.fromOpaque(existing).takeUnretainedValue()
    .owners[ObjectIdentifier(owner)] = nil
}

/// Hosted fixed-storage owner of one `KernelMcsSpinLock`.
///
/// The lock's queue scalability comes from waiting on caller-owned per-
/// execution-context nodes rather than on one shared word. Those nodes are
/// therefore part of the primitive's lifetime contract, not independent
/// scratch memory. This owner allocates and initializes the complete node
/// slab before lock construction, pins it for exactly the object's lifetime
/// and exposes the primitive without exposing mutable access to the nodes.
///
/// Node-role discipline remains the upstream contract: one node names one
/// execution context, overlapping use of a node is typed `.contextBusy`
/// evidence rather than reentrant ownership, every acquired ticket must be
/// released exactly once and no acquisition or release may still be in flight
/// when the owner is released.
///
/// The optional binding convenience gives one host thread lifetime ownership
/// of one node. Explicit and automatic binding both allocate a node that no
/// other live host thread can own. Current-thread acquisition forms use that
/// exact node and track the tickets they issue; unbinding is refused while
/// one of those tickets is live. Explicit use of `lock` with a bound node is
/// still the primitive operation and is not counted as binding ownership, in
/// the same way explicit epoch-slot reads remain outside convenience-read
/// depth accounting. Correct hosted compositions that want thread-lifetime
/// node ownership therefore use the current-thread forms for bound nodes.
public final class HostedMcsSpinLock: @unchecked Sendable {
  public let capacity: Int
  private let storage: HostedMcsNodeStorage
  public let lock: KernelMcsSpinLock

  private let monitor = HostedMcsBindingMonitor()
  private var bindings: [UInt64: Int] = [:]
  private var occupiedNodes: Set<Int> = []
  private var liveTickets: [Int: KernelMcsTicket] = [:]

  /// Create an owner whose node slab has room for exactly `capacity`
  /// execution contexts. Zero is refused because no context could ever
  /// acquire the lock. `lockClass` has the same debug lock-order meaning as
  /// the primitive constructor.
  public init?(capacity: Int, class lockClass: LockClass = .none) {
    guard capacity > 0 else { return nil }
    let storage = HostedMcsNodeStorage(capacity: capacity)
    guard let lock = KernelMcsSpinLock(nodes: storage.nodes, class: lockClass)
    else { return nil }
    self.capacity = capacity
    self.storage = storage
    self.lock = lock
  }

  private static func currentHostThreadKey() -> UInt64 {
    #if os(Linux)
      return UInt64(pthread_self())
    #else
      var identifier: UInt64 = 0
      pthread_threadid_np(nil, &identifier)
      return identifier
    #endif
  }

  /// Bind the calling host thread to `node`. Binding the same thread to the
  /// same node is a successful no-op. A thread may own only one node and a
  /// node may have only one live bound owner; otherwise the convenience
  /// acquisition edge would depend on caller discipline rather than machine
  /// state to prove one execution context per node.
  @discardableResult
  public func bindCurrentThread(node: Int) -> Bool {
    guard node >= 0, node < capacity else { return false }
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    if bindings[host] == node {
      noteHostedMcsBinding(self)
      return true
    }
    guard bindings[host] == nil, !occupiedNodes.contains(node) else { return false }
    bindings[host] = node
    occupiedNodes.insert(node)
    noteHostedMcsBinding(self)
    return true
  }

  /// Bind the calling host thread to the lowest free execution-context node.
  /// An existing binding is returned unchanged. Nil means every node in the
  /// fixed slab already has a live bound owner.
  @discardableResult
  public func bindCurrentThread() -> Int? {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    if let node = bindings[host] { return node }
    guard let node = (0..<capacity).first(where: { !occupiedNodes.contains($0) })
    else { return nil }
    bindings[host] = node
    occupiedNodes.insert(node)
    noteHostedMcsBinding(self)
    return node
  }

  /// Remove the calling host thread's node binding. False means the thread
  /// was not bound or a ticket issued through the current-thread convenience
  /// is still live. Refusing the live-ticket case is fail-closed: recycling
  /// the node would let a successor host thread enter queue state belonging
  /// to the old execution context.
  @discardableResult
  public func unbindCurrentThread() -> Bool {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    guard let node = bindings[host], liveTickets[node] == nil else { return false }
    bindings[host] = nil
    occupiedNodes.remove(node)
    dropHostedMcsBinding(self)
    return true
  }

  /// Execution-context node owned by the calling host thread, if one is bound.
  public func currentBoundNode() -> Int? {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    defer { monitor.unlock() }
    return bindings[host]
  }

  private func noteAcquired(_ ticket: KernelMcsTicket) {
    let host = Self.currentHostThreadKey()
    monitor.lock()
    if bindings[host] == ticket.node {
      liveTickets[ticket.node] = ticket
    }
    monitor.unlock()
  }

  private func noteReleaseIfLive(_ ticket: KernelMcsTicket, result: KernelMcsReleaseResult) {
    guard result == .released else { return }
    monitor.lock()
    if let live = liveTickets[ticket.node], live == ticket {
      liveTickets[ticket.node] = nil
    }
    monitor.unlock()
  }

  /// Acquire through the calling thread's bound node. The primitive performs
  /// the complete MCS admission; this composition only supplies exact node
  /// identity and records the issued ticket for binding lifetime ownership.
  public func lockCurrentThread(
    pause: () -> Void = {}
  ) -> HostedMcsCurrentAcquireResult {
    guard let node = currentBoundNode() else { return .unbound }
    switch lock.lock(node: node, pause: pause) {
    case .acquired(let ticket):
      noteAcquired(ticket)
      return .acquired(ticket)
    case .contextBusy:
      return .contextBusy
    case .invalid:
      preconditionFailure("hosted MCS binding named a node outside its pinned slab")
    }
  }

  /// Try to acquire through the calling thread's bound node without queueing.
  public func tryLockCurrentThread(
    pause: () -> Void = {}
  ) -> HostedMcsCurrentTryAcquireResult {
    guard let node = currentBoundNode() else { return .unbound }
    switch lock.tryLock(node: node, pause: pause) {
    case .acquired(let ticket):
      noteAcquired(ticket)
      return .acquired(ticket)
    case .contended:
      return .contended
    case .contextBusy:
      return .contextBusy
    case .invalid:
      preconditionFailure("hosted MCS binding named a node outside its pinned slab")
    }
  }

  /// Interrupt-safe acquisition through the calling thread's bound node. An
  /// unbound thread is answered before invoking `mask`; every primitive
  /// failure after masking restores its exact token inside the primitive.
  public func lockCurrentThreadInterrupts(
    mask: () -> UInt64,
    pause: () -> Void = {},
    restore: (UInt64) -> Void
  ) -> HostedMcsCurrentInterruptAcquireResult {
    guard let node = currentBoundNode() else { return .unbound }
    switch lock.lockInterrupts(node: node, mask: mask, pause: pause, restore: restore) {
    case .acquired(let ticket):
      noteAcquired(ticket.ticket)
      return .acquired(ticket)
    case .contextBusy:
      return .contextBusy
    case .invalid:
      preconditionFailure("hosted MCS binding named a node outside its pinned slab")
    }
  }

  /// Interrupt-safe nonblocking acquisition through the calling thread's
  /// bound node. An unbound thread is answered before invoking `mask`.
  public func tryLockCurrentThreadInterrupts(
    pause: () -> Void = {},
    mask: () -> UInt64,
    restore: (UInt64) -> Void
  ) -> HostedMcsCurrentInterruptTryAcquireResult {
    guard let node = currentBoundNode() else { return .unbound }
    switch lock.tryLockInterrupts(node: node, pause: pause, mask: mask, restore: restore) {
    case .acquired(let ticket):
      noteAcquired(ticket.ticket)
      return .acquired(ticket)
    case .contended:
      return .contended
    case .contextBusy:
      return .contextBusy
    case .invalid:
      preconditionFailure("hosted MCS binding named a node outside its pinned slab")
    }
  }

  /// Run `body` inside one bound-node blocking-form acquisition. The
  /// convenience ticket is recorded before the body exactly as in manual
  /// current-thread acquisition, so unbinding remains refused inside the
  /// scope; it is released through the owner's matching convenience even when
  /// the body throws. `.unbound` and `.contextBusy` run no body.
  public func withLockCurrentThread<R: ~Copyable>(
    pause: () -> Void = {}, _ body: () throws -> R
  ) rethrows -> HostedMcsCurrentScopedLockResult<R> {
    switch lockCurrentThread(pause: pause) {
    case .acquired(let ticket):
      defer {
        precondition(
          unlock(ticket, pause: pause) == .released,
          "hosted MCS scoped ticket changed ownership inside its critical section")
      }
      return .completed(try body())
    case .contextBusy:
      return .contextBusy
    case .unbound:
      return .unbound
    }
  }

  /// Run `body` inside one successful bound-node nonblocking acquisition.
  /// The exact contention and overlapping-node refusals are preserved, no
  /// ticket escapes, and owner binding-lifetime evidence is retired by the
  /// deferred release even across a throwing body.
  public func withTryLockCurrentThread<R: ~Copyable>(
    pause: () -> Void = {}, _ body: () throws -> R
  ) rethrows -> HostedMcsCurrentScopedTryLockResult<R> {
    switch tryLockCurrentThread(pause: pause) {
    case .acquired(let ticket):
      defer {
        precondition(
          unlock(ticket, pause: pause) == .released,
          "hosted MCS scoped ticket changed ownership inside its critical section")
      }
      return .completed(try body())
    case .contended:
      return .contended
    case .contextBusy:
      return .contextBusy
    case .unbound:
      return .unbound
    }
  }

  /// Run `body` inside one interrupt-masked bound-node acquisition. The
  /// architecture token remains hidden inside the scope: admission, body,
  /// ownership release and exact restoration complete before normal or
  /// throwing return. `.unbound` invokes neither `mask` nor `body`.
  public func withLockCurrentThreadInterrupts<R: ~Copyable>(
    mask: () -> UInt64,
    pause: () -> Void = {},
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedMcsCurrentScopedLockResult<R> {
    switch lockCurrentThreadInterrupts(mask: mask, pause: pause, restore: restore) {
    case .acquired(let interruptTicket):
      defer {
        precondition(
          unlockInterrupts(interruptTicket, pause: pause, restore: restore) == .released,
          "hosted MCS scoped interrupt ticket changed ownership inside its critical section")
      }
      return .completed(try body())
    case .contextBusy:
      return .contextBusy
    case .unbound:
      return .unbound
    }
  }

  /// Run `body` inside one successful interrupt-masked bound-node try
  /// acquisition. Contention restores before refusal and runs no body;
  /// success keeps admission, body, release and exact token restoration in
  /// one scoped interval even when the body throws.
  public func withTryLockCurrentThreadInterrupts<R: ~Copyable>(
    pause: () -> Void = {},
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    _ body: () throws -> R
  ) rethrows -> HostedMcsCurrentScopedTryLockResult<R> {
    switch tryLockCurrentThreadInterrupts(pause: pause, mask: mask, restore: restore) {
    case .acquired(let interruptTicket):
      defer {
        precondition(
          unlockInterrupts(interruptTicket, pause: pause, restore: restore) == .released,
          "hosted MCS scoped interrupt ticket changed ownership inside its critical section")
      }
      return .completed(try body())
    case .contended:
      return .contended
    case .contextBusy:
      return .contextBusy
    case .unbound:
      return .unbound
    }
  }

  /// Release one ticket and retire exactly the live convenience acquisition
  /// it names. A successful release of a copied or manually managed ticket
  /// cannot erase a different live ticket record for the same node.
  @discardableResult
  public func unlock(
    _ ticket: KernelMcsTicket, pause: () -> Void = {}
  ) -> KernelMcsReleaseResult {
    let result = lock.unlock(ticket, pause: pause)
    noteReleaseIfLive(ticket, result: result)
    return result
  }

  /// Release interrupt-carrying ownership. The primitive restores the exact
  /// token after the ownership edge even when the ticket is stale; successful
  /// release also retires matching binding-lifetime evidence.
  @discardableResult
  public func unlockInterrupts(
    _ interruptTicket: KernelMcsInterruptTicket,
    pause: () -> Void = {},
    restore: (UInt64) -> Void
  ) -> KernelMcsReleaseResult {
    let result = lock.unlockInterrupts(interruptTicket, pause: pause, restore: restore)
    noteReleaseIfLive(interruptTicket.ticket, result: result)
    return result
  }
}
