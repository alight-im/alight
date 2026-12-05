import LibTesseraTarwin
import TarwinABI

// The Launcher's own process creation (Tarwin.md section 11.2): the two
// train-private calls of the bank at 0x10200. `Process.launch` is an
// application's request to the Launcher; these are what the Launcher makes
// of it, and like every call they leave from LibTessera's code (section
// 10.1).

/// What the Launcher states about the process it creates (64 bytes).
public struct ProcessCreateOptions: Sendable {
  public struct Flags: OptionSet, Sendable {
    public var rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let developerMode = Flags(rawValue: 1 << 0)
    /// The application's main process, the only one given a Presence.
    public static let mainProcess = Flags(rawValue: 1 << 1)
    static let known: UInt32 = 3
  }
  /// The executable's node; the kernel asks `Read` and `Execute` of it.
  public var executable: Handle
  /// The child's end of the bootstrap channel, held with `Transfer`. It
  /// leaves the caller's table when the process is created and is the
  /// child's one initial handle.
  public var bootstrap: Handle
  public var appId: UInt64 = 0
  public var team: UInt64 = 0
  /// The kernel entitlement bits the Launcher derived; the process holds
  /// those its executable declares and its job allows.
  public var entitlements: UInt64 = 0
  /// The main thread's stack; zero selects the default.
  public var stackSize: UInt64 = 0
  /// Where the code signature comes from, in the security layer's encoding.
  public var signingSource: UInt32 = 0
  public var flags = Flags(rawValue: 0)
  public static let byteCount = 64

  public init(executable: Handle, bootstrap: Handle) {
    self.executable = executable
    self.bootstrap = bootstrap
  }

  func encode(into b: UnsafeMutableRawBufferPointer) {
    Wire.put(executable.raw, b, 0)
    Wire.put(bootstrap.raw, b, 8)
    Wire.put(appId, b, 16)
    Wire.put(team, b, 24)
    Wire.put(entitlements, b, 32)
    Wire.put(stackSize, b, 40)
    Wire.put(signingSource, b, 48)
    Wire.put(flags.rawValue, b, 52)
  }
}

/// One launch request the Launcher took with `Launch.next` (EX-181). The
/// name and entries borrow the output buffer the kernel wrote; nothing is
/// copied into a second home.
public struct LaunchRequest {
  public static let headerByteCount = 128
  public static let maximumEntryCount = 259
  public static let maximumByteCount = headerByteCount + maximumEntryCount * StartupEntry.byteCount

  /// The identifier `launchComplete` answers.
  public let id: UInt64
  /// The kernel object identifiers of the launching process and its job.
  public let parentProcess, parentJob: UInt64
  public let flags: LaunchFlags
  public let stackSize: UInt64
  /// The executable name the parent asked for, at most 64 bytes.
  public let name: UnsafeRawBufferPointer
  public let entryCount: Int
  private let bytes: UnsafeRawBufferPointer

  /// A strict view of exactly the bytes the kernel wrote.
  public init(wire bytes: UnsafeRawBufferPointer) throws(TesseraError) {
    guard bytes.count >= Self.headerByteCount else { throw TesseraError(.invalidArgument) }
    let countWord = Wire.u64(bytes, 24)
    let count = countWord >> 32
    guard count <= UInt64(Self.maximumEntryCount),
      bytes.count == Self.headerByteCount + Int(count) * StartupEntry.byteCount
    else { throw TesseraError(.invalidArgument) }
    let nameCount = Wire.u64(bytes, 40)
    guard nameCount <= 64 else { throw TesseraError(.invalidArgument) }
    let nameBytes = UnsafeRawBufferPointer(rebasing: bytes[48..<(48 + Int(nameCount))])
    guard wireValidUTF8(nameBytes) else { throw TesseraError(.invalidArgument) }
    id = Wire.u64(bytes, 0)
    parentProcess = Wire.u64(bytes, 8)
    parentJob = Wire.u64(bytes, 16)
    flags = LaunchFlags(rawValue: UInt32(truncatingIfNeeded: countWord))
    stackSize = Wire.u64(bytes, 32)
    name = UnsafeRawBufferPointer(rebasing: bytes[48..<(48 + Int(nameCount))])
    entryCount = Int(count)
    self.bytes = bytes
  }

