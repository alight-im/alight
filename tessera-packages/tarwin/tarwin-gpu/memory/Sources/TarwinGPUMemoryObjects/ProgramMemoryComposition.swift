import TarwinGPU
import TarwinKMetal
import TarwinObject

/// Why memory-backed admission of one verified program was refused. Program
/// shape and authority refusals remain the program registry's own nil result;
/// these are the memory composition failures that can be exact.
public enum GpuKMetalProgramMemoryRefusal: Equatable {
  /// The allocation ticket is stale or retiring, or the accountant record
  /// does not resolve.
  case memoryLifetime
  /// The allocation is not the exact charged backing, process, device and
  /// slot epoch of the program admission, or the verified byte count cannot
  /// be inside that allocation.
  case wrongComposition
  /// The memory accountant had no fixed reference slot for the execution
  /// lifetime the program needs.
  case referenceCapacity
}

/// The result of admitting one verified program together with its memory
/// lifetime.
public enum GpuKMetalProgramAdmission: Equatable {
  /// The program registry refused the verified-module, family, context,
  /// authority, backing-class or fixed-slot admission before memory was
  /// published. No memory use remains from this call.
  case programRefused
  /// Memory composition refused either before registry admission or while
  /// atomically rolling a failed registry admission back. No program proof
  /// or memory use remains from this call.
  case memoryRefused(GpuKMetalProgramMemoryRefusal)
  case admitted(GpuKMetalProgramLease)

  public var lease: GpuKMetalProgramLease? {
    guard case .admitted(let lease) = self else { return nil }
    return lease
  }
}

/// Exact memory lifetime of one admitted program generation. A program is
/// executable device state: even before a particular command drains, the
/// verified binary bytes named by the program proof must remain the bytes of
/// the same charged allocation. The allocation therefore holds one execution
/// reference from successful atomic admission until after the program
/// generation has been removed and every command/translation reference the
/// registry removal contract names has drained.
public struct GpuKMetalProgramLease: Equatable {
  public let program: GpuProgramProof
  public let allocation: KMetalMemoryAllocationTicket
  public let execution: KMetalMemoryUseTicket

  internal init(
    program: GpuProgramProof, allocation: KMetalMemoryAllocationTicket,
    execution: KMetalMemoryUseTicket
  ) {
    self.program = program
    self.allocation = allocation
    self.execution = execution
  }
}

extension GpuKMetalMemoryComposition {
  /// Atomically admit one verified program and the execution memory lifetime
  /// of its binary allocation. The memory reference is begun only after the
  /// charged allocation, backing class, process, device, slot epoch and
  /// verified byte count compose exactly, but before the registry proof can
  /// exist. If registry admission then fails, the reference is rolled back;
  /// if the registry succeeds, no unreferenced program proof is ever
  /// published by this boundary.
  ///
  /// Program memory is execution memory even when it is also reachable
  /// through a GPU translation. The translation reference of any explicit
  /// address-space publication remains separate; this lease is the lifetime
  /// of the program object itself and ends only after the registry removes
  /// the generation on positive drain evidence.
  public static func admitProgramMemory(
    registry: inout GpuProgramRegistry,
    admission: GpuKMetalMemoryAllocationAdmission,
    context: GpuContextProof,
    family: GpuAdapterFamily,
    evidence: GpuProgramEvidence,
    allocation: borrowing GpuAllocation,
    operation: UInt64,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree,
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalProgramAdmission {
    guard let description = accountant.resolve(admission.ticket), !description.retiring
    else { return .memoryRefused(.memoryLifetime) }
    guard description.allocation == allocation.id,
      description.bytes == allocation.bytes,
      description.bytes == admission.backing.bytes,
      description.process == admission.charge.process,
      allocation.chargedProcess == context.process,
      allocation.id == admission.charge.allocation,
      context.process.id == admission.charge.process,
      context.device == admission.backing.device,
      context.slotEpoch == admission.charge.epoch,
      family.device == context.device,
      family.slotEpoch == context.slotEpoch,
      evidence.bytes <= allocation.bytes
    else { return .memoryRefused(.wrongComposition) }
    switch (allocation.backing, admission.backing.memoryBacking) {
    case (.system, .system), (.deviceLocal, .deviceLocal):
      break
    default:
      return .memoryRefused(.wrongComposition)
    }

    guard let execution = accountant.beginUse(admission.ticket, kind: .execution)
    else { return .memoryRefused(.referenceCapacity) }
    guard let program = registry.admit(
      context: context, family: family, evidence: evidence,
      allocation: allocation, operation: operation, client: client, tree: tree)
    else {
      _ = accountant.endUse(execution)
      return .programRefused
    }
    guard program.process == context.process,
      program.context == context.context,
      program.device == context.device,
      program.slotEpoch == context.slotEpoch,
      program.allocation == allocation.id,
      program.operation == operation,
      program.engine == evidence.engine,
      program.digest == evidence.digest,
      program.bytes == evidence.bytes,
      program.debugInformation == evidence.debugInformation
    else {
      _ = registry.remove(program.program, referencesDrained: { true })
      _ = accountant.endUse(execution)
      return .memoryRefused(.wrongComposition)
    }
    return .admitted(
      GpuKMetalProgramLease(
        program: program, allocation: admission.ticket, execution: execution))
  }

  /// End one program's execution memory lifetime after registry removal.
  /// `program` must be the exact proof the lease published and its generation
  /// must no longer be live in the same registry; passing the registry again
  /// makes premature consumption of a still-admitted program definite failure
  /// rather than caller-order dependent behavior. The registry removal
  /// contract remains responsible for positive drain of command execution
  /// and translations before this call. False consumes nothing.
  public static func endProgramLease(
    _ lease: GpuKMetalProgramLease,
    program: GpuProgramProof,
    registry: borrowing GpuProgramRegistry,
    accountant: inout KMetalMemoryAccountant
  ) -> Bool {
    guard program == lease.program,
      !registry.contains(program.program),
      let execution = accountant.resolveUse(lease.execution),
      execution.allocation == lease.allocation,
      execution.kind == .execution
    else { return false }
    return accountant.endUse(lease.execution)
  }
}
