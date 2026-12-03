import Synchronization

// §28.2 kernel trace events. A ring slot carries a kind, a subject and a
// value; this file is the one definition of what those two words mean for
// each of the nine kernel event classes, used by the kernel paths that emit
// them and by the trace service that decodes them. Decoding is strict: a
// payload no emitter can produce is not an event.

public enum KernelEventPhase: UInt8, Sendable {
  case entry = 1
  case exit = 2
}
public enum KernelFaultAccess: UInt8, Sendable {
  case read = 1
  case write = 2
  case execute = 3
}
public enum KernelIOPhase: UInt8, Sendable {
  case request = 1
  case completion = 2
}
public enum KernelBlockOperation: UInt8, Sendable {
  case read = 1
  case write = 2
  case flush = 3
  case discard = 4
  case writeZeroes = 5
  /// A write that must be durable before it completes.
  case forcedWrite = 6
  /// A zone management command (open, close, finish, reset).
  case zone = 7
  /// A write that is applied entirely or not at all.
  case atomicWrite = 8
}
public enum KernelNetworkDirection: UInt8, Sendable {
  case ingress = 1
  case egress = 2
}

public enum KernelEvent: Equatable, Sendable {
  /// The CPU stopped running `previousThread` and runs `nextThread`; zero is
  /// the CPU's idle thread. subject: next, value: previous.
  case contextSwitch(previousThread: UInt64, nextThread: UInt64)
  /// `thread` became runnable. `wakerThread` is zero when no thread is
  /// identified as the waker: an interrupt or a timer woke it, or the site
  /// reporting the wake-up does not know. subject: thread, value: waker.
  case wakeUp(thread: UInt64, wakerThread: UInt64)
  /// subject: interrupt number, value: phase.
  case interrupt(number: UInt64, phase: KernelEventPhase)
  /// subject: thread. value: phase in bits 0-7, call number in bits 8-31,
  /// status in bits 32-63. An entry has no status. The number field holds
  /// every train's numbering, the Tarwin-only calls above 0x10000 included.
  case systemCall(thread: UInt64, number: UInt32, phase: KernelEventPhase, status: UInt32)
  /// subject: thread. value: the faulting page's address with the access in
  /// bits 0-1 and the user-mode flag in bit 2.
  case pageFault(thread: UInt64, page: UInt64, access: KernelFaultAccess, user: Bool)
  /// subject: device. value: phase in bits 0-7, operation in bits 8-15,
  /// request identifier in bits 16-63.
  case block(device: UInt64, request: UInt64, operation: KernelBlockOperation, phase: KernelIOPhase)
  /// subject: interface. value: direction in bits 0-7, transport protocol in
  /// bits 8-15, byte count in bits 16-63.
  case network(
    interface: UInt64, direction: KernelNetworkDirection, transportProtocol: UInt8,
    byteCount: UInt64)
  /// subject: fence, value: the status it was signalled with.
  case fenceSignal(fence: UInt64, status: UInt64)
  /// subject: the power domain (zero is the whole system). value: previous
  /// state in bits 0-31, new state in bits 32-63.
  case powerState(domain: UInt64, previous: UInt32, next: UInt32)

  public static let pageMask: UInt64 = 0xfff
  public static let packedFieldLimit: UInt64 = 1 << 48
  /// System-call numbers are below this.
  public static let callNumberLimit: UInt32 = 1 << 24

  /// A page-fault event for any faulting address: the trace records the page.
  @inlinable
  public static func pageFault(
    thread: UInt64, address: UInt64, access: KernelFaultAccess, user: Bool
  ) -> KernelEvent {
    .pageFault(thread: thread, page: address & ~pageMask, access: access, user: user)
  }

  @inlinable
  public var kind: TraceKind {
    switch self {
    case .contextSwitch: return .contextSwitch
    case .wakeUp: return .wake
    case .interrupt: return .interrupt
    case .systemCall: return .syscall
    case .pageFault: return .fault
    case .block: return .block
    case .network: return .network
    case .fenceSignal: return .fence
    case .powerState: return .power
    }
  }

  /// The ring record for this event, or nil when a field does not fit its
  /// place in the record. Nothing is truncated.
  @inlinable
  public func record(monotonicNanos: UInt64) -> TraceRecord? {
    let subject: UInt64
    let value: UInt64
    switch self {
    case .contextSwitch(let previous, let next):
      (subject, value) = (next, previous)
    case .wakeUp(let thread, let waker):
      guard thread != 0 else { return nil }
      (subject, value) = (thread, waker)
    case .interrupt(let number, let phase):
      (subject, value) = (number, UInt64(phase.rawValue))
    case .systemCall(let thread, let number, let phase, let status):
      guard phase == .exit || status == 0, number < KernelEvent.callNumberLimit else {
        return nil
      }
      subject = thread
      value = UInt64(phase.rawValue) | UInt64(number) << 8 | UInt64(status) << 32
    case .pageFault(let thread, let page, let access, let user):
      guard page & KernelEvent.pageMask == 0 else { return nil }
      subject = thread
      value = page | UInt64(access.rawValue) | (user ? 4 : 0)
    case .block(let device, let request, let operation, let phase):
      guard request < KernelEvent.packedFieldLimit else { return nil }
      subject = device
      value = UInt64(phase.rawValue) | UInt64(operation.rawValue) << 8 | request << 16
    case .network(let interface, let direction, let transportProtocol, let byteCount):
      guard byteCount < KernelEvent.packedFieldLimit else { return nil }
      subject = interface
      value = UInt64(direction.rawValue) | UInt64(transportProtocol) << 8 | byteCount << 16
    case .fenceSignal(let fence, let status):
      guard fence != 0 else { return nil }
      (subject, value) = (fence, status)
    case .powerState(let domain, let previous, let next):
      (subject, value) = (domain, UInt64(previous) | UInt64(next) << 32)
    }
    return TraceRecord(monotonicNanos: monotonicNanos, kind: kind, subject: subject, value: value)
  }

