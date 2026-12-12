#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import TarwinSync
import TarwinSyncAdvanced

/// Result of a scoped current-thread physical-address wait observation
/// section. The advanced cases preserve exact wait evidence; `.unbound` means
/// the calling host thread owns no sleeper slot of this table, so neither
/// primitive state nor the body was touched.
public enum HostedBlockingScopedAddressWaitResult<R: ~Copyable>: ~Copyable {
  case woken(R)
  case timeout
  case cancelled
  case badState
  case fault
  case invalid
  case unbound
}

/// Result of a scoped current-thread synchronous-object wait observation
/// section. `.signaled` pairs the body result with the frozen publication
/// word the body consumed; the other advanced cases preserve exact evidence.
/// `.unbound` means no sleeper slot belongs to the calling host thread and
/// neither primitive state nor the body was touched.
public enum HostedBlockingScopedObjectWaitResult<R: ~Copyable>: ~Copyable {
  case signaled(R, signals: UInt32)
  case timeout
  case cancelled
  case badState
  case fault
  case invalid
  case missingWakeEvidence
  case unbound
}

/// Result of a scoped current-thread private-sleep observation section.
/// `.elapsed` means the monotonic deadline was the exact completion edge and
/// the body ran once; the other advanced cases preserve exact evidence.
/// `.unbound` means no sleeper slot belongs to the calling host thread, so
/// neither queue state nor the body was touched.
public enum HostedBlockingScopedSleepResult<R: ~Copyable>: ~Copyable {
  case elapsed(R)
  case cancelled
  case woken
  case badState
  case fault
  case invalid
  case unbound
}

/// Serialization for hosted address-queue sleeper-slot binding. The wait
/// primitive itself remains its fixed bucket gates; this mutex protects only
/// host-thread ownership bookkeeping and is never held while the primitive
/// arms, parks, finishes or publishes a wait.
private final class HostedAddressSlotMonitor: @unchecked Sendable {
  private let mutex: UnsafeMutablePointer<pthread_mutex_t>

  init() {
    mutex = .allocate(capacity: 1)
    mutex.initialize(to: pthread_mutex_t())
    precondition(pthread_mutex_init(mutex, nil) == 0, "hosted address binding mutex")
  }

  deinit {
    pthread_mutex_destroy(mutex)
    mutex.deallocate()
  }

  func lock() { pthread_mutex_lock(mutex) }
  func unlock() { pthread_mutex_unlock(mutex) }
}

/// Mutable binding state of one hosted address table. A sleeper slot is one
/// execution context's fixed sleep storage, so its ownership lifetime is the
/// host thread's rather than the duration of one blocking call.
final class HostedAddressSlotState: @unchecked Sendable {
  fileprivate let monitor = HostedAddressSlotMonitor()
  var bindings: [UInt64: Int] = [:]
  var occupiedSlots: Set<Int> = []
  var useDepths: [Int]

  init(sleeperCount: Int) {
    useDepths = Array(repeating: 0, count: sleeperCount)
  }
}

/// Binding ownership of one host thread. The thread-local record keeps every
/// address-queue owner whose sleeper slot belongs to the thread alive until
/// unbind or normal host-thread exit. The destructor is required because
/// POSIX may reuse a dead thread's numeric identifier; without it a successor
/// could inherit the old execution context's fixed sleeper storage.
private final class HostedAddressBindingRecord {
  var owners: [ObjectIdentifier: HostedAddressQueue] = [:]
}

private let hostedAddressBindingKey: pthread_key_t = {
  var key = pthread_key_t()
  #if canImport(Darwin)
    let result = pthread_key_create(&key) { raw in
      let record = Unmanaged<HostedAddressBindingRecord>.fromOpaque(raw).takeRetainedValue()
      for owner in Array(record.owners.values) {
        _ = owner.unbindCurrentThread()
      }
    }
  #else
    let result = pthread_key_create(&key) { raw in
      if let raw {
        let record = Unmanaged<HostedAddressBindingRecord>.fromOpaque(raw).takeRetainedValue()
        for owner in Array(record.owners.values) {
          _ = owner.unbindCurrentThread()
        }
      }
    }
  #endif
  precondition(result == 0, "hosted address binding key")
  return key
}()

