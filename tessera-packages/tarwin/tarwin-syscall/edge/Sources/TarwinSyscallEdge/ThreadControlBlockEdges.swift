import TarwinSyscallExact

/// Exact thread-control-block edges of Tarwin section 11.3 and TVISA section
/// 19. The kernel's Thread.create input is an address, so the address-side
/// validation is independent of the TCB's mutable contents. The content
/// validator is conformance evidence for the initial 64 bytes LibTessera
/// publishes before the thread first runs.

// Invariant: `bytes` has at least eight bytes at `offset`; the fixed-size
// guard in `ThreadControlBlockFacts.init(wire:)` establishes that before this
// helper is used. The encoding is little endian wire data, never host layout.
private func tcbWireUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    unsafe value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

public enum ThreadControlBlockAddressIssue: Equatable, Sendable {
  case misaligned
  case notReadable
  case notWritable
  case outsideUserRange(UserSpanRefusal)
  case overlapsGuard
  case overlapsStack
}

public enum ThreadControlBlockAddressAssessment: Equatable, Sendable {
  case valid
  case refused(ThreadControlBlockAddressIssue)
}

private func rangesOverlap(_ left: Range<UInt64>, _ right: Range<UInt64>) -> Bool {
  left.lowerBound < right.upperBound && right.lowerBound < left.upperBound
}

/// Validate the address the kernel will install in the thread-pointer
/// register. TVISA fixes a 64-byte TCB aligned to 64. It must be user data
/// LibTessera and libtirrt can both read and write, wholly inside the user
/// range, and disjoint from the new thread's stack and the guard below it.
/// Adjacency is exact: ending at the first byte of the stack or guard is not
/// overlap.
public func assessThreadControlBlockAddress(
  address: UInt64,
  userRange: Range<UInt64>,
  readable: Bool,
  writable: Bool,
  stack: Range<UInt64>,
  guardRegion: Range<UInt64>
) -> ThreadControlBlockAddressAssessment {
  guard address & 63 == 0 else { return .refused(.misaligned) }
  guard readable else { return .refused(.notReadable) }
  guard writable else { return .refused(.notWritable) }
  switch assessUserByteSpan(address: address, byteCount: 64, userRange: userRange, alignment: 64) {
  case .valid:
    break
  case .zeroLengthNoAccess:
    return .refused(.outsideUserRange(.emptyUserRange))
  case .refused(let refusal):
    return .refused(.outsideUserRange(refusal))
  }
  // The range check above proves address+64 cannot wrap inside this user
  // range: address is below the exclusive end and the whole byte count fits.
  let tcb = address..<(address + 64)
  if rangesOverlap(tcb, guardRegion) { return .refused(.overlapsGuard) }
  if rangesOverlap(tcb, stack) { return .refused(.overlapsStack) }
  return .valid
}

/// The scalar content of TVISA's exact 64-byte thread control block.
public struct ThreadControlBlockFacts: Equatable, Sendable {
  public var selfAddress: UInt64
  public var stackProtector: UInt64
  public var stackLimit: UInt64
  public var runtimeThreadState: UInt64
  public var libTesseraThreadState: UInt64
  public var shadowStackBase: UInt64
  public var reserved48: UInt64
  public var reserved56: UInt64

  public init(
    selfAddress: UInt64 = 0, stackProtector: UInt64 = 0, stackLimit: UInt64 = 0,
    runtimeThreadState: UInt64 = 0, libTesseraThreadState: UInt64 = 0,
    shadowStackBase: UInt64 = 0, reserved48: UInt64 = 0, reserved56: UInt64 = 0
  ) {
    self.selfAddress = selfAddress
    self.stackProtector = stackProtector
    self.stackLimit = stackLimit
    self.runtimeThreadState = runtimeThreadState
    self.libTesseraThreadState = libTesseraThreadState
    self.shadowStackBase = shadowStackBase
    self.reserved48 = reserved48
    self.reserved56 = reserved56
  }

  /// Decode the exact wire fields at offsets 0, 8, 16, 24, 32, 40, 48 and 56.
  /// Nil means the input was not TVISA's fixed 64-byte TCB.
  // Invariant: the count guard makes every offset read inside `bytes`.
  public init?(wire bytes: UnsafeRawBufferPointer) {
    guard bytes.count == 64 else { return nil }
    self.init(
      selfAddress: unsafe tcbWireUInt64(bytes, at: 0),
      stackProtector: unsafe tcbWireUInt64(bytes, at: 8),
      stackLimit: unsafe tcbWireUInt64(bytes, at: 16),
      runtimeThreadState: unsafe tcbWireUInt64(bytes, at: 24),
      libTesseraThreadState: unsafe tcbWireUInt64(bytes, at: 32),
      shadowStackBase: unsafe tcbWireUInt64(bytes, at: 40),
      reserved48: unsafe tcbWireUInt64(bytes, at: 48),
      reserved56: unsafe tcbWireUInt64(bytes, at: 56))
  }
}

public enum ThreadControlBlockContentIssue: Equatable, Sendable {
  case selfPointerMismatch(expected: UInt64, actual: UInt64)
  case nonzeroReserved(offset: Int)
}

public enum ThreadControlBlockContentAssessment: Equatable, Sendable {
  case valid
  case refused(ThreadControlBlockContentIssue)
}

/// Validate the invariant bytes of an initial TCB. The pointer at offset zero
/// is the TCB's own address and the two reserved words are zero. The other
/// words are runtime state or values whose validity belongs to the creator's
/// stack/TLS layout, so this validator does not invent restrictions for them.
public func assessThreadControlBlockContents(
  _ facts: ThreadControlBlockFacts, address: UInt64
) -> ThreadControlBlockContentAssessment {
  guard facts.selfAddress == address else {
    return .refused(.selfPointerMismatch(expected: address, actual: facts.selfAddress))
  }
  guard facts.reserved48 == 0 else { return .refused(.nonzeroReserved(offset: 48)) }
  guard facts.reserved56 == 0 else { return .refused(.nonzeroReserved(offset: 56)) }
  return .valid
}

/// The thread-pointer value belongs to exactly one thread. A context switch
/// must publish the destination thread's own TCB address, never preserve the
/// source thread's across the switch. This small state machine is the exact
/// ownership edge a scheduler can use when moving the architectural register.
public enum ThreadPointerSwitchIssue: Equatable, Sendable {
  case sourceThreadPointerKept(expected: UInt64, actual: UInt64)
  case unrelatedThreadPointer(expected: UInt64, actual: UInt64)
}

public func threadPointerSwitchIssue(
  destinationTCB: UInt64, sourceTCB: UInt64, publishedAfterSwitch: UInt64
) -> ThreadPointerSwitchIssue? {
  if publishedAfterSwitch == destinationTCB { return nil }
  if publishedAfterSwitch == sourceTCB {
    return .sourceThreadPointerKept(expected: destinationTCB, actual: publishedAfterSwitch)
  }
  return .unrelatedThreadPointer(expected: destinationTCB, actual: publishedAfterSwitch)
}
