import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinGPU
import TarwinObject
import TarwinSyscall

/// The machine services a composed GPU kernel needs. They are one protocol
/// composition only so a kernel machine can conform once. Device-memory
/// charging is named through ``GpuDeviceMemoryServiceMachine`` rather than
/// the bare hook protocol so a production machine carries the one footprint
/// ledger and lifecycle publication edge those hooks must use. Doorbell
/// backing is named through ``GpuDoorbellBackingServiceMachine`` so the
/// machine carries the fixed registered-enumeration table that hook uses;
/// fence, platform doorbell-mapping, address-draw and memory-mapping
/// services remain machine-specific. No implementation is hidden by this
/// type.
public typealias KernelGpuMachine = FenceCallMachine & GpuDeviceMemoryServiceMachine
  & GpuDoorbellBackingServiceMachine & AddressReservationCallMachine

/// The complete GPU call surface of one calling thread, composed without
/// heap allocation or type erasure (Tarwin.md sections 22.1 through 22.4).
///
/// The provider owns exactly the section's ten call numbers: public fence
/// wait/signal, the two fence-driver calls, the four device-local memory
/// calls, the doorbell grant, and the two GPU address-space placement calls.
/// It is a narrow adapter around nested ``CallProviderRouter`` composition:
/// every authority check remains in the individual provider and its kernel
/// context, and a duplicate number anywhere in the composition remains a
/// composition error hidden by the router rather than arbitrarily routed.
///
/// The contexts are per-thread because their ``KernelCallContext`` is. The
/// spaces are pinned kernel storage shared by every thread. A kernel image
/// therefore needs only to construct this provider for each call context and
/// register it with dispatch, rather than repeating five provider pairings
/// at every composition site and risking omission of one section-22 surface.
public struct KernelGpuCallProvider<M: KernelGpuMachine>: CallProvider {
  private typealias DriverAndMemory = CallProviderRouter<
    CallProviderRouter<
      FenceCalls<KernelGpuFenceContext<M>>, FenceDriverCalls<KernelGpuFenceContext<M>>
    >,
    DeviceMemoryCalls<KernelGpuMemoryContext<M>>
  >
  private typealias DoorbellsAndAddresses = CallProviderRouter<
    DoorbellGrantCall<KernelGpuDoorbellContext<M>>,
    AddressReservationCalls<KernelGpuAddressContext<M>>
  >
  private typealias Chain = CallProviderRouter<DriverAndMemory, DoorbellsAndAddresses>

  private var chain: Chain

  /// Compose every GPU provider over one thread's native call context.
  ///
  /// `fenceSpace`, `memorySpace`, `doorbellSpace` and `addressSpace` are
  /// pinned kernel storage that outlive every call dispatched through the
  /// result. Two independent fence context values are made deliberately:
  /// client fence operations and driver fence creation/management may be
  /// routed independently even though both use the same kernel fence space.
  // Invariant: the pinned-space promise is the caller's, as it is for each
  // space's own initializer. This value never stores or follows the call
  // context beyond the lifetime already guaranteed to that context.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>,
    fenceSpace: UnsafePointer<KernelFenceSpace>,
    memorySpace: UnsafePointer<KernelDeviceMemorySpace>,
    doorbellSpace: UnsafePointer<KernelDoorbellSpace>,
    addressSpace: UnsafePointer<KernelAddressReservationSpace>
  ) {
    let clientFences = unsafe KernelGpuFenceContext(calls: calls, space: fenceSpace)
    let driverFences = unsafe KernelGpuFenceContext(calls: calls, space: fenceSpace)
    let memory = unsafe KernelGpuMemoryContext(calls: calls, space: memorySpace)
    let doorbells = unsafe KernelGpuDoorbellContext(calls: calls, space: doorbellSpace)
    let addresses = unsafe KernelGpuAddressContext(calls: calls, space: addressSpace)
    chain = CallProviderRouter(
      first: CallProviderRouter(
        first: CallProviderRouter(
          first: FenceCalls(clientFences), second: FenceDriverCalls(driverFences)),
        second: DeviceMemoryCalls(memory)),
      second: CallProviderRouter(
        first: DoorbellGrantCall(doorbells), second: AddressReservationCalls(addresses)))
  }

  /// The exact argument count of the one provider owning `number`, or nil
  /// when none owns it or a composition error made ownership ambiguous.
  public func argumentCount(for number: UInt64) -> UInt32? {
    chain.argumentCount(for: number)
  }

  /// The section's calls currently have register-only signatures. This
  /// legacy hook therefore fails closed; dispatch uses the number-aware hook.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  /// Copy an argument tail with the provider owning this exact call. The
  /// present GPU surface has no tail-taking call, but routing by number is
  /// still required so a future provider cannot inherit another provider's
  /// copy behavior accidentally.
  public mutating func copyUserWords(
    number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe chain.copyUserWords(number: number, from: address, into: destination)
  }

  /// Invoke the provider owning `number`.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    unsafe chain.invoke(number: number, words: words)
  }
}

