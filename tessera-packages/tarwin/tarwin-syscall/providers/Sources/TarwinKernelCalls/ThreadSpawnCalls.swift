import KCore
import TarwinABI
import TarwinSyscall

public enum ThreadSpawnOutcome {
  case spawned(UInt64)
  case invalidArgument
  case outOfMemory
  case quotaExceeded
  case notEntitled
  case unsupported
  /// The class asked for is above the job's QoS ceiling (Tarwin §11.1).
  case denied
  /// The calling process is exiting and takes no new thread (Tarwin §11.5).
  case badState
}

/// Kernel boundary for Thread.spawn. The implementation owns machine-context
/// setup, the run queue, the job thread quota and the realtime entitlement;
/// the provider validates the wire shape and copies the options struct and
/// name through the fault-recoverable user accessors.
public protocol ThreadSpawnContext {
  var userRange: Range<UInt64> { get }
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
  /// Create a thread that starts at entry(argument) with the validated
  /// options and make it runnable. When detached, no handle is returned and
  /// the outcome carries 0.
  mutating func spawn(
    entry: UInt64, argument: UInt64, stackSize: UInt64, guardSize: UInt64,
    qos: UInt32, detached: Bool, name: UnsafeRawBufferPointer
  ) -> ThreadSpawnOutcome
}

/// Thread.spawn is synchronous: the thread runs immediately. The wire shape
/// is (entry, argument, options pointer); the 40-byte ThreadOptions struct
/// carries the sizes, qos, flags and the name buffer pair.
public struct ThreadSpawnCalls<C: ThreadSpawnContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.threadSpawn ? 3 : nil
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.threadSpawn else { return Self.error(10) }
    guard words.count == 3, unsafe words[0] != 0 else { return Self.error(1) }
    let optionsAddress = unsafe words[2]
    guard userBufferInRange(
      optionsAddress, 40, context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    var storage = InlineArray<40, UInt8>(repeating: 0)
    let copied = withUnsafeMutableBytes(of: &storage) { raw in
      unsafe context.readBytes(from: optionsAddress, into: raw)
    }
    guard copied else { return Self.error(1) }
    let fields = withUnsafeBytes(of: &storage) { raw in
      unsafe (
        stackSize: wireUInt64(raw, at: 0), guardSize: wireUInt64(raw, at: 8),
        qos: wireUInt32(raw, at: 16), flags: wireUInt32(raw, at: 20),
        nameAddress: wireUInt64(raw, at: 24), nameCount: wireUInt64(raw, at: 32)
      )
    }
    let qos = fields.qos
    let flags = fields.flags
    guard qos <= 5, flags & ~1 == 0 else { return Self.error(1) }
    let nameAddress = fields.nameAddress
    let nameCount = fields.nameCount
    guard nameCount <= 64 else { return Self.error(8) }
    guard nameCount == 0 || nameAddress != 0,
      userBufferInRange(nameAddress, nameCount, context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    var nameStorage = InlineArray<64, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &nameStorage) { raw in
      let scratch = unsafe UnsafeMutableRawBufferPointer(rebasing: raw[..<Int(nameCount)])
      guard unsafe context.readBytes(from: nameAddress, into: scratch),
        unsafe validCopiedUTF8(UnsafeRawBufferPointer(scratch))
      else { return Self.error(1) }
      switch unsafe context.spawn(
        entry: words[0], argument: words[1], stackSize: fields.stackSize, guardSize: fields.guardSize,
        qos: qos, detached: flags & 1 != 0, name: UnsafeRawBufferPointer(scratch)
      ) {
      case .spawned(let handle): return CallResult(first: handle)
      case .invalidArgument: return Self.error(1)
      case .outOfMemory: return Self.error(30)
      case .quotaExceeded: return Self.error(32)
      case .notEntitled: return Self.error(5)
      case .unsupported: return Self.error(10)
      case .denied: return Self.error(4)
      case .badState: return Self.error(23)
      }
    }
  }
}
