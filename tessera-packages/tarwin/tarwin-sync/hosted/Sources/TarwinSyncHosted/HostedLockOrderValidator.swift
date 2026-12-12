#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

import Synchronization
import TarwinSync
import TarwinSyncAdvanced

/// One serialized lock-order cycle report retained by the hosted validator.
///
/// `order` is the validator-local publication sequence. `context` is the
/// dense validator context of the thread whose acquisition was refused;
/// `held` and `acquiring` are the exact classes supplied by
/// `LockOrderDebug`'s fatal-report boundary. A report is diagnostic evidence
/// only: after `LockOrderDebug` invokes it the primitive traps before the
/// forbidden critical section, so correct hosted tests normally construct
/// cycle evidence by entering the validator directly rather than by taking a
/// cyclic lock in-process.
public struct HostedLockOrderCycleReport: Equatable, Sendable {
  public let order: UInt64
  public let context: Int
  public let held: Int
  public let acquiring: Int

  public init(order: UInt64, context: Int, held: Int, acquiring: Int) {
    self.order = order
    self.context = context
    self.held = held
    self.acquiring = acquiring
  }
}


/// Hosted reconstruction of one refused cycle edge through the recorded
/// lock-order graph. The path starts with the held class, continues with the
/// refused acquiring class, follows recorded edges, and ends with the held
/// class again.
public enum HostedLockOrderCycleWitness: Equatable, Sendable {
  case witness(path: [UInt16])
  case noRecordedPath
  case invalid
  case insufficientStorage
}

/// Hosted longest-chain analysis of the recorded lock-order graph. `path` is
/// one longest chain in outer-to-inner acquisition order when one was found.
public enum HostedLockOrderDepthAnalysis: Equatable, Sendable {
  case acyclic(report: LockOrderDepthReport, path: [UInt16])
  case cyclic(unprocessedClasses: Int)
  case invalid
  case insufficientStorage
}

/// Hosted live-depth audit at a stopped checkpoint, including every dense
/// context's exact held depth in context order.
public struct HostedLockOrderLiveDepth: Equatable, Sendable {
  public let report: LockOrderLiveDepthReport
  public let depths: [UInt16]

  public init(report: LockOrderLiveDepthReport, depths: [UInt16]) {
    self.report = report
    self.depths = depths
  }
}

/// The host thread's dense lock-order context is carried in thread-local
/// storage as one generation-tagged word. The high 48 bits are the active
/// installation generation and the low 16 bits are context + 1. Zero is absent,
/// so an unbound thread is not silently context zero; a stale generation is
/// not silently adopted by a replacement validator after an earlier close.
private let hostedLockOrderContextKey: pthread_key_t = {
  var key = pthread_key_t()
  let result = pthread_key_create(&key, nil)
  precondition(result == 0, "hosted lock-order context key")
  return key
}()

/// Binding ownership of one host thread. The record keeps every hosted
/// lock-order validator it is bound to alive until unbind or normal thread
/// exit. Its destructor is exact execution-context lifecycle evidence: POSIX
/// may reuse a dead thread's numeric identifier, and a successor must not
/// inherit a dense validation context whose held stack belongs to the dead
/// thread. A context that still holds a class cannot be recycled even at
/// thread exit; in that case `unbindCurrentThread` remains false and the
/// validator preserves the fail-closed held-depth evidence.
private final class HostedLockOrderBindingRecord {
  var owners: [ObjectIdentifier: HostedLockOrderValidator] = [:]
}

private let hostedLockOrderBindingKey: pthread_key_t = {
  var key = pthread_key_t()
  #if canImport(Darwin)
    let result = pthread_key_create(&key) { raw in
      let record = Unmanaged<HostedLockOrderBindingRecord>.fromOpaque(raw).takeRetainedValue()
      for owner in Array(record.owners.values) {
        _ = owner.unbindCurrentThread()
      }
    }
  #else
    let result = pthread_key_create(&key) { raw in
      if let raw {
        let record = Unmanaged<HostedLockOrderBindingRecord>.fromOpaque(raw).takeRetainedValue()
        for owner in Array(record.owners.values) {
          _ = owner.unbindCurrentThread()
        }
      }
    }
  #endif
  precondition(result == 0, "hosted lock-order binding key")
  return key
}()

