import TarwinSched
import TarwinTime

/// A hosted boot-owned fixed CPU-accounting binding.
///
/// The scheduler dispatch adapter needs exact thread-to-clock lookup on every
/// context switch. Scanning the machine's maximum thread population there
/// would make preemption-off cost depend on object population, so the binding
/// is the fixed exact-match directory of section 17.1. This composition pins
/// that directory's slots, hash index and noncopyable value in one object
/// graph. The thread and process clocks themselves remain kernel objects:
/// they are registered by pinned pointer when the object graph creates them
/// and unregistered only after their final accounting run has closed.
///
/// Construction is boot-time allocation. Dispatch-path begin and end perform
/// no allocation or copy of the directory. The composition deliberately adds
/// no synchronization domain of its own: registration, unregistration, begin
/// and end are one mutable state machine and must run in the serialization
/// that covers scheduler dispatch accounting, or in a stronger machine
/// composition critical section that excludes it. Boot-time registration
/// before any CPU can dispatch needs no further exclusion because no concurrent
/// accounting operation exists yet.
public final class HostedKernelCPUAccountingComposition: @unchecked Sendable {
  /// Thread bindings the pinned directory can hold.
  public let slotCapacity: Int
  /// Power-of-two buckets in the pinned exact-match index.
  public let bucketCount: Int

  private let slots: UnsafeMutableBufferPointer<CPUAccountingBindingSlot>
  private let buckets: UnsafeMutableBufferPointer<Int>
  private let bindingStorage: UnsafeMutablePointer<FixedCPUAccountingBinding>

  private init(
    slotCapacity: Int, bucketCount: Int,
    slots: UnsafeMutableBufferPointer<CPUAccountingBindingSlot>,
    buckets: UnsafeMutableBufferPointer<Int>,
    bindingStorage: UnsafeMutablePointer<FixedCPUAccountingBinding>
  ) {
    self.slotCapacity = slotCapacity
    self.bucketCount = bucketCount
    self.slots = slots
    self.buckets = buckets
    self.bindingStorage = bindingStorage
  }

  /// Pin one fixed accounting directory. Nil when `slotCapacity` is zero or
  /// its power-of-two index geometry cannot be represented. The index is the
  /// smallest power of two at least the slot count, so insertion and lookup
  /// never degrade into the population scan the dispatch path must not take.
  public static func pin(slotCapacity: Int) -> HostedKernelCPUAccountingComposition? {
    guard slotCapacity > 0 else { return nil }
    var bucketCount = 1
    while bucketCount < slotCapacity {
      guard bucketCount <= Int.max / 2 else { return nil }
      bucketCount <<= 1
    }

    let slots = UnsafeMutableBufferPointer<CPUAccountingBindingSlot>.allocate(
      capacity: slotCapacity)
    slots.initialize(repeating: CPUAccountingBindingSlot())
    let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: bucketCount)
    buckets.initialize(repeating: -1)
    let bindingStorage = UnsafeMutablePointer<FixedCPUAccountingBinding>.allocate(capacity: 1)
    var bindingInitialized = false
    var complete = false
    defer {
      if !complete {
        if bindingInitialized { bindingStorage.deinitialize(count: 1) }
        bindingStorage.deallocate()
        buckets.deinitialize()
        buckets.deallocate()
        slots.deinitialize()
        slots.deallocate()
      }
    }

    let binding = unsafe FixedCPUAccountingBinding(storage: slots, index: buckets)
    bindingStorage.initialize(to: binding)
    bindingInitialized = true
    complete = true
    return HostedKernelCPUAccountingComposition(
      slotCapacity: slotCapacity, bucketCount: bucketCount,
      slots: slots, buckets: buckets, bindingStorage: bindingStorage)
  }

  /// Invoke one serialized operation on the pinned directory. The closure is
  /// non-escaping and must not re-enter the composition. Registration and
  /// unregistration are object-owner operations and begin and end are scheduler
  /// operations, but the directory they mutate is one state machine: the caller
  /// uses the same serialization for both sides exactly as it would use a
  /// `FixedCPUAccountingBinding` stored directly in the kernel object graph.
  // Invariant: the directory value is noncopyable and remains pinned here;
  // only the duration of `body` receives mutable access to it.
  public func withBinding<Result>(
    _ body: (inout FixedCPUAccountingBinding) throws -> Result
  ) rethrows -> Result {
    try body(&bindingStorage.pointee)
  }

  /// Register one thread's caller-pinned clocks. The caller vouches that both
  /// clock objects remain pinned and exclusively owned by the kernel object
  /// graph until `unbind(thread:)` succeeds. False is exact refusal evidence:
  /// wrong visible clock identities, a duplicate thread, malformed geometry or
  /// a full fixed table never become a partial binding.
  @_semantics("tarwin.context.any")
  @unsafe @discardableResult
  public func bind(
    thread: UInt64, process: UInt64,
    threadClock: UnsafeMutablePointer<ThreadCPUTime>,
    processClock: UnsafeMutablePointer<ProcessCPUTime>
  ) -> Bool {
    withBinding { binding in
      unsafe binding.bind(
        thread: thread, process: process,
        threadClock: threadClock, processClock: processClock)
    }
  }

  /// Remove one inactive binding after the object graph has finished the
  /// thread's final accounting run. An open run refuses removal, so pinned
  /// clock storage can never be reused under a live accounting token.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func unbind(thread: UInt64) -> Bool {
    withBinding { $0.unbind(thread: thread) }
  }

  /// Whether one thread currently has a live binding, for composition audit.
  @_semantics("tarwin.context.any")
  public func isBound(thread: UInt64) -> Bool {
    withBinding { $0.isBound(thread) }
  }

  /// Live registrations in the fixed directory, for composition audit.
  @_semantics("tarwin.context.any")
  public var liveCount: Int {
    withBinding { $0.liveCount }
  }

  deinit {
    bindingStorage.deinitialize(count: 1)
    bindingStorage.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
    slots.deinitialize()
    slots.deallocate()
  }
}

/// A hosted kernel owner that pins the fixed CPU-accounting composition as
/// part of boot. Supplying the composition installs the scheduler platform's
/// exact-match accounting lookup without copying directory storage or hash
/// wiring into every kernel owner. Registration remains the kernel object
/// graph's operation because only that graph knows when thread and process
/// clock objects are created and when their final accounting run has closed.
public protocol HostedKernelCPUAccountingOwner: HostedKernelSchedulerOwner {
  /// Boot-owned accounting binding storage whose lifetime covers every
  /// scheduler CPU.
  static var cpuAccountingComposition: HostedKernelCPUAccountingComposition { get }
}

extension HostedKernelCPUAccountingOwner {
  @_semantics("tarwin.context.any")
  public static func beginCPUAccountingRun(
    thread: UInt64, cpu: Int, counter: UInt64
  ) -> CPUTimeRun? {
    cpuAccountingComposition.withBinding { binding in
      binding.begin(thread: thread, cpu: cpu, counter: counter)
    }
  }

  @_semantics("tarwin.context.any")
  public static func endCPUAccountingRun(_ run: CPUTimeRun, counter: UInt64) -> Bool {
    cpuAccountingComposition.withBinding { binding in
      binding.end(run, counter: counter)
    }
  }
}