  /// One handle of the child-to-be. Its handle value is the name the handle
  /// now has in the Launcher's own table, not in the parent's.
  public func entry(_ index: Int) -> StartupEntry {
    precondition(index >= 0 && index < entryCount)
    let at = Self.headerByteCount + index * StartupEntry.byteCount
    let first = Wire.u64(bytes, at)
    return StartupEntry(
      tag: StartupTag(rawValue: UInt32(truncatingIfNeeded: first)),
      rights: UInt32(truncatingIfNeeded: first >> 32), handle: Handle(raw: Wire.u64(bytes, at + 8)))
  }

  /// Calls `body` with each entry in the request's order: the executable,
  /// then the job and the arguments when the parent named them, then the
  /// parent's own startup entries.
  public func forEachEntry(_ body: (StartupEntry) -> Void) {
    for index in 0..<entryCount { body(entry(index)) }
  }
}

extension LibTessera {
  /// Train-private, for the Launcher: makes a process in `job` (held with
  /// `Manage`) around `options.executable`, with a main thread that does
  /// not run yet. `launch` is the Launcher's `Launch` resource. The
  /// returned handle carries `Wait`, `Inspect`, `Manage`, `Duplicate` and
  /// `Transfer`. When the call fails, the bootstrap handle is still the
  /// caller's and nothing of the process remains.
  public mutating func processCreate(
    launch: Handle, job: Handle, options: ProcessCreateOptions
  ) throws(TesseraError) -> (process: Handle, processId: UInt64) {
    guard options.flags.rawValue & ~ProcessCreateOptions.Flags.known == 0 else {
      throw TesseraError(.invalidArgument)
    }
    return try withRecord(ProcessCreateOptions.byteCount) { (bytes) throws(TesseraError) in
      options.encode(into: bytes)
      let result = try call(
        TarwinCall.processCreate, launch.raw, job.raw, address(bytes.baseAddress))
      return (Handle(raw: result.first), result.second)
    }
  }

  /// Train-private, for the Launcher: runs the main thread of a process
  /// made by `processCreate`, once. The Launcher writes the Startup message
  /// to the bootstrap channel before it calls this.
  public mutating func processStart(_ process: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.processStart, process.raw)
  }

  /// Train-private, for the Launcher: take the oldest waiting launch
  /// request. `out` must hold the largest request; the answer is nil when
  /// none waits. On success the request's handles have entered the
  /// Launcher's table and the entries name them there.
  public mutating func launchNext(
    _ launch: Handle, into out: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> LaunchRequest? {
    guard out.count >= LaunchRequest.maximumByteCount else {
      throw TesseraError(.invalidArgument)
    }
    let result = try call(
      TarwinCall.launchNext, launch.raw, address(out.baseAddress), UInt64(out.count))
    guard result.first != 0 else { return nil }
    guard result.first <= UInt64(out.count), result.first <= UInt64(LaunchRequest.maximumByteCount)
    else { throw TesseraError(.badState) }
    return try LaunchRequest(
      wire: UnsafeRawBufferPointer(rebasing: out[..<Int(result.first)]))
  }

  /// Train-private, for the Launcher: answer request `id`. With `status`
  /// `.ok`, `process` and `channel` leave the Launcher's table for the
  /// parent's and the result is whether the parent received the answer.
  /// With any other status the handles must be invalid and the launch fails
  /// with that error; `id` zero then fails every request this Launcher took
  /// and has not answered, and the result is how many.
  @discardableResult
  public mutating func launchComplete(
    _ launch: Handle, id: UInt64, status: ErrorCode = .ok,
    process: Handle = .invalid, channel: Handle = .invalid
  ) throws(TesseraError) -> UInt64 {
    if status == .ok {
      guard id != 0, process.isValid, channel.isValid else {
        throw TesseraError(.invalidArgument)
      }
    } else {
      guard !process.isValid, !channel.isValid else { throw TesseraError(.invalidArgument) }
    }
    return try call(
      TarwinCall.launchComplete, launch.raw, id, UInt64(status.rawValue), process.raw, channel.raw
    ).first
  }
}
