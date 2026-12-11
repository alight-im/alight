/// The rv64 architecture half of §28.3 performance-sample call chains.
///
/// Tarwin samples two independent kinds of return-edge evidence. The ordinary
/// frame-pointer chain is architecture software convention: on rv64 a nonzero
/// frame pointer names the caller's frame base, the previous frame pointer is
/// at `fp - 16` and the return address at `fp - 8`. The Zicfiss shadow stack
/// is hardware return-edge evidence: `ssp` names the newest stored return
/// address and older entries follow at successively higher words until the
/// top of the shadow extent.
///
/// This file validates the geometry of both chains; it deliberately does not
/// dereference the interrupted thread's memory. The composition supplies the
/// word reader because the correct reader depends on the sampling context:
/// current-hart kernel memory can often be read directly, user memory needs
/// the copy-fault path, and a stopped remote hart may need translation. A
/// malformed chain ends the capture rather than manufacturing callers.

/// Whether a call chain belongs to user or kernel execution. The answer
/// selects both the canonical half that frame and shadow memory may occupy
/// and the canonical half that every return PC may name.
public enum RvCallChainPrivilege: UInt8, Equatable, Sendable {
  case user = 0
  case kernel = 1

  @_semantics("tarwin.context.any")
  func validAddress(_ address: UInt64, sv57: Bool) -> Bool {
    self == .user
      ? rvCanonicalUserAddress(address, sv57: sv57)
      : rvCanonicalKernelAddress(address, sv57: sv57)
  }
}

/// The interrupted instruction and return-edge state of one rv64 trap frame,
/// reduced to exactly the facts a performance sample needs.
///
/// `s0` is the architectural frame-pointer register. It may be zero when the
/// interrupted image does not use frame pointers; the shadow-stack pointer
/// remains independent hardware evidence. The entry assembly captures the
/// user SSP in a user frame and, for a kernel frame, captures the live
/// supervisor SSP before dispatcher calls can add return edges of their own.
public struct RvPerformanceSampleContext: Equatable, Sendable {
  public let privilege: RvCallChainPrivilege
  /// Interrupted instruction address, the leading PC of a non-statistical
  /// counter sample.
  public let interruptedPC: UInt64
  /// Interrupted frame pointer, or zero when no frame chain exists.
  public let framePointer: UInt64
  /// Interrupted context's SSP. This is the newest occupied shadow word, or
  /// the top of its shadow extent when empty.
  public let shadowStackPointer: UInt64
  /// Translation mode the architectural evidence was validated for.
  public let sv57: Bool

  /// Extract and validate architectural evidence from `frame`. User evidence
  /// must stay in the user canonical half and kernel evidence in the kernel
  /// canonical half. A zero frame pointer is the documented absence of frame
  /// evidence; every nonzero one must have the 16-byte alignment rv64's stack
  /// discipline gives frame bases. A user frame reads its captured user SSP
  /// and a kernel frame its captured kernel SSP.
  @_semantics("tarwin.context.any")
  public init?(frame: borrowing Rv64TrapFrame, sv57: Bool = false) {
    let pc = frame.loadWord(Rv64TrapLayout.sepc)
    let fp = frame.loadWord(Rv64TrapLayout.s0)
    let chainPrivilege: RvCallChainPrivilege
    let ssp: UInt64
    if frame.isUser {
      guard pc & 1 == 0, rvCanonicalUserAddress(pc, sv57: sv57),
        fp == 0 || (fp & 15 == 0 && rvCanonicalUserAddress(fp, sv57: sv57)),
        let capturedSSP = frame.userShadowStackPointer,
        capturedSSP != 0, capturedSSP & 7 == 0,
        rvCanonicalUserAddress(capturedSSP, sv57: sv57)
      else { return nil }
      chainPrivilege = .user
      ssp = capturedSSP
    } else {
      guard pc & 1 == 0, rvCanonicalKernelAddress(pc, sv57: sv57),
        fp == 0 || (fp & 15 == 0 && rvCanonicalKernelAddress(fp, sv57: sv57)),
        let kernelSSP = frame.kernelShadowStackPointer,
        kernelSSP != 0, kernelSSP & 7 == 0,
        rvCanonicalKernelAddress(kernelSSP, sv57: sv57)
      else { return nil }
      chainPrivilege = .kernel
      ssp = kernelSSP
    }
    privilege = chainPrivilege
    shadowStackPointer = ssp
    interruptedPC = pc
    framePointer = fp
    self.sv57 = sv57
  }