/// Cross-space lifecycle ownership of the GPU kernel composition.
///
/// The individual spaces each know how to revoke or withdraw their records,
/// but correctness at teardown is a composition property: a driver group
/// must lose its completion timelines, doorbell mappings, device-memory
/// mappings and reservations together, and a client process must lose every
/// mapping before its address space is released. This object encodes that
/// order once. It is copyable because it owns no space; the spaces remain
/// pinned kernel storage supplied by the kernel composition.
///
/// `maskInterrupts` first disconnects the group's fences so waiters receive
/// a terminal device-lost transition rather than sleeping into teardown, then
/// lets the machine retire the group's completion-worker registrations and
/// their scheduler floors in that exact order.
/// `revokeMappings` then unmaps doorbells and device-local CPU mappings and
/// releases address reservations. The mapping operations can honestly report
/// incomplete removal; the hardware-registry retry calls the step again, and
/// already removed records are not visited again. Only when both unmapping
/// spaces answer complete may the device teardown report its map-revocation
/// step done.
///
/// `withdrawClient` is for a process address-space teardown. Fences are not
/// withdrawn here because a fence belongs to its driver slot lease, not to a
/// client that may wait on it. Doorbell and device-local mappings of the
/// client are removed first; only then are its GPU address reservations
/// withdrawn. Incomplete unmapping preserves the corresponding records and
/// returns false, so process teardown cannot publish address-space reuse
/// while stale device access remains.
public struct KernelGpuLifecycle {
  public let fences: UnsafePointer<KernelFenceSpace>
  public let memory: UnsafePointer<KernelDeviceMemorySpace>
  public let doorbells: UnsafePointer<KernelDoorbellSpace>
  public let addresses: UnsafePointer<KernelAddressReservationSpace>

  /// Bind the pinned spaces of the kernel composition. The result borrows
  /// them; it never extends their lifetime.
  // Invariant: the spaces are pinned and immortal for the kernel composition,
  // exactly as required by their own initializers.
  @_semantics("tarwin.context.any")
  public init(
    fences: UnsafePointer<KernelFenceSpace>,
    memory: UnsafePointer<KernelDeviceMemorySpace>,
    doorbells: UnsafePointer<KernelDoorbellSpace>,
    addresses: UnsafePointer<KernelAddressReservationSpace>
  ) {
    unsafe self.fences = fences
    unsafe self.memory = memory
    unsafe self.doorbells = doorbells
    unsafe self.addresses = addresses
  }

  /// Apply the first device-teardown step: disconnect the group's fences so
  /// every waiter receives the terminal device-lost transition before the
  /// platform reports interrupts masked. Revocation is idempotent because a
  /// staged teardown may call this step again while a later step is pending.
  // Invariant: the machine is the same kernel machine used by the spaces;
  // machine calls occur outside their gates under the spaces' own contracts.
  @_semantics("tarwin.context.any")
  public func maskInterrupts<M: KernelGpuMachine>(group: UInt64, machine: M) {
    unsafe fences.pointee.revoke(group: group, machine: machine)
  }

  /// Apply the mapping-revocation step across the GPU kernel spaces. True
  /// means every doorbell and device-memory mapping of the group is gone in
  /// this pass. False means at least one platform unmap is still incomplete
  /// and the composition must call again before reporting its teardown step
  /// complete. Address reservations are released in the same pass: their
  /// records carry no CPU mapping of their own, but they must not outlive
  /// the lease whose driver was permitted to place them.
  // Invariant: as for `maskInterrupts`.
  @_semantics("tarwin.context.any")
  public func revokeMappings<M: KernelGpuMachine>(group: UInt64, machine: M) -> Bool {
    let doorbellsDone = unsafe doorbells.pointee.revoke(group: group, machine: machine)
    let memoryDone = unsafe memory.pointee.revoke(group: group, machine: machine)
    unsafe addresses.pointee.revoke(group: group, machine: machine)
    return doorbellsDone && memoryDone
  }

