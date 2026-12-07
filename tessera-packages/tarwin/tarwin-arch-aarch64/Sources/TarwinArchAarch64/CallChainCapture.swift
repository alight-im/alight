/// Bounded AArch64 frame-pointer call-chain capture for performance samples
/// (Tarwin section 28.3). The architecture surface owns the ABI chain shape:
/// a frame pointer is sixteen-byte aligned, names a frame record inside the
/// sampled stack, contains the caller's frame pointer at offset zero and the
/// link value at offset eight, and caller frame pointers increase because the
/// AArch64 stack grows down. It does not dereference memory itself. The
/// composition supplies a memory reader implemented with the user-copy or
/// kernel-memory primitive appropriate to the sampled execution context.
///
/// Capture is deliberately partial-evidence preserving. A broken or exhausted
/// chain returns every return address already proved plus an exact termination
/// reason; it is never silently converted into a complete profile. The fixed
/// depth keeps interrupt-context work bounded independent of stack depth or
/// profile volume.

/// Memory access used by the call-chain walker. Implementations must not
/// fault and must return nil rather than inventing data when translation,
/// permission or ownership evidence is absent. A reader may snapshot the two
/// words independently because the walker validates chain shape after every
/// read; it must not write through this interface.
public protocol ArmCallChainMemory {
  @_semantics("tarwin.context.any")
  mutating func readWord(at address: UInt64) -> UInt64?
}

/// One contiguous stack extent in which frame records may live. The extent is
/// virtual-address evidence after the composition has already established that
/// it is the sampled thread's stack. It is deliberately not a general memory
/// permission grant.
public struct ArmCallChainWindow: Equatable, Sendable {
  public let baseAddress: UInt64
  public let length: UInt64

  @_semantics("tarwin.context.any")
  public init?(baseAddress: UInt64, length: UInt64) {
    guard length >= 16, baseAddress <= UInt64.max - length else { return nil }
    self.baseAddress = baseAddress
    self.length = length
  }

  @_semantics("tarwin.context.any")
  public var endAddress: UInt64 { baseAddress + length }

  /// Whether `framePointer` can name a complete two-word frame record in this
  /// window. Sixteen-byte alignment is the AArch64 frame-record shape, not a
  /// convenience check.
  @_semantics("tarwin.context.any")
  public func containsFrameRecord(at framePointer: UInt64) -> Bool {
    guard framePointer & 15 == 0,
      framePointer >= baseAddress,
      framePointer <= endAddress - 16
    else { return false }
    return true
  }
}

/// Why frame-pointer walking stopped.
public enum ArmCallChainTermination: UInt8, Equatable, Sendable {
  /// The chain reached its zero root frame pointer.
  case complete = 0
  /// The caller's bounded depth was reached. More frames may exist.
  case depthLimit = 1
  /// A frame pointer was unaligned or outside the validated stack window.
  case invalidFrame = 2
  /// The composition's safe memory reader could not supply a frame word.
  case unreadableFrame = 3
  /// A caller frame pointer did not move upward, so continuing could loop or
  /// cross into unrelated memory.
  case nonMonotonicChain = 4
  /// A frame's link value was zero. Return addresses of zero are not useful
  /// profiling evidence and are characteristic of a corrupt hand-written chain.
  case zeroReturnAddress = 5
  /// The interrupted program counter itself was zero.
  case invalidProgramCounter = 6
}

/// A fixed-depth call chain. Element zero is the interrupted program counter;
/// later elements are link values in caller order. `count` is the only length
/// evidence and `termination` says whether that length is complete.
public struct ArmFramePointerCallChain: Equatable, Sendable {
  public static let maximumDepth = 32

  private var addresses = InlineArray<32, UInt64>(repeating: 0)
  public private(set) var count: UInt8 = 0
  public private(set) var termination: ArmCallChainTermination = .complete

  @_semantics("tarwin.context.any")
  public init() {}

  /// Equality is semantic capture evidence: the termination reason, live
  /// count and live addresses. Unwritten fixed storage is not evidence.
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
  mutating func terminate(_ reason: ArmCallChainTermination) {
    termination = reason
  }
}

/// The bounded frame-pointer walker. A walker is cheap value configuration;
/// it owns no memory and can be reused for every sample on one stack window.
public struct ArmFramePointerCallChainWalker: Equatable, Sendable {
  public let window: ArmCallChainWindow
  public let depth: UInt8

  @_semantics("tarwin.context.any")
  public init?(window: ArmCallChainWindow, depth: UInt8) {
    guard depth > 0, depth <= ArmFramePointerCallChain.maximumDepth else { return nil }
    self.window = window
    self.depth = depth
  }

