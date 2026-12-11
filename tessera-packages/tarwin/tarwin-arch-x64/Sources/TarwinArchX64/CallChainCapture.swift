/// x64 call-chain capture primitives for stopped-thread and performance
/// samples (Tarwin §28.3). The architecture owns the machine layout and the
/// canonical-address discipline: an ordinary x64 frame record is the caller's
/// frame pointer at `[rbp]` followed by the return address at `[rbp + 8]`,
/// while a user shadow stack is a contiguous set of return addresses growing
/// downward from its end. The architecture does not decide whether an address
/// is executable, whether memory may be read at sample time, or how a partial
/// chain is reported; those are trace, memory and session-composition policy.
///
/// Both walkers are deliberately non-allocating and bounded by caller-provided
/// output storage. They write only a valid prefix: the frame chain begins with
/// the sampled instruction and then contains caller return addresses, while
/// the shadow chain contains return addresses only. A malformed next frame or
/// shadow word never appears in the prefix. Memory readers are expected to be
/// recoverable user/kernel copy owners supplied by composition, never raw
/// dereferences of untrusted memory.

/// The address half a sampled chain belongs to. Frame and return addresses
/// are validated in that half under the active paging mode; crossing from
/// user into kernel or back through a corrupted pointer is malformed evidence,
/// not a caller.
public enum X64CallChainAddressSpace: UInt8, Equatable, Sendable {
  case user = 0
  case kernel = 1

  @_semantics("tarwin.context.any")
  public func containsCanonical(_ address: UInt64, la57: Bool = false) -> Bool {
    switch self {
    case .user: return x64CanonicalUserAddress(address, la57: la57)
    case .kernel: return x64CanonicalKernelAddress(address, la57: la57)
    }
  }
}

/// The architectural frame-record layout used by x64 frame-pointer chains.
/// x64 has no link-register or tagged-frame metadata to strip: once the frame
/// pointer itself has been validated, the two words are exactly the previous
/// frame pointer and the return address.
public enum X64FrameChainLayout {
  public static let previousFramePointerOffset: UInt64 = 0
  public static let returnAddressOffset: UInt64 = 8
  public static let frameRecordBytes: UInt64 = 16
}

/// Validated stack storage in which frame records may be looked up. The
/// range is half-open and must itself be canonical in the sampled address
/// space. This type proves geometric containment only; the memory reader
/// still owns recoverability and the composition still owns stack identity.
public struct X64FrameChainBounds: Equatable, Sendable {
  public let lowerBound: UInt64
  public let upperBound: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    lowerBound: UInt64,
    upperBound: UInt64,
    space: X64CallChainAddressSpace,
    la57: Bool = false
  ) {
    guard lowerBound < upperBound,
      upperBound - lowerBound >= X64FrameChainLayout.frameRecordBytes,
      space.containsCanonical(lowerBound, la57: la57),
      space.containsCanonical(upperBound - 1, la57: la57)
    else { return nil }
    self.lowerBound = lowerBound
    self.upperBound = upperBound
  }

  /// Whether one aligned complete frame record can exist at `framePointer`.
  /// Sixteen-byte alignment is the x64 ABI frame-base shape; checking it with
  /// containment before the memory read prevents a corrupted high frame
  /// pointer from carrying the arithmetic around the end of memory.
  @_semantics("tarwin.context.any")
  public func containsFrame(at framePointer: UInt64) -> Bool {
    framePointer & 15 == 0
      && framePointer >= lowerBound
      && framePointer <= upperBound - X64FrameChainLayout.frameRecordBytes
  }
}

/// Recoverable word access used by the walkers. Implementations read exactly
/// one little-endian 64-bit word at an already validated canonical address or
/// return nil when the access faults, is unmapped or is outside the sampled
/// memory ownership. They must not fabricate zeroes for failed reads: zero is
/// meaningful input in a frame chain.
public protocol X64CallChainMemory {
  @_semantics("tarwin.context.any")
  mutating func readWord(at address: UInt64) -> UInt64?
}

