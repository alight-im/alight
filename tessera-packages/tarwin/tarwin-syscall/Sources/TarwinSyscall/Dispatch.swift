import TarwinABI

/// The composition layer supplies only registered handlers. A handler must
/// enforce its authority checks before operating on any kernel object.
public protocol CallProvider {
  /// Return the number of logical argument words accepted by `number`, or nil
  /// when this provider does not implement that call.
  ///
  /// The count is part of the provider's trusted static signature. Dispatch
  /// uses it to decide how many register words to gather and whether a
  /// user-memory tail block must be copied before invocation.
  func argumentCount(for number: UInt64) -> UInt32?
  /// Return ownership of `number` within this provider or composition.
  ///
  /// Leaf providers have unique ownership exactly where `argumentCount` is
  /// non-nil. Static routers refine the answer so boot composition validation
  /// can distinguish a missing implementation from a duplicated one even
  /// though both are hidden from dispatch.
  func ownership(of number: UInt64) -> CallProviderOwnership
  /// Must use the platform's fault-recoverable unprivileged copy. Never
  /// construct a Swift pointer directly from the user's integer address.
  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool
  /// Number-aware copy hook used when independent providers are composed.
  /// Implementations that do not override it use the original copy hook.
  mutating func copyUserWords(
    number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool
  /// Invoke the implementation of `number` with its gathered logical argument
  /// words.
  ///
  /// The buffer contains exactly the word count previously returned by
  /// `argumentCount(for:)`, in the ABI's logical order. It is kernel scratch
  /// valid only for this invocation. Implementations must perform their own
  /// authority checks before operating on any object named by those words and
  /// must return all results in the architecture-independent `CallResult`
  /// representation.
  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult
}

public extension CallProvider {
  /// Leaf-provider ownership: a call the provider implements is uniquely its
  /// own, and every other call is absent. Static composition types implement
  /// the recursive form instead.
  func ownership(of number: UInt64) -> CallProviderOwnership {
    argumentCount(for: number) == nil ? .absent : .unique
  }

  /// Default number-aware tail copy hook for providers that implement only the
  /// original copy operation.
  ///
  /// The default intentionally ignores the call number and delegates to
  /// `copyUserWords(from:into:)`. Providers whose copy behavior depends on the
  /// exact call override the number-aware requirement instead.
  mutating func copyUserWords(
    number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    // Invariant: The dispatcher's kernel buffer is handed on unchanged to the
    // provider's own copy hook.
    unsafe copyUserWords(from: address, into: destination)
  }
}

/// The control-flow outcome of one validated system-call dispatch.
///
/// Architecture entry code uses this result to decide whether it may write
/// user-visible result registers and resume the caller, must switch away from
/// a successfully exited thread or process, or must terminate the caller for
/// a forbidden instruction origin.
public enum DispatchResult {
  /// The entry instruction did not originate in executable LibTessera code.
  ///
  /// This is TARWIN-S0001; the trap path must not resume this process.
  case terminateBadOrigin  // TARWIN-S0001; the trap path must not resume this process.
  /// A successful process or thread exit consumed the calling context.
  ///
  /// The kernel must switch off this stack before acknowledging the exit.
  case stopCaller  // Successful process/thread exit. Switch off this stack before acknowledging it.
  /// Dispatch completed or was refused with an ordinary call result that can
  /// be returned to user code.
  case returned(CallResult)
}

@inlinable
func callOriginAllowed(isa: CallISA, savedPC: UInt64, libraryCode: Range<UInt64>) -> Bool {
  guard let ip = isa.instruction(savedPC: savedPC) else { return false }
  return syscallOriginAllowed(
    ip, isa.instructionWidth, libraryCode.lowerBound, libraryCode.upperBound)
}

/// The system-call hook site of sections 27.3 and 28.2: entry carries the
/// call number and its arguments, exit the same and the call's result.
///
/// This is the site, not the consumer: the trace rings and the probes
/// attached to system-call entry and exit are composed behind an observer,
/// so the system-call layer depends on neither. A call dispatched without an
/// observer runs the same code with these two calls compiled away.
///
/// Every call that passed the origin check is reported, entry then exit, on
/// the calling thread, including one refused before a handler ran (an
/// unassigned number, a faulting argument tail). A call from outside
/// LibTessera's code is not a system call and is not reported; it ends the
/// process (`TARWIN-S0001`).
///
/// `words` holds the argument words the dispatcher gathered, in the call's
/// logical order: all of them for a call that reached its handler, the
/// register-passed ones when the tail could not be copied, none for a number
/// with no handler. The buffer is the entry's scratch and is valid only for
/// the duration of the report.
public protocol CallObserver {
  mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>)
  mutating func callExited(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult)
}

/// The observer of a dispatch nobody observes.
@usableFromInline
struct NoCallObserver: CallObserver {
  @inlinable init() {}
  @inlinable @inline(__always)
  mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>) {}
  @inlinable @inline(__always)
  mutating func callExited(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult
  ) {}
}

