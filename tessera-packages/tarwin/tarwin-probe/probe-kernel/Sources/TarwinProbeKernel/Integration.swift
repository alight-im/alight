import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinProbe
import TarwinSync
import TarwinSyscall

/// The object-lifecycle half of probe kernel integration (Tarwin §27.4,
/// PR-050). Kernel composition uses one of these values wherever it would
/// otherwise use `base` as the system-call machine. Every operation is the
/// base machine's unchanged except object destruction: a Probe object's last
/// reference is routed first to the pinned probe space, which queues the
/// detach without taking sleeping locks, while every other object continues
/// to its ordinary owner.
///
/// This type is deliberately small and total. A kernel that reimplements it
/// by hand can easily test only the happy path; routing through this adapter
/// makes the Probe lifetime edge part of the reusable production surface.
@safe
public struct ProbeKernelMachine<Base: ProbeCallMachine> {
  public typealias Copy = Base.Copy
  public typealias Word = Base.Word

  public var base: Base
  public let probes: UnsafePointer<KernelProbeSpace>

  /// `probes` is pinned kernel storage built over the same object space that
  /// destroys objects through this machine. It outlives every machine value.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(base: Base, probes: UnsafePointer<KernelProbeSpace>) {
    self.base = base
    unsafe self.probes = probes
  }

  public var copy: Copy { base.copy }
  public var userRange: Range<UInt64> { base.userRange }
  @_semantics("tarwin.context.any")
  public var cpuSlot: Int { base.cpuSlot }
  public var threadSlot: Int { base.threadSlot }

  public func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
    base.withWaitWord(address, width: width, body)
  }
  public func critical<R>(_ body: () -> R) -> R { base.critical(body) }
  @_semantics("tarwin.context.any")
  public func monotonic() -> UInt64 { base.monotonic() }
  @_semantics("tarwin.context.any")
  public func liveOwner32(encodedWord: UInt32) -> UInt64 {
    base.liveOwner32(encodedWord: encodedWord)
  }
  @_semantics("tarwin.context.any")
  public func schedule(_ event: AddressChange, deadline: UInt64) {
    base.schedule(event, deadline: deadline)
  }
  public func park(_ ticket: SleepTicket) -> WaitEnd { base.park(ticket) }

  /// Route object destruction by owner. `KernelProbeSpace.destroy` only
  /// queues, as required when destruction is reached under handle-table or
  /// process-teardown locks; settlement happens outside those locks through
  /// `ProbeLifecycleProvider` or timer maintenance.
  // Invariant: `probes` is the pinned space the initializer was promised;
  // the header address is only located in its slab here.
  @_semantics("tarwin.context.any")
  public func destroy(_ header: UnsafePointer<ObjectHeader>) {
    if unsafe probes.pointee.destroy(header) { return }
    unsafe base.destroy(header)
  }

  public func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome {
    unsafe base.objectInfo(object, version: version, address: address, bytesAvailable: bytesAvailable)
  }
  @_semantics("tarwin.context.any")
  public func lastHandleClosed(koid: UInt64, kind: UInt32) {
    base.lastHandleClosed(koid: koid, kind: kind)
  }
  @_semantics("tarwin.context.any")
  public func invalidated(process: UInt64, name: UInt64) {
    base.invalidated(process: process, name: name)
  }
  @_semantics("tarwin.context.any")
  public func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
    unsafe base.signalsChanged(object)
  }
  @_semantics("tarwin.context.any")
  public func kick(process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.kick(process: process)
  }
  @_semantics("tarwin.context.any")
  public func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.stop(thread: thread, of: process)
  }
  public func exitCurrentThread(code: Int64) { base.exitCurrentThread(code: code) }
  @_semantics("tarwin.context.any")
  public func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.terminated(process: process)
  }
  public func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation {
    unsafe base.prepareThread(thread, launch: launch, of: process)
  }
  public func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.discardThread(thread, of: process)
  }
  @_semantics("tarwin.context.any")
  public func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.started(thread: thread, of: process)
  }
  @_semantics("tarwin.context.any")
  public func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult {
    unsafe base.apply(policy, toThread: thread, of: process)
  }

  public func probeImageStanding(
    image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> ProbeImageStanding {
    unsafe base.probeImageStanding(image: image, signature: signature)
  }
  public func sealProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool {
    unsafe base.sealProbeText(text)
  }
  public func unsealProbeText(_ text: UnsafeMutableRawBufferPointer) {
    unsafe base.unsealProbeText(text)
  }
  public func pinProbeMap(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> ProbeMapMemory? {
    unsafe base.pinProbeMap(memory, bytes: bytes)
  }
  public func unpinProbeMap(_ token: UInt64) {
    base.unpinProbeMap(token)
  }
  public func probeMapKey() -> (UInt64, UInt64) { base.probeMapKey() }
  public func probeInstructionMetersArmed(cpus: UInt64) -> Bool {
    base.probeInstructionMetersArmed(cpus: cpus)
  }
}

extension ProbeKernelMachine: ProbeCallMachine {}

/// The timer or idle-CPU maintenance edge of the probe space. `settle` is
/// attempted first because a detached object can retire in the same call;
/// `reclaim` then drives the object-space epoch and returns the number of
/// slots returned to the free pool. When nothing is pending or retired the
/// operation is two atomic loads.
@safe
public struct ProbeKernelMaintenance<M: ProbeCallMachine> {
  public var machine: M
  public let probes: UnsafePointer<KernelProbeSpace>

  /// `probes` is the pinned probe space of the kernel whose machine values
  /// are represented by `machine`.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(machine: M, probes: UnsafePointer<KernelProbeSpace>) {
    self.machine = machine
    unsafe self.probes = probes
  }

  /// Run one bounded maintenance round. The return value is the number of
  /// object slots reclaimed, not the number of detachments attempted.
  // Invariant: The probe space, object space and hook directory are the
  // pinned storage their initializers were promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func tick() -> Int {
    unsafe probes.pointee.settle(machine: machine)
    return unsafe probes.pointee.reclaim()
  }
}