/// How a bounded chain walk ended. `capacityReached` is not corruption: the
/// returned prefix is complete as far as output storage allowed. The other
/// non-complete outcomes mean the walk stopped before the malformed or
/// unreadable element, which is not included in `framesWritten`.
public enum X64CallChainTermination: UInt8, Equatable, Sendable {
  case completed = 0
  case capacityReached = 1
  case invalidSeed = 2
  case invalidFramePointer = 3
  case invalidReturnAddress = 4
  case invalidShadowStack = 5
  case unreadableMemory = 6
}

public struct X64FrameChainWalkResult: Equatable, Sendable {
  public let framesWritten: Int
  public let termination: X64CallChainTermination

  @_semantics("tarwin.context.any")
  public init(framesWritten: Int, termination: X64CallChainTermination) {
    self.framesWritten = framesWritten
    self.termination = termination
  }
}

// Invariant: `output` writes below are guarded by `written < output.count`
// (or the explicit nonzero-count seed guard) and use the buffer's validated
// base. No frame-pointer word is dereferenced by this function: memory reads
// go through the caller's recoverable reader after the bounds proof. The
// buffer pointer does not escape.
@_semantics("tarwin.context.any")
public func x64WalkFrameChain<M: X64CallChainMemory>(
  seedInstructionPointer: UInt64,
  firstFramePointer: UInt64,
  bounds: X64FrameChainBounds,
  space: X64CallChainAddressSpace,
  la57: Bool = false,
  memory: inout M,
  into output: UnsafeMutableBufferPointer<UInt64>
) -> X64FrameChainWalkResult {
  guard seedInstructionPointer != 0,
    space.containsCanonical(seedInstructionPointer, la57: la57)
  else { return X64FrameChainWalkResult(framesWritten: 0, termination: .invalidSeed) }
  guard output.count != 0, let outputBase = output.baseAddress else {
    return X64FrameChainWalkResult(framesWritten: 0, termination: .capacityReached)
  }

  unsafe outputBase[0] = seedInstructionPointer
  var written = 1
  guard firstFramePointer != 0 else {
    return X64FrameChainWalkResult(framesWritten: written, termination: .completed)
  }

  var framePointer = firstFramePointer
  while true {
    guard written < output.count else {
      return X64FrameChainWalkResult(framesWritten: written, termination: .capacityReached)
    }
    guard bounds.containsFrame(at: framePointer),
      space.containsCanonical(framePointer, la57: la57)
    else {
      return X64FrameChainWalkResult(framesWritten: written, termination: .invalidFramePointer)
    }
    guard framePointer <= UInt64.max - X64FrameChainLayout.returnAddressOffset,
      let previous = memory.readWord(
        at: framePointer + X64FrameChainLayout.previousFramePointerOffset),
      let returnAddress = memory.readWord(
        at: framePointer + X64FrameChainLayout.returnAddressOffset)
    else {
      return X64FrameChainWalkResult(framesWritten: written, termination: .unreadableMemory)
    }
    guard returnAddress != 0,
      space.containsCanonical(returnAddress, la57: la57)
    else {
      return X64FrameChainWalkResult(framesWritten: written, termination: .invalidReturnAddress)
    }

    unsafe outputBase[written] = returnAddress
    written += 1
    if previous == 0 {
      return X64FrameChainWalkResult(framesWritten: written, termination: .completed)
    }

    // x64 stacks grow downward, so every older frame record is at a higher
    // address. Strict monotonicity bounds the walk by the stack's length and
    // excludes cycles without a visited-pointer table or allocation.
    guard previous > framePointer else {
      return X64FrameChainWalkResult(framesWritten: written, termination: .invalidFramePointer)
    }
    framePointer = previous
  }
}

/// The active portion of a user shadow stack. On x64 a CALL stores a return
/// address at the next lower qword and RET consumes it upward; the sampling
/// boundary is therefore the half-open qword range `pointer..<end`. The empty
/// initial stack has `pointer == end`. This type is for user shadow stacks:
/// supervisor shadow stacks also carry context-switch and restore-token
/// machine state whose interpretation is owned by the kernel switch path, so
/// they are deliberately outside this ordinary return-chain walker.
public struct X64UserShadowChainWindow: Equatable, Sendable {
  public let pointer: UInt64
  public let end: UInt64