// Invariant: `scratch` is handed on unchanged under the observed dispatch's
// contract.
/// Dispatch one system call without an observer.
///
/// Gate metadata and scratch are private to this entry. Pass the executable
/// LibTessera mapping, not a span that includes other images or data. The
/// function validates the instruction origin, gathers direct and tail argument
/// words into `scratch`, invokes the provider that owns `number`, and reports
/// whether user execution may resume.
///
/// - Parameters:
///   - isa: Architecture ABI used to interpret `savedPC` and direct registers.
///   - savedPC: Architecture-specific saved program counter at trap entry.
///   - libraryCode: Verified executable LibTessera byte range.
///   - userRange: Caller user-address range used to validate tail blocks.
///   - number: Assigned Tarwin system-call number.
///   - registers: Logical direct argument words captured at entry.
///   - scratch: Private kernel word storage large enough for the call's
///     signature.
///   - provider: Composed provider that implements the call.
public func dispatchCall<P: CallProvider>(
  isa: CallISA, savedPC: UInt64, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, number: UInt64, registers: CallRegisters,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P
) -> DispatchResult {
  var observer = NoCallObserver()
  return unsafe dispatchCall(
    isa: isa, savedPC: savedPC, libraryCode: libraryCode, userRange: userRange, number: number,
    registers: registers, scratch: scratch, provider: &provider, observer: &observer)
}

/// The reply of a call refused before a handler ran, reported as entered and
/// exited with the `gathered` argument words it had.
// Invariant: `gathered` is at most the count of words the dispatcher wrote
// into `scratch`, so the rebased slice lies inside it.
@inlinable @inline(__always)
func refuseCall<O: CallObserver>(
  number: UInt64, code: UInt32, scratch: UnsafeMutableBufferPointer<UInt64>, gathered: Int,
  observer: inout O
) -> DispatchResult {
  let result = CallResult(status: syscallStatus(code, 1))
  let words = unsafe UnsafeBufferPointer(rebasing: UnsafeBufferPointer(scratch)[..<gathered])
  unsafe observer.callEntered(number: number, words: words)
  unsafe observer.callExited(number: number, words: words, result: result)
  return .returned(result)
}

// Invariant: `scratch` is private kernel storage of at least n words (the guard
// below); every index written is below n, and the rebased slices handed to the
// provider and the observer lie inside it.
/// Dispatch one system call and report its entry and exit to `observer`.
///
/// This is the observed form of `dispatchCall`: after the instruction-origin
/// proof succeeds, every assigned or refused dispatch reports entry and exit
/// exactly once in the `CallObserver` contract. A forbidden origin is not a
/// system call and produces no observer events.
///
/// The observer receives only slices of private kernel scratch. Those slices
/// are valid for the duration of each callback and must not be stored.
@inlinable @inline(__always)
public func dispatchCall<P: CallProvider, O: CallObserver>(
  isa: CallISA, savedPC: UInt64, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, number: UInt64, registers: CallRegisters,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P, observer: inout O
) -> DispatchResult {
  guard callOriginAllowed(isa: isa, savedPC: savedPC, libraryCode: libraryCode) else {
    return .terminateBadOrigin
  }
  guard TarwinCall.isAssigned(number) else {
    return unsafe refuseCall(
      number: number, code: 1, scratch: scratch, gathered: 0, observer: &observer)
  }
  guard let slots = provider.argumentCount(for: number) else {
    return unsafe refuseCall(
      number: number, code: 10, scratch: scratch, gathered: 0, observer: &observer)
  }
  let n = Int(slots)
  let capacity = isa.argumentCount
  guard n <= scratch.count else {
    return unsafe refuseCall(
      number: number, code: 90, scratch: scratch, gathered: 0, observer: &observer)
  }
  let count = n > capacity ? capacity - 1 : n
  for i in 0..<count { unsafe scratch[i] = registers[i] }
  if count != n {
    let address = registers[count]
    let bytes = syscallTailBytes(slots, UInt32(capacity))
    guard syscallTailInRange(address, bytes, userRange.lowerBound, userRange.upperBound),
      unsafe provider.copyUserWords(
        number: number, from: address,
        into: UnsafeMutableBufferPointer(rebasing: scratch[count..<n]))
    else {
      return unsafe refuseCall(
        number: number, code: 1, scratch: scratch, gathered: count, observer: &observer)
    }
  }
  let words = unsafe UnsafeBufferPointer(rebasing: UnsafeBufferPointer(scratch)[..<n])
  unsafe observer.callEntered(number: number, words: words)
  let result = unsafe provider.invoke(number: number, words: words)
  unsafe observer.callExited(number: number, words: words, result: result)
  if (number == TarwinCall.processExit || number == TarwinCall.threadExit) && result.status == 0 {
    return .stopCaller
  }
  return .returned(result)
}
