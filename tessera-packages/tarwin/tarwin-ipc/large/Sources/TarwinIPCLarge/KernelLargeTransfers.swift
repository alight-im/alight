import TarwinCallKernel
import TarwinMemoryKernel
import TarwinMM
import TarwinMMChannelTransfers

/// The transfer owner a native kernel gives its channel and service
/// contexts. `memory` is the kernel memory space that owns `calls`'s
/// process; `table` is pinned capture-table storage shared by every channel
/// transfer owner of that memory space.
///
/// The result performs memory-composition work only while the caller holds
/// the memory serialization (`LargeMessageSerialization`). The channel and
/// service paths in this package establish that ordering; passing the value
/// to an unserialized path is a composition error.
public typealias KernelLargeMessageTransfers<M: MemoryCallMachine> =
  MemoryChannelTransfers<KernelMemoryContext<M>>

/// Build the production transfer owner for one calling thread. Nil means the
/// calling process has no live address space in `memory`; such a process
/// cannot offer the section 16.1 page-transfer path.
@_semantics("tarwin.context.any")
public func kernelLargeMessageTransfers<M: MemoryCallMachine>(
  calls: KernelCallContext<M>,
  memory: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
  table: UnsafeMutablePointer<MessageCaptureTable>
) -> KernelLargeMessageTransfers<M>? {
  guard let context = unsafe KernelMemoryContext(calls: calls, space: memory) else { return nil }
  return unsafe MemoryChannelTransfers(context: context, table: table)
}