private func hostedLockOrderBindingRecord() -> HostedLockOrderBindingRecord {
  if let existing = pthread_getspecific(hostedLockOrderBindingKey) {
    return Unmanaged<HostedLockOrderBindingRecord>.fromOpaque(existing).takeUnretainedValue()
  }
  let record = HostedLockOrderBindingRecord()
  pthread_setspecific(hostedLockOrderBindingKey, Unmanaged.passRetained(record).toOpaque())
  return record
}

private func noteHostedLockOrderBinding(_ owner: HostedLockOrderValidator) {
  hostedLockOrderBindingRecord().owners[ObjectIdentifier(owner)] = owner
}

private func dropHostedLockOrderBinding(_ owner: HostedLockOrderValidator) {
  guard let existing = pthread_getspecific(hostedLockOrderBindingKey) else { return }
  Unmanaged<HostedLockOrderBindingRecord>.fromOpaque(existing).takeUnretainedValue()
    .owners[ObjectIdentifier(owner)] = nil
}

private let hostedLockOrderActiveGeneration = Atomic<UInt64>(0)

private func hostedLockOrderStoredContext() -> Int {
  let raw = pthread_getspecific(hostedLockOrderContextKey)
  let word = UInt64(UInt(bitPattern: raw))
  let generation = hostedLockOrderActiveGeneration.load(ordering: .acquiring)
  guard generation != 0, word >> 16 == generation else { return -1 }
  return Int(word & 0xffff) - 1
}

private func hostedLockOrderContext() -> Int {
  hostedLockOrderStoredContext()
}

private func hostedLockOrderSetContext(generation: UInt64, context: Int) {
  pthread_setspecific(
    hostedLockOrderContextKey,
    UnsafeRawPointer(bitPattern: Int((generation << 16) | UInt64(context + 1))))
}

/// Clear exactly one generation-tagged binding word. A closed installation's
/// stale binding may be unbound after a replacement has bound the same host
/// thread; unconditional clearing would erase the replacement's live context
/// even though its dense stack remains owned by that thread.
private func hostedLockOrderClearContext(generation: UInt64, context: Int) {
  let raw = pthread_getspecific(hostedLockOrderContextKey)
  let expected = (generation << 16) | UInt64(context + 1)
  guard UInt64(UInt(bitPattern: raw)) == expected else { return }
  pthread_setspecific(hostedLockOrderContextKey, nil)
}

private func hostedLockOrderReport(held: Int, acquiring: Int) {
  HostedLockOrderRegistry.shared.record(
    context: hostedLockOrderStoredContext(), held: held, acquiring: acquiring)
}

/// Process-wide routing for the C callbacks `LockOrderDebug.install`
/// requires. The active instance is weak: a report copies it into a strong
/// local while the registry mutex is held, so object teardown cannot leave a
/// callback with dangling storage. Closing uninstalls the kernel validation
/// hooks before unregistering, and the kernel contract already requires that
/// no classed lock is being taken or held during uninstall.
private final class HostedLockOrderRegistry: @unchecked Sendable {
  static let shared = HostedLockOrderRegistry()

  private let mutex: UnsafeMutablePointer<pthread_mutex_t>
  private weak var active: HostedLockOrderValidator?
  private var nextGeneration: UInt64 = 0

  private init() {
    mutex = .allocate(capacity: 1)
    mutex.initialize(to: pthread_mutex_t())
    let result = pthread_mutex_init(mutex, nil)
    precondition(result == 0, "hosted lock-order registry mutex")
  }

  private func lock() { pthread_mutex_lock(mutex) }
  private func unlock() { pthread_mutex_unlock(mutex) }

  func activate(_ validator: HostedLockOrderValidator) -> UInt64? {
    lock()
    defer { unlock() }
    guard active == nil else { return nil }
    nextGeneration = (nextGeneration &+ 1) & 0xffff_ffff_ffff
    if nextGeneration == 0 { nextGeneration = 1 }
    active = validator
    hostedLockOrderActiveGeneration.store(nextGeneration, ordering: .releasing)
    return nextGeneration
  }

  func deactivate(_ validator: HostedLockOrderValidator) {
    lock()
    if active === validator {
      active = nil
      hostedLockOrderActiveGeneration.store(0, ordering: .releasing)
    }
    unlock()
  }

  func record(context: Int, held: Int, acquiring: Int) {
    lock()
    let validator = active
    unlock()
    validator?.recordCycle(context: context, held: held, acquiring: acquiring)
  }
}

