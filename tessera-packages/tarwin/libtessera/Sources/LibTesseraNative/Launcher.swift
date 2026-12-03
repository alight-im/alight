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
}