  @_semantics("tarwin.context.any")
  public init?(pointer: UInt64, end: UInt64, la57: Bool = false) {
    guard end != 0, pointer <= end, pointer & 7 == 0, end & 7 == 0,
      x64CanonicalUserAddress(end - 1, la57: la57),
      pointer == end || x64CanonicalUserAddress(pointer, la57: la57)
    else { return nil }
    self.pointer = pointer
    self.end = end
  }

  /// Number of architectural qword entries in the active window.
  @_semantics("tarwin.context.any")
  public var entries: UInt64 { (end - pointer) / 8 }
}

public struct X64ShadowChainWalkResult: Equatable, Sendable {
  public let framesWritten: Int
  public let termination: X64CallChainTermination

  @_semantics("tarwin.context.any")
  public init(framesWritten: Int, termination: X64CallChainTermination) {
    self.framesWritten = framesWritten
    self.termination = termination
  }
}

// Invariant: Every output index is guarded by `written < output.count` and
// the base is non-nil before use. Shadow memory itself is never dereferenced
// here; the composition's recoverable memory reader performs that access.
// `address` advances by eight only while below `end`, so the arithmetic
// cannot pass the validated window or wrap. No pointer escapes.
@_semantics("tarwin.context.any")
public func x64WalkUserShadowChain<M: X64CallChainMemory>(
  window: X64UserShadowChainWindow,
  la57: Bool = false,
  memory: inout M,
  into output: UnsafeMutableBufferPointer<UInt64>
) -> X64ShadowChainWalkResult {
  var address = window.pointer
  var written = 0
  while address < window.end {
    guard written < output.count, let outputBase = output.baseAddress else {
      return X64ShadowChainWalkResult(framesWritten: written, termination: .capacityReached)
    }
    guard let returnAddress = memory.readWord(at: address) else {
      return X64ShadowChainWalkResult(framesWritten: written, termination: .unreadableMemory)
    }
    // A return address need not be aligned because x64 instructions have
    // variable length. It must nevertheless be nonzero and in the user half;
    // zero bytes beyond the active top are not ordinary entries and a
    // canonical kernel address is a corrupted or misinterpreted stack.
    guard returnAddress != 0,
      x64CanonicalUserAddress(returnAddress, la57: la57)
    else {
      return X64ShadowChainWalkResult(framesWritten: written, termination: .invalidReturnAddress)
    }
    unsafe outputBase[written] = returnAddress
    written += 1
    address += 8
  }
  return X64ShadowChainWalkResult(framesWritten: written, termination: .completed)
}

/// Whether one caller position agrees between a frame chain in
/// `x64WalkFrameChain` output form (index zero is the sampled instruction)
/// and a shadow chain in `x64WalkUserShadowChain` output form (index zero is
/// the first caller). Nil means the requested position does not exist in both
/// chains, so there is no evidence either way. This is comparison evidence
/// only: trace composition decides whether a mismatch terminates the frame
/// chain or selects the shadow backend instead.
@_semantics("tarwin.context.any")
public func x64CallerChainsAgree(
  frameChain: UnsafeBufferPointer<UInt64>,
  shadowChain: UnsafeBufferPointer<UInt64>,
  callerIndex: Int
) -> Bool? {
  guard callerIndex >= 0,
    callerIndex < shadowChain.count,
    callerIndex + 1 < frameChain.count,
    let frameBase = frameChain.baseAddress,
    let shadowBase = shadowChain.baseAddress
  else { return nil }
  // Invariant: The bounds checks above prove both indexed words exist in the
  // caller-provided buffers; no pointer is stored or escapes.
  let frameCaller = unsafe frameBase[callerIndex + 1]
  let shadowCaller = unsafe shadowBase[callerIndex]
  return frameCaller == shadowCaller
}

// MARK: - Fixed-depth performance-sample capture

/// A fixed-depth x64 frame-pointer call chain. Element zero is the sampled
/// instruction pointer and later elements are caller return addresses. The
/// depth is architectural sampling evidence, not a dynamic profile buffer:
/// interrupt-context capture must stay bounded independent of stack depth or
/// session population.
public struct X64FramePointerCallChain: Equatable, Sendable {
  public static let maximumDepth = 32

