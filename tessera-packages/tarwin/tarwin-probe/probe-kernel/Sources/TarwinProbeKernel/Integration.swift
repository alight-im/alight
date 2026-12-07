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
  /// Preserve the base machine's verified admission implementation through
  /// the lifecycle-routing adapter. Without this forward the extension's
  /// legacy standing-plus-parse fallback would be selected here even when the
  /// production machine authenticates and parses in one fixed workspace.
  public func probeImageAdmission(
    image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
    architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion
  ) -> ProbeImageAdmission {
    unsafe base.probeImageAdmission(
      image: image, signature: signature, architecture: architecture,
      hardening: hardening, train: train)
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

/// The pinned probe half of a kernel's system-call composition. The object
/// owns no storage: `probes` is the boot-pinned space and every value returned
/// here is a per-thread adapter over it. Its purpose is to make the complete
/// production ordering constructible as one operation rather than folklore:
/// the base machine is first adapted for Probe destruction, `Probe.attach` is
/// decoded against that exact machine and this exact probe space, the attach
/// provider is routed beside the kernel's other providers without type
/// erasure, and lifecycle settlement wraps the routed provider.
///
/// The composition allocates nothing at attach, dispatch or close time. A
/// call owned by neither side is still the wrapped router's refusal, while a
/// duplicated implementation is hidden by `CallProviderRouter` as a
/// composition error instead of being routed arbitrarily.
@safe
public struct ProbeKernelIntegration {
  /// The pinned kernel-wide probe space. It must belong to the same object
  /// space and resource directory as every call context composed here.
  public let probes: UnsafePointer<KernelProbeSpace>

  /// `probes` is pinned for the kernel's life and outlives every machine,
  /// provider and maintenance value constructed from this integration.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(probes: UnsafePointer<KernelProbeSpace>) {
    unsafe self.probes = probes
  }

  /// Adapt `base` once for Probe object destruction. This is the machine
  /// that both the attach context and lifecycle maintenance must share.
  public func machine<Base: ProbeCallMachine>(
    base: Base
  ) -> ProbeKernelMachine<Base> {
    unsafe ProbeKernelMachine(base: base, probes: probes)
  }

  /// The timer or idle-CPU maintenance adapter for this probe space.
  public func maintenance<M: ProbeCallMachine>(
    machine: M
  ) -> ProbeKernelMaintenance<M> {
    unsafe ProbeKernelMaintenance(machine: machine, probes: probes)
  }

  /// Wrap an already routed provider in post-call probe settlement. Use
  /// `callProvider` for the complete production chain; this lower-level
  /// adapter remains public for kernels whose provider routing has a shape
  /// the fixed-size router cannot express.
  public func lifecycleProvider<Wrapped: CallProvider, M: ProbeCallMachine>(
    wrapped: Wrapped, machine: M
  ) -> ProbeLifecycleProvider<Wrapped, M> {
    unsafe ProbeLifecycleProvider(wrapped: wrapped, machine: machine, probes: probes)
  }

  /// Construct the `Probe.attach` provider against this integration's probe
  /// space. `calls` must use the machine generation of the same kernel and
  /// calling thread; the type carries that requirement rather than a second
  /// independent probe-space argument.
  public func attachProvider<M: ProbeCallMachine>(
    calls: KernelCallContext<M>
  ) -> ProbeAttachCalls<KernelProbeContext<M>> {
    let context = unsafe KernelProbeContext(calls: calls, space: probes)
    return ProbeAttachCalls(context: context)
  }

  /// Construct the complete per-thread system-call surface for probes.
  /// `context` receives the exact Probe-aware machine after it is created,
  /// builds that thread's native call context with it, and returns the
  /// context together with the provider chain that handles the kernel's
  /// other calls. The returned provider routes `Probe.attach` beside that
  /// chain and runs settle/reclaim after every invocation, including an
  /// attach, a close that destroys the Probe object and unrelated calls.
  ///
  /// The closure is composition-time wiring, not a run-time callback held by
  /// the provider. It lets the compiler tie the machine inside
  /// `KernelProbeContext` to the machine used for destruction and settlement
  /// instead of relying on two separately constructed copies agreeing by
  /// convention.
  public func callProvider<Base: ProbeCallMachine, Wrapped: CallProvider>(
    base: Base,
    context: (ProbeKernelMachine<Base>) -> (
      KernelCallContext<ProbeKernelMachine<Base>>, Wrapped
    )
  ) -> ProbeLifecycleProvider<
    CallProviderRouter<
      ProbeAttachCalls<KernelProbeContext<ProbeKernelMachine<Base>>>, Wrapped
    >,
    ProbeKernelMachine<Base>
  > {
    let machine = self.machine(base: base)
    let composed = context(machine)
    let attach: ProbeAttachCalls<KernelProbeContext<ProbeKernelMachine<Base>>> =
      attachProvider(calls: composed.0)
    let routed = CallProviderRouter(first: attach, second: composed.1)
    return lifecycleProvider(wrapped: routed, machine: machine)
  }
}
