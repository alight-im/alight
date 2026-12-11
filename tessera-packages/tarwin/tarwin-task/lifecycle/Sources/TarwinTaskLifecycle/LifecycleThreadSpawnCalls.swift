import TarwinABI
import TarwinKernelCalls
import TarwinSyscall
import TarwinTaskCore

/// `Thread.spawn` for lifecycle composition. The generic context remains the
/// machine, memory, scheduler, object and job owner, but the scalar and text
/// input it consumes is normalized only by `ThreadSpawnOptionsWire`. In
/// particular zero stack and guard selectors never reach that owner as
/// ambiguous numbers: the wire contract resolves them against explicit
/// system-information and target-ISA evidence before execution admission.
///
/// Validation is total before spawn authority is consumed. The fixed options
/// record and the exact byte-counted diagnostic name are both copied through
/// the context's fault-recoverable user-memory edge, the copied extent is the
/// extent normalized, and malformed UTF-8 or missing default evidence cannot
/// become a partially created thread.
public struct LifecycleThreadSpawnCalls<C: ThreadSpawnContext>: CallProvider {
  public var context: C
  /// Exact userspace ISA whose architectural page selects the default guard
  /// size. This is machine evidence fixed by the kernel composition, not a
  /// caller preference or an architecture-specific test convenience.
  public let isa: TaskISA
  /// The system-information owner's default thread-stack size. Zero means
  /// the composition carries no default evidence, so the zero-selects-default
  /// wire form fails closed while explicit nonzero sizes remain usable.
  public let defaultStackSize: UInt64

  public init(context: C, isa: TaskISA, defaultStackSize: UInt64) {
    self.context = context
    self.isa = isa
    self.defaultStackSize = defaultStackSize
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.threadSpawn ? 3 : nil
  }

  /// The fixed record and diagnostic name are variable user input validated
  /// inside the invoke edge after the argument words are complete. The legacy
  /// numberless tail-copy hook therefore fails closed.
  // Invariant: The caller's buffer is never touched here.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func result(_ outcome: ThreadSpawnOutcome) -> CallResult {
    switch outcome {
    case .spawned(let handle):
      return CallResult(first: handle)
    case .invalidArgument:
      return Self.error(1)
    case .outOfMemory:
      return Self.error(30)
    case .quotaExceeded:
      return Self.error(32)
    case .notEntitled:
      return Self.error(5)
    case .unsupported:
      return Self.error(10)
    case .denied:
      return Self.error(4)
    case .badState:
      return Self.error(23)
    }
  }

  // Invariant: every pointer passed onward names kernel scratch whose lifetime
  // is this invocation. User addresses remain integers and are copied only by
  // the context's fault-recoverable `readBytes` edge.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.threadSpawn else { return Self.error(10) }
    guard words.count == 3 else { return Self.error(1) }
    let entry = unsafe words[0]
    let argument = unsafe words[1]
    let optionsAddress = unsafe words[2]
    guard entry != 0,
      userBufferInRange(
        optionsAddress, UInt64(ThreadSpawnOptionsWire.byteCount),
        context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }

    var fixedStorage = InlineArray<40, UInt8>(repeating: 0)
    let copiedFixed = withUnsafeMutableBytes(of: &fixedStorage) { raw in
      unsafe context.readBytes(from: optionsAddress, into: raw)
    }
    guard copiedFixed else { return Self.error(1) }

    let parse = withUnsafeBytes(of: &fixedStorage) { raw in
      unsafe ThreadSpawnOptionsWire.parse(raw)
    }
    guard case .valid(let request) = parse else { return Self.error(1) }
    guard userBufferInRange(
      request.nameAddress, request.nameCount,
      context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }

    var nameStorage = InlineArray<64, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &nameStorage) { raw in
      let nameBytes = unsafe UnsafeMutableRawBufferPointer(
        rebasing: raw[..<Int(request.nameCount)])
      if request.nameCount != 0 {
        guard unsafe context.readBytes(from: request.nameAddress, into: nameBytes)
        else { return Self.error(1) }
      }
      let nameInput = unsafe UnsafeRawBufferPointer(nameBytes)
      let assessment = unsafe request.normalizedOptions(
        isa: isa, copiedName: nameInput, defaultStackSize: defaultStackSize)
      guard case .valid(let contract) = assessment else { return Self.error(1) }
      return Self.result(unsafe context.spawn(
        entry: entry,
        argument: argument,
        stackSize: contract.requestedStackBytes,
        guardSize: contract.requestedGuardBytes,
        qos: UInt32(contract.qos),
        detached: contract.detached,
        name: nameInput))
    }
  }
}