  /// Validate the memory extents of both chain shapes around this interrupted
  /// context. Composition supplies extents because it owns stack allocation,
  /// translation and thread identity; this operation adds the architectural
  /// containment proof and never dereferences either stack.
  @_semantics("tarwin.context.any")
  public func chainCapture(
    ordinaryStack: Range<UInt64>, shadowStack: Range<UInt64>
  ) -> RvCallChainCapture? {
    guard let frames = RvFramePointerCapture(
      stack: ordinaryStack, privilege: privilege, sv57: sv57),
      frames.validStart(framePointer),
      let shadow = RvShadowStackCapture(
        shadow: shadowStack, pointer: shadowStackPointer, privilege: privilege, sv57: sv57)
    else { return nil }
    return RvCallChainCapture(framePointer: frames, shadowStack: shadow)
  }
}

/// A validated stack extent used for one frame-pointer capture.
///
/// rv64 ordinary stacks grow downward. Consequently a caller frame pointer
/// must be strictly above its callee's frame pointer. The range is half-open,
/// page-aligned only if the owner happens to supply pages; alignment of the
/// range itself is not part of the architectural stack discipline. What is
/// architectural is the 16-byte alignment of every frame base and the exact
/// containment of the two-word frame record.
public struct RvFramePointerCapture: Equatable, Sendable {
  /// Half-open byte extent of the ordinary stack being walked.
  public let stack: Range<UInt64>
  public let privilege: RvCallChainPrivilege
  public let sv57: Bool

  @_semantics("tarwin.context.any")
  public init?(stack: Range<UInt64>, privilege: RvCallChainPrivilege, sv57: Bool = false) {
    guard !stack.isEmpty, privilege.validAddress(stack.lowerBound, sv57: sv57),
      privilege.validAddress(stack.upperBound - 1, sv57: sv57)
    else { return nil }
    self.stack = stack
    self.privilege = privilege
    self.sv57 = sv57
  }

  /// The byte range `[fp - 16, fp)` when it lies entirely in the validated
  /// stack. A frame pointer below sixteen bytes above the stack base cannot
  /// name a complete rv64 frame record.
  @_semantics("tarwin.context.any")
  private func frameRecordRange(_ frame: UInt64) -> Range<UInt64>? {
    guard frame & 15 == 0, frame >= 16, privilege.validAddress(frame, sv57: sv57)
    else { return nil }
    let base = frame - 16
    guard base >= stack.lowerBound, frame <= stack.upperBound else { return nil }
    return base..<frame
  }

  /// Validate the first frame pointer supplied by the composition. A zero
  /// frame is the architectural empty-chain terminal, not malformed evidence.
  @_semantics("tarwin.context.any")
  public func validStart(_ frame: UInt64) -> Bool {
    frame == 0 || frameRecordRange(frame) != nil
  }

  /// Decode one frame step from the two architectural words.
  ///
  /// `read` must return nil when either word cannot be read exactly. The
  /// result is nil at a clean terminal frame or at malformed evidence; both
  /// stop the chain. A valid step's next frame is strictly above the current
  /// frame, which gives termination in a bounded stack even before the sample
  /// writer's fixed chain cap. A zero next frame is the terminal frame and is
  /// returned with this frame's return PC; the writer then ends naturally on
  /// the next iteration.
  @_semantics("tarwin.context.any")
  public func step(
    _ frame: UInt64, read: (UInt64) -> UInt64?
  ) -> (next: UInt64, pc: UInt64)? {
    guard let record = frameRecordRange(frame),
      let previous = read(record.lowerBound),
      let returnPC = read(record.lowerBound + 8)
    else { return nil }
    guard returnPC != 0, returnPC & 1 == 0,
      privilege.validAddress(returnPC, sv57: sv57)
    else { return nil }
    if previous == 0 { return (0, returnPC) }
    guard previous > frame, previous & 15 == 0,
      frameRecordRange(previous) != nil
    else { return nil }
    return (previous, returnPC)
  }
}

