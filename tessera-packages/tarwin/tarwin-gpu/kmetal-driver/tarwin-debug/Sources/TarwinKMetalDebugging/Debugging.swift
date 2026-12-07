import TarwinGPU
import TarwinKMetal
import TarwinObject

/// Kernel-authoritative shader debugging for KMetal programs (Tarwin.md
/// section 22.10 rule 4).
///
/// `KMetalShaderDebugTable` is deliberately independent of Tarwin process,
/// job and object proof types: it receives current inspection authority as a
/// proof bit. This composition is where that bit is answered. Every open,
/// state read and breakpoint mutation compares the kernel-facing context
/// proof with the driver context, compares the kernel-facing program proof
/// with the program table's frozen verified identity, and evaluates
/// `GpuInspection.debugAdmits` again. The kernel proof should be the fresh
/// result of `GpuProgramRegistry.inspectionProof` for the operation, which is
/// the resolution path available to an inspect-entitled external tool as well
/// as the owner. Nothing is admitted because a session was opened earlier,
/// because a numeric process ID matched once, or because shared memory still
/// contains a stale ticket.
///
/// The bridge adds no memory access surface. It only decides whether the
/// program-scoped ordinal debug state and instruction-offset breakpoints of
/// the core table may operate. `inspectorTicket` is the authenticated debug
/// client's own session identity in the surrounding composition; it is used
/// to keep sessions apart, while authority over the target comes exclusively
/// from `GpuInspector` and the exact target process inside the program proof.
/// A tool whose inspect right has narrowed fails the next operation even if
/// its ticket and session still exist.
public enum KMetalKernelShaderDebugging {
  /// Whether the kernel-facing context proof and the KMetal client's context
  /// describe the same logical admission. Both values are evidence to
  /// compare; neither one is trusted independently.
  public static func contextsMatch(
    kernel kernelContext: GpuContextProof, contract context: borrowing KMetalContext
  ) -> Bool {
    kernelContext.process.id == context.process
      && kernelContext.context == context.id
      && kernelContext.adapter == context.adapter
      && kernelContext.slotEpoch == context.epoch
      && kernelContext.operations == context.operations
  }

  private static func digestMatches(
    _ kernel: GpuProgramDigest, _ contract: KMetalProgramDigest
  ) -> Bool {
    kernel.a == contract.a && kernel.b == contract.b
      && kernel.c == contract.c && kernel.d == contract.d
  }

  /// Whether a kernel program proof and the driver program-table resolution
  /// name the same frozen verified binary in the same context epoch. The
  /// proof's digest, exact byte count and debug-information bit must match;
  /// an equally sized binary, copied digest from another generation or a
  /// release rebuild is not the debug target.
  public static func programMatches(
    kernel program: GpuProgramProof, context kernelContext: GpuContextProof,
    contract description: KMetalProgramDescription
  ) -> Bool {
    program.process == kernelContext.process
      && program.context == kernelContext.context
      && program.device == kernelContext.device
      && program.slotEpoch == kernelContext.slotEpoch
      && program.bytes == description.bytes
      && program.operation == description.operation
      && program.engine == description.engine
      && program.debugInformation == description.debugInformation
      && digestMatches(program.digest, description.digest)
  }

  private static func commonAdmits(
    kernelProgram: GpuProgramProof,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    adapter: UInt64,
    description: KMetalProgramDescription,
    inspector: GpuInspector
  ) -> Bool {
    guard contextsMatch(kernel: kernelContext, contract: context),
      adapter == kernelContext.adapter,
      programMatches(
        kernel: kernelProgram, context: kernelContext, contract: description)
    else { return false }
    return GpuInspection.debugAdmits(program: kernelProgram, inspector: inspector)
  }

  private static func openAdmits<Device: KMetalShaderDebugDevice & ~Copyable>(
    program programTicket: KMetalProgram,
    kernelProgram: GpuProgramProof,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    programs: borrowing KMetalProgramTable,
    debug: borrowing KMetalShaderDebugTable<Device>,
    inspector: GpuInspector
  ) -> Bool {
    guard let description = programs.resolve(programTicket, context: context)
    else { return false }
    return commonAdmits(
      kernelProgram: kernelProgram, kernelContext: kernelContext, context: context,
      adapter: debug.facts.adapter, description: description, inspector: inspector)
  }

  private static func sessionAdmits<Device: KMetalShaderDebugDevice & ~Copyable>(
    _ session: KMetalShaderDebugSession,
    kernelProgram: GpuProgramProof,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    debug: borrowing KMetalShaderDebugTable<Device>,
    inspector: GpuInspector
  ) -> Bool {
    guard let description = debug.program(of: session) else { return false }
    return commonAdmits(
      kernelProgram: kernelProgram, kernelContext: kernelContext, context: context,
      adapter: debug.facts.adapter, description: description, inspector: inspector)
  }

