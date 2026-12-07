import LibTesseraTarwin
import TarwinABI

// LibTessera.md section 11.

public struct LaunchFlags: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let suspended = LaunchFlags(rawValue: 1 << 0)
  public static let inheritQos = LaunchFlags(rawValue: 1 << 1)
  public static let confined = LaunchFlags(rawValue: 1 << 2)
}

/// Tags of the handles a process starts with (LibTessera.md section 11.3).
public struct StartupTag: RawRepresentable, Equatable, Hashable, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let system = StartupTag(rawValue: 1)
  public static let presence = StartupTag(rawValue: 2)
  public static let containerData = StartupTag(rawValue: 3)
  public static let containerCache = StartupTag(rawValue: 4)
  public static let containerTemp = StartupTag(rawValue: 5)
  public static let bundle = StartupTag(rawValue: 6)
  public static let entitlements = StartupTag(rawValue: 7)
  public static let launch = StartupTag(rawValue: 8)
  public static let stdIn = StartupTag(rawValue: 9)
  public static let stdOut = StartupTag(rawValue: 10)
  public static let stdErr = StartupTag(rawValue: 11)
  public static let parentChannel = StartupTag(rawValue: 12)
  public static let job = StartupTag(rawValue: 13)
  public static let executable = StartupTag(rawValue: 14)
  public static let systemRoot = StartupTag(rawValue: 15)
  /// Tags from here up belong to the application.
  public static let firstApplicationTag: UInt32 = 4096
  /// The tags a launching process may supply: the three standard streams
  /// and its own. Everything else is the Launcher's to hand out.
  public var isParentSuppliable: Bool {
    self == .stdIn || self == .stdOut || self == .stdErr
      || rawValue >= Self.firstApplicationTag
  }
}

/// One initial handle for a child (16 bytes on the wire).
public struct StartupEntry: Sendable {
  public var tag: StartupTag
  /// Rights the child receives; truncated to the generic and type bits.
  public var rights: UInt32
  public var handle: Handle
  public static let byteCount = 16
  public init(tag: StartupTag, rights: UInt32, handle: Handle) {
    self.tag = tag
    self.rights = rights
    self.handle = handle
  }
}

public struct LaunchOptions: Sendable {
  /// Memory object holding the encoded `LaunchInfo`, or invalid for none.
  public var arguments: Handle = .invalid
  public var flags = LaunchFlags(rawValue: 0)
  /// Job to place the child in; invalid selects the caller's job.
  public var job: Handle = .invalid
  /// Zero selects the default stack size.
  public var stackSize: UInt64 = 0
  public static let byteCount = 64
  /// The most initial handles one launch may carry.
  public static let maximumInitialHandles = 256
  public init() {}
}

public struct ProcessInfo: Equatable, Sendable {
  public enum State: UInt32, Sendable { case created, running, suspended, terminated }
  public enum TerminationReason: UInt32, Sendable {
    case exited, killed, crashed, jobKilled, outOfMemory
  }
  public var processId, jobId, appId: UInt64
  public var state: UInt32
  public var isMain: Bool
  public var exitCode: Int64
  public var startTime, cpuTime: UInt64
  public var threadCount, handleCount: UInt32
  public var residentBytes, mappedBytes: UInt64
  public var terminationReason: UInt32
  public static let byteCount = 96
  public static let topic = ObjectType.process.rawValue
  public init(wire b: UnsafeRawBufferPointer) {
    processId = Wire.u64(b, 0)
    jobId = Wire.u64(b, 8)
    appId = Wire.u64(b, 16)
    state = Wire.u32(b, 24)
    isMain = Wire.u8(b, 28) != 0
    exitCode = Wire.i64(b, 32)
    startTime = Wire.u64(b, 40)
    cpuTime = Wire.u64(b, 48)
    threadCount = Wire.u32(b, 56)
    handleCount = Wire.u32(b, 60)
    residentBytes = Wire.u64(b, 64)
    mappedBytes = Wire.u64(b, 72)
    terminationReason = Wire.u32(b, 80)
  }

  /// Strictly decode a complete version-1 object record. Closed lifecycle
  /// enumerants and every reserved byte must be in schema; impossible kernel
  /// state is never partially exposed as process evidence.
  public init?(strictWire b: UnsafeRawBufferPointer) {
    guard b.count == Self.byteCount else { return nil }
    self.init(wire: b)
    guard ProcessInfo.State(rawValue: state) != nil,
      Wire.u8(b, 28) <= 1,
      Wire.u8(b, 29) == 0, Wire.u8(b, 30) == 0, Wire.u8(b, 31) == 0,
      ProcessInfo.TerminationReason(rawValue: terminationReason) != nil,
      Wire.u32(b, 84) == 0, Wire.u64(b, 88) == 0
    else { return nil }
  }
}