  /// Capture the interrupted PC and the frame chain rooted at
  /// `framePointer`. A zero initial frame pointer is the ABI's complete root,
  /// not damage. Every subsequent frame must lie in the configured window;
  /// this prevents an attacker-controlled or merely stale frame pointer from
  /// making the sampler read unrelated memory even when the memory primitive
  /// itself is safe.
  @_semantics("tarwin.context.any")
  public func capture<M: ArmCallChainMemory>(
    interruptedPC: UInt64,
    framePointer: UInt64,
    memory: inout M
  ) -> ArmFramePointerCallChain {
    var chain = ArmFramePointerCallChain()
    guard interruptedPC != 0 else {
      chain.terminate(.invalidProgramCounter)
      return chain
    }
    guard chain.append(interruptedPC) else {
      chain.terminate(.depthLimit)
      return chain
    }

    var current = framePointer
    while current != 0 {
      guard chain.count < depth else {
        chain.terminate(.depthLimit)
        return chain
      }
      guard window.containsFrameRecord(at: current) else {
        chain.terminate(.invalidFrame)
        return chain
      }
      guard let callerFramePointer = memory.readWord(at: current),
        let linkValue = memory.readWord(at: current + 8)
      else {
        chain.terminate(.unreadableFrame)
        return chain
      }
      guard linkValue != 0 else {
        chain.terminate(.zeroReturnAddress)
        return chain
      }
      if callerFramePointer != 0, callerFramePointer <= current {
        chain.terminate(.nonMonotonicChain)
        return chain
      }
      guard chain.append(linkValue) else {
        chain.terminate(.depthLimit)
        return chain
      }
      current = callerFramePointer
    }
    chain.terminate(.complete)
    return chain
  }
}

extension ArmTrapFrame {
  /// Capture the interrupted frame-pointer chain described by this trap frame.
  /// ELR is the interrupted PC and x29 is the current frame pointer in the
  /// vector-entry layout. Nil means x29 itself is absent, which cannot happen
  /// for a whole trap frame; callers therefore do not confuse that structural
  /// impossibility with a zero ABI frame-pointer root.
  @_semantics("tarwin.context.any")
  public func captureFramePointerCallChain<M: ArmCallChainMemory>(
    walker: ArmFramePointerCallChainWalker,
    memory: inout M
  ) -> ArmFramePointerCallChain? {
    guard let framePointer = integerRegister(29) else { return nil }
    return walker.capture(
      interruptedPC: exceptionLink, framePointer: framePointer, memory: &memory)
  }
}


// MARK: - Guarded-control-stack capture

/// One contiguous guarded-control-stack extent. The base and length are
/// eight-byte aligned because every GCS entry is one aligned word; page
/// ownership, guarded permissions and exclusion from ordinary writable
/// aliases remain composition proofs. The window is memory evidence only,
/// never authority to write the stack.
public struct ArmGuardedControlStackWindow: Equatable, Sendable {
  public let baseAddress: UInt64
  public let length: UInt64

  @_semantics("tarwin.context.any")
  public init?(baseAddress: UInt64, length: UInt64) {
    guard length >= 8, baseAddress & 7 == 0, length & 7 == 0,
      baseAddress <= UInt64.max - length
    else { return nil }
    self.baseAddress = baseAddress
    self.length = length
  }

  @_semantics("tarwin.context.any")
  public var endAddress: UInt64 { baseAddress + length }

  /// Whether `pointer` names one complete GCS entry in the window. GCSPR
  /// itself is the address of the next entry hardware would pop; when it is
  /// equal to `endAddress` the live chain is empty.
  @_semantics("tarwin.context.any")
  public func containsEntry(at pointer: UInt64) -> Bool {
    pointer & 7 == 0 && pointer >= baseAddress && pointer < endAddress
  }
}

/// Why guarded-control-stack walking stopped.
public enum ArmGuardedControlCallChainTermination: UInt8, Equatable, Sendable {
  /// GCSPR reached the top of the validated guarded-stack window.
  case complete = 0
  /// The caller's bounded entry-examination depth was reached. More return
  /// entries may exist. Control entries consume this budget as well as PCs
  /// so interrupt-context capture stays bounded even across stack switches.
  case depthLimit = 1
  /// GCSPR was zero, unaligned or outside the validated window before the
  /// top of the stack was reached.
  case invalidPointer = 2
  /// The composition's safe reader could not supply an entry.
  case unreadableEntry = 3
  /// An entry is neither an A64-aligned return address nor a valid GCS cap
  /// token. Exception-shaped data, in-progress switch tokens and unrelated
  /// memory are deliberately not interpreted as return addresses; the already
  /// captured prefix remains exact evidence.
  case malformedEntry = 4
}

/// A fixed-depth guarded-control-stack return chain. Element zero is the
/// newest live return entry and later elements are older entries in pop
/// order, from the current GCSPR upward in memory. The interrupted PC is not
/// part of this chain: it is not a GCS entry and already leads the frame
/// chain of the same sample. AArch64 GCS pushes decrement GCSPR by eight and
/// pops read the entry before advancing it by eight, so increasing addresses
/// are the architectural chain order. A zero entry is the architecture's
/// end-of-stack marker and ends the chain; a valid cap token is control-flow
/// switching evidence rather than a PC and is filtered without being emitted.
/// The 128-entry maximum matches the architecture-neutral performance-sample
/// record's per-chain capacity.
public struct ArmGuardedControlCallChain: Equatable, Sendable {
  public static let maximumDepth = 128