  /// Decode a kernel ring record. Nil for a user record and for any payload
  /// `record(monotonicNanos:)` cannot have produced.
  public init?(_ record: TraceRecord) {
    let subject = record.subject
    let value = record.value
    let low = UInt8(truncatingIfNeeded: value)
    switch record.kind {
    case .contextSwitch:
      self = .contextSwitch(previousThread: value, nextThread: subject)
    case .wake:
      guard subject != 0 else { return nil }
      self = .wakeUp(thread: subject, wakerThread: value)
    case .interrupt:
      guard value < 256, let phase = KernelEventPhase(rawValue: low) else { return nil }
      self = .interrupt(number: subject, phase: phase)
    case .syscall:
      guard let phase = KernelEventPhase(rawValue: low) else { return nil }
      let status = UInt32(truncatingIfNeeded: value >> 32)
      guard phase == .exit || status == 0 else { return nil }
      self = .systemCall(
        thread: subject, number: UInt32(truncatingIfNeeded: value >> 8) & (KernelEvent.callNumberLimit - 1),
        phase: phase,
        status: status)
    case .fault:
      guard let access = KernelFaultAccess(rawValue: low & 3), value & 0xff8 == 0 else {
        return nil
      }
      self = .pageFault(
        thread: subject, page: value & ~KernelEvent.pageMask, access: access,
        user: value & 4 != 0)
    case .block:
      guard let phase = KernelIOPhase(rawValue: low),
        let operation = KernelBlockOperation(rawValue: UInt8(truncatingIfNeeded: value >> 8))
      else { return nil }
      self = .block(device: subject, request: value >> 16, operation: operation, phase: phase)
    case .network:
      guard let direction = KernelNetworkDirection(rawValue: low) else { return nil }
      self = .network(
        interface: subject, direction: direction,
        transportProtocol: UInt8(truncatingIfNeeded: value >> 8), byteCount: value >> 16)
    case .fence:
      guard subject != 0 else { return nil }
      self = .fenceSignal(fence: subject, status: value)
    case .power:
      self = .powerState(
        domain: subject, previous: UInt32(truncatingIfNeeded: value),
        next: UInt32(truncatingIfNeeded: value >> 32))
    case .userBegin, .userEnd, .userInstant, .userCounter:
      return nil
    }
  }
}

/// Which kernel event classes are being traced. The trace service turns
/// classes on and off; every kernel emit site asks first, so a class nobody
/// is tracing costs its site one load and one test and nothing else: no
/// clock read, no event construction, no ring access.
public struct KernelTraceGate: ~Copyable, Sendable {
  @usableFromInline let mask = Atomic<UInt32>(0)

  public init() {}

  @inlinable @inline(__always)
  static func bit(_ kind: TraceKind) -> UInt32 { 1 << UInt32(kind.rawValue) }

  @inlinable @inline(__always)
  public borrowing func enabled(_ kind: TraceKind) -> Bool {
    mask.load(ordering: .relaxed) & KernelTraceGate.bit(kind) != 0
  }

  /// Turn one kernel event class on or off. User event kinds are not kernel
  /// classes and are refused.
  public borrowing func set(_ kind: TraceKind, enabled: Bool) -> Bool {
    guard kernelWireKind(kind) else { return false }
    if enabled {
      mask.bitwiseOr(KernelTraceGate.bit(kind), ordering: .sequentiallyConsistent)
    } else {
      mask.bitwiseAnd(~KernelTraceGate.bit(kind), ordering: .sequentiallyConsistent)
    }
    return true
  }
}

public enum KernelTraceEmitResult: Equatable, Sendable {
  case disabled, invalid, wrongCPU, nonMonotonic, full, stored
  /// The ring was already being written: by an interrupt that arrived inside
  /// an emission on the same CPU, or by another CPU acting on this CPU's
  /// queue. The event is counted as lost; the ring is untouched.
  case reentered
}

extension KernelTraceProducer {
  /// The kernel emit site for one event class on this CPU's ring. `event`,
  /// `monotonic` and `consumed` run only when the class is being traced. The
  /// record is written as canonical ring bytes and published last.
  @inline(__always)
  public mutating func emit(
    _ kind: TraceKind, gate: borrowing KernelTraceGate, currentCpu: UInt64,
    event: () -> KernelEvent, monotonic: () -> UInt64, consumed: () -> UInt64,
    writeByte: (UInt64, UInt64, UInt8) -> Void, releaseHead: (UInt64) -> Void
  ) -> KernelTraceEmitResult {
    if !gate.enabled(kind) { return .disabled }
    let event = event()
    guard event.kind == kind, let record = event.record(monotonicNanos: monotonic()) else {
      return .invalid
    }
    switch recordBytes(
      currentCpu: currentCpu, record, consumed: consumed(), writeByte: writeByte,
      releaseHead: releaseHead)
    {
    case .stored: return .stored
    case .full: return .full
    case .nonMonotonic: return .nonMonotonic
    case .wrongCPU: return .wrongCPU
    case .userRecord: return .invalid
    }
  }
}
