/// Tarwin section 18.3: the kernel uses IPIs for rescheduling, remote
/// function calls and stopping CPUs. On x64 an IPI is an x2APIC interrupt
/// command. Reschedule and remote calls are fixed interrupts on two vectors
/// of the highest priority class, above every device vector the interrupt
/// composition allocates. Stop is delivered as an NMI, so a CPU that holds an
/// interrupt-masking lock still stops; an NMI carries no vector, so the
/// sender publishes the stop request in the target's per-CPU state before it
/// sends and the NMI handler reads it there.
public enum X64KernelIPI: UInt8, Equatable, Sendable {
  /// Ask the target to run its scheduler at the next preemption point.
  case reschedule = 0
  /// Ask the target to drain its remote-function-call queue.
  case remoteCall = 1
  /// Stop the target: panic, power-off and CPU offlining.
  case stop = 2

  public static let count = 3

  /// The lowest vector the kernel's fixed IPIs occupy. The interrupt
  /// composition allocates device vectors below it and places the spurious
  /// vector above the IPIs.
  public static let firstVector: UInt8 = 0xfc

  /// The IDT vector that carries this request, or nil for stop, which
  /// arrives through the NMI vector.
  @_semantics("tarwin.context.any")
  public var vector: UInt8? {
    switch self {
    case .remoteCall: return Self.firstVector
    case .reschedule: return Self.firstVector + 1
    case .stop: return nil
    }
  }

  /// Classify the vector of a delivered fixed interrupt. Returns nil for
  /// every vector that is not one of the kernel's fixed IPIs; stop is never
  /// classified here because it does not arrive as a fixed interrupt.
  @_semantics("tarwin.context.any")
  public init?(acknowledgedVector vector: UInt64) {
    switch vector {
    case UInt64(Self.firstVector): self = .remoteCall
    case UInt64(Self.firstVector) + 1: self = .reschedule
    default: return nil
    }
  }

  /// Whether the request reaches a target that runs with RFLAGS.IF clear.
  @_semantics("tarwin.context.any")
  public var deliveredWhileInterruptsMasked: Bool { self == .stop }

  /// Whether the handler ends the interrupt at the local APIC. An NMI is not
  /// recorded in the in-service register and takes no EOI.
  @_semantics("tarwin.context.any")
  public var needsEndOfInterrupt: Bool { self != .stop }

  /// The interrupt command that sends this request to one CPU, named by its
  /// x2APIC ID.
  @_semantics("tarwin.context.any")
  public func command(to apicID: UInt32) -> X64InterruptCommand? {
    if let vector {
      return X64InterruptCommand(vector: vector, deliveryMode: .fixed, destination: apicID)
    }
    return X64InterruptCommand(vector: 0, deliveryMode: .nmi, destination: apicID)
  }

  /// The interrupt command that sends this request to every CPU except the
  /// sender. Only stop is broadcast: a panic must not walk CPU topology that
  /// may be the thing that is corrupt. Reschedule and remote calls name their
  /// targets, so an idle CPU is never woken for another CPU's work.
  @_semantics("tarwin.context.any")
  public var broadcastCommand: X64InterruptCommand? {
    guard self == .stop else { return nil }
    return X64InterruptCommand(vector: 0, deliveryMode: .nmi, shorthand: .allExcludingSelf)
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Send one kernel IPI to the CPU with this x2APIC ID. For stop the caller
  /// has already published the request in the target's per-CPU state.
  @_semantics("tarwin.context.any")
  public func x64SendKernelIPI(_ ipi: X64KernelIPI, to apicID: UInt32) -> Bool {
    guard let command = ipi.command(to: apicID) else { return false }
    x64SendInterruptCommand(command)
    return true
  }

  /// Stop every other CPU. The caller has published the request where every
  /// CPU's NMI handler reads it.
  @_semantics("tarwin.context.any")
  public func x64BroadcastStop() -> Bool {
    guard let command = X64KernelIPI.stop.broadcastCommand else { return false }
    x64SendInterruptCommand(command)
    return true
  }
#endif