  /// Open a program-scoped debug session after kernel inspection admission.
  /// `kernelProgram` must be freshly resolved through
  /// `GpuProgramRegistry.inspectionProof` for the same verified binary as
  /// `programTicket`; this method compares it
  /// with the program table rather than trusting either side. nil publishes
  /// no device debug control.
  public static func open<Device: KMetalShaderDebugDevice & ~Copyable>(
    program programTicket: KMetalProgram,
    kernelProgram: GpuProgramProof,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    programs: inout KMetalProgramTable,
    debug: inout KMetalShaderDebugTable<Device>,
    inspector: GpuInspector,
    inspectorTicket: UInt64
  ) -> KMetalShaderDebugSession? {
    guard inspectorTicket != 0,
      openAdmits(
        program: programTicket, kernelProgram: kernelProgram,
        kernelContext: kernelContext, context: context, programs: programs,
        debug: debug, inspector: inspector)
    else { return nil }
    return debug.open(
      program: programTicket, context: context, programs: &programs,
      inspector: inspectorTicket, inspectionAuthority: true)
  }

  /// Read one ordinal debug-state word after re-evaluating exact target
  /// identity and current inspection authority. `index` remains a debug
  /// ordinal, never a memory address.
  public static func readState<Device: KMetalShaderDebugDevice & ~Copyable>(
    _ session: KMetalShaderDebugSession,
    index: UInt64,
    kernelProgram: GpuProgramProof,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    debug: inout KMetalShaderDebugTable<Device>,
    inspector: GpuInspector,
    inspectorTicket: UInt64
  ) -> UInt64? {
    guard inspectorTicket != 0,
      sessionAdmits(
        session, kernelProgram: kernelProgram, kernelContext: kernelContext,
        context: context, debug: debug, inspector: inspector)
    else { return nil }
    return debug.readState(
      session, index: index, context: context, inspector: inspectorTicket,
      inspectionAuthority: true)
  }

  /// Install one instruction-offset breakpoint after re-evaluating kernel
  /// inspection authority. The core table enforces offset alignment and the
  /// frozen program extent.
  public static func setBreakpoint<Device: KMetalShaderDebugDevice & ~Copyable>(
    _ session: KMetalShaderDebugSession,
    offset: UInt64,
    kernelProgram: GpuProgramProof,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    debug: inout KMetalShaderDebugTable<Device>,
    inspector: GpuInspector,
    inspectorTicket: UInt64
  ) -> Bool {
    guard inspectorTicket != 0,
      sessionAdmits(
        session, kernelProgram: kernelProgram, kernelContext: kernelContext,
        context: context, debug: debug, inspector: inspector)
    else { return false }
    return debug.setBreakpoint(
      session, offset: offset, context: context, inspector: inspectorTicket,
      inspectionAuthority: true)
  }

  /// Remove one exact instruction-offset breakpoint after re-evaluating
  /// kernel inspection authority. A device refusal is not rewritten as
  /// removal by either layer.
  public static func clearBreakpoint<Device: KMetalShaderDebugDevice & ~Copyable>(
    _ session: KMetalShaderDebugSession,
    offset: UInt64,
    kernelProgram: GpuProgramProof,
    kernelContext: GpuContextProof,
    context: borrowing KMetalContext,
    debug: inout KMetalShaderDebugTable<Device>,
    inspector: GpuInspector,
    inspectorTicket: UInt64
  ) -> Bool {
    guard inspectorTicket != 0,
      sessionAdmits(
        session, kernelProgram: kernelProgram, kernelContext: kernelContext,
        context: context, debug: debug, inspector: inspector)
    else { return false }
    return debug.clearBreakpoint(
      session, offset: offset, context: context, inspector: inspectorTicket,
      inspectionAuthority: true)
  }

  /// Close a session. Closing and epoch-end detach are lifetime operations,
  /// not disclosure operations, so they do not require inspection authority;
  /// a revoked debugger must never leave breakpoints or halted device state
  /// behind merely because its authority ended.
  public static func close<Device: KMetalShaderDebugDevice & ~Copyable>(
    _ session: KMetalShaderDebugSession,
    programs: inout KMetalProgramTable,
    debug: inout KMetalShaderDebugTable<Device>
  ) -> Bool {
    debug.close(session, programs: &programs)
  }

  /// End every session of one exact context epoch. This is the composition
  /// point a context teardown or device reset calls before the context slot
  /// may be reused. Failed detachment remains occupied-but-inactive in the
  /// core table rather than becoming reusable state.
  @discardableResult
  public static func contextEnded<Device: KMetalShaderDebugDevice & ~Copyable>(
    kernel kernelContext: GpuContextProof,
    programs: inout KMetalProgramTable,
    debug: inout KMetalShaderDebugTable<Device>
  ) -> Bool {
    guard kernelContext.context != 0, kernelContext.adapter == debug.facts.adapter
    else { return false }
    debug.contextEnded(
      context: kernelContext.context, epoch: kernelContext.slotEpoch, programs: &programs)
    return true
  }
}
