import TarwinCallKernel
import TarwinMemoryKernel
import TarwinMM
import TarwinMMChannelTransfers

/// The transfer owner a native kernel gives its channel and service
/// contexts. `memory` is the kernel memory space that owns `calls`'s
/// process; `table` is pinned capture-table storage shared by every channel
/// transfer owner of that memory space; `precapture` is pinned per-calling-
/// thread storage that lets an outbound capture be prepared before service,
/// port, channel and handle-table locks.
///
/// The result performs memory-composition work only while the caller holds
/// the memory serialization (`LargeMessageSerialization`), except for the
/// consumption of a capture already prepared under it. The channel and
/// service paths in this package establish that ordering; passing the value
/// to an unserialized path is a composition error.
public typealias KernelLargeMessageTransfers<M: MemoryCallMachine> =
  SerializedLargeMessagePrecapturingTransfers<
    MemoryChannelTransfers<KernelMemoryContext<M>>, KernelLargeMessageSerialization<M>
  >

/// Build the production transfer owner for one calling thread. Nil means the
/// calling process has no live address space in `memory`; such a process
/// cannot offer the section 16.1 page-transfer path. `precapture` must be
/// pinned storage assigned to that calling thread for the owner's life.
@_semantics("tarwin.context.any")
public func kernelLargeMessageTransfers<M: MemoryCallMachine>(
  calls: KernelCallContext<M>,
  memory: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
  table: UnsafeMutablePointer<MessageCaptureTable>,
  precapture: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>
) -> KernelLargeMessageTransfers<M>? {
  guard let context = unsafe KernelMemoryContext(calls: calls, space: memory) else { return nil }
  return unsafe SerializedLargeMessagePrecapturingTransfers(
    base: MemoryChannelTransfers(context: context, table: table), state: precapture,
    serialization: KernelLargeMessageSerialization<M>(space: memory))
}
