import TarwinABI
import TarwinObject
import TarwinSyscall

/// Result of the composition's atomic create operation. On `.created` the
/// thread object is admitted to the caller's process, still suspended, and
/// the returned handle is already installed with Thread.spawn's rights:
/// Wait | Inspect | Manage | SetProperty | Duplicate, never Transfer.
public enum ThreadCreateOutcome {
  case created(UInt64)
  case invalidArgument
  case outOfMemory
  case quotaExceeded
  case badState
}

public enum ThreadStartOutcome {
  case started
  case invalidHandle
  case wrongType
  case accessDenied
  case badState
}

/// Kernel composition boundary for the private suspended-thread primitives.
/// The implementation proves that the stack range is a writable Memory
/// mapping with at least ThreadLaunch.minimumGuardBytes of inaccessible guard
/// below it, proves the 64-byte TCB range is readable and writable user data,
/// allocates the user shadow stack and kernel stack, installs the machine
/// context, admits the thread to the current process and publishes its handle
/// as one atomic operation. It owns rollback of every allocation when any
/// step fails. The provider proves the input geometry that needs no memory
/// lookup: alignment, user-range containment and disjointness.
public protocol ThreadCreationContext {
  /// The addresses user mappings of the calling process may occupy. Contexts
  /// that do not carry one keep the widest representable default, which still
  /// leaves alignment, overflow and overlap validation exact.
  var userRange: Range<UInt64> { get }

  /// Copy the initial thread control block at `address` once into the
  /// provider's kernel scratch. `destination` is exactly TVISA's 64-byte
  /// control block. False is the user-memory fault/refusal outcome; no user
  /// address is ever dereferenced directly.
  mutating func readThreadControlBlock(
    at address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool

  mutating func createThread(_ launch: ThreadLaunch) -> ThreadCreateOutcome
  /// Resolve in the caller's table with exact Thread type and Manage, prove
  /// that the object belongs to the caller's process, then make a created
  /// thread runnable. A thread that already started or terminated is badState.
  mutating func startThread(named: UInt64) -> ThreadStartOutcome
}

extension ThreadCreationContext {
  public var userRange: Range<UInt64> { 0..<UInt64.max }

  /// Composition and conformance models without a user-memory model present
  /// the least restrictive valid initial block. A production user-memory
  /// context must override this with its fault-recoverable copy, as
  /// `KernelTaskContext` does; the default exists so a model that never
  /// claims to model memory does not have to invent one.
  // Invariant: `destination` is exactly the provider's 64-byte scratch when
  // the call succeeds; every byte written is inside it.
  public mutating func readThreadControlBlock(
    at address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard destination.count == 64 else { return false }
    for index in 0..<64 { unsafe destination[index] = 0 }
    for index in 0..<8 {
      unsafe destination[index] = UInt8(truncatingIfNeeded: address >> UInt64(index * 8))
    }
    return true
  }
}

private func userSpanInRange(
  address: UInt64, byteCount: UInt64, userRange: Range<UInt64>, alignment: UInt64 = 1
) -> Bool {
  guard byteCount != 0, alignment != 0 else { return false }
  guard address % alignment == 0, userRange.lowerBound < userRange.upperBound,
    address >= userRange.lowerBound, address < userRange.upperBound
  else { return false }
  return byteCount <= userRange.upperBound - address
}

private func rangesOverlap(_ left: Range<UInt64>, _ right: Range<UInt64>) -> Bool {
  left.lowerBound < right.upperBound && right.lowerBound < left.upperBound
}

// Invariant: `bytes` is the 64-byte control-block scratch whose count the
// caller established; offsets 0, 48 and 56 plus eight therefore remain inside
// it. The wire encoding is little endian on every Tarwin architecture.
private func controlBlockWord(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    unsafe value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

/// The Thread.create input geometry Tarwin §11.3 and TVISA §19 make exact.
/// The stack and at least the minimum guard must be user addresses; the TCB
/// is 64 bytes aligned to 64, inside the user range, and disjoint from both.
/// Adjacency is not overlap. Mapping access remains the composition's memory
/// proof because it cannot be decided from the register words.
private func threadCreateGeometryAdmissible(
  _ launch: ThreadLaunch, userRange: Range<UInt64>
) -> Bool {
  guard userSpanInRange(
    address: launch.stackBase, byteCount: launch.stackSize, userRange: userRange),
    launch.stackBase >= ThreadLaunch.minimumGuardBytes
  else { return false }
  let guardBase = launch.stackBase - ThreadLaunch.minimumGuardBytes
  guard userSpanInRange(
    address: guardBase, byteCount: ThreadLaunch.minimumGuardBytes, userRange: userRange),
    userSpanInRange(
      address: launch.threadControlBlock, byteCount: 64, userRange: userRange, alignment: 64)
  else { return false }
  let stack = launch.stackBase..<(launch.stackBase + launch.stackSize)
  let guardRegion = guardBase..<launch.stackBase
  // The user-span proof above establishes that this addition cannot wrap.
  let control = launch.threadControlBlock..<(launch.threadControlBlock + 64)
  return !rangesOverlap(control, guardRegion) && !rangesOverlap(control, stack)
}

/// Tarwin §11.3 private wire:
/// Thread.create(entry, argument, stackBase, stackSize, threadControlBlock),
/// Thread.start(thread). These calls are train-private because LibTessera's
/// public Thread.spawn composes them with its own Memory/TLS setup.
public struct ThreadCreationCalls<C: ThreadCreationContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.threadCreate: 5
    case TarwinCall.threadStart: 1
    default: nil
    }
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number), words.count == Int(count) else {
      return Self.error(argumentCount(for: number) == nil ? 10 : 1)
    }
    if number == TarwinCall.threadStart {
      switch unsafe context.startThread(named: words[0]) {
      case .started: return CallResult()
      case .invalidHandle: return Self.error(2)
      case .wrongType: return Self.error(3)
      case .accessDenied: return Self.error(4)
      case .badState: return Self.error(23)
      }
    }
    guard let launch = unsafe ThreadLaunch(
      entry: words[0], argument: words[1], stackBase: words[2], stackSize: words[3],
      threadControlBlock: words[4]),
      threadCreateGeometryAdmissible(launch, userRange: context.userRange)
    else { return Self.error(1) }
    // Copy the fixed block once, then validate the immutable snapshot. The
    // self pointer and reserved words are the only contents TVISA makes
    // kernel-checkable creation input; the runtime-owned words may be any
    // bit pattern their layout owners admit.
    var controlBlock = InlineArray<64, UInt8>(repeating: 0)
    let copied = withUnsafeMutableBytes(of: &controlBlock) { raw in
      unsafe context.readThreadControlBlock(at: launch.threadControlBlock, into: raw)
    }
    guard copied else { return Self.error(1) }
    let initial = withUnsafeBytes(of: &controlBlock) { raw in
      unsafe (
        selfAddress: controlBlockWord(raw, at: 0),
        reserved48: controlBlockWord(raw, at: 48),
        reserved56: controlBlockWord(raw, at: 56)
      )
    }
    guard initial.selfAddress == launch.threadControlBlock,
      initial.reserved48 == 0, initial.reserved56 == 0
    else { return Self.error(1) }
    switch context.createThread(launch) {
    case .created(let handle): return CallResult(first: handle)
    case .invalidArgument: return Self.error(1)
    case .outOfMemory: return Self.error(30)
    case .quotaExceeded: return Self.error(32)
    case .badState: return Self.error(23)
    }
  }
}
