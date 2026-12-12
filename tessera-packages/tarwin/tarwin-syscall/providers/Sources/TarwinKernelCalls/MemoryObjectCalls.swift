import TarwinABI
import TarwinSyscall

public enum MemoryObjectOutcome {
  case ok
  case handle(UInt64)
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case notEntitled
  case outOfRange
  case outOfMemory
  case quotaExceeded
  case busy
}

/// Kernel boundary for the Memory object calls. The implementation owns the
/// memory-object space, per-object rights, slice windows and job accounting;
/// the provider validates the wire shape — page alignment, flag masks and
/// user buffer ranges — before any object state is touched, matching the
/// wire-shape-first convention of the other providers.
public protocol MemoryObjectContext {
  var userRange: Range<UInt64> { get }
  var memoryPageSize: UInt64 { get }
  mutating func memoryCreate(size: UInt64, options: UInt32) -> MemoryObjectOutcome
  mutating func memoryResize(memory: UInt64, size: UInt64) -> MemoryObjectOutcome
  mutating func memorySlice(parent: UInt64, offset: UInt64, length: UInt64, options: UInt32)
    -> MemoryObjectOutcome
  mutating func memoryRead(memory: UInt64, offset: UInt64, into: UInt64, count: UInt64)
    -> MemoryObjectOutcome
  mutating func memoryWrite(memory: UInt64, offset: UInt64, from: UInt64, count: UInt64)
    -> MemoryObjectOutcome
}

/// Memory options bit0 Resizable, bit1 Contiguous, bit2 DeviceShareable,
/// bit3 Discardable, bit4 NoCommit; slice options are exactly Shared (0) or
/// CopyOnWrite (1). All sizes in create/resize/slice are page-aligned.
public struct MemoryObjectCalls<C: MemoryObjectContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.memoryCreate: return 2
    case TarwinCall.memoryResize: return 2
    case TarwinCall.memorySlice: return 4
    case TarwinCall.memoryRead, TarwinCall.memoryWrite: return 4
    default: return nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func result(_ outcome: MemoryObjectOutcome) -> CallResult {
    switch outcome {
    case .ok: return CallResult()
    case .handle(let handle): return CallResult(first: handle)
    case .invalidArgument: return error(1)
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .notEntitled: return error(5)
    case .outOfRange: return error(6)
    case .outOfMemory: return error(30)
    case .quotaExceeded: return error(32)
    case .busy: return error(22)
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let page = context.memoryPageSize
    switch number {
    case TarwinCall.memoryCreate:
      guard words.count == 2 else { return Self.error(1) }
      let options = unsafe words[1]
      guard unsafe words[0] != 0, unsafe words[0] % page == 0, options & ~0x1f == 0 else { return Self.error(1) }
      return unsafe Self.result(context.memoryCreate(size: words[0], options: UInt32(options)))
    case TarwinCall.memoryResize:
      guard words.count == 2, unsafe words[1] % page == 0 else { return Self.error(1) }
      return unsafe Self.result(context.memoryResize(memory: words[0], size: words[1]))
    case TarwinCall.memorySlice:
      guard words.count == 4 else { return Self.error(1) }
      let offset = unsafe words[1]
      let length = unsafe words[2]
      let rawOptions = unsafe words[3]
      guard offset % page == 0, length != 0, length % page == 0,
        offset <= UInt64.max - length, rawOptions & ~1 == 0
      else { return Self.error(1) }
      return unsafe Self.result(context.memorySlice(
        parent: words[0], offset: offset, length: length, options: UInt32(rawOptions)))
    case TarwinCall.memoryRead:
      guard words.count == 4,
        unsafe userBufferInRange(words[2], words[3], context.userRange.lowerBound, context.userRange.upperBound)
      else { return Self.error(1) }
      return unsafe Self.result(context.memoryRead(memory: words[0], offset: words[1], into: words[2], count: words[3]))
    case TarwinCall.memoryWrite:
      guard words.count == 4,
        unsafe userBufferInRange(words[2], words[3], context.userRange.lowerBound, context.userRange.upperBound)
      else { return Self.error(1) }
      return unsafe Self.result(context.memoryWrite(memory: words[0], offset: words[1], from: words[2], count: words[3]))
    default: return Self.error(10)
    }
  }
}
