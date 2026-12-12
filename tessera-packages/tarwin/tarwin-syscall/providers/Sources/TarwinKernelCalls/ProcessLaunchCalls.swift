import TarwinABI
import TarwinSyscall

public enum ProcessLaunchOutcome {
  case submitted
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case notEntitled
  case notFound
  case quotaExceeded
  case outOfMemory
}

/// Kernel boundary for Process.launch. The implementation resolves the
/// executable node (Read | Execute), the optional job handle and the port,
/// moves the handles in the provider's copied StartupEntry snapshot, and
/// routes the request to the Launcher. The provider validates the wire shape
/// and user ranges, copies the fixed 64-byte options struct, and copies and
/// validates the entry list — the only fixed tags a parent may supply are
/// StdIn, StdOut and StdErr; application tags start at 4096 — before any of
/// that.
public protocol ProcessLaunchContext {
  var userRange: Range<UInt64> { get }
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
  /// §9.3.2 ordering: resolve the executable (node, Read | Execute) and the
  /// completion port before any user memory is copied. Returns nil when every
  /// nonzero handle is usable. The job handle lives inside the options struct,
  /// so the provider first calls this with job 0 (the caller's job needs no
  /// handle resolution), copies the fixed options record, then calls it again
  /// with the copied job value before copying variable-length user input or
  /// submitting the launch.
  mutating func preflight(executable: UInt64, job: UInt64, port: UInt64) -> ProcessLaunchOutcome?
  /// `initialEntries` is the exact copied wire list, `initialCount * 16`
  /// bytes long, with tags already validated. It is valid only for this call:
  /// the implementation must synchronously move the entry handles and copy any
  /// other fields it needs before returning submission or failure. A result
  /// other than `.submitted` means submission never happened, so every entry
  /// handle must still be in the caller's table; `.submitted` means each one
  /// was moved exactly once.
  mutating func launch(
    executable: UInt64, name: UnsafeRawBufferPointer, arguments: UInt64,
    initialEntries: UnsafeRawBufferPointer, initialCount: UInt32, flags: UInt32, job: UInt64,
    stackSize: UInt64, port: UInt64, key: UInt64
  ) -> ProcessLaunchOutcome
}

/// Process.launch is asynchronous: the completion carries the process handle,
/// the parent end of the private channel and the child process id. The wire
/// shape is (executable, options pointer, port, key).
public struct ProcessLaunchCalls<C: ProcessLaunchContext>: CallProvider {
  /// Parent-supplied startup entries are capped; the spec does not bound the
  /// list, and an unbounded one is a copy amplification channel.
  public static var maximumStartupEntries: UInt64 { 256 }

  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.processLaunch ? 4 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func preflightError(_ failure: ProcessLaunchOutcome) -> CallResult {
    switch failure {
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .notEntitled: return error(5)
    case .notFound: return error(20)
    case .quotaExceeded: return error(32)
    case .outOfMemory: return error(30)
    default: return error(1)
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.processLaunch else { return Self.error(10) }
    guard words.count == 4 else { return Self.error(1) }
    let optionsAddress = unsafe words[1]
    guard userBufferInRange(
      optionsAddress, 64, context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    var storage = InlineArray<64, UInt8>(repeating: 0)
    if let failure = unsafe context.preflight(executable: words[0], job: 0, port: words[2]) {
      return Self.preflightError(failure)
    }
    let copied = withUnsafeMutableBytes(of: &storage) { raw in
      unsafe context.readBytes(from: optionsAddress, into: raw)
    }
    guard copied else { return Self.error(1) }
    // name Buffer @0, arguments @16, initialHandles @24, initialCount u32 @32,
    // flags u32 @36, job @40, stackSize @48, reserved @56.
    let fields = withUnsafeBytes(of: &storage) { raw in
      unsafe (
        nameAddress: wireUInt64(raw, at: 0), nameCount: wireUInt64(raw, at: 8),
        arguments: wireUInt64(raw, at: 16), initialHandles: wireUInt64(raw, at: 24),
        initialCount: wireUInt32(raw, at: 32), flags: wireUInt32(raw, at: 36),
        job: wireUInt64(raw, at: 40), stackSize: wireUInt64(raw, at: 48),
        reserved: wireUInt64(raw, at: 56)
      )
    }
    let nameCount = fields.nameCount
    let initialCount64 = UInt64(fields.initialCount)
    let flags = fields.flags
    guard nameCount <= 64 else { return Self.error(8) }
    guard userBufferInRange(fields.nameAddress, nameCount, context.userRange.lowerBound, context.userRange.upperBound),
      initialCount64 <= Self.maximumStartupEntries,
      userBufferInRange(
        fields.initialHandles, initialCount64 &* 16, context.userRange.lowerBound, context.userRange.upperBound),
      flags & ~7 == 0, fields.reserved == 0
    else { return Self.error(1) }
    // The fixed options copy is the only way to learn which job handle the
    // caller named. Prove that exact handle's type and rights now, before
    // copying variable-length user input or letting the launch boundary move
    // startup handles out of the caller's table.
    if let failure = unsafe context.preflight(executable: words[0], job: fields.job, port: words[2]) {
      return Self.preflightError(failure)
    }
    // Copy the entries once, after all handle authority has been proved. The
    // launch boundary consumes this snapshot synchronously, so a user thread
    // racing writes to the source array cannot change the tag or handle values
    // after validation. EX-125 bounds the snapshot at 4 KiB.
    var entryStorage = InlineArray<4096, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &entryStorage) { entriesRaw in
      let entryBytes = Int(initialCount64) * 16
      let entries = unsafe UnsafeMutableRawBufferPointer(rebasing: entriesRaw[..<entryBytes])
      guard unsafe context.readBytes(from: fields.initialHandles, into: entries),
        unsafe validParentStartupEntries(UnsafeRawBufferPointer(entries))
      else { return Self.error(1) }
      var nameStorage = InlineArray<64, UInt8>(repeating: 0)
      return withUnsafeMutableBytes(of: &nameStorage) { raw in
        let scratch = unsafe UnsafeMutableRawBufferPointer(rebasing: raw[..<Int(nameCount)])
        guard unsafe context.readBytes(from: fields.nameAddress, into: scratch),
          unsafe validCopiedUTF8(UnsafeRawBufferPointer(scratch))
        else { return Self.error(1) }
        switch unsafe context.launch(
          executable: words[0], name: UnsafeRawBufferPointer(scratch), arguments: fields.arguments,
          initialEntries: UnsafeRawBufferPointer(entries), initialCount: fields.initialCount, flags: flags,
          job: fields.job, stackSize: fields.stackSize, port: words[2], key: words[3]
        ) {
        case .submitted: return CallResult()
        case .invalidArgument: return Self.error(1)
        case .invalidHandle: return Self.error(2)
        case .wrongType: return Self.error(3)
        case .accessDenied: return Self.error(4)
        case .notEntitled: return Self.error(5)
        case .notFound: return Self.error(20)
        case .quotaExceeded: return Self.error(32)
        case .outOfMemory: return Self.error(30)
        }
      }
    }
  }
}
