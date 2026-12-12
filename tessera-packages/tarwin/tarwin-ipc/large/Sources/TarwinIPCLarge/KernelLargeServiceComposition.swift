import TarwinCallKernel
import TarwinIPCObservers
import TarwinIPCKernel
import TarwinMemoryKernel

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