/// Serializer for binding and diagnostic-ring mutation. It is deliberately
/// separate from the registry mutex, so a report can copy the active object
/// and then publish without creating a lock-order dependency through the
/// hosted diagnostic machinery itself.
private final class HostedLockOrderMutex: @unchecked Sendable {
  private let mutex: UnsafeMutablePointer<pthread_mutex_t>

  init() {
    mutex = .allocate(capacity: 1)
    mutex.initialize(to: pthread_mutex_t())
    let result = pthread_mutex_init(mutex, nil)
    precondition(result == 0, "hosted lock-order mutex")
  }

  deinit {
    pthread_mutex_destroy(mutex)
    mutex.deallocate()
  }

  func lock() { pthread_mutex_lock(mutex) }
  func unlock() { pthread_mutex_unlock(mutex) }
}

/// Hosted debug-image lock-order validation.
///
/// `LockOrderValidator` is kernel-shaped fixed storage and `LockOrderDebug`
/// expects a dense context number for every thread or interrupt level. The
/// hosted machine needs the same exact graph and refusal behavior, but it
/// must additionally translate real host threads and their kernel-thread
/// identities into those dense contexts without making every composition
/// duplicate pthread key and pinned-storage plumbing. This type is that
/// composition boundary.
///
/// Construction allocates the complete validator matrix, search scratch,
/// context depths and held stacks, pins them for the object's life and
/// installs the primitive validator in `LockOrderDebug`. Only one hosted
/// validator may be active in a process because the kernel validation hook
/// itself is process-wide; construction fails rather than replacing an
/// active installation. `close` (or destruction) uninstalls it. As with the
/// kernel form, no classed lock may be held or in flight across close.
///
/// A host thread must call `bindCurrentThread` before taking classed locks.
/// The first binding of a nonzero kernel-thread identifier consumes one dense
/// validator context and stores it in fast thread-local storage. Acquisition
/// itself therefore needs no host mutex, dictionary lookup or allocation:
/// the installed context callback is one pthread key read. Unbinding reuses
/// the dense context only after that context's held depth is zero. Two live
/// host threads cannot bind the same kernel thread, and one host thread
/// cannot bind two identities at once, because either would make validation
/// evidence non-exact.
///
/// An installation constructed with the optional interrupt mask/restore pair
/// forwards that exact architecture contract to `LockOrderDebug`: cold
/// first-edge graph insertion masks before validator-gate admission while the
/// outermost and recorded-edge validation fast paths remain unmasked. The
/// hooks are process-wide validation installation state, not per-thread host
/// blocking machinery, and are withdrawn with close exactly as the primitive
/// installation is.
///
/// Fatal cycle publications are retained in a fixed oldest-overwritten ring.
/// This does not weaken the kernel contract: the report remains a pre-trap
/// diagnostic, and in-process tests should exercise nonfatal refusals through
/// `withValidator` rather than causing a classed lock to trap. Diagnostic
/// witness, longest-chain and live-depth conveniences allocate their scratch
/// away from acquisition and forward exactly to the advanced iterative
/// fixed-storage analyses.
public final class HostedLockOrderValidator: @unchecked Sendable {
  private let edges: UnsafeMutableBufferPointer<LockOrderEdge>
  private let search: UnsafeMutableBufferPointer<UInt16>
  private let depths: UnsafeMutableBufferPointer<UInt16>
  private let stacks: UnsafeMutableBufferPointer<UInt16>
  private let validatorStorage: UnsafeMutablePointer<LockOrderValidator>
  private let mutex = HostedLockOrderMutex()

  private var hostBindings: [UInt64: (thread: UInt64, context: Int)] = [:]
  private var kernelThreads: [UInt64: Int] = [:]
  private var freeContexts: [Int]
  private var generation: UInt64 = 0
  private var reportStorage: [HostedLockOrderCycleReport?]
  private var reportHead = 0
  private var reportLength = 0
  private var overwrittenReports = 0
  private var nextReportOrder: UInt64 = 0
  private var installed = false
  private var closed = false

  private static func currentHostThreadKey() -> UInt64 {
    #if os(Linux)
      return UInt64(pthread_self())
    #else
      var identifier: UInt64 = 0
      pthread_threadid_np(nil, &identifier)
      return identifier
    #endif
  }