  /// Apply one client address-space withdrawal pass. True means every
  /// doorbell and device-memory mapping of the client is gone and its GPU
  /// address reservations have been withdrawn. The reservations are touched
  /// only after both unmapping spaces complete, so no pass can publish reuse
  /// of the client's GPU address ranges ahead of the CPU-side device
  /// mappings whose lifetime those ranges helped describe.
  // Invariant: `client` is only compared and passed to the machine under the
  // spaces' existing contracts; this composition owns no extra reference.
  @_semantics("tarwin.context.any")
  public func withdrawClient<M: KernelGpuMachine>(
    client: UnsafePointer<ObjectHeader>, machine: M
  ) -> Bool {
    let doorbellsDone = unsafe doorbells.pointee.withdraw(client: client, machine: machine)
    let memoryDone = unsafe memory.pointee.withdraw(client: client, machine: machine)
    guard doorbellsDone, memoryDone else { return false }
    unsafe addresses.pointee.withdraw(client: client, machine: machine)
    return true
  }

  /// Reclaim destroyed fence slots whose object-space grace period has
  /// elapsed. This is separated from teardown so a caller can run it from its
  /// ordinary fence-call maintenance path without confusing it with the
  /// terminal revocation ordering above.
  @_semantics("tarwin.context.any")
  public func reclaimFences<M: KernelGpuMachine>(machine: M) -> Int {
    unsafe fences.pointee.reclaim(machine: machine)
  }
}

/// The device teardown adapter a kernel image hands to the hardware
/// registry when its machine has GPU fences, doorbells, device-local memory
/// and GPU address reservations. It preserves the registry's staged
/// contract rather than collapsing teardown into one best-effort pass:
///
/// - fence revocation happens before `maskInterrupts` is answered;
/// - doorbell, CPU device-memory and address-reservation revocation happens
///   before `revokeMaps` is answered;
/// - DMA retirement and reset remain the wrapped machine provider's exact
///   steps.
///
/// False answers propagate incomplete work. In particular, while a GPU
/// unmap is still syncing through CPUs, the wrapped provider's
/// `revokeMaps` is not called; when the registry retries, the GPU spaces
/// resume their retained pending records instead of forgetting them. This
/// adapter contains no policy beyond that ordering: the platform machine
/// still decides how interrupts, DMA and reset are performed.
public struct KernelGpuGroupTeardown<Base: GroupTeardown & ~Copyable, M: KernelGpuMachine>:
  GroupTeardown, ~Copyable
{
  public var base: Base
  public let lifecycle: KernelGpuLifecycle
  public let machine: M

  /// Wrap the platform teardown. `lifecycle` names the pinned GPU spaces
  /// and `machine` the same machine those spaces use for pinning, unmapping,
  /// destruction and scheduler interaction.
  // Invariant: `base` is consumed exactly as it would have been handed to
  // the registry; this adapter neither copies nor shares it.
  @_semantics("tarwin.context.any")
  public init(base: consuming Base, lifecycle: KernelGpuLifecycle, machine: M) {
    self.base = consume base
    self.lifecycle = lifecycle
    self.machine = machine
  }

  /// Disconnect group-owned timelines first, then run the platform's
  /// interrupt-masking step.
  @_semantics("tarwin.context.any")
  public mutating func maskInterrupts(group: UInt64) -> Bool {
    lifecycle.maskInterrupts(group: group, machine: machine)
    return base.maskInterrupts(group: group)
  }

  /// Remove the GPU userspace mappings before the platform's mapping
  /// teardown. The wrapped step is deliberately not attempted while GPU
  /// unmaps remain incomplete, preserving the hardware registry's step
  /// ordering across retries.
  @_semantics("tarwin.context.any")
  public mutating func revokeMaps(group: UInt64) -> Bool {
    guard lifecycle.revokeMappings(group: group, machine: machine) else { return false }
    return base.revokeMaps(group: group)
  }

  @_semantics("tarwin.context.any")
  public mutating func retireDma(group: UInt64) -> Bool { base.retireDma(group: group) }

  @_semantics("tarwin.context.any")
  public mutating func reset(group: UInt64) -> Bool { base.reset(group: group) }
}

/// `DeviceCallMachine` names a copyable teardown value. A platform teardown
/// made only of copyable handles therefore remains copyable when the GPU
/// ordering adapter wraps it: the adapter adds only copyable lifecycle and
/// machine veneers. One whose base is noncopyable keeps the adapter
/// noncopyable with it.
extension KernelGpuGroupTeardown: Copyable where Base: Copyable {}
