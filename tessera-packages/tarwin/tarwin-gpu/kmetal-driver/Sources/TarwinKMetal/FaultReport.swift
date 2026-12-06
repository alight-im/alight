/// Narrowest honest scope of one GPU or accelerator fault (Tarwin.md
/// section 22.10 rules 1 and 2), ordered from the most specific command
/// scope outward. A report never widens merely because wider device state
/// exists, and never narrows itself by guessing an identity the hardware or
/// driver does not know.
public enum KMetalFaultScope: UInt8, Equatable {
  case command = 1
  case queue = 2
  case context = 3
  case engine = 4
  case device = 5
}

/// The driver-visible kind of one fault. The first four cases are the fault
/// classes section 22.10 rule 1 names; the later cases distinguish terminal
/// ownership transitions that clients must not mistake for execution faults.
public enum KMetalFaultKind: UInt8, Equatable {
  /// A device or shared-virtual memory access faulted.
  case memory = 1
  /// A command was malformed, impossible for the admitted objects, or
  /// rejected by family execution validation.
  case command = 2
  /// Device firmware reported a fault or stopped answering honestly.
  case firmware = 3
  /// Execution did not make progress inside the device's honest timeout.
  case hang = 4
  /// The user-mode or mediated transport lost canonical ordering evidence.
  case transportCorruption = 5
  /// A driver or device reset ended the affected epoch.
  case reset = 6
  /// The device was removed.
  case removal = 7
  /// Adapter power went down; recovery is a fresh epoch, never reuse of the
  /// old one.
  case powerLoss = 8
  /// Protected content could no longer be kept behind its negotiated path.
  case protectionFailure = 9
}

/// The class of the faulting address, never the address value. `.none` is
/// exact for a command, firmware, hang or transport fault that has no
/// faulting address; it is not an omission or an unknown. Keeping the value
/// out of the report is deliberate: a raw GPU or host address can disclose
/// another client's layout while adding no recovery authority.
public enum KMetalFaultAddressClass: UInt8, Equatable {
  case none = 1
  case systemMemory = 2
  case deviceLocal = 3
  case gpuVirtual = 4
  case sharedVirtual = 5
}

/// One privacy-preserving GPU or accelerator fault report (Tarwin.md
/// section 22.10 rule 2). It carries only the narrowest honest scope,
/// adapter identity, context and queue where known, kind, address class and
/// whether recovery is possible. There is deliberately no API for command
/// bytes, pixel or backing memory, register dumps, host pointers, a raw
/// fault address or another client's payload: those bytes are not diagnostic
/// identity and must never cross the reporting boundary.
///
/// Zero means the corresponding identity is honestly unknown. Identity shape
/// is validated by scope:
///
/// - a command report must know its context, queue and nonzero queue-local
///   serial;
/// - a queue report must know its context and queue and cannot name one
///   serial;
/// - a context report must know its context and cannot name one serial;
/// - an engine or device report cannot name a serial. It may still carry a
///   context or queue when the hardware honestly knows one.
///
/// The serial is the queue-local execution identity the driver already uses
/// for completion ownership. It is not a client capability and is never
/// stable across an epoch.
public struct KMetalFaultReport: Equatable {
  public let scope: KMetalFaultScope
  public let adapter: UInt64
  public let context: UInt64
  public let queue: UInt64
  public let serial: UInt64
  public let kind: KMetalFaultKind
  public let addressClass: KMetalFaultAddressClass
  public let recoveryPossible: Bool

  public init?(
    scope: KMetalFaultScope,
    adapter: UInt64,
    context: UInt64 = 0,
    queue: UInt64 = 0,
    serial: UInt64 = 0,
    kind: KMetalFaultKind,
    addressClass: KMetalFaultAddressClass,
    recoveryPossible: Bool
  ) {
    guard adapter != 0 else { return nil }
    switch scope {
    case .command:
      guard context != 0, queue != 0, serial != 0 else { return nil }
    case .queue:
      guard context != 0, queue != 0, serial == 0 else { return nil }
    case .context:
      guard context != 0, serial == 0 else { return nil }
    case .engine, .device:
      guard serial == 0 else { return nil }
    }
    self.scope = scope
    self.adapter = adapter
    self.context = context
    self.queue = queue
    self.serial = serial
    self.kind = kind
    self.addressClass = addressClass
    self.recoveryPossible = recoveryPossible
  }

  /// The recovery scope at which `GpuDeviceRecovery` or a family-equivalent
  /// epoch owner may begin. Command and queue faults are still recovery
  /// evidence, not proof that the hardware can isolate either object: the
  /// driver chooses the honest wider hardware scope. This property only
  /// prevents a report from being read as narrower than context recovery.
  public var recoveryScope: KMetalFaultScope {
    switch scope {
    case .command, .queue, .context: return .context
    case .engine: return .engine
    case .device: return .device
    }
  }
}

/// Caller-owned fixed storage for privacy-preserving fault reports of one
/// serialized lane or device service. Reports are retained oldest first; a
/// full store refuses new evidence rather than overwriting the oldest
/// unreported fault or allocating behind the kernel profile. The service
/// owner chooses capacity for the lane state machine it implements.
///
/// This buffer is transport, not analysis: it does not merge, widening or
/// interpret reports. Merging independent faults would risk turning the
/// narrowest honest scope into a guessed one.
public struct KMetalFaultReportBuffer: ~Copyable {
  /// Caller-owned report slots. A slot is meaningful only when `live` is
  /// true; the value is otherwise ignored and overwritten before reuse.
  public struct Slot {
    internal var live = false
    internal var report = KMetalFaultReport(
      scope: .device, adapter: 1, kind: .reset, addressClass: .none,
      recoveryPossible: false)!

    public init() {}
  }

  private let slots: UnsafeMutableBufferPointer<Slot>
  private var oldest = 0
  private var count = 0

  public init?(slots: UnsafeMutableBufferPointer<Slot>) {
    guard !slots.isEmpty else { return nil }
    for slot in slots where slot.live { return nil }
    self.slots = slots
  }

  public var isEmpty: Bool { count == 0 }
  public var isFull: Bool { count == slots.count }
  public var retained: Int { count }

  /// Retain one already validated report. False when storage is full; the
  /// caller must then preserve the fault through its recovery ownership path
  /// rather than pretending it was reported.
  @discardableResult
  public mutating func publish(_ report: KMetalFaultReport) -> Bool {
    guard count < slots.count else { return false }
    let index = (oldest + count) % slots.count
    slots[index].report = report
    slots[index].live = true
    count += 1
    return true
  }

  /// Copy out and remove the oldest retained report.
  public mutating func take() -> KMetalFaultReport? {
    guard count != 0 else { return nil }
    let index = oldest
    let report = slots[index].report
    slots[index].live = false
    slots[index].report = KMetalFaultReport(
      scope: .device, adapter: 1, kind: .reset, addressClass: .none,
      recoveryPossible: false)!
    oldest = (oldest + 1) % slots.count
    count -= 1
    if count == 0 { oldest = 0 }
    return report
  }

  /// Remove every retained report without reporting it. This is valid only
  /// when the owning epoch itself is being destroyed after its clients have
  /// received reset or loss indications; it is not a overflow policy.
  public mutating func removeAll() {
    while take() != nil {}
  }
}