/// A provider wrapper that gives probe-object lifecycle maintenance the same
/// dispatch path as the calls that can close handles. The wrapped provider
/// keeps complete authority over call ownership and results. After every
/// invocation returns, this wrapper runs one probe settle/reclaim round with
/// no handle-table lock held, so closing the last Probe handle detaches before
/// a later unrelated call rather than depending on a timer alone.
///
/// The wrapper is intended to sit around the kernel's composed object/handle
/// provider chain. Its unknown-call behavior remains exactly the wrapped
/// provider's; it neither claims nor rejects a call itself. The maintenance
/// fast path is constant-cost: one atomic pending check plus one atomic
/// retired check.
@safe
public struct ProbeLifecycleProvider<Wrapped: CallProvider, M: ProbeCallMachine>: CallProvider {
  public var wrapped: Wrapped
  public var machine: M
  public let probes: UnsafePointer<KernelProbeSpace>

  /// `probes` is the pinned probe space attached to the same object space
  /// and machine used by `wrapped`.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(wrapped: Wrapped, machine: M, probes: UnsafePointer<KernelProbeSpace>) {
    self.wrapped = wrapped
    self.machine = machine
    unsafe self.probes = probes
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    wrapped.argumentCount(for: number)
  }

  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe wrapped.copyUserWords(from: address, into: destination)
  }

  public mutating func copyUserWords(
    number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe wrapped.copyUserWords(number: number, from: address, into: destination)
  }

  /// Invoke the wrapped provider, then run the same maintenance edge a timer
  /// would run. Maintenance deliberately happens after the provider returns:
  /// destruction inside the close path only queues the object, and unsealing
  /// or unpinning must not occur while handle-table locks are held.
  // Invariant: `probes` is pinned storage the initializer was promised.
  @_semantics("tarwin.context.any")
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let result = unsafe wrapped.invoke(number: number, words: words)
    unsafe probes.pointee.settle(machine: machine)
    _ = unsafe probes.pointee.reclaim()
    return result
  }
}
