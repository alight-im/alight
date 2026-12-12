import TarwinABI
import TarwinObject
import TarwinSyscall

/// What the kernel records about a process when the Launcher creates it
/// (Tarwin §11.2 step 1). The process identifier is the process object's
/// koid, which the kernel assigns.
public struct ProcessIdentity: Equatable, Sendable {
  /// The application (bundle) identifier, as `Object.info` reports it.
  public var appId: UInt64
  /// The developer team the executable is signed for.
  public var team: UInt64
  /// Where the code signature comes from, in the security layer's encoding.
  public var signingSource: UInt32
  public var developerMode: Bool
  /// The application's main process, the only one given a Presence.
  public var isMain: Bool

  @_semantics("tarwin.context.any")
  public init(
    appId: UInt64 = 0, team: UInt64 = 0, signingSource: UInt32 = 0, developerMode: Bool = false,
    isMain: Bool = false
  ) {
    self.appId = appId
    self.team = team
    self.signingSource = signingSource
    self.developerMode = developerMode
    self.isMain = isMain
  }
}

/// One decoded `Process.create`.
public struct ProcessCreateRequest {
  /// The Launcher's `Launch` resource and the job the process goes into.
  public let launch, job: UInt64
  /// The executable's node, and the child end of the bootstrap channel,
  /// which leaves the caller's table and becomes the child's one handle.
  public let executable, bootstrap: UInt64
  public let identity: ProcessIdentity
  /// The entitlements the Launcher derived; the process holds those of them
  /// its executable's signed note declares. Job ceilings are applied whenever
  /// that stored word is used, not destructively copied into it here.
  public let entitlements: UInt64
  /// The main thread's stack; zero asks for the default.
  public let stackSize: UInt64
}

public enum ProcessCreateOutcome {
  /// The handle installed in the caller's table and the process identifier.
  case created(handle: UInt64, id: UInt64)
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case notFound
  case badState
  case quotaExceeded
  case outOfMemory
}

public enum ProcessStartOutcome {
  case started
  case invalidHandle
  case wrongType
  case accessDenied
  case badState
}

/// Kernel composition boundary for the Launcher's process creation (Tarwin
/// §11.2). `createProcess` is one transaction: it proves the `Launch`
/// resource by the object's registered identity, resolves the job with
/// `Manage`, the executable with `Read | Execute` and the bootstrap channel
/// with `Transfer`, makes the address space, the handle table and the
/// suspended main thread, records the identity and entitlements, moves the
/// bootstrap channel in as the process's initial handle and names the
/// process in the caller's table. When any step fails nothing of the process
/// remains and the bootstrap channel is still the caller's.
public protocol ProcessCreationContext {
  var userRange: Range<UInt64> { get }
  mutating func readWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool
  /// §9.3.2: prove the resource and the job before user memory is copied.
  /// Nil when both are usable.
  mutating func preflight(launch: UInt64, job: UInt64) -> ProcessCreateOutcome?
  mutating func createProcess(_ request: ProcessCreateRequest) -> ProcessCreateOutcome
  /// Resolve with exact Process type and `Manage`, then run the main thread
  /// of a process that has never run. Any other process is `badState`.
  mutating func startProcess(named: UInt64) -> ProcessStartOutcome
}

/// Tarwin §11.2 private wire, for the Launcher service only:
/// `Process.create(launch, job, options)` returns the process handle (Wait |
/// Inspect | Manage | Duplicate | Transfer) and the process identifier;
/// `Process.start(process)` runs its main thread. `options` is 64 bytes:
/// executable @0, bootstrap @8, appId @16, team @24, entitlements @32,
/// stackSize @40, one-byte signingSource zero-extended to u32 @48, flags u32 @52 (bit 0 developer
/// mode, bit 1 main process), reserved @56 (zero).
public struct ProcessCreationCalls<C: ProcessCreationContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.processCreate: 3
    case TarwinCall.processStart: 1
    default: nil
    }
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func result(_ outcome: ProcessCreateOutcome) -> CallResult {
    switch outcome {
    case .created(let handle, let id): return CallResult(first: handle, second: id)
    case .invalidArgument: return error(1)
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .notFound: return error(20)
    case .badState: return error(23)
    case .outOfMemory: return error(30)
    case .quotaExceeded: return error(32)
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. The options are copied
  // once into kernel scratch of exactly eight words; the user address is
  // never turned into a pointer and goes to the context's fault-recoverable
  // copy.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return Self.error(10) }
    guard words.count == Int(count) else { return Self.error(1) }
    if number == TarwinCall.processStart {
      switch unsafe context.startProcess(named: words[0]) {
      case .started: return CallResult()
      case .invalidHandle: return Self.error(2)
      case .wrongType: return Self.error(3)
      case .accessDenied: return Self.error(4)
      case .badState: return Self.error(23)
      }
    }
    let launch = unsafe words[0]
    let job = unsafe words[1]
    let address = unsafe words[2]
    if let failure = context.preflight(launch: launch, job: job) { return Self.result(failure) }
    guard
      userBufferInRange(address, 64, context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    var storage = InlineArray<8, UInt64>(repeating: 0)
    let copied = withUnsafeMutablePointer(to: &storage) { pointer in
      unsafe pointer.withMemoryRebound(to: UInt64.self, capacity: 8) { first in
        unsafe context.readWords(
          from: address, into: UnsafeMutableBufferPointer(start: first, count: 8))
      }
    }
    guard copied else { return Self.error(1) }
    let source = storage[6] & 0xffff_ffff
    let flags = storage[6] >> 32
    guard storage[0] != 0, storage[1] != 0, flags & ~3 == 0, source <= 3,
      storage[7] == 0, source != 2 || flags & 1 != 0
    else { return Self.error(1) }
    return Self.result(
      context.createProcess(
        ProcessCreateRequest(
          launch: launch, job: job, executable: storage[0], bootstrap: storage[1],
          identity: ProcessIdentity(
            appId: storage[2], team: storage[3], signingSource: UInt32(source),
            developerMode: flags & 1 != 0, isMain: flags & 2 != 0),
          entitlements: storage[4], stackSize: storage[5])))
  }
}
