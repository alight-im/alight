import TarwinABI

/// The composition layer supplies only registered handlers. A handler must
/// enforce its authority checks before operating on any kernel object.
public protocol CallProvider {
  func argumentCount(for number: UInt64) -> UInt32?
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
  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult
}

public extension CallProvider {
  mutating func copyUserWords(
    number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    // Invariant: The dispatcher's kernel buffer is handed on unchanged to the
    // provider's own copy hook.
    unsafe copyUserWords(from: address, into: destination)
  }
}

public enum DispatchResult {
  case terminateBadOrigin  // TARWIN-S0001; the trap path must not resume this process.
  case stopCaller  // Successful process/thread exit. Switch off this stack before acknowledging it.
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

/// Gate metadata and scratch are private to this entry. Pass the executable
/// LibTessera mapping, not a span that includes other images or data.
// Invariant: `scratch` is handed on unchanged under the observed dispatch's
// contract.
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

/// `dispatchCall` with the call reported to `observer` (`CallObserver`).
// Invariant: `scratch` is private kernel storage of at least n words (the guard
// below); every index written is below n, and the rebased slices handed to the
// provider and the observer lie inside it.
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