  private var addresses = InlineArray<128, UInt64>(repeating: 0)
  public private(set) var count: UInt8 = 0
  public private(set) var termination: ArmGuardedControlCallChainTermination = .complete

  @_semantics("tarwin.context.any")
  public init() {}

  /// Semantic equality over the live capture rather than unused fixed storage.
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
  mutating func terminate(_ reason: ArmGuardedControlCallChainTermination) {
    termination = reason
  }
}

/// Bounded reader of live GCS return entries. The walker deliberately does
/// not use ordinary frame-pointer shape: a guarded stack has no caller-link
/// word, and entries already proven are kept when later memory or control-flow
/// evidence is malformed.
public struct ArmGuardedControlCallChainWalker: Equatable, Sendable {
  public let window: ArmGuardedControlStackWindow
  public let depth: UInt8

  @_semantics("tarwin.context.any")
  public init?(window: ArmGuardedControlStackWindow, depth: UInt8) {
    guard depth > 0, depth <= ArmGuardedControlCallChain.maximumDepth else { return nil }
    self.window = window
    self.depth = depth
  }

  /// Capture the return chain rooted at `gcsPointer`. `gcsPointer` must be
  /// the interrupted context's architectural GCSPR value: GCSPR_EL0 for a
  /// user frame and the interrupted EL2 pointer for a kernel frame. Passing
  /// the exception stack's current pointer instead would capture the
  /// sampler's own execution rather than the interrupted thread, so ownership
  /// of that choice is explicit in this API.
  @_semantics("tarwin.context.any")
  public func capture<M: ArmCallChainMemory>(
    gcsPointer: UInt64,
    memory: inout M
  ) -> ArmGuardedControlCallChain {
    var chain = ArmGuardedControlCallChain()
    var entriesVisited: UInt16 = 0
    var current = gcsPointer
    while current != window.endAddress {
      guard entriesVisited < UInt16(depth) else {
        chain.terminate(.depthLimit)
        return chain
      }
      entriesVisited += 1
      guard window.containsEntry(at: current) else {
        chain.terminate(.invalidPointer)
        return chain
      }
      guard let entry = memory.readWord(at: current) else {
        chain.terminate(.unreadableEntry)
        return chain
      }
      if entry == 0 {
        chain.terminate(.complete)
        return chain
      }
      if entry & 3 != 0 {
        // A valid cap is the cap's own address in bits 63...12 with the
        // valid token value in bits 11...0. It is evidence of a checked stack
        // switch or signal boundary, not a return PC, so exact sampling keeps
        // walking older entries without publishing the token as one.
        let capAddressBits = ~UInt64(0xfff)
        if (entry & 0xfff) == 1, (entry & capAddressBits) == (current & capAddressBits) {
          current += 8
          continue
        }
        chain.terminate(.malformedEntry)
        return chain
      }
      guard chain.append(entry) else {
        chain.terminate(.depthLimit)
        return chain
      }
      current += 8
    }
    chain.terminate(.complete)
    return chain
  }
}

extension ArmTrapFrame {
  /// Capture the interrupted context's guarded-control-stack chain. The trap
  /// frame carries two architectural pointers: user GCSPR_EL0 for an EL0
  /// frame and the interrupted kernel GCSPR_EL2 for a kernel frame. Selecting
  /// by the frame's own exception level prevents a user sample from being
  /// silently attributed to the kernel exception stack.
  @_semantics("tarwin.context.any")
  public func captureGuardedControlCallChain<M: ArmCallChainMemory>(
    walker: ArmGuardedControlCallChainWalker,
    memory: inout M
  ) -> ArmGuardedControlCallChain {
    walker.capture(
      gcsPointer: isUserException ? userGCSPointer : kernelGCSPointer,
      memory: &memory)
  }
}

/// The exact evidence a sampling performance session can hand to its owner
/// after proving a PMU overflow. The architecture package does not serialize
/// this as a profile record: process identity, privilege, timestamp policy and
/// aggregate storage belong to the performance-session composition.
public struct ArmPerformanceSampleEvidence: Equatable, Sendable {
  public let counterIndex: UInt8
  public let event: ArmPerformanceCounterEvent
  public let sampleOrdinal: UInt64
  public let callChain: ArmFramePointerCallChain
  /// Guarded-control-stack corroboration when the interrupted machine has
  /// FEAT_GCS state to sample. Nil means the composition did not prove a
  /// guarded stack for this context; it is not evidence that the chain was
  /// empty or complete.
  public let guardedControlCallChain: ArmGuardedControlCallChain?

  @_semantics("tarwin.context.any")
  public init(
    counterIndex: UInt8,
    event: ArmPerformanceCounterEvent,
    sampleOrdinal: UInt64,
    callChain: ArmFramePointerCallChain,
    guardedControlCallChain: ArmGuardedControlCallChain? = nil
  ) {
    self.counterIndex = counterIndex
    self.event = event
    self.sampleOrdinal = sampleOrdinal
    self.callChain = callChain
    self.guardedControlCallChain = guardedControlCallChain
  }
}