  /// Allocate, pin and install one hosted validator. `classCount`,
  /// `contextCount` and `depthLimit` have the same meanings as the kernel
  /// validator's dimensions. `reportCapacity` bounds the retained fatal-cycle
  /// diagnostic ring independently of validation capacity. Supplying both
  /// interrupt hooks installs the architecture-masked validation contract;
  /// supplying neither keeps the original unmasked contract. A half pair is
  /// refused because validation could otherwise mask without an exact restore
  /// or restore a token it never acquired.
  public init?(
    classCount: Int = 64,
    contextCount: Int = 256,
    depthLimit: Int = 16,
    reportCapacity: Int = 128,
    interruptMask: (@convention(c) () -> UInt64)? = nil,
    interruptRestore: (@convention(c) (_ token: UInt64) -> Void)? = nil
  ) {
    guard (interruptMask == nil) == (interruptRestore == nil) else { return nil }
    guard classCount > 0, classCount <= Int(UInt16.max),
      contextCount > 0, contextCount <= Int(UInt16.max),
      depthLimit > 0, reportCapacity > 0
    else { return nil }
    let edgeProduct = classCount.multipliedReportingOverflow(by: classCount)
    let stackProduct = contextCount.multipliedReportingOverflow(by: depthLimit)
    let searchProduct = classCount.multipliedReportingOverflow(by: 2)
    guard !edgeProduct.overflow, !stackProduct.overflow, !searchProduct.overflow else {
      return nil
    }

    let edgeStorage = UnsafeMutableBufferPointer<LockOrderEdge>.allocate(
      capacity: edgeProduct.partialValue)
    for index in edgeStorage.indices {
      edgeStorage.initializeElement(at: index, to: LockOrderEdge())
    }
    let searchStorage = UnsafeMutableBufferPointer<UInt16>.allocate(
      capacity: searchProduct.partialValue)
    searchStorage.initialize(repeating: 0)
    let depthStorage = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: contextCount)
    depthStorage.initialize(repeating: 0)
    let stackStorage = UnsafeMutableBufferPointer<UInt16>.allocate(
      capacity: stackProduct.partialValue)
    stackStorage.initialize(repeating: 0)

    let storage = UnsafeMutablePointer<LockOrderValidator>.allocate(capacity: 1)
    guard let validator = LockOrderValidator(
      edges: edgeStorage,
      search: searchStorage,
      depths: depthStorage,
      stacks: stackStorage,
      classCount: classCount,
      contextCount: contextCount,
      depthLimit: depthLimit)
    else {
      edgeStorage.deallocate()
      searchStorage.deallocate()
      depthStorage.deallocate()
      stackStorage.deallocate()
      storage.deallocate()
      return nil
    }
    storage.initialize(to: validator)

    edges = edgeStorage
    search = searchStorage
    depths = depthStorage
    stacks = stackStorage
    validatorStorage = storage
    freeContexts = Array((0..<contextCount).reversed())
    reportStorage = Array(repeating: nil, count: reportCapacity)