/// A validated Zicfiss shadow-stack extent used for one capture.
///
/// The hardware stack grows downward like the ordinary stack: `ssp` is the
/// newest occupied word and older return addresses are above it. `ssp == top`
/// means the shadow stack is empty. Because `writePerformanceSample` indexes
/// this chain, every indexed read remains constant-time; there is no scan or
/// allocation in the capture operation.
public struct RvShadowStackCapture: Equatable, Sendable {
  /// Half-open byte extent of the shadow-stack mapping.
  public let shadow: Range<UInt64>
  /// The interrupted context's architectural SSP.
  public let pointer: UInt64
  public let privilege: RvCallChainPrivilege
  public let sv57: Bool

  @_semantics("tarwin.context.any")
  public init?(
    shadow: Range<UInt64>, pointer: UInt64, privilege: RvCallChainPrivilege,
    sv57: Bool = false
  ) {
    guard !shadow.isEmpty, shadow.lowerBound < shadow.upperBound,
      shadow.lowerBound & 7 == 0, shadow.upperBound & 7 == 0,
      privilege.validAddress(shadow.lowerBound, sv57: sv57),
      privilege.validAddress(shadow.upperBound - 1, sv57: sv57),
      pointer & 7 == 0, pointer >= shadow.lowerBound,
      pointer <= shadow.upperBound
    else { return nil }
    self.shadow = shadow
    self.pointer = pointer
    self.privilege = privilege
    self.sv57 = sv57
  }

  /// The address of the zero-based return-PC slot from the newest entry, or
  /// nil when the index passes the top of the shadow extent. Index zero is
  /// the interrupted context's newest return edge.
  @_semantics("tarwin.context.any")
  public func slotAddress(_ index: UInt64) -> UInt64? {
    guard index <= UInt64.max / 8 else { return nil }
    let displacement = index * 8
    guard pointer <= UInt64.max - displacement else { return nil }
    let address = pointer + displacement
    guard address < shadow.upperBound else { return nil }
    return address
  }

  /// Read and validate the return PC at `index`, or nil at the end of the
  /// stack or at malformed evidence. Zicfiss entries are instruction
  /// addresses, so they are nonzero and at least two-byte aligned; privilege
  /// validation keeps a user sample from claiming kernel text and a kernel
  /// sample from escaping into user text.
  @_semantics("tarwin.context.any")
  public func pc(_ index: UInt64, read: (UInt64) -> UInt64?) -> UInt64? {
    guard let address = slotAddress(index), let value = read(address),
      value != 0, value & 1 == 0, privilege.validAddress(value, sv57: sv57)
    else { return nil }
    return value
  }
}

/// Both architectural chain shapes of one interrupted rv64 context.
///
/// Frame pointers are optional software evidence even in a kernel compiled
/// with them; shadow-stack evidence is mandatory where Zicfiss is active but
/// can be empty at the outermost frame. The writer decides which backend a
/// sample advertises. This value only proves the memory geometry once so the
/// hot sampling path repeats no range or canonical-half validation.
public struct RvCallChainCapture: Equatable, Sendable {
  public let framePointer: RvFramePointerCapture?
  public let shadowStack: RvShadowStackCapture?

  @_semantics("tarwin.context.any")
  public init(
    framePointer: RvFramePointerCapture? = nil,
    shadowStack: RvShadowStackCapture? = nil
  ) {
    self.framePointer = framePointer
    self.shadowStack = shadowStack
  }

  /// One frame-chain step, or nil when this capture has no validated ordinary
  /// stack or the chain has ended.
  @_semantics("tarwin.context.any")
  public func frameStep(
    _ frame: UInt64, read: (UInt64) -> UInt64?
  ) -> (next: UInt64, pc: UInt64)? {
    framePointer?.step(frame, read: read)
  }

  /// One shadow-chain return PC, or nil when this capture has no validated
  /// shadow stack or the chain has ended.
  @_semantics("tarwin.context.any")
  public func shadowPC(_ index: UInt64, read: (UInt64) -> UInt64?) -> UInt64? {
    shadowStack?.pc(index, read: read)
  }
}

// MARK: - Fixed-depth interrupt-time capture

