import TarwinABI
import TarwinSyscall

public enum FileIoOutcome {
  case submitted
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case outOfRange
  case noSpace
  case quotaExceeded
  case busy
  case unsupported
  case cancelled
  case internalError
}

/// Kernel boundary for the File data plane. The implementation resolves file
/// and memory handles with the required rights, validates the scatter list
/// and every user buffer inside it, and performs the pager-backed I/O,
/// completing on the port with kind Io and result0 = bytes transferred.
/// `offset` of UInt64.max on write is the atomic-append marker. The provider
/// validates the wire shape and nothing else; every buffer byte is the
/// boundary's fault-recoverable copy.
public protocol FileIoContext {
  var userRange: Range<UInt64> { get }
  /// §9.3.2 ordering: prove the file handle's type and required right, plus
  /// the completion port, before any user memory is inspected. `need` is the
  /// exact rights mask. Returns nil when usable.
  mutating func preflight(file: UInt64, need: UInt64, port: UInt64) -> FileIoOutcome?
  /// Positional scatter/gather I/O. Write is false for read.
  mutating func io(
    file: UInt64, offset: UInt64, buffers: UInt64, bufferCount: UInt32,
    write: Bool, port: UInt64, key: UInt64
  ) -> FileIoOutcome
  /// Memory-object I/O. writeMemory requires Read on memory; readMemory
  /// requires Write. The boundary validates memoryOffset + length inside the
  /// object.
  mutating func ioMemory(
    file: UInt64, offset: UInt64, memory: UInt64, memoryOffset: UInt64,
    length: UInt64, write: Bool, port: UInt64, key: UInt64
  ) -> FileIoOutcome
  /// Synchronous control: sync, resize, allocate, clone and lock are
  /// submitted asynchronous; unlock and info complete inline. `operation` is the exact
  /// call number so the boundary never re-decodes words it did not validate.
  mutating func control(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> FileIoOutcome
  /// Synchronous File.info write of the 48-byte struct through the
  /// fault-recoverable accessor.
  mutating func info(file: UInt64, into address: UInt64) -> FileIoOutcome
  /// Validate one user span; used for the scatter array itself.
  mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool
  /// Copy through the fault-recoverable unprivileged user accessor. The
  /// provider uses it only for the Appendix A.3 argument tail, whose span
  /// the dispatcher has already proved; a call's payload copies remain the
  /// boundary's own.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
}

public extension FileIoContext {
  /// Fail-closed default for a boundary composed before the tail copy was
  /// wired: the dispatcher refuses the argument tail as InvalidArgument
  /// rather than invoking the call with its registers alone. A composition
  /// whose calls carry tails implements this with its fault-recoverable
  /// unprivileged copy.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool { false }
}

public struct FileIoCalls<C: FileIoContext>: CallProvider {
  /// Scatter entries are (pointer, length) pairs; the cap bounds the list the
  /// boundary copies before validating each entry.
  public static var maximumScatterEntries: UInt64 { 1024 }

  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.fileRead, TarwinCall.fileWrite: return 6
    case TarwinCall.fileReadMemory, TarwinCall.fileWriteMemory: return 7
    case TarwinCall.fileSync, TarwinCall.fileResize, TarwinCall.fileClone: return 4
    case TarwinCall.fileAllocate, TarwinCall.fileLock: return 6
    case TarwinCall.fileUnlock: return 3
    case TarwinCall.fileInfo: return 2
    default: return nil
    }
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe copyTailWordsThroughBytes(from: address, into: destination) { from, bytes in
      unsafe context.readBytes(from: from, into: bytes)
    }
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func map(_ outcome: FileIoOutcome) -> CallResult {
    switch outcome {
    case .submitted: return CallResult()
    case .invalidArgument: return error(1)
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .outOfRange: return error(6)
    case .noSpace: return error(31)
    case .quotaExceeded: return error(32)
    case .busy: return error(22)
    case .unsupported: return error(10)
    case .cancelled: return error(26)
    case .internalError: return error(90)
    }
  }

  private mutating func preflightResult(_ file: UInt64, _ need: UInt64, _ port: UInt64) -> CallResult? {
    guard let failure = context.preflight(file: file, need: need, port: port) else { return nil }
    return Self.map(failure)
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number), words.count == Int(count) else {
      return Self.error(argumentCount(for: number) == nil ? 10 : 1)
    }
    switch number {
    case TarwinCall.fileRead, TarwinCall.fileWrite:
      let write = number == TarwinCall.fileWrite
      let need: UInt64 = write ? 8 : 4
      if let failure = unsafe preflightResult(words[0], need, words[4]) { return failure }
      guard unsafe words[3] <= Self.maximumScatterEntries,
        unsafe context.spanInRange(words[2], words[3] &* 16)
      else { return Self.error(1) }
      return unsafe Self.map(context.io(
        file: words[0], offset: words[1], buffers: words[2], bufferCount: UInt32(words[3]),
        write: write, port: words[4], key: words[5]))
    case TarwinCall.fileReadMemory, TarwinCall.fileWriteMemory:
      let write = number == TarwinCall.fileWriteMemory
      let need: UInt64 = write ? 8 : 4
      if let failure = unsafe preflightResult(words[0], need, words[5]) { return failure }
      return unsafe Self.map(context.ioMemory(
        file: words[0], offset: words[1], memory: words[2], memoryOffset: words[3],
        length: words[4], write: write, port: words[5], key: words[6]))
    case TarwinCall.fileSync:
      guard unsafe words[1] <= 1 else { return Self.error(1) }
      if let failure = unsafe preflightResult(words[0], 0, words[2]) { return failure }
      return unsafe Self.map(context.control(number: number, words: words))
    case TarwinCall.fileResize:
      if let failure = unsafe preflightResult(words[0], 8, words[2]) { return failure }
      return unsafe Self.map(context.control(number: number, words: words))
    case TarwinCall.fileAllocate:
      guard unsafe words[3] & ~3 == 0 else { return Self.error(1) }
      if let failure = unsafe preflightResult(words[0], 8, words[4]) { return failure }
      return unsafe Self.map(context.control(number: number, words: words))
    case TarwinCall.fileClone:
      // file, source, port, key. The destination's contents are replaced, so
      // it needs Write; the source is read, so it needs Read. Both handles
      // are proved before the boundary runs.
      guard unsafe words[0] != words[1] else { return Self.error(1) }
      if let failure = unsafe preflightResult(words[0], 8, words[2]) { return failure }
      if let failure = unsafe preflightResult(words[1], 4, words[2]) { return failure }
      return unsafe Self.map(context.control(number: number, words: words))
    case TarwinCall.fileLock:
      guard unsafe words[3] <= 1 else { return Self.error(1) }
      if let failure = unsafe preflightResult(words[0], 0, words[4]) { return failure }
      return unsafe Self.map(context.control(number: number, words: words))
    case TarwinCall.fileUnlock:
      // Synchronous and releases rather than acquires: no completion port,
      // but the handle is still proved before the boundary runs.
      if let failure = unsafe preflightResult(words[0], 0, 0) { return failure }
      return unsafe Self.map(context.control(number: number, words: words))
    default:
      // File.info: synchronous 48-byte struct to validated user memory.
      if let failure = unsafe preflightResult(words[0], 0, 0) { return failure }
      guard unsafe context.spanInRange(words[1], 48) else { return Self.error(1) }
      return unsafe Self.map(context.info(file: words[0], into: words[1]))
    }
  }
}