    // After every stored property is initialized a failed failable
    // initializer still destroys the object, so activation failure must not
    // manually release this storage here: `deinit` is exactly the cleanup
    // path. `installed` remains false there, preventing that destruction from
    // uninstalling the independent validator that caused activation to fail.
    guard let activeGeneration = HostedLockOrderRegistry.shared.activate(self) else {
      return nil
    }
    generation = activeGeneration
    if let interruptMask, let interruptRestore {
      LockOrderDebug.install(
        UnsafePointer(storage),
        context: hostedLockOrderContext,
        report: hostedLockOrderReport,
        mask: interruptMask,
        restore: interruptRestore)
    } else {
      LockOrderDebug.install(
        UnsafePointer(storage),
        context: hostedLockOrderContext,
        report: hostedLockOrderReport)
    }
    installed = true
  }

  deinit {
    close()
    validatorStorage.deinitialize(count: 1)
    validatorStorage.deallocate()
    edges.deallocate()
    search.deallocate()
    depths.deallocate()
    stacks.deallocate()
  }

  /// Stop installing this validator in newly entered classed locks. The
  /// caller must ensure no classed lock is held or being acquired, exactly as
  /// `LockOrderDebug.uninstall` requires. Repeated close is a successful
  /// no-op. The storage remains valid for inspection until object teardown.
  public func close() {
    mutex.lock()
    let wasClosed = closed
    closed = true
    mutex.unlock()
    guard !wasClosed, installed else { return }
    LockOrderDebug.uninstall()
    HostedLockOrderRegistry.shared.deactivate(self)
  }

  /// Whether close has removed this object as the process's hosted
  /// installation. Existing acquired-lock validation data remains inspectable
  /// through `withValidator`; new binding is refused.
  public var isClosed: Bool {
    mutex.lock()
    defer { mutex.unlock() }
    return closed
  }

  /// Bind the calling host thread to the nonzero kernel-thread identity whose
  /// lock ordering it executes. The first successful binding returns the
  /// lowest free dense context. Rebinding the same identity on the same host
  /// thread is a successful no-op. Binding ownership is the host thread's
  /// lifetime: normal thread exit attempts the same unbind through the
  /// pthread-thread-local destructor so numeric host-thread reuse cannot
  /// inherit the dead execution context. False means the thread or identity is
  /// already bound, the identity is zero, every validator context is live, or
  /// the validator is closed.
  @discardableResult
  public func bindCurrentThread(_ thread: UInt64) -> Bool {
    let host = Self.currentHostThreadKey()
    mutex.lock()
    defer { mutex.unlock() }
    guard !closed else { return false }
    if let existing = hostBindings[host] {
      return existing.thread == thread
    }
    guard thread != 0, kernelThreads[thread] == nil,
      let context = freeContexts.min(),
      let freeIndex = freeContexts.firstIndex(of: context)
    else { return false }
    freeContexts.remove(at: freeIndex)
    hostBindings[host] = (thread: thread, context: context)
    kernelThreads[thread] = context
    noteHostedLockOrderBinding(self)
    hostedLockOrderSetContext(generation: generation, context: context)
    return true
  }

  /// Remove the calling host thread's binding. The dense context becomes
  /// reusable only when it holds no lock class; false leaves every binding
  /// and validator stack unchanged. The pthread-exit destructor uses this
  /// same operation, so a thread that ends inside a classed critical section
  /// never has that impossible ownership silently erased or recycled.
  @discardableResult
  public func unbindCurrentThread() -> Bool {
    let host = Self.currentHostThreadKey()
    mutex.lock()
    defer { mutex.unlock() }
    guard let binding = hostBindings[host] else { return false }
    guard validatorStorage.pointee.heldDepth(context: binding.context) == 0 else {
      return false
    }
    hostBindings[host] = nil
    kernelThreads[binding.thread] = nil
    freeContexts.append(binding.context)
    // Binding selection scans for the minimum, so this list need not stay
    // ordered; appending preserves exact reuse without making unbinding O(n).
    hostedLockOrderClearContext(generation: generation, context: binding.context)
    dropHostedLockOrderBinding(self)
    return true
  }

  /// The dense validator context bound to the calling host thread, if any.
  /// This is a fast thread-local sample and does not serialize with bind or
  /// unbind operations on other host threads.
  public func currentContext() -> Int? {
    let context = hostedLockOrderStoredContext()
    return context >= 0 ? context : nil
  }

  /// The kernel-thread identity bound to the calling host thread.
  public func currentBoundThread() -> UInt64? {
    let host = Self.currentHostThreadKey()
    mutex.lock()
    defer { mutex.unlock() }
    return hostBindings[host]?.thread
  }

  /// Dense context currently assigned to a kernel-thread identity.
  public func context(forKernelThread thread: UInt64) -> Int? {
    mutex.lock()
    defer { mutex.unlock() }
    return kernelThreads[thread]
  }

  /// Exact number of dense contexts currently bound to live host threads.
  public var boundContextCount: Int {
    mutex.lock()
    defer { mutex.unlock() }
    return kernelThreads.count
  }

  /// Access the pinned kernel validator for depth analysis, witness
  /// reconstruction or diagnostic inspection. The object keeps the storage
  /// pinned across the callback. This is not a license to enter or leave
  /// arbitrary contexts by hand: hosted validation evidence is exact only
  /// when classed lock primitives perform those mutations through
  /// `LockOrderDebug` for their bound threads.
  public func withValidator<R>(
    _ body: (borrowing LockOrderValidator) throws -> R
  ) rethrows -> R {
    try body(validatorStorage.pointee)
  }


  /// Reconstruct the shortest recorded witness for a hypothetical or
  /// fatal refusal of `acquiring` while `held` is innermost. Unlike the
  /// kernel-shaped analysis this hosted convenience allocates its scratch and
  /// path storage; it is diagnostic work, never part of lock acquisition.
  /// Inspect at a stopped checkpoint when an exact stable graph is required.
  public func witnessCycle(held: Int, acquiring: Int) -> HostedLockOrderCycleWitness {
    withValidator { validator in
      var scratch = Array(repeating: UInt16(0), count: 3 * validator.classCount)
      var path = Array(repeating: UInt16(0), count: validator.classCount + 1)
      let result = scratch.withUnsafeMutableBufferPointer { scratchBuffer in
        path.withUnsafeMutableBufferPointer { pathBuffer in
          LockOrderDepth.witnessCycle(
            validator: validator, held: held, acquiring: acquiring,
            scratch: scratchBuffer, path: pathBuffer)
        }
      }
      switch result {
      case .witness(let nodes):
        return .witness(path: Array(path.prefix(nodes)))
      case .noRecordedPath:
        return .noRecordedPath
      case .invalid:
        return .invalid
      case .insufficientStorage:
        return .insufficientStorage
      }
    }
  }

  /// Analyze the longest acquisition chain implied by the monotonic recorded
  /// class graph. The hosted convenience supplies exactly the fixed scratch
  /// and path storage required by the kernel-shaped iterative analysis.
  public func depthAnalysis() -> HostedLockOrderDepthAnalysis {
    withValidator { validator in
      var scratch = Array(repeating: UInt32(0), count: 4 * validator.classCount)
      var path = Array(repeating: UInt16(0), count: validator.classCount)
      let result = scratch.withUnsafeMutableBufferPointer { scratchBuffer in
        path.withUnsafeMutableBufferPointer { pathBuffer in
          LockOrderDepth.analyze(
            validator: validator, scratch: scratchBuffer, path: pathBuffer)
        }
      }
      switch result {
      case .acyclic(let report):
        return .acyclic(report: report, path: Array(path.prefix(report.chainPathNodes)))
      case .cyclic(let unprocessedClasses):
        return .cyclic(unprocessedClasses: unprocessedClasses)
      case .invalid:
        return .invalid
      case .insufficientStorage:
        return .insufficientStorage
      }
    }
  }

  /// Scan every context's live held depth at a stopped hosted checkpoint.
  /// The returned depths are in dense-context order. This shares the advanced
  /// audit's synchronization contract: scanning live contexts while their
  /// threads enter or leave classed locks would race the deliberately unowned
  /// per-context validator stacks, so callers must first stop or join them.
  public func liveDepthAudit() -> HostedLockOrderLiveDepth? {
    withValidator { validator in
      var depths = Array(repeating: UInt16(0), count: validator.contextCount)
      let result = depths.withUnsafeMutableBufferPointer { buffer in
        LockOrderDepth.auditHeldDepths(validator: validator, depths: buffer)
      }
      guard case .report(let report) = result else { return nil }
      return HostedLockOrderLiveDepth(report: report, depths: depths)
    }
  }

  fileprivate func recordCycle(context: Int, held: Int, acquiring: Int) {
    mutex.lock()
    nextReportOrder &+= 1
    let report = HostedLockOrderCycleReport(
      order: nextReportOrder, context: context, held: held, acquiring: acquiring)
    if reportLength < reportStorage.count {
      let index = (reportHead + reportLength) % reportStorage.count
      reportStorage[index] = report
      reportLength += 1
    } else {
      reportStorage[reportHead] = report
      reportHead = (reportHead + 1) % reportStorage.count
      overwrittenReports += 1
    }
    mutex.unlock()
  }

  /// Oldest-first retained fatal-cycle publications.
  public func cycleReports() -> [HostedLockOrderCycleReport] {
    mutex.lock()
    defer { mutex.unlock() }
    var result: [HostedLockOrderCycleReport] = []
    result.reserveCapacity(reportLength)
    for offset in 0..<reportLength {
      let index = (reportHead + offset) % reportStorage.count
      if let report = reportStorage[index] { result.append(report) }
    }
    return result
  }

  /// Reports overwritten because the fixed diagnostic ring filled.
  public var droppedCycleReportCount: Int {
    mutex.lock()
    defer { mutex.unlock() }
    return overwrittenReports
  }

  /// Drop retained reports without changing validation or thread bindings.
  public func clearCycleReports() {
    mutex.lock()
    for index in reportStorage.indices { reportStorage[index] = nil }
    reportHead = 0
    reportLength = 0
    overwrittenReports = 0
    nextReportOrder = 0
    mutex.unlock()
  }
}
