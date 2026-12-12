import TarwinABI
import TarwinKernelCalls
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

// These types are the task lifecycle's syscall-edge interpretation of launch
// input. They deliberately keep the object and memory ownership split of the
// generic providers, but they do not privately re-derive wire meaning: copied
// or decoded fixed records are validated by TarwinTaskCore's canonical codecs
// before executable, bootstrap, port or startup-entry authority can move. The
// fixed scratch sizes below are the whole amplification bound; a caller cannot
// make the kernel scan or copy more by naming more processes, threads or
// handles.

private func lifecycleStoreUInt32(
  _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
) {
  for index in 0..<4 {
    unsafe output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
  }
}

private func lifecycleStoreUInt64(
  _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int
) {
  for index in 0..<8 {
    unsafe output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

/// Process-creation context adapter used by lifecycle composition. The generic
/// `ProcessCreationCalls` provider remains the fixed-record decoder and object
/// outcome owner because its request type is module-private construction
/// evidence; this adapter validates the exact decoded scalar facts against the
/// canonical `ProcessCreateOptionsWire` contract before creation is entered.
/// It therefore closes the provider's semantic holes — zero handles, unknown
/// signer classes, developer-signed input without developer-mode evidence and
/// default-stack requests without default evidence — without copying user
/// memory twice or changing object-owner ordering. A zero stack selector is
/// still forwarded as the public request protocol defines it; the adapter's
/// contract check proves that nonzero default evidence exists for the machine
/// edge that performs the actual resolution.
public struct LifecycleProcessCreationContext<C: ProcessCreationContext>: ProcessCreationContext {
  public var base: C
  public let defaultStackSize: UInt64

  public init(base: C, defaultStackSize: UInt64) {
    self.base = base
    self.defaultStackSize = defaultStackSize
  }

  public var userRange: Range<UInt64> { base.userRange }

  public mutating func readWords(
    from address: UInt64, into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe base.readWords(from: address, into: output)
  }

  public mutating func preflight(launch: UInt64, job: UInt64) -> ProcessCreateOutcome? {
    unsafe base.preflight(launch: launch, job: job)
  }

  // Invariant: `request` is the provider's complete decoded fixed record. The
  // canonical byte reconstruction is validation evidence only; it never
  // replaces the request object or samples user memory again.
  public mutating func createProcess(_ request: ProcessCreateRequest) -> ProcessCreateOutcome {
    var wireStorage = InlineArray<64, UInt8>(repeating: 0)
    withUnsafeMutableBytes(of: &wireStorage) { raw in
      unsafe lifecycleStoreUInt64(request.executable, into: raw, at: 0)
      unsafe lifecycleStoreUInt64(request.bootstrap, into: raw, at: 8)
      unsafe lifecycleStoreUInt64(request.identity.appId, into: raw, at: 16)
      unsafe lifecycleStoreUInt64(request.identity.team, into: raw, at: 24)
      unsafe lifecycleStoreUInt64(request.entitlements, into: raw, at: 32)
      unsafe lifecycleStoreUInt64(request.stackSize, into: raw, at: 40)
      unsafe lifecycleStoreUInt32(request.identity.signingSource, into: raw, at: 48)
      var flags: UInt32 = 0
      if request.identity.developerMode {
        flags |= ProcessCreateOptionsContract.developerModeFlag
      }
      if request.identity.isMain {
        flags |= ProcessCreateOptionsContract.mainProcessFlag
      }
      unsafe lifecycleStoreUInt32(flags, into: raw, at: 52)
    }
    let assessment = withUnsafeBytes(of: &wireStorage) { raw in
      unsafe ProcessCreateOptionsWire.assess(
        bytes: raw, defaultStackSize: defaultStackSize)
    }
    switch assessment {
    case .valid:
      break
    case .refused:
      return .invalidArgument
    }
    return unsafe base.createProcess(request)
  }

  public mutating func startProcess(named process: UInt64) -> ProcessStartOutcome {
    unsafe base.startProcess(named: process)
  }
}

/// Lifecycle's `Process.create`/`Process.start` provider boundary. Scalar
/// input to creation is assessed by `ProcessCreateScalarContract` before the
/// object owner's preflight or any user-memory copy can be consumed, while
/// the one-word start shape is assessed by `ProcessLifecycleScalarContract`
/// before object authority is delegated. The fixed argument block itself is
/// still copied once by the generic creation provider because its
/// `ProcessCreateRequest` construction evidence is module-owned;
/// `LifecycleProcessCreationContext` remains the canonical-wire validation
/// adapter around that handoff. This composition therefore gives lifecycle
/// one canonical scalar edge without copying user memory twice or
/// reconstructing object-owner request evidence unsafely.
public struct LifecycleProcessCreationCalls<C: ProcessCreationContext>: CallProvider {
  private var base: ProcessCreationCalls<LifecycleProcessCreationContext<C>>

  public init(context: C, defaultStackSize: UInt64) {
    base = ProcessCreationCalls(
      context: LifecycleProcessCreationContext(
        base: context, defaultStackSize: defaultStackSize))
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.processCreate:
      UInt32(ProcessCreateScalarContract.argumentCount)
    case TarwinCall.processStart:
      UInt32(ProcessLifecycleScalarContract.oneArgumentCount)
    default:
      nil
    }
  }

  public func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    base.copyUserWords(from: address, into: destination)
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: scalar assessment happens before delegation and performs no
  // memory access. Valid input is forwarded unchanged, so the generic provider
  // remains the single copier of the fixed argument block.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    if number == TarwinCall.processCreate {
      guard case .valid = unsafe ProcessCreateScalarContract.assess(
        words: words, userRange: base.context.userRange)
      else { return Self.error(1) }
    } else if number == TarwinCall.processStart {
      guard case .valid(.start(_)) = unsafe ProcessLifecycleScalarContract.assessStart(words: words)
      else { return Self.error(1) }
    }
    return base.invoke(number: number, words: words)
  }
}