private func hostedAddressBindingRecord() -> HostedAddressBindingRecord {
  if let existing = pthread_getspecific(hostedAddressBindingKey) {
    return Unmanaged<HostedAddressBindingRecord>.fromOpaque(existing).takeUnretainedValue()
  }
  let record = HostedAddressBindingRecord()
  pthread_setspecific(hostedAddressBindingKey, Unmanaged.passRetained(record).toOpaque())
  return record
}

private func noteHostedAddressBinding(_ owner: HostedAddressQueue) {
  hostedAddressBindingRecord().owners[ObjectIdentifier(owner)] = owner
}

private func dropHostedAddressBinding(_ owner: HostedAddressQueue) {
  guard let existing = pthread_getspecific(hostedAddressBindingKey) else { return }
  Unmanaged<HostedAddressBindingRecord>.fromOpaque(existing).takeUnretainedValue()
    .owners[ObjectIdentifier(owner)] = nil
}

private func hostedAddressCurrentHostThreadKey() -> UInt64 {
  #if os(Linux)
    return UInt64(pthread_self())
  #else
    var identifier: UInt64 = 0
    pthread_threadid_np(nil, &identifier)
    return identifier
  #endif
}

extension HostedAddressQueue {
  /// Bind the calling host thread to `slot`. Binding the same thread to the
  /// same slot is idempotent. A thread may own only one sleeper slot of this
  /// table and a slot may have only one live owner; sharing either side would
  /// make exact sleep-ticket storage depend on caller discipline rather than
  /// machine state.
  @discardableResult
  public func bindCurrentThread(slot: Int) -> Bool {
    guard slot >= 0, slot < sleeperCount else { return false }
    let host = hostedAddressCurrentHostThreadKey()
    let state = slotState
    state.monitor.lock()
    if state.bindings[host] == slot {
      state.monitor.unlock()
      noteHostedAddressBinding(self)
      return true
    }
    guard state.bindings[host] == nil, !state.occupiedSlots.contains(slot)
    else {
      state.monitor.unlock()
      return false
    }
    state.bindings[host] = slot
    state.occupiedSlots.insert(slot)
    state.monitor.unlock()
    noteHostedAddressBinding(self)
    return true
  }

  /// Bind the calling host thread to the lowest free sleeper slot. Nil means
  /// the thread is already bound to another slot or every fixed sleeper slot
  /// has a live owner. An existing binding is returned unchanged.
  @discardableResult
  public func bindCurrentThread() -> Int? {
    let host = hostedAddressCurrentHostThreadKey()
    let state = slotState
    state.monitor.lock()
    if let slot = state.bindings[host] {
      state.monitor.unlock()
      return slot
    }
    guard let slot = (0..<sleeperCount).first(where: { !state.occupiedSlots.contains($0) })
    else {
      state.monitor.unlock()
      return nil
    }
    state.bindings[host] = slot
    state.occupiedSlots.insert(slot)
    state.monitor.unlock()
    noteHostedAddressBinding(self)
    return slot
  }

  /// Remove the calling host thread's sleeper-slot binding. False means the
  /// thread was not bound or is still inside one of this owner's current-thread
  /// blocking forms. Direct use of the exposed primitive is outside the
  /// convenience depth count exactly as direct fixed-slot use is outside an
  /// epoch binding's convenience-read count; its finish discipline remains the
  /// primitive contract documented by the owner.
  @discardableResult
  public func unbindCurrentThread() -> Bool {
    let host = hostedAddressCurrentHostThreadKey()
    let state = slotState
    state.monitor.lock()
    guard let slot = state.bindings[host], state.useDepths[slot] == 0 else {
      state.monitor.unlock()
      return false
    }
    state.bindings[host] = nil
    state.occupiedSlots.remove(slot)
    state.monitor.unlock()
    dropHostedAddressBinding(self)
    return true
  }