  private var addresses = InlineArray<32, UInt64>(repeating: 0)
  public private(set) var count: UInt8 = 0
  public private(set) var termination: X64CallChainTermination = .completed

  @_semantics("tarwin.context.any")
  public init() {}

  /// Equality is semantic capture evidence: termination, live count and the
  /// live addresses. Unwritten fixed storage is not evidence.
  @_semantics("tarwin.context.any")
  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.count == rhs.count, lhs.termination == rhs.termination else { return false }
    var index: UInt8 = 0
    while index < lhs.count {
      guard lhs.addresses[Int(index)] == rhs.addresses[Int(index)] else { return false }
      index += 1
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public subscript(index: UInt8) -> UInt64? {
    guard index < count else { return nil }
    return addresses[Int(index)]
  }

  @_semantics("tarwin.context.any")
  mutating func append(_ address: UInt64) -> Bool {
    guard count < Self.maximumDepth else { return false }
    addresses[Int(count)] = address
    count += 1
    return true
  }

  @_semantics("tarwin.context.any")
  mutating func terminate(_ reason: X64CallChainTermination) {
    termination = reason
  }
}

/// Bounded frame-pointer capture configuration for one sampled stack. The
/// bounds prove only geometry and canonical-half membership; the composition
/// still owns stack identity and the recoverable memory authority.
public struct X64FramePointerCallChainWalker: Equatable, Sendable {
  public let bounds: X64FrameChainBounds
  public let depth: UInt8
  public let space: X64CallChainAddressSpace
  public let la57: Bool

  @_semantics("tarwin.context.any")
  public init?(
    bounds: X64FrameChainBounds,
    depth: UInt8,
    space: X64CallChainAddressSpace,
    la57: Bool = false
  ) {
    guard depth > 0, depth <= X64FramePointerCallChain.maximumDepth else { return nil }
    self.bounds = bounds
    self.depth = depth
    self.space = space
    self.la57 = la57
  }

  /// Capture the interrupted program counter and the caller chain rooted at
  /// `framePointer`. A zero frame pointer is the ABI root. Every later frame
  /// must lie inside the configured stack window and move upward because x64
  /// stacks grow downward; cycles and descending pointers are malformed
  /// evidence rather than something a sampler may follow.
  @_semantics("tarwin.context.any")
  public func capture<M: X64CallChainMemory>(
    interruptedPC: UInt64,
    framePointer: UInt64,
    memory: inout M
  ) -> X64FramePointerCallChain {
    var chain = X64FramePointerCallChain()
    guard interruptedPC != 0, space.containsCanonical(interruptedPC, la57: la57) else {
      chain.terminate(.invalidSeed)
      return chain
    }
    guard chain.append(interruptedPC) else {
      chain.terminate(.capacityReached)
      return chain
    }

    var current = framePointer
    while current != 0 {
      guard chain.count < depth else {
        chain.terminate(.capacityReached)
        return chain
      }
      guard bounds.containsFrame(at: current),
        space.containsCanonical(current, la57: la57)
      else {
        chain.terminate(.invalidFramePointer)
        return chain
      }
      guard current <= UInt64.max - X64FrameChainLayout.returnAddressOffset,
        let previous = memory.readWord(
          at: current + X64FrameChainLayout.previousFramePointerOffset),
        let returnAddress = memory.readWord(
          at: current + X64FrameChainLayout.returnAddressOffset)
      else {
        chain.terminate(.unreadableMemory)
        return chain
      }
      guard returnAddress != 0,
        space.containsCanonical(returnAddress, la57: la57)
      else {
        chain.terminate(.invalidReturnAddress)
        return chain
      }
      guard chain.append(returnAddress) else {
        chain.terminate(.capacityReached)
        return chain
      }
      if previous == 0 {
        chain.terminate(.completed)
        return chain
      }
      guard previous > current else {
        chain.terminate(.invalidFramePointer)
        return chain
      }
      current = previous
    }
    chain.terminate(.completed)
    return chain
  }
}

/// The interrupted x64 instruction and frame-pointer evidence needed for one
/// non-statistical performance sample. The type binds the trap frame's own
/// privilege to the canonical half used for the chain: a user program counter
/// and user frame pointer cannot be walked as kernel evidence, nor the
/// reverse. A zero frame pointer is the ABI's empty-chain root; every nonzero
/// one must have the sixteen-byte alignment of an x64 frame base.
public struct X64PerformanceFrameContext: Equatable, Sendable {
  public let space: X64CallChainAddressSpace
  public let interruptedPC: UInt64
  public let framePointer: UInt64
  public let la57: Bool