/// `Process.launch` for lifecycle composition. Scalar shape is canonicalized
/// by `ProcessLaunchScalarContract`, while fixed bytes are decoded only by
/// `ProcessLaunchOptionsWire`. Validation is sequenced around authority rather
/// than convenience: executable and port preflight precede the fixed copy, the
/// selected job is proved before variable-sized input is copied, and only
/// after the canonical options and every parent startup entry pass validation
/// does the launch implementation receive the exact copied bytes. Validation
/// itself moves nothing, so malformed input cannot consume a startup handle
/// before being refused.
public struct LifecycleProcessLaunchCalls<C: ProcessLaunchContext>: CallProvider {
  public var context: C
  public let defaultStackSize: UInt64

  public init(context: C, defaultStackSize: UInt64) {
    self.context = context
    self.defaultStackSize = defaultStackSize
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.processLaunch ? 4 : nil
  }

  public func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func result(_ outcome: ProcessLaunchOutcome) -> CallResult {
    switch outcome {
    case .submitted:
      return CallResult()
    case .invalidArgument:
      return Self.error(1)
    case .invalidHandle:
      return Self.error(2)
    case .wrongType:
      return Self.error(3)
    case .accessDenied:
      return Self.error(4)
    case .notEntitled:
      return Self.error(5)
    case .notFound:
      return Self.error(20)
    case .quotaExceeded:
      return Self.error(32)
    case .outOfMemory:
      return Self.error(30)
    }
  }

  private static func preflightError(_ outcome: ProcessLaunchOutcome) -> CallResult {
    switch outcome {
    case .submitted, .invalidArgument:
      return Self.error(1)
    default:
      return result(outcome)
    }
  }

  // Invariant: all pointers passed onward refer to kernel scratch in this
  // invocation, never user memory. `entryStorage` is a fixed 4 KiB bound from
  // EX-125 rather than population-dependent storage; an empty input copies
  // nothing into it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.processLaunch else { return Self.error(10) }
    guard case .valid(let scalar) = unsafe ProcessLaunchScalarContract.assess(
      words: words, userRange: context.userRange)
    else { return Self.error(1) }
    let executable = scalar.executable
    let optionsAddress = scalar.optionsAddress
    let port = scalar.port
    let key = scalar.key
    if let failure = unsafe context.preflight(executable: executable, job: 0, port: port) {
      return Self.preflightError(failure)
    }

    var fixedStorage = InlineArray<64, UInt8>(repeating: 0)
    let copiedFixed = withUnsafeMutableBytes(of: &fixedStorage) { raw in
      unsafe context.readBytes(from: optionsAddress, into: raw)
    }
    guard copiedFixed else { return Self.error(1) }

    let parse = withUnsafeBytes(of: &fixedStorage) { raw in
      unsafe ProcessLaunchOptionsWire.parse(raw)
    }
    guard case .valid(let request) = parse else { return Self.error(1) }

    let initialCount64 = UInt64(request.initialEntryCount)
    let initialByteCount = initialCount64 * 16
    guard userBufferInRange(
      request.nameAddress, request.nameCount,
      context.userRange.lowerBound, context.userRange.upperBound),
      userBufferInRange(
        request.initialEntriesAddress, initialByteCount,
        context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    if let failure = unsafe context.preflight(
      executable: executable, job: request.job, port: port)
    {
      return Self.preflightError(failure)
    }

    var entryStorage = InlineArray<4096, UInt8>(repeating: 0)
    var nameStorage = InlineArray<64, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &entryStorage) { entryRaw in
      withUnsafeMutableBytes(of: &nameStorage) { nameRaw in
        let entryBytes = unsafe UnsafeMutableRawBufferPointer(
          rebasing: entryRaw[..<Int(initialByteCount)])
        let nameBytes = unsafe UnsafeMutableRawBufferPointer(
          rebasing: nameRaw[..<Int(request.nameCount)])
        if initialByteCount != 0 {
          guard unsafe context.readBytes(from: request.initialEntriesAddress, into: entryBytes)
          else { return Self.error(1) }
        }
        if request.nameCount != 0 {
          guard unsafe context.readBytes(from: request.nameAddress, into: nameBytes)
          else { return Self.error(1) }
        }

        let entryInput = unsafe UnsafeRawBufferPointer(entryBytes)
        switch unsafe StartupMessageContract.validateParentEntryWire(bytes: entryInput) {
        case .valid:
          break
        case .refused:
          return Self.error(1)
        }

        let nameInput = unsafe UnsafeRawBufferPointer(nameBytes)
        let assessment = unsafe request.normalizedOptions(
          copiedName: nameInput, defaultStackSize: defaultStackSize)
        guard case .valid(let contract) = assessment else { return Self.error(1) }
        var launchFlags: UInt32 = 0
        if contract.startSuspended {
          launchFlags |= ProcessLaunchOptionsContract.suspendedFlag
        }
        if contract.inheritQoS {
          launchFlags |= ProcessLaunchOptionsContract.inheritQoSFlag
        }
        if contract.confined {
          launchFlags |= ProcessLaunchOptionsContract.confinedFlag
        }

        return Self.result(unsafe context.launch(
          executable: executable,
          name: nameInput,
          arguments: contract.argumentsMemory,
          initialEntries: entryInput,
          initialCount: contract.initialEntryCount,
          flags: launchFlags,
          job: contract.job,
          stackSize: contract.requestedStackBytes,
          port: port,
          key: key))
      }
    }
  }
}
