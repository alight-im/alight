import TarwinABI
import TarwinSyscall

/// Kernel boundary for the trace calls. The implementation owns the
/// shared-page category bitmap, the per-process ring and the tessera.trace
/// entitlement check. Copies are bounded: category at most 64 bytes, name at
/// most 128, args at most 4 KiB; longer inputs are invalid, never truncated.
public protocol TraceCallContext {
  var userRange: Range<UInt64> { get }
  /// Copy through the fault-recoverable unprivileged user accessor.
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
  /// Shared-page bitmap check; false means the event is dropped, never an error.
  func categoryEnabled(_ category: UnsafeRawBufferPointer) -> Bool
  mutating func recordBegin(category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, args: UnsafeRawBufferPointer)
  mutating func recordEnd(category: UnsafeRawBufferPointer)
  mutating func recordInstant(category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, args: UnsafeRawBufferPointer)
  mutating func recordCounter(category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, value: Int64)
  mutating func recordFlow(category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, flowId: UInt64, phase: UInt32)
}

/// The six trace calls share one shape: pointer/length pairs for the string
/// and payload fields, plus small scalar tails. Enabled is a bitmap probe;
/// the rest copy before validating so a disabled category still costs the
/// copies it would have cost — the zero-cost fast path lives in LibTessera,
/// which never traps for a disabled category.
public struct TraceCalls<C: TraceCallContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.traceEnabled: return 2
    case TarwinCall.traceBegin, TarwinCall.traceInstant: return 6
    case TarwinCall.traceEnd: return 2
    case TarwinCall.traceCounter: return 5
    case TarwinCall.traceFlow: return 6
    default: return nil
    }
  }
  /// Copy an Appendix A.3 argument tail through the same fault-recoverable
  /// byte input the trace record fields use. The present train arities fit
  /// the reference architectures' direct registers, but the provider is
  /// architecture-neutral and must not silently mis-gather a tail on a
  /// narrower entry contract; the dispatcher has already proved the tail's
  /// alignment and user-range containment.
  // Invariant: `into` is dispatcher-owned kernel scratch. A user address is
  // never made a pointer here; every byte comes through the context's copy.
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

  /// Copy one user field into scratch at the given offset. False means the
  /// range, the cap or the copy failed.
  // Invariant: Buffers are kernel scratch, sliced only inside the size they
  // were made with; a user address is never turned into a pointer and goes to
  // the context's fault-recoverable copy.
  private mutating func copy(
    _ address: UInt64, _ count: UInt64, cap: Int, into scratch: UnsafeMutableRawBufferPointer,
    at offset: Int
  ) -> Bool {
    guard count <= UInt64(cap),
      userBufferInRange(address, count, context.userRange.lowerBound, context.userRange.upperBound)
    else { return false }
    if count == 0 { return true }
    return unsafe context.readBytes(
      from: address,
      into: UnsafeMutableRawBufferPointer(rebasing: scratch[offset..<offset + Int(count)]))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard argumentCount(for: number) != nil else { return Self.error(10) }
    guard words.count == Int(argumentCount(for: number)!) else { return Self.error(1) }
    // Fixed kernel scratch: category 64 at 0, name 128 at 64, args 4096 at
    // 192. The trace entry path is kernel code and cannot allocate a scratch
    // buffer from the host runtime heap.
    var storage = InlineArray<4288, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &storage) { scratch -> CallResult in
      guard unsafe copy(words[0], words[1], cap: 64, into: scratch, at: 0) else { return Self.error(1) }
      let category = unsafe UnsafeRawBufferPointer(rebasing: scratch[0..<Int(words[1])])
      // Validate the kernel snapshot after copying. LibTessera checks its own
      // input first, but the source pages remain mutable while the syscall is
      // entered; only these bytes are race-proof wire contents.
      guard unsafe validCopiedUTF8(category) else { return Self.error(1) }
      switch number {
      case TarwinCall.traceEnabled:
        return unsafe CallResult(first: context.categoryEnabled(category) ? 1 : 0)
      case TarwinCall.traceEnd:
        guard unsafe context.categoryEnabled(category) else { return CallResult() }
        unsafe context.recordEnd(category: category)
        return CallResult()
      case TarwinCall.traceBegin, TarwinCall.traceInstant:
        guard unsafe copy(words[2], words[3], cap: 128, into: scratch, at: 64),
          unsafe copy(words[4], words[5], cap: 4096, into: scratch, at: 192)
        else { return Self.error(1) }
        let name = unsafe UnsafeRawBufferPointer(rebasing: scratch[64..<64 + Int(words[3])])
        let args = unsafe UnsafeRawBufferPointer(rebasing: scratch[192..<192 + Int(words[5])])
        guard unsafe validCopiedUTF8(name) else { return Self.error(1) }
        guard unsafe context.categoryEnabled(category) else { return CallResult() }
        if number == TarwinCall.traceBegin {
          unsafe context.recordBegin(category: category, name: name, args: args)
        } else {
          unsafe context.recordInstant(category: category, name: name, args: args)
        }
        return CallResult()
      case TarwinCall.traceCounter:
        guard unsafe copy(words[2], words[3], cap: 128, into: scratch, at: 64) else { return Self.error(1) }
        let name = unsafe UnsafeRawBufferPointer(rebasing: scratch[64..<64 + Int(words[3])])
        guard unsafe validCopiedUTF8(name) else { return Self.error(1) }
        guard unsafe context.categoryEnabled(category) else { return CallResult() }
        unsafe context.recordCounter(
          category: category, name: name, value: Int64(bitPattern: words[4]))
        return CallResult()
      case TarwinCall.traceFlow:
        guard unsafe copy(words[2], words[3], cap: 128, into: scratch, at: 64),
          let phase = unsafe UInt32(exactly: words[5]), phase <= 2
        else { return Self.error(1) }
        let name = unsafe UnsafeRawBufferPointer(rebasing: scratch[64..<64 + Int(words[3])])
        guard unsafe validCopiedUTF8(name) else { return Self.error(1) }
        guard unsafe context.categoryEnabled(category) else { return CallResult() }
        unsafe context.recordFlow(
          category: category, name: name, flowId: words[4], phase: phase)
        return CallResult()
      default:
        preconditionFailure("arity table and dispatch disagree")
      }
    }
  }
}