/// Recoverable word access used by fixed-depth rv64 chain walkers. The
/// implementation owns translation, copy-fault recovery and memory ownership;
/// it returns nil rather than inventing a word when any of those proofs is
/// absent. The walker validates every returned word before publishing it.
public protocol RvCallChainMemory {
  @_semantics("tarwin.context.any")
  mutating func readWord(at address: UInt64) -> UInt64?
}

/// Why a bounded rv64 chain walk ended. `capacityReached` is not corruption:
/// the returned prefix is exact as far as the configured depth allowed. Every
/// other non-complete outcome stopped before the malformed or unreadable
/// element, which is not included in the chain.
public enum RvCallChainTermination: UInt8, Equatable, Sendable {
  case completed = 0
  case capacityReached = 1
  case invalidSeed = 2
  case invalidFramePointer = 3
  case invalidReturnAddress = 4
  case invalidShadowStack = 5
  case unreadableMemory = 6
}

/// Detailed result of decoding one rv64 frame-pointer step. The existing
/// incremental `step` API intentionally collapses every failure to nil for
/// iterator composition; interrupt-time capture needs the exact reason so a
/// partial chain remains diagnosable evidence rather than silent truncation.
public enum RvFramePointerDetailedStep: Equatable, Sendable {
  case step(next: UInt64, pc: UInt64)
  case invalidFramePointer
  case invalidReturnAddress
  case unreadableMemory
}

extension RvFramePointerCapture {
  /// Decode one frame step through the caller's recoverable memory authority,
  /// preserving the failure classification. Validation is exactly the
  /// incremental walker's architectural rule: the current frame record must
  /// be contained and sixteen-byte aligned, its return PC must be nonzero,
  /// even and in the chain's canonical half, and a nonzero caller frame must
  /// move strictly upward in the downward-growing stack.
  @_semantics("tarwin.context.any")
  public func detailedStep<M: RvCallChainMemory>(
    _ frame: UInt64, memory: inout M
  ) -> RvFramePointerDetailedStep {
    guard let record = frameRecordRange(frame) else { return .invalidFramePointer }
    guard let previous = memory.readWord(at: record.lowerBound),
      let returnPC = memory.readWord(at: record.lowerBound + 8)
    else { return .unreadableMemory }
    guard returnPC != 0, returnPC & 1 == 0,
      privilege.validAddress(returnPC, sv57: sv57)
    else { return .invalidReturnAddress }
    if previous == 0 { return .step(next: 0, pc: returnPC) }
    guard previous > frame, previous & 15 == 0,
      frameRecordRange(previous) != nil
    else { return .invalidFramePointer }
    return .step(next: previous, pc: returnPC)
  }
}

/// A fixed-depth rv64 frame-pointer call chain. Element zero is the sampled
/// instruction pointer and later elements are caller return PCs. The fixed
/// storage is architectural evidence capture for interrupt context, not a
/// dynamically sized profile buffer.
public struct RvFramePointerCallChain: Equatable, Sendable {
  public static let maximumDepth = 32

  private var addresses = InlineArray<32, UInt64>(repeating: 0)
  public private(set) var count: UInt8 = 0
  public private(set) var termination: RvCallChainTermination = .completed

  @_semantics("tarwin.context.any")
  public init() {}

  /// Semantic equality over termination and live entries only. Unwritten
  /// fixed storage is not evidence.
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
  mutating func terminate(_ reason: RvCallChainTermination) {
    termination = reason
  }
}

/// Bounded frame-pointer capture configuration for one rv64 ordinary stack.
/// The stack extent and privilege are composition evidence; this type adds
/// architectural geometry and keeps every interrupt-time walk bounded.
public struct RvFramePointerCallChainWalker: Equatable, Sendable {
  public let capture: RvFramePointerCapture
  public let depth: UInt8

  @_semantics("tarwin.context.any")
  public init?(
    stack: Range<UInt64>, privilege: RvCallChainPrivilege, depth: UInt8,
    sv57: Bool = false
  ) {
    guard depth > 0, depth <= RvFramePointerCallChain.maximumDepth,
      let capture = RvFramePointerCapture(stack: stack, privilege: privilege, sv57: sv57)
    else { return nil }
    self.capture = capture
    self.depth = depth
  }