public struct JobPolicy: Equatable, Sendable {
  public struct Flags: OptionSet, Sendable {
    public var rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let denyLaunch = Flags(rawValue: 1 << 0)
    public static let denyNetwork = Flags(rawValue: 1 << 1)
    public static let denyJit = Flags(rawValue: 1 << 2)
  }
  /// The most processes the job and the jobs beneath it may hold. It is a
  /// count, not an option: zero admits no process.
  public var maxProcesses: UInt32 = 0
  /// Threads and handles a process of the job may have. Zero states no
  /// width: a new job gets the system default, lowered to its parent's.
  public var maxThreads: UInt32 = 0
  public var maxHandlesPerProcess: UInt32 = 0
  /// Bytes; zero inherits the parent's.
  public var memoryLimit: UInt64 = 0
  /// A relative weight; zero inherits the parent's.
  public var cpuShare: UInt32 = 0
  public var maxQos: UInt32 = 0
  public var flags = Flags(rawValue: 0)
  public static let byteCount = 64
  public init() {}
  func encode(into b: UnsafeMutableRawBufferPointer) {
    Wire.put(maxProcesses, b, 0)
    Wire.put(maxThreads, b, 4)
    Wire.put(maxHandlesPerProcess, b, 8)
    Wire.put(memoryLimit, b, 16)
    Wire.put(cpuShare, b, 24)
    Wire.put(maxQos, b, 28)
    Wire.put(flags.rawValue, b, 32)
  }
}

public struct JobInfo: Equatable, Sendable {
  public enum State: UInt32, Sendable { case active, killing, dead }
  public var jobId, parentJobId: UInt64
  public var processCount, childJobCount, state: UInt32
  public var residentBytes, cpuTime: UInt64
  public static let byteCount = 48
  public static let topic = ObjectType.job.rawValue
  public init(wire b: UnsafeRawBufferPointer) {
    jobId = Wire.u64(b, 0)
    parentJobId = Wire.u64(b, 8)
    processCount = Wire.u32(b, 16)
    childJobCount = Wire.u32(b, 20)
    state = Wire.u32(b, 24)
    residentBytes = Wire.u64(b, 32)
    cpuTime = Wire.u64(b, 40)
  }

  /// Strictly decode a complete version-1 object record, including its
  /// closed state enumeration and zero reserved word.
  public init?(strictWire b: UnsafeRawBufferPointer) {
    guard b.count == Self.byteCount else { return nil }
    self.init(wire: b)
    guard JobInfo.State(rawValue: state) != nil, Wire.u32(b, 28) == 0 else { return nil }
  }
}

/// Validates the launch facts the caller owns. Object type, rights,
/// entitlement and job admission remain the kernel and Launcher's judgment.
@inline(__always)
func validateLaunchRequest(
  name: UnsafeRawBufferPointer, initialHandles: UnsafeBufferPointer<StartupEntry>
) throws(TesseraError) {
  guard name.count <= 64 else { throw TesseraError(.nameTooLong) }
  guard wireValidUTF8(name) else { throw TesseraError(.invalidArgument) }
  guard initialHandles.count <= LaunchOptions.maximumInitialHandles else {
    throw TesseraError(.outOfRange)
  }
  for entry in initialHandles where !entry.tag.isParentSuppliable {
    throw TesseraError(.invalidArgument)
  }
}

/// Bytes of the canonical launch record for this many initial handles. One
/// entry slot is present even for an empty vector so the record size and
/// alignment are stable; its pointer is then zero and its bytes remain zero.
@inline(__always)
func launchRecordByteCount(initialHandleCount: Int) -> Int {
  LaunchOptions.byteCount + max(initialHandleCount, 1) * StartupEntry.byteCount
}

/// Writes the exact little-endian launch record the kernel copies when it
/// consumes `Process.launch`. Ring callers leave `zeroing` true because their
/// caller-owned storage may previously have held another operation; the
/// synchronous form passes false because its fixed frame is already zero.
func encodeLaunchRecord(
  options: LaunchOptions, name: UnsafeRawBufferPointer,
  initialHandles: UnsafeBufferPointer<StartupEntry>, into bytes: UnsafeMutableRawBufferPointer,
  zeroing: Bool = true
) {
  let byteCount = launchRecordByteCount(initialHandleCount: initialHandles.count)
  precondition(bytes.count >= byteCount)
  if zeroing { Wire.zero(bytes, 0..<byteCount) }
  let entries = UnsafeMutableRawBufferPointer(rebasing: bytes[LaunchOptions.byteCount..<byteCount])
  for i in 0..<initialHandles.count {
    let entry = initialHandles[i]
    Wire.put(entry.tag.rawValue, entries, i * 16)
    Wire.put(entry.rights, entries, i * 16 + 4)
    Wire.put(entry.handle.raw, entries, i * 16 + 8)
  }
  Wire.put(address(name.baseAddress), bytes, 0)
  Wire.put(UInt64(name.count), bytes, 8)
  Wire.put(options.arguments.raw, bytes, 16)
  Wire.put(initialHandles.isEmpty ? 0 : address(entries.baseAddress), bytes, 24)
  Wire.put(UInt32(initialHandles.count), bytes, 32)
  Wire.put(options.flags.rawValue, bytes, 36)
  Wire.put(options.job.raw, bytes, 40)
  Wire.put(options.stackSize, bytes, 48)
}

