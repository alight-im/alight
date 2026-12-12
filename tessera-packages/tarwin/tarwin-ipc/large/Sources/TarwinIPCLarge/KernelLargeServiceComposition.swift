import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPCObservers
import TarwinIPCKernel
import TarwinMemoryKernel
import TarwinMM

/// The production synchronous-service context over the large-message memory
/// composition. The machine is one native kernel machine conforming both to
/// the memory calls and to synchronous IPC scheduling; the user memory is
/// the activation's capture/input/output lease and the transfer owner is its
/// per-thread precapturing memory owner.
public typealias KernelLargeServiceContext<M: MemoryCallMachine & ServiceCallMachine> =
  KernelServiceContext<M, KernelLargeChannelUserMemory<M>, KernelLargeMessageTransfers<M>>

/// The production service provider over that context. `LargeServiceCalls`
/// keeps Service.receive and Service.reply mutations in one value; no
/// additional reply precapture wrapper is applied because
/// `KernelServiceContext` performs operation-scoped preparation itself before
/// it enters scheduler, service or channel state.
public typealias KernelLargeServiceCalls<M: MemoryCallMachine & ServiceCallMachine> =
  LargeServiceCalls<KernelLargeServiceContext<M>>

/// The production blocking half of Channel.call over the same service
/// context type. Start and park remain outside memory serialization; collect
/// and end are serialized by the wrapper. Composition of asynchronous calls
/// and byte-channel operations remains the activation-wide edge supplied by
/// `KernelLargeChannelMemory`.
public typealias KernelLargeBlockingServiceCallCaller<
  M: MemoryCallMachine & ServiceCallMachine
> = SerializedLargeBlockingChannelCallCaller<
  KernelLargeServiceContext<M>, KernelLargeMessageSerialization<M>
>

/// The complete Channel.call plus Service.receive/Service.reply surface over
/// one production synchronous-service context. The asynchronous caller remains
/// a separate edge because its completion-port state is not service state.
/// The input is the activation's capture/input/output lease, through which
/// dispatch gathers Channel.call's user-memory argument tail on every target.
public typealias KernelLargeCallServiceCalls<
  M: MemoryCallMachine & ServiceCallMachine, Async: ChannelCallCaller
> = LargeCallServiceCalls<
  Async, KernelLargeServiceContext<M>, KernelLargeMessageSerialization<M>,
  KernelLargeChannelUserMemory<M>
>

/// Construct the production service context from one activation's large
/// channel memory. `calls` must be the calling thread/process pair that made
/// `memory.transfers`: the transfer owner carries that identity in its memory
/// call context and its pinned precapture cell is operation storage of this
/// thread. `services` and the storage backing `areas` are pinned kernel memory
/// that outlive the call, exactly as `KernelServiceContext` requires.
///
/// The result intentionally keeps `memory.inputOutput` rather than only its
/// input or output half. A waiting reply uses the same server buffer first as
/// reply input and then as request output (IP-082), and the activation lease
/// is what makes both directions valid while the operation parks.
@_semantics("tarwin.context.any")
public func kernelLargeServiceContext<M: MemoryCallMachine & ServiceCallMachine>(
  calls: KernelCallContext<M>,
  services: UnsafePointer<KernelServiceSpace<M.CPU>>,
  areas: KernelServiceAreas,
  memory: KernelLargeChannelMemory<M>,
  settleLimit: Int = 64
) -> KernelLargeServiceContext<M> {
  unsafe KernelServiceContext(
    calls: calls, services: services, areas: areas,
    memory: memory.inputOutput, transfers: memory.transfers,
    settleLimit: settleLimit)
}

/// Build the shared Service.receive/Service.reply provider for one production
/// activation context.
public func kernelLargeServiceCalls<M: MemoryCallMachine & ServiceCallMachine>(
  context: KernelLargeServiceContext<M>
) -> KernelLargeServiceCalls<M> {
  LargeServiceCalls(context: context)
}

/// Build the serialized blocking Channel.call boundary over the same
/// production service context. This is a separate value because a trap layer
/// may need the split begin/park/resume boundary; when both values are used,
/// they must be rebuilt from the canonical service context after each call
/// rather than being allowed to diverge as independent long-lived copies.
public func kernelLargeBlockingServiceCallCaller<M: MemoryCallMachine & ServiceCallMachine>(
  context: KernelLargeServiceContext<M>,
  memory: KernelLargeChannelMemory<M>
) -> KernelLargeBlockingServiceCallCaller<M> {
  SerializedLargeBlockingChannelCallCaller(
    context: context, serialization: memory.serialization)
}

/// Build the complete call/service provider over the canonical production
/// service context. Rebuild or write back this provider from that canonical
/// context at activation boundaries rather than registering independent
/// blocking and service copies.
public func kernelLargeCallServiceCalls<
  M: MemoryCallMachine & ServiceCallMachine, Async: ChannelCallCaller
>(
  asynchronous: Async,
  context: KernelLargeServiceContext<M>,
  memory: KernelLargeChannelMemory<M>
) -> KernelLargeCallServiceCalls<M, Async> {
  LargeCallServiceCalls(
    asynchronous: asynchronous, context: context, serialization: memory.serialization,
    input: memory.inputOutput)
}