  @_semantics("tarwin.context.any")
  public init?(frame: borrowing X64TrapFrame, la57: Bool = false) {
    let chainSpace: X64CallChainAddressSpace = frame.isUserException ? .user : .kernel
    let pc = frame.instructionPointer
    guard pc != 0, chainSpace.containsCanonical(pc, la57: la57),
      let fp = frame.integerRegister(6),
      fp == 0 || (fp & 15 == 0 && chainSpace.containsCanonical(fp, la57: la57))
    else { return nil }
    space = chainSpace
    interruptedPC = pc
    framePointer = fp
    self.la57 = la57
  }

  /// Capture this context through one bounded walker. Nil means the walker
  /// was configured for another privilege or paging mode; that mismatch is
  /// composition damage, not a partial call chain.
  @_semantics("tarwin.context.any")
  public func capture<M: X64CallChainMemory>(
    walker: X64FramePointerCallChainWalker,
    memory: inout M
  ) -> X64FramePointerCallChain? {
    guard walker.space == space, walker.la57 == la57 else { return nil }
    return walker.capture(
      interruptedPC: interruptedPC,
      framePointer: framePointer,
      memory: &memory)
  }
}

extension X64TrapFrame {
  /// Capture the interrupted frame-pointer chain after binding the frame's
  /// own privilege, program counter, RBP and paging mode together. Nil means
  /// the frame evidence or walker configuration is malformed. A zero RBP is
  /// not nil: it is the ABI root and produces a complete seed-only chain.
  @_semantics("tarwin.context.any")
  public func captureFramePointerCallChain<M: X64CallChainMemory>(
    walker: X64FramePointerCallChainWalker,
    memory: inout M
  ) -> X64FramePointerCallChain? {
    guard let context = X64PerformanceFrameContext(frame: self, la57: walker.la57)
    else { return nil }
    return context.capture(walker: walker, memory: &memory)
  }
}

/// A fixed-depth user-shadow-stack return chain. Element zero is the first
/// caller, matching the shadow stack's architectural contents; unlike the
/// frame chain it has no sampled-instruction seed.
public struct X64UserShadowCallChain: Equatable, Sendable {
  public static let maximumDepth = 32

  private var addresses = InlineArray<32, UInt64>(repeating: 0)
  public private(set) var count: UInt8 = 0
  public private(set) var termination: X64CallChainTermination = .completed

  @_semantics("tarwin.context.any")
  public init() {}

  /// Equality is semantic capture evidence only. Unused fixed storage is not
  /// part of the profile sample.
  @_semantics("tarwin.context.any")
  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.count == rhs.count, lhs.termination == rhs.termination else { return false }
    var index: UInt8 = 0
    while index < lhs.count {
      guard lhs.addresses[Int(index)] == rhs.addresses[Int(index)] else { return false }
      index += 1
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public subscript(index: UInt8) -> UInt64? {
    guard index < count else { return nil }
    return addresses[Int(index)]
  }

  @_semantics("tarwin.context.any")
  mutating func append(_ address: UInt64) -> Bool {
    guard count < Self.maximumDepth else { return false }
    addresses[Int(count)] = address
    count += 1
    return true
  }

  @_semantics("tarwin.context.any")
  mutating func terminate(_ reason: X64CallChainTermination) {
    termination = reason
  }
}

/// Bounded user-shadow-stack capture configuration. `end` is the architectural
/// end of the thread's shadow-stack extent. The current pointer is sampled
/// from the interrupted frame rather than configured here, so the sampler
/// cannot accidentally attribute the kernel's own shadow stack or sampling
/// context to user execution.
public struct X64UserShadowChainWalker: Equatable, Sendable {
  public let end: UInt64
  public let depth: UInt8
  public let la57: Bool