extension LibTessera {
  /// The process's fixed version-1 `Object.info` record, typed as
  /// `ProcessInfo`.
  ///
  /// The record is one live kernel snapshot, not cached creation state: its
  /// lifecycle fields, counts and CPU or memory figures can differ on every
  /// call. `process` must carry Inspect; a short kernel answer is never
  /// partially decoded.
  public mutating func processInfo(_ process: Handle) throws(TesseraError) -> ProcessInfo {
    try objectRecord(process, topic: ProcessInfo.topic, byteCount: ProcessInfo.byteCount) {
      (bytes) throws(TesseraError) in
      guard let info = ProcessInfo(strictWire: bytes) else {
        throw TesseraError(.badState, subsystem: .kernel)
      }
      return info
    }
  }

  /// The job's fixed version-1 `Object.info` record, typed as `JobInfo`.
  ///
  /// Population and memory figures are the job tree's live accounting at
  /// the snapshot; no scan of the machine's jobs or processes is exposed or
  /// implied. `job` must carry Inspect.
  public mutating func jobInfo(_ job: Handle) throws(TesseraError) -> JobInfo {
    try objectRecord(job, topic: JobInfo.topic, byteCount: JobInfo.byteCount) {
      (bytes) throws(TesseraError) in
      guard let info = JobInfo(strictWire: bytes) else {
        throw TesseraError(.badState, subsystem: .kernel)
      }
      return info
    }
  }

  /// Asks the Launcher to start `executable`. The initial handles are moved
  /// into the child. The completion has kind `Launch`: result0 is the
  /// child's Process handle, result1 the channel to it, aux its process id.
  public mutating func processLaunch(
    executable: Handle, options: LaunchOptions = LaunchOptions(),
    name: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0),
    initialHandles: UnsafeBufferPointer<StartupEntry> = UnsafeBufferPointer(start: nil, count: 0),
    port: Handle, key: UInt64
  ) throws(TesseraError) {
    try validateLaunchRequest(name: name, initialHandles: initialHandles)
    try withLaunchRecord(launchRecordByteCount(initialHandleCount: initialHandles.count)) {
      (bytes) throws(TesseraError) in
      encodeLaunchRecord(
        options: options, name: name, initialHandles: initialHandles, into: bytes, zeroing: false)
      _ = try call(
        TarwinCall.processLaunch, executable.raw, address(bytes.baseAddress), port.raw, key)
    }
  }

  public mutating func processExit(code: Int64) -> Never {
    while true {
      _ = gate.enter(
        number: TarwinCall.processExit, registers: CallRegisters(UInt64(bitPattern: code)))
    }
  }

  /// A borrowed handle: never close it.
  public mutating func processCurrent() -> Handle {
    Handle(raw: gate.enter(number: TarwinCall.processCurrent, registers: CallRegisters()).first)
  }

  public mutating func processKill(_ process: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.processKill, process.raw)
  }

  public mutating func processSuspend(_ process: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.processSuspend, process.raw)
  }

  public mutating func processResume(_ process: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.processResume, process.raw)
  }

  public mutating func jobCreate(parent: Handle, policy: JobPolicy) throws(TesseraError) -> Handle
  {
    guard policy.maxQos <= Qos.realtime.rawValue else { throw TesseraError(.invalidArgument) }
    return try withRecord(JobPolicy.byteCount) { (bytes) throws(TesseraError) in
      policy.encode(into: bytes)
      return Handle(
        raw: try call(TarwinCall.jobCreate, parent.raw, address(bytes.baseAddress)).first)
    }
  }

  /// Kills every process in the job and its descendants.
  public mutating func jobKill(_ job: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.jobKill, job.raw)
  }

  /// Policies only tighten: a child can never exceed its parent.
  public mutating func jobSetPolicy(_ job: Handle, policy: JobPolicy) throws(TesseraError) {
    guard policy.maxQos <= Qos.realtime.rawValue else { throw TesseraError(.invalidArgument) }
    try withRecord(JobPolicy.byteCount) { (bytes) throws(TesseraError) in
      policy.encode(into: bytes)
      _ = try call(TarwinCall.jobSetPolicy, job.raw, address(bytes.baseAddress))
    }
  }

  /// Train-private: stop and resume every thread of a job (the lifecycle
  /// manager's suspend), without killing anything.
  public mutating func jobFreeze(_ job: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.jobFreeze, job.raw)
  }

  public mutating func jobThaw(_ job: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.jobThaw, job.raw)
  }

  /// Registers the channel a crash report for this process is written to.
  /// The call requires the `tessera.debug.crash` entitlement and Write on
  /// `channel`; a later registration atomically replaces the earlier one.
  /// Fatal-fault evidence arrives as one unsolicited `TarwinCrash/report`
  /// channel event decoded by `CrashReport`, produced by the system before
  /// termination rather than by the crashing process.
  public mutating func crashSetReporter(_ channel: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.crashSetReporter, channel.raw)
  }
}