  /// Capture the interrupted PC and the caller chain rooted at
  /// `framePointer`. A zero frame pointer is the ABI's empty-chain root. The
  /// depth counts the sampled PC as element zero, matching the performance
  /// record's chain shape.
  @_semantics("tarwin.context.any")
  public func captureChain<M: RvCallChainMemory>(
    interruptedPC: UInt64,
    framePointer: UInt64,
    memory: inout M
  ) -> RvFramePointerCallChain {
    var chain = RvFramePointerCallChain()
    guard interruptedPC != 0, interruptedPC & 1 == 0,
      capture.privilege.validAddress(interruptedPC, sv57: capture.sv57)
    else {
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
      switch capture.detailedStep(current, memory: &memory) {
      case .step(let next, let pc):
        guard chain.append(pc) else {
          chain.terminate(.capacityReached)
          return chain
        }
        current = next
      case .invalidFramePointer:
        chain.terminate(.invalidFramePointer)
        return chain
      case .invalidReturnAddress:
        chain.terminate(.invalidReturnAddress)
        return chain
      case .unreadableMemory:
        chain.terminate(.unreadableMemory)
        return chain
      }
    }
    chain.terminate(.completed)
    return chain
  }
}

extension Rv64TrapFrame {
  /// Capture the interrupted frame-pointer chain after binding the frame's
  /// own privilege, program counter, s0 and translation mode together. Nil
  /// means the frame evidence or walker configuration is malformed. A zero s0
  /// is not nil: it is the ABI empty-chain root and produces a complete
  /// seed-only chain.
  @_semantics("tarwin.context.any")
  public func captureFramePointerCallChain<M: RvCallChainMemory>(
    walker: RvFramePointerCallChainWalker,
    memory: inout M
  ) -> RvFramePointerCallChain? {
    let framePrivilege: RvCallChainPrivilege = isUser ? .user : .kernel
    guard walker.capture.privilege == framePrivilege else { return nil }
    let pc = loadWord(Rv64TrapLayout.sepc)
    let fp = loadWord(Rv64TrapLayout.s0)
    guard pc != 0, pc & 1 == 0,
      framePrivilege.validAddress(pc, sv57: walker.capture.sv57),
      fp == 0 || (fp & 15 == 0 && framePrivilege.validAddress(fp, sv57: walker.capture.sv57))
    else { return nil }
    return walker.captureChain(interruptedPC: pc, framePointer: fp, memory: &memory)
  }
}

/// A fixed-depth rv64 Zicfiss shadow-stack return chain. Element zero is the
/// newest return PC. Unlike the frame chain it has no sampled-instruction
/// seed because the interrupted PC is not a shadow-stack entry. The 128-entry
/// bound is the architecture-neutral sample record's per-chain capacity.
public struct RvShadowCallChain: Equatable, Sendable {
  public static let maximumDepth = 128

  private var addresses = InlineArray<128, UInt64>(repeating: 0)
  public private(set) var count: UInt8 = 0
  public private(set) var termination: RvCallChainTermination = .completed

  @_semantics("tarwin.context.any")
  public init() {}

  /// Semantic equality over termination and live entries only.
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
  mutating func terminate(_ reason: RvCallChainTermination) {
    termination = reason
  }
}

/// Bounded Zicfiss shadow-chain capture configuration. The shadow extent is
/// composition-owned memory evidence; the interrupted SSP is supplied at
/// capture time so a sampler cannot accidentally attribute its own shadow
/// stack to the interrupted context.
public struct RvShadowCallChainWalker: Equatable, Sendable {
  public let shadow: Range<UInt64>
  public let privilege: RvCallChainPrivilege
  public let sv57: Bool
  public let depth: UInt8

  @_semantics("tarwin.context.any")
  public init?(
    shadow: Range<UInt64>, privilege: RvCallChainPrivilege, depth: UInt8,
    sv57: Bool = false
  ) {
    guard depth > 0, depth <= RvShadowCallChain.maximumDepth,
      !shadow.isEmpty, shadow.lowerBound < shadow.upperBound,
      shadow.lowerBound & 7 == 0, shadow.upperBound & 7 == 0,
      privilege.validAddress(shadow.lowerBound, sv57: sv57),
      privilege.validAddress(shadow.upperBound - 1, sv57: sv57)
    else { return nil }
    self.shadow = shadow
    self.privilege = privilege
    self.sv57 = sv57
    self.depth = depth
  }