  @_semantics("tarwin.context.any")
  public init?(end: UInt64, depth: UInt8, la57: Bool = false) {
    guard depth > 0, depth <= X64UserShadowCallChain.maximumDepth,
      end != 0, end & 7 == 0,
      x64CanonicalUserAddress(end - 1, la57: la57)
    else { return nil }
    self.end = end
    self.depth = depth
    self.la57 = la57
  }

  /// Capture the active shadow-stack window beginning at
  /// `shadowStackPointer`. Every published word is a canonical nonzero user
  /// return address. Malformed or unreadable memory ends the chain without
  /// discarding entries already proved.
  @_semantics("tarwin.context.any")
  public func capture<M: X64CallChainMemory>(
    shadowStackPointer: UInt64,
    memory: inout M
  ) -> X64UserShadowCallChain {
    var chain = X64UserShadowCallChain()
    guard let window = X64UserShadowChainWindow(
      pointer: shadowStackPointer, end: end, la57: la57)
    else {
      chain.terminate(.invalidShadowStack)
      return chain
    }

    var address = window.pointer
    while address < window.end {
      guard chain.count < depth else {
        chain.terminate(.capacityReached)
        return chain
      }
      guard let returnAddress = memory.readWord(at: address) else {
        chain.terminate(.unreadableMemory)
        return chain
      }
      guard returnAddress != 0,
        x64CanonicalUserAddress(returnAddress, la57: la57)
      else {
        chain.terminate(.invalidReturnAddress)
        return chain
      }
      guard chain.append(returnAddress) else {
        chain.terminate(.capacityReached)
        return chain
      }
      address += 8
    }
    chain.terminate(.completed)
    return chain
  }
}

extension X64TrapFrame {
  /// Capture the interrupted user shadow-stack chain, or nil when this is a
  /// kernel frame or the frame carries no architectural user SSP. Kernel
  /// supervisor shadow stacks carry context-switch machine state outside the
  /// ordinary return-chain contract and are deliberately not decoded as user
  /// profile evidence.
  @_semantics("tarwin.context.any")
  public func captureUserShadowCallChain<M: X64CallChainMemory>(
    walker: X64UserShadowChainWalker,
    memory: inout M
  ) -> X64UserShadowCallChain? {
    guard isUserException, let pointer = userShadowStackPointer else { return nil }
    return walker.capture(shadowStackPointer: pointer, memory: &memory)
  }
}

/// Exact evidence a sampling x64 performance session can hand to its owner
/// after proving counter ownership. Process identity, timestamp policy,
/// profile-record serialization and aggregate storage remain composition
/// responsibilities above the architecture port.
public struct X64PerformanceSampleEvidence: Equatable, Sendable {
  /// Tarwin x64 counter slot: programmable counters 0...31 and Intel fixed
  /// counters 32...34.
  public let counterSlot: UInt8
  public let event: X64PerformanceCounterEvent
  public let scope: X64PerformanceCounterScope
  /// One-based-in-practice overflow ordinal of the owning session. Zero is
  /// not synthesized here; the session increments its exact counter before
  /// evidence is constructed.
  public let sampleOrdinal: UInt64
  public let frameCallChain: X64FramePointerCallChain
  /// User shadow-stack corroboration when the interrupted context is ring 3
  /// and the composition proved its shadow-stack extent. Nil is absence of
  /// authority or applicability, never evidence of an empty or complete chain.
  public let shadowCallChain: X64UserShadowCallChain?

  @_semantics("tarwin.context.any")
  public init(
    counterSlot: UInt8,
    event: X64PerformanceCounterEvent,
    scope: X64PerformanceCounterScope,
    sampleOrdinal: UInt64,
    frameCallChain: X64FramePointerCallChain,
    shadowCallChain: X64UserShadowCallChain? = nil
  ) {
    self.counterSlot = counterSlot
    self.event = event
    self.scope = scope
    self.sampleOrdinal = sampleOrdinal
    self.frameCallChain = frameCallChain
    self.shadowCallChain = shadowCallChain
  }
}