  /// Sleeper slot owned by the calling host thread, if one is bound.
  public func currentBoundSlot() -> Int? {
    let host = hostedAddressCurrentHostThreadKey()
    let state = slotState
    state.monitor.lock()
    defer { state.monitor.unlock() }
    return state.bindings[host]
  }

  private func beginSlotUse(_ slot: Int) {
    let state = slotState
    state.monitor.lock()
    state.useDepths[slot] += 1
    state.monitor.unlock()
  }

  private func endSlotUse(_ slot: Int) {
    let state = slotState
    state.monitor.lock()
    state.useDepths[slot] -= 1
    state.monitor.unlock()
  }

  /// Complete a physical-address wait through the calling thread's bound
  /// sleeper slot. Nil means the host thread owns no slot of this table. The
  /// machine's independent kernel-thread binding is unchanged: the sleeper
  /// slot chooses fixed queue storage, while the machine identity chooses
  /// which scheduler park consumes exact wake evidence.
  public func waitCurrentThreadBlocking<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    key: WaitAddress,
    width: UInt32,
    expected: UInt64,
    deadline: UInt64 = .max,
    owner: UInt64 = 0,
    machine: inout M,
    load: () -> UInt64?,
    now: () -> UInt64
  ) -> BlockingAddressWaitEnd? {
    guard let slot = currentBoundSlot() else { return nil }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    return queue.pointee.waitBlocking(
      pause: pause, slot: slot, key: key, width: width, expected: expected,
      deadline: deadline, owner: owner, machine: &machine, load: load, now: now)
  }

  /// Complete a synchronous-object wait through the calling thread's bound
  /// sleeper slot, preserving the primitive's frozen publication word exactly.
  /// Nil means the host thread owns no slot of this table.
  public func objectWaitCurrentThreadBlocking<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    key: WaitAddress,
    objectMask: UInt32,
    deadline: UInt64 = .max,
    machine: inout M,
    load: () -> UInt64?,
    now: () -> UInt64
  ) -> BlockingObjectWaitEnd? {
    guard let slot = currentBoundSlot() else { return nil }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    return queue.pointee.objectWaitBlocking(
      pause: pause, slot: slot, key: key, objectMask: objectMask,
      deadline: deadline, machine: &machine, load: load, now: now)
  }

  /// Complete a private sleep through the calling thread's bound sleeper
  /// slot. Nil means the host thread owns no slot of this table.
  public func sleepCurrentThreadBlocking<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    deadline: UInt64,
    machine: inout M,
    now: () -> UInt64
  ) -> BlockingSleepEnd? {
    guard let slot = currentBoundSlot() else { return nil }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    return queue.pointee.sleepBlocking(
      pause: pause, slot: slot, deadline: deadline, machine: &machine, now: now)
  }

  /// Complete one scoped private sleep through the calling thread's bound
  /// sleeper slot. The body runs once only after the monotonic deadline is
  /// the exact completion edge; cancellation, machine wake evidence, bad
  /// state, fault and invalid evidence run no body. `.unbound` touches no
  /// queue state and runs no body. Slot ownership is retained across
  /// scheduler resolution and the body, so the body cannot unbind the fixed
  /// storage whose admission evidence the scope consumed.
  public func withSleepCurrentThreadBlocking<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    deadline: UInt64,
    machine: inout M,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedSleepResult<R> {
    guard let slot = currentBoundSlot() else { return .unbound }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    switch try queue.pointee.withSleepBlocking(
      pause: pause, slot: slot, deadline: deadline, machine: &machine,
      now: now, body)
    {
    case .elapsed(let value): return .elapsed(value)
    case .cancelled: return .cancelled
    case .woken: return .woken
    case .badState: return .badState
    case .fault: return .fault
    case .invalid: return .invalid
    }
  }

  /// Complete one scoped physical-address wait through the calling thread's
  /// bound sleeper slot. The body runs once only after the exact wake edge
  /// wins and the primitive/scheduler ticket race is fully resolved. Timeout,
  /// cancellation, bad state, fault and invalid evidence run no body.
  /// `.unbound` performs neither the atomic pinned-word sample nor the body.
  public func withWaitCurrentThreadBlocking<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    key: WaitAddress,
    width: UInt32,
    expected: UInt64,
    deadline: UInt64 = .max,
    owner: UInt64 = 0,
    machine: inout M,
    load: () -> UInt64?,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedAddressWaitResult<R> {
    guard let slot = currentBoundSlot() else { return .unbound }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    switch try queue.pointee.withWaitBlocking(
      pause: pause, slot: slot, key: key, width: width, expected: expected,
      deadline: deadline, owner: owner, machine: &machine,
      load: load, now: now, body)
    {
    case .woken(let value): return .woken(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .badState: return .badState
    case .fault: return .fault
    case .invalid: return .invalid
    }
  }

  /// Complete one scoped synchronous-object wait through the calling thread's
  /// bound sleeper slot. The body receives the exact frozen publication word
  /// after ticket resolution; timeout, cancellation, admission failure,
  /// invalid input and missing frozen evidence run no body. `.unbound`
  /// performs neither the atomic object sample nor the body.
  public func withObjectWaitCurrentThreadBlocking<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    key: WaitAddress,
    objectMask: UInt32,
    deadline: UInt64 = .max,
    machine: inout M,
    load: () -> UInt64?,
    now: () -> UInt64,
    _ body: (UInt32) throws -> R
  ) rethrows -> HostedBlockingScopedObjectWaitResult<R> {
    guard let slot = currentBoundSlot() else { return .unbound }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    switch try queue.pointee.withObjectWaitBlocking(
      pause: pause, slot: slot, key: key, objectMask: objectMask,
      deadline: deadline, machine: &machine, load: load, now: now, body)
    {
    case .signaled(let value, signals: let signals):
      return .signaled(value, signals: signals)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .badState: return .badState
    case .fault: return .fault
    case .invalid: return .invalid
    case .missingWakeEvidence: return .missingWakeEvidence
    }
  }

  /// Interrupt-safe physical-address wait through the calling thread's bound
  /// sleeper slot. Masking and restoration remain inside the primitive's exact
  /// admission and post-park resolution intervals; they are not broadened into
  /// host bookkeeping or the scheduler park itself. Nil means no slot is bound.
  public func waitCurrentThreadBlockingInterrupts<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    key: WaitAddress,
    width: UInt32,
    expected: UInt64,
    deadline: UInt64 = .max,
    owner: UInt64 = 0,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    load: () -> UInt64?,
    now: () -> UInt64
  ) -> BlockingAddressWaitEnd? {
    guard let slot = currentBoundSlot() else { return nil }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    return queue.pointee.waitBlockingInterrupts(
      pause: pause, slot: slot, key: key, width: width, expected: expected,
      deadline: deadline, owner: owner, machine: &machine, mask: mask,
      restore: restore, load: load, now: now)
  }

  /// Interrupt-safe synchronous-object wait through the calling thread's
  /// bound sleeper slot, preserving the frozen publication word exactly. Nil
  /// means no slot is bound.
  public func objectWaitCurrentThreadBlockingInterrupts<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    key: WaitAddress,
    objectMask: UInt32,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    load: () -> UInt64?,
    now: () -> UInt64
  ) -> BlockingObjectWaitEnd? {
    guard let slot = currentBoundSlot() else { return nil }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    return queue.pointee.objectWaitBlockingInterrupts(
      pause: pause, slot: slot, key: key, objectMask: objectMask,
      deadline: deadline, machine: &machine, mask: mask, restore: restore,
      load: load, now: now)
  }

  /// Interrupt-safe scoped physical-address wait through the calling
  /// thread's bound sleeper slot. Primitive admission and cancellation
  /// resolution keep the exact mask/restore pairing; host parking and the
  /// body remain outside the architecture mask. `.unbound` masks nothing,
  /// samples nothing and runs no body.
  public func withWaitCurrentThreadBlockingInterrupts<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    key: WaitAddress,
    width: UInt32,
    expected: UInt64,
    deadline: UInt64 = .max,
    owner: UInt64 = 0,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    load: () -> UInt64?,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedAddressWaitResult<R> {
    guard let slot = currentBoundSlot() else { return .unbound }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    switch try queue.pointee.withWaitBlockingInterrupts(
      pause: pause, slot: slot, key: key, width: width, expected: expected,
      deadline: deadline, owner: owner, machine: &machine,
      mask: mask, restore: restore, load: load, now: now, body)
    {
    case .woken(let value): return .woken(value)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .badState: return .badState
    case .fault: return .fault
    case .invalid: return .invalid
    }
  }

  /// Interrupt-safe scoped synchronous-object wait through the calling
  /// thread's bound sleeper slot. The exact frozen word reaches the body only
  /// after masked primitive resolution; host parking and the body remain
  /// outside the mask. `.unbound` masks nothing, samples nothing and runs no
  /// body.
  public func withObjectWaitCurrentThreadBlockingInterrupts<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    key: WaitAddress,
    objectMask: UInt32,
    deadline: UInt64 = .max,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    load: () -> UInt64?,
    now: () -> UInt64,
    _ body: (UInt32) throws -> R
  ) rethrows -> HostedBlockingScopedObjectWaitResult<R> {
    guard let slot = currentBoundSlot() else { return .unbound }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    switch try queue.pointee.withObjectWaitBlockingInterrupts(
      pause: pause, slot: slot, key: key, objectMask: objectMask,
      deadline: deadline, machine: &machine,
      mask: mask, restore: restore, load: load, now: now, body)
    {
    case .signaled(let value, signals: let signals):
      return .signaled(value, signals: signals)
    case .timeout: return .timeout
    case .cancelled: return .cancelled
    case .badState: return .badState
    case .fault: return .fault
    case .invalid: return .invalid
    case .missingWakeEvidence: return .missingWakeEvidence
    }
  }

  /// Interrupt-safe private sleep through the calling thread's bound sleeper
  /// slot. Nil means no slot is bound.
  public func sleepCurrentThreadBlockingInterrupts<M: AddressBlockingMachine>(
    pause: () -> Void = {},
    deadline: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64
  ) -> BlockingSleepEnd? {
    guard let slot = currentBoundSlot() else { return nil }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    return queue.pointee.sleepBlockingInterrupts(
      pause: pause, slot: slot, deadline: deadline, machine: &machine,
      mask: mask, restore: restore, now: now)
  }

  /// Interrupt-safe scoped private sleep through the calling thread's bound
  /// sleeper slot. Primitive admission and cancellation resolution keep the
  /// exact mask/restore pairing; host parking and the body remain outside
  /// the architecture mask. `.unbound` masks nothing, touches no queue state
  /// and runs no body.
  public func withSleepCurrentThreadBlockingInterrupts<M: AddressBlockingMachine, R: ~Copyable>(
    pause: () -> Void = {},
    deadline: UInt64,
    machine: inout M,
    mask: () -> UInt64,
    restore: (UInt64) -> Void,
    now: () -> UInt64,
    _ body: () throws -> R
  ) rethrows -> HostedBlockingScopedSleepResult<R> {
    guard let slot = currentBoundSlot() else { return .unbound }
    beginSlotUse(slot)
    defer { endSlotUse(slot) }
    switch try queue.pointee.withSleepBlockingInterrupts(
      pause: pause, slot: slot, deadline: deadline, machine: &machine,
      mask: mask, restore: restore, now: now, body)
    {
    case .elapsed(let value): return .elapsed(value)
    case .cancelled: return .cancelled
    case .woken: return .woken
    case .badState: return .badState
    case .fault: return .fault
    case .invalid: return .invalid
    }
  }
}