  /// Capture the active shadow-chain window rooted at
  /// `shadowStackPointer`. Every published entry is a nonzero even PC in the
  /// chain's canonical half. Unreadable or malformed memory terminates the
  /// chain without discarding entries already proved.
  @_semantics("tarwin.context.any")
  public func captureChain<M: RvCallChainMemory>(
    shadowStackPointer: UInt64,
    memory: inout M
  ) -> RvShadowCallChain {
    var chain = RvShadowCallChain()
    guard let geometry = RvShadowStackCapture(
      shadow: shadow, pointer: shadowStackPointer, privilege: privilege, sv57: sv57)
    else {
      chain.terminate(.invalidShadowStack)
      return chain
    }

    var index: UInt64 = 0
    while let address = geometry.slotAddress(index) {
      guard chain.count < depth else {
        chain.terminate(.capacityReached)
        return chain
      }
      guard let pc = memory.readWord(at: address) else {
        chain.terminate(.unreadableMemory)
        return chain
      }
      guard pc != 0, pc & 1 == 0, privilege.validAddress(pc, sv57: sv57) else {
        chain.terminate(.invalidReturnAddress)
        return chain
      }
      guard chain.append(pc) else {
        chain.terminate(.capacityReached)
        return chain
      }
      index += 1
    }
    chain.terminate(.completed)
    return chain
  }
}

extension Rv64TrapFrame {
  /// Capture the interrupted context's shadow-stack chain, or nil when the
  /// frame carries no architectural SSP for the walker's privilege. Kernel
  /// capture uses the kernel SSP recorded at trap delivery rather than the
  /// sampler's live SSP; user capture uses userSSP.
  @_semantics("tarwin.context.any")
  public func captureShadowCallChain<M: RvCallChainMemory>(
    walker: RvShadowCallChainWalker,
    memory: inout M
  ) -> RvShadowCallChain? {
    let framePrivilege: RvCallChainPrivilege = isUser ? .user : .kernel
    guard walker.privilege == framePrivilege else { return nil }
    let pointer: UInt64?
    if isUser {
      pointer = userShadowStackPointer
    } else {
      pointer = kernelShadowStackPointer
    }
    guard let ssp = pointer, ssp != 0, ssp & 7 == 0,
      framePrivilege.validAddress(ssp, sv57: walker.sv57)
    else { return nil }
    return walker.captureChain(shadowStackPointer: ssp, memory: &memory)
  }
}

/// Exact evidence a sampling rv64 performance session can hand to its owner
/// after proving counter ownership. Process identity, timestamp policy,
/// profile-record serialization and aggregate storage remain composition
/// responsibilities above the architecture port.
public struct RvPerformanceSampleEvidence: Equatable, Sendable {
  /// Architectural hpmcounter number, also the bit number in scountovf.
  public let hpmIndex: UInt8
  public let event: Rv64PerformanceEvent
  public let privilege: Rv64PerformancePrivilege
  /// One-based-in-practice ordinal of the newest completed sample period in
  /// the owning counter. Delayed interrupt service can account for several
  /// periods, but one overflow interrupt still produces this one interrupted
  /// context sample.
  public let sampleOrdinal: UInt64
  public let frameCallChain: RvFramePointerCallChain
  /// Shadow-stack corroboration when the composition proved the interrupted
  /// context's shadow extent. Nil is absence of authority or applicability,
  /// never evidence of an empty or complete chain.
  public let shadowCallChain: RvShadowCallChain?

  @_semantics("tarwin.context.any")
  public init(
    hpmIndex: UInt8,
    event: Rv64PerformanceEvent,
    privilege: Rv64PerformancePrivilege,
    sampleOrdinal: UInt64,
    frameCallChain: RvFramePointerCallChain,
    shadowCallChain: RvShadowCallChain? = nil
  ) {
    self.hpmIndex = hpmIndex
    self.event = event
    self.privilege = privilege
    self.sampleOrdinal = sampleOrdinal
    self.frameCallChain = frameCallChain
    self.shadowCallChain = shadowCallChain
  }
}