// KernelServiceContext already exposes its stored transfer owner under the
// protocol's exact name. Declaring the carrier conformance here keeps the
// IPC kernel package independent of the memory-manager composition while
// letting the complete large-message surface exchange that owner inout.
extension KernelServiceContext: LargeMessageTransferCarrier, LargeMessageMemoryCarrier {}

/// The deferred-settlement production context used by the complete surface.
public typealias KernelLargeDeferredServiceContext<M: MemoryCallMachine & ServiceCallMachine> =
  KernelDeferredSettlementServiceContext<
    M, KernelLargeChannelUserMemory<M>, KernelLargeMessageTransfers<M>
  >

extension KernelDeferredSettlementServiceContext: LargeMessageTransferCarrier,
  LargeMessageMemoryCarrier, LargeChannelSettlementContext
{
  public mutating func settleLargeChannelCloses() -> Int {
    settleDeferredChannelCloses()
  }
}

/// The complete native channel, service and handle surface over one
/// production synchronous-service context. Its memory value is the joined
/// activation input/output lease and its transfer owner is the context's own
/// per-thread precapturing owner, so byte operations, handle closes,
/// Channel.call and Service.receive/reply advance one canonical value. The
/// deferred context keeps close settlement outside the byte/create/handle
/// leaf and outside its memory serialization while forwarding the synchronous
/// service operations unchanged.
public typealias KernelLargeChannelServiceCalls<
  M: MemoryCallMachine & ServiceCallMachine, Async: ChannelCallCaller
> = LargeChannelServiceCalls<
  Async, KernelLargeDeferredServiceContext<M>, KernelLargeChannelUserMemory<M>,
  KernelLargeMessageSerialization<M>
>

/// Build the complete provider over the canonical production service
/// context. The lifecycle stream and activation memory owner are derived
/// from that same context before the first invocation; afterwards the
/// provider writes every value back together, including pinning and
/// retirement mutations made by a byte-channel transfer or a handle close.
public func kernelLargeChannelServiceCalls<
  M: MemoryCallMachine & ServiceCallMachine, Async: ChannelCallCaller
>(
  asynchronous: Async,
  context: KernelLargeServiceContext<M>,
  memory: KernelLargeChannelMemory<M>
) -> KernelLargeChannelServiceCalls<M, Async> {
  var context = context
  let lifecycle = context.retirement()
  let deferred = KernelLargeDeferredServiceContext<M>(service: context)
  return LargeChannelServiceCalls(
    asynchronous: asynchronous, context: deferred,
    lifecycle: lifecycle, serialization: memory.serialization)
}

/// Lease one calling context's complete large-message memory and run `body`
/// with the complete production channel/service/handle provider over it.
///
/// This is the activation composition a native trap dispatcher uses when the
/// calling thread has a service context. `captureSpace`, `outputSpace`,
/// `pinSpace`, `captureTable`, `precapture`, `frameBase` and `mapping` have
/// exactly the pinned-store and slot-exclusion contracts of
/// `withKernelLargeChannelMemory`; `services` and the storage backing
/// `areas` have the pinned-service-space contract of `KernelServiceContext`.
/// The omitted slots are the machine thread slot, exact for a hardware
/// thread executing one activation at a time.
///
/// The provider exists only inside `body`: its user-memory value borrows the
/// capture and output leases, its transfer owner shares the caller-pinned
/// precapture cell and its context names the pinned service space. Nil means
/// a memory lease could not be taken or the calling process has no live
/// memory-manager address space; in that case no service, channel or handle
/// invocation is attempted through this surface.
// Invariant: all pinned-store promises of `withKernelLargeChannelMemory`,
// `kernelLargeServiceContext` and `kernelLargeChannelServiceCalls` are the
// caller's. The provider is handed on only inside the lease body.
@_semantics("tarwin.context.any")
public func withKernelLargeChannelServiceCalls<
  M: MemoryCallMachine & ServiceCallMachine,
  Async: ChannelCallCaller,
  R
>(
  calls: KernelCallContext<M>,
  memorySpace: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
  captureSpace: borrowing ChannelCaptureSpace,
  outputSpace: borrowing ChannelOutputSpace,
  pinSpace: borrowing LargeChannelOutputPinningSpace,
  captureTable: UnsafeMutablePointer<MessageCaptureTable>,
  precapture: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>,
  frameBase: UInt64,
  mapping: LargeChannelOutputWindowMapping,
  services: UnsafePointer<KernelServiceSpace<M.CPU>>,
  areas: KernelServiceAreas,
  asynchronous: Async,
  inputSlot: Int? = nil,
  outputSlot: Int? = nil,
  settleLimit: Int = 64,
  _ body: (inout KernelLargeChannelServiceCalls<M, Async>) -> R
) -> R? {
  unsafe withKernelLargeChannelMemory(
    calls: calls, memorySpace: memorySpace,
    captureSpace: captureSpace, outputSpace: outputSpace, pinSpace: pinSpace,
    captureTable: captureTable, precapture: precapture,
    frameBase: frameBase, mapping: mapping,
    inputSlot: inputSlot, outputSlot: outputSlot
  ) { memory in
    let context = unsafe kernelLargeServiceContext(
      calls: calls, services: services, areas: areas, memory: memory,
      settleLimit: settleLimit)
    var provider = kernelLargeChannelServiceCalls(
      asynchronous: asynchronous, context: context, memory: memory)
    return body(&provider)
  }
}
