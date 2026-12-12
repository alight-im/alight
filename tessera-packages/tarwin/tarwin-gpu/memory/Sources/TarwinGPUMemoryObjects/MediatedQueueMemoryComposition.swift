import TarwinGPU
import TarwinKMetal

/// Why memory-backed publication of one mediated queue was refused. These
/// are exact composition failures, not client wire errors.
public enum GpuKMetalMediatedQueueRefusal: Equatable {
  /// The allocation ticket is stale or retiring, or the accountant record
  /// does not resolve.
  case memoryLifetime
  /// The queue is not the exact charged system-memory allocation, process,
  /// device, slot epoch and byte payload the admission carries.
  case wrongComposition
  /// The memory accountant had no fixed reference slot for the execution
  /// lifetime the queue needs.
  case referenceCapacity
}

/// The result of publishing the memory lifetime of one mediated queue.
public enum GpuKMetalMediatedQueuePublication: Equatable {
  case published(GpuKMetalMediatedQueueLease)
  case refused(GpuKMetalMediatedQueueRefusal)

  public var lease: GpuKMetalMediatedQueueLease? {
    guard case .published(let lease) = self else { return nil }
    return lease
  }
}

/// Exact memory lifetime of one published mediated queue generation. The
/// queue's fixed slot storage is one whole charged system-memory allocation,
/// but the queue object is not that Memory object's owner: it carries only
/// the allocation identity after publication. While any command byte in the
/// private storage can still be consumed by the driver or device, the
/// allocation therefore holds one execution reference in the driver memory
/// ledger. Ending the lease is explicit after the queue generation has been
/// disconnected and its FIFO storage drained; never at command completion of
/// only the newest or oldest item.
public struct GpuKMetalMediatedQueueLease: Equatable {
  public let queue: UInt64
  public let allocation: KMetalMemoryAllocationTicket
  public let process: UInt64
  public let context: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let bytes: UInt64
  public let execution: KMetalMemoryUseTicket

  internal init(
    queue: UInt64, allocation: KMetalMemoryAllocationTicket, process: UInt64,
    context: UInt64, device: UInt64, slotEpoch: UInt64, bytes: UInt64,
    execution: KMetalMemoryUseTicket
  ) {
    self.queue = queue
    self.allocation = allocation
    self.process = process
    self.context = context
    self.device = device
    self.slotEpoch = slotEpoch
    self.bytes = bytes
    self.execution = execution
  }
}

extension GpuKMetalMemoryComposition {
  /// Publish the memory lifetime of one mediated queue generation. The
  /// queue constructor already copied no client bytes and validated that its
  /// private storage length is exactly one charged system allocation of the
  /// owning process; this boundary joins that queue proof to the memory
  /// ledger's exact backing composition before the generation may admit
  /// work. The admission ticket must resolve to a live, non-retiring
  /// allocation, the backing must be system memory, and the queue's process,
  /// context, device, slot epoch, allocation identity and fixed byte count
  /// must be that admission byte for byte, and the generation must never
  /// have admitted a command: even a drained command would otherwise have
  /// consumed private storage before the charge reference existed.
  ///
  /// The reference kind is execution rather than a DMA translation: a
  /// mediated queue's private storage is not itself the device-visible ring
  /// or necessarily device-mapped at all. It remains execution memory
  /// because the driver/device pipeline can still consume commands copied
  /// into it. That distinction keeps a system allocation's DMA lifetime and
  /// a queue generation's consumption lifetime independently drainable.
  /// A refusal publishes nothing.
  public static func publishMediatedQueueMemory(
    admission: GpuKMetalMemoryAllocationAdmission,
    queue: borrowing GpuMediatedQueue,
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalMediatedQueuePublication {
    guard let description = accountant.resolve(admission.ticket), !description.retiring
    else { return .refused(.memoryLifetime) }
    guard case .system(let proof) = admission.backing else {
      return .refused(.wrongComposition)
    }
    let queueBytes = UInt64(queue.capacity) * UInt64(queue.slotBytes)
    let binding = proof.binding
    guard description.allocation == binding.allocation,
      description.bytes == binding.bytes,
      description.process == admission.charge.process,
      description.backing == .system,
      queue.process.id == admission.charge.process,
      queue.device == proof.device,
      queue.slotEpoch == proof.slotEpoch,
      queue.slotEpoch == admission.charge.epoch,
      queue.allocation == binding.allocation,
      queueBytes == binding.bytes,
      queue.admittedCommands == 0
    else { return .refused(.wrongComposition) }
    guard let execution = accountant.beginUse(admission.ticket, kind: .execution)
    else { return .refused(.referenceCapacity) }
    return .published(
      GpuKMetalMediatedQueueLease(
        queue: queue.queue, allocation: admission.ticket,
        process: queue.process.id, context: queue.context, device: queue.device,
        slotEpoch: queue.slotEpoch, bytes: queueBytes, execution: execution))
  }

  /// End the memory lifetime of one mediated queue generation after its
  /// teardown drain. The queue must be disconnected so no later submission
  /// can enter storage whose charge is about to retire, and its live count
  /// must be zero so no private command byte remains consumption evidence.
  /// The queue's generation identity, process, context, device, epoch and
  /// fixed byte count are validated against the lease, and the use ticket
  /// against its allocation and execution kind, before anything is consumed.
  /// False consumes nothing when the queue is still usable or undrained, or
  /// when the lease is stale, wrong-kind or foreign.
  public static func endMediatedQueueLease(
    _ lease: GpuKMetalMediatedQueueLease,
    queue: borrowing GpuMediatedQueue,
    accountant: inout KMetalMemoryAccountant
  ) -> Bool {
    let queueBytes = UInt64(queue.capacity) * UInt64(queue.slotBytes)
    guard queue.disconnected, queue.count == 0,
      queue.queue == lease.queue,
      queue.process.id == lease.process,
      queue.context == lease.context,
      queue.device == lease.device,
      queue.slotEpoch == lease.slotEpoch,
      queueBytes == lease.bytes,
      let execution = accountant.resolveUse(lease.execution),
      execution.allocation == lease.allocation,
      execution.kind == .execution
    else { return false }
    return accountant.endUse(lease.execution)
  }
}
