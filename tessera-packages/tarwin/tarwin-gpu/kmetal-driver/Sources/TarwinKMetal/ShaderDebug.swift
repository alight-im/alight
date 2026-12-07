/// Trusted debug hardware facts of one adapter in one device epoch. These
/// are family facts, never client claims. `stateWords` is the number of
/// family-defined debug state words the device exposes for one program; a
/// state word is a debug-register ordinal, never a GPU memory address.
/// `breakpointsPerProgram` is the exact number of hardware breakpoint slots
/// available to one program session, and `instructionAlignment` the byte
/// alignment of one instruction boundary in this family's verified program
/// encoding.
public struct KMetalShaderDebugFacts: Equatable {
  public let adapter: UInt64
  public let stateWords: UInt64
  public let breakpointsPerProgram: Int
  public let instructionAlignment: UInt64

  public init?(
    adapter: UInt64, stateWords: UInt64, breakpointsPerProgram: Int,
    instructionAlignment: UInt64
  ) {
    guard adapter != 0, stateWords != 0,
      breakpointsPerProgram > 0, breakpointsPerProgram <= 256,
      instructionAlignment != 0, instructionAlignment & (instructionAlignment - 1) == 0
    else { return nil }
    self.adapter = adapter
    self.stateWords = stateWords
    self.breakpointsPerProgram = breakpointsPerProgram
    self.instructionAlignment = instructionAlignment
  }
}

/// The family backend's access to shader-debug hardware for one adapter
/// (Tarwin.md section 22.10 rule 4).
///
/// This protocol deliberately has no GPU-memory read or write operation.
/// Debug state is family-defined state of one exact verified program, and a
/// breakpoint is an instruction offset inside that program's frozen bytes.
/// A backend must not widen either operation into access to arbitrary device
/// memory, another program or another client's payload. `detach` must leave
/// no breakpoint, watchpoint, halted execution or debug mode owned by the
/// session; false means there is no positive evidence of that, so the table
/// keeps the slot closed but occupied and retries rather than risking reuse.
public protocol KMetalShaderDebugDevice: ~Copyable {
  /// Attach debugging for one exact program description. The description is
  /// the program table's frozen verified identity and memory extent. False
  /// attaches nothing.
  mutating func attachShaderDebugger(program: KMetalProgramDescription) -> Bool
  /// Detach every debug control of this exact program session. False means
  /// the backend cannot prove the controls are gone.
  mutating func detachShaderDebugger(program: KMetalProgramDescription) -> Bool
  /// Install or remove a breakpoint at an already validated instruction
  /// offset of the exact frozen program. False changes nothing the backend
  /// can prove.
  mutating func setShaderBreakpoint(
    program: KMetalProgramDescription, offset: UInt64, enabled: Bool
  ) -> Bool
  /// Read one family-defined debug state word of the exact program. `index`
  /// is an ordinal in the trusted debug-state interface, never an address.
  mutating func readShaderDebugWord(
    program: KMetalProgramDescription, index: UInt64
  ) -> UInt64?
}

/// A driver reference to one shader-debug session. It names a slot and a
/// generation of one table; it is an object-local ticket, not a capability
/// independent of the authority check made on every operation.
public struct KMetalShaderDebugSession: Equatable {
  internal let raw: UInt64
}

/// Caller-owned storage of one shader-debug session.
public struct KMetalShaderDebugSessionSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  /// The device positively has this session's debug controls.
  internal var attached = false
  /// A close or epoch end asked the device to detach and has not received
  /// positive evidence. The slot is closed to operations but cannot be
  /// reused while this is uncertain.
  internal var detachOutstanding = false
  internal var inspector: UInt64 = 0
  internal var context: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var programRaw: UInt64 = 0
  internal var program: KMetalProgramDescription?
  internal var breakpointCount = 0

  public init() {}
}

/// Caller-owned storage of one hardware breakpoint inside a session. The
/// table partitions this storage equally across sessions, so breakpoint
/// capacity is fixed per program and independent of other clients.
public struct KMetalShaderBreakpointSlot {
  internal var occupied = false
  internal var offset: UInt64 = 0

  public init() {}
}

/// Shader debugging for verified KMetal device programs (Tarwin.md section
/// 22.10 rule 4).
///
/// The rule admits debugging only at the intersection of three exact proofs:
/// the program was built with debug information, the program resolves in a
/// live context of this adapter and epoch, and the driver supplies current
/// inspection authority for the requesting process or tool. The authority is
/// a proof bit because the GPU operation entitlements name no shader-debug
/// class; the driver answers it from the kernel or security-service query on
/// every operation, never from a value captured in client memory.
///
/// Debugging is program-scoped, not memory access. A session copies the
/// program table's validated description once, holds one program use for the
/// session's life so closing the client reference cannot reuse the frozen
/// bytes, and exposes only ordinal debug state words and instruction-offset
/// breakpoints through the family backend. There is intentionally no method
/// that takes or returns a GPU address, buffer range or arbitrary byte count:
/// release system builds must not acquire an arbitrary GPU memory readback
/// interface merely because debugging exists.
///
/// At most one session attaches to one program generation. At most the
/// trusted hardware number of breakpoints exists in one session. Reset,
/// device loss or process death ends the context epoch; the owner then calls
/// `contextEnded`, which detaches every affected session. If detaching is
/// not positively proven the slot remains occupied but inactive, so a later
/// session cannot inherit uncertain breakpoints or halted device state.
///
/// All storage is caller-owned and fixed. Session lookup is a direct index
/// plus generation, and the at-most-one-session rule is a direct lookup in
/// the fixed program-to-session map, so opening never scans other clients'
/// sessions. Breakpoint lookup scans only that session's trusted hardware
/// breakpoint slots. No operation allocates or walks retired client history.
private let kMetalShaderDebugIndexBits: UInt64 = 20
private let kMetalShaderDebugIndexMask: UInt64 = (1 << 20) - 1
private let kMetalShaderDebugMaximumGeneration: UInt64 = (1 << 44) - 1

public struct KMetalShaderDebugTable<Device: KMetalShaderDebugDevice & ~Copyable>: ~Copyable {

  public let facts: KMetalShaderDebugFacts
  private let slots: UnsafeMutableBufferPointer<KMetalShaderDebugSessionSlot>
  private let breakpoints: UnsafeMutableBufferPointer<KMetalShaderBreakpointSlot>
  /// Program-table slot index to session slot index, or -1. This fixed map
  /// makes the at-most-one-session rule a direct lookup without restricting
  /// scarce hardware sessions to low-numbered program slots.
  private let programSessions: UnsafeMutableBufferPointer<Int32>
  private var device: Device
  private var freeHead: Int32 = -1
  /// Occupied sessions, including closed sessions whose detach evidence is
  /// still outstanding.
  public private(set) var count = 0

  /// Construct a debug table over pristine fixed storage. `breakpoints` must
  /// contain exactly `facts.breakpointsPerProgram` slots for every session
  /// slot. `programSessions` is fixed scratch storage with one element for
  /// every slot of the program table it serves; the table initializes it to
  /// empty and uses it only to map a program slot to its at-most-one session.
  /// The table exists only for an adapter whose family offers a
  /// program-scoped debug interface; an adapter without one simply has no
  /// table rather than an emulation with weaker isolation.
  public init?(
    facts: KMetalShaderDebugFacts,
    sessions: UnsafeMutableBufferPointer<KMetalShaderDebugSessionSlot>,
    breakpoints: UnsafeMutableBufferPointer<KMetalShaderBreakpointSlot>,
    programSessions: UnsafeMutableBufferPointer<Int32>,
    device: consuming Device
  ) {
    guard !sessions.isEmpty, sessions.count <= 1 << 20,
      !programSessions.isEmpty, programSessions.count <= 1 << 20,
      breakpoints.count == sessions.count * facts.breakpointsPerProgram
    else { return nil }
    for index in sessions.indices
    where sessions[index].live || sessions[index].generation != 0
      || sessions[index].program != nil || sessions[index].attached
    {
      return nil
    }
    for index in breakpoints.indices where breakpoints[index].occupied { return nil }
    for index in sessions.indices {
      sessions[index].generation = 1
      sessions[index].nextFree = index + 1 == sessions.count ? -1 : Int32(index + 1)
    }
    for index in programSessions.indices { programSessions[index] = -1 }
    self.facts = facts
    self.slots = sessions
    self.breakpoints = breakpoints
    self.programSessions = programSessions
    self.device = device
    freeHead = 0
  }

  private func held(_ raw: UInt64) -> Int? {
    let index = Int(raw & kMetalShaderDebugIndexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == raw >> kMetalShaderDebugIndexBits
    else { return nil }
    return index
  }

  private func usable(
    _ session: KMetalShaderDebugSession, context: borrowing KMetalContext,
    inspector: UInt64, inspectionAuthority: Bool
  ) -> Int? {
    guard inspectionAuthority, inspector != 0, context.acceptsWork,
      context.adapter == facts.adapter, let index = held(session.raw),
      slots[index].attached, !slots[index].detachOutstanding,
      slots[index].context == context.id, slots[index].epoch == context.epoch,
      slots[index].inspector == inspector
    else { return nil }
    return index
  }

  private func breakpointPosition(_ session: Int, _ breakpoint: Int) -> Int {
    session * facts.breakpointsPerProgram + breakpoint
  }

  /// Open one program-scoped debug session. `inspector` is the authenticated
  /// process or tool identity; it need not equal the target context's
  /// process because an entitled tool may inspect another process.
  /// `inspectionAuthority` must be the driver's current kernel/security
  /// proof for that inspector, not a creation-time or client-supplied claim.
  /// nil when the program is not live in this context, lacks debug
  /// information, already has a session, the hardware sessions are full or the
  /// device refuses attachment. A refusal publishes no debug control.
  public mutating func open(
    program programTicket: KMetalProgram,
    context: borrowing KMetalContext,
    programs: inout KMetalProgramTable,
    inspector: UInt64,
    inspectionAuthority: Bool
  ) -> KMetalShaderDebugSession? {
    guard inspectionAuthority, inspector != 0, context.acceptsWork,
      context.adapter == facts.adapter,
      let description = programs.resolve(programTicket, context: context),
      description.debugInformation
    else { return nil }
    let programIndex = Int(programTicket.raw & kMetalShaderDebugIndexMask)
    guard programIndex < programSessions.count, programSessions[programIndex] < 0,
      freeHead >= 0
    else { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < kMetalShaderDebugMaximumGeneration,
      programs.beginUse(programTicket, context: context)
    else { return nil }
    guard device.attachShaderDebugger(program: description) else {
      programs.endUse(programTicket)
      return nil
    }
    freeHead = slots[index].nextFree
    programSessions[programIndex] = Int32(index)
    slots[index].live = true
    slots[index].attached = true
    slots[index].detachOutstanding = false
    slots[index].inspector = inspector
    slots[index].context = context.id
    slots[index].epoch = context.epoch
    slots[index].programRaw = programTicket.raw
    slots[index].program = description
    slots[index].breakpointCount = 0
    count += 1
    return KMetalShaderDebugSession(
      raw: slots[index].generation << kMetalShaderDebugIndexBits | UInt64(index))
  }

  /// Read one family-defined debug state word of the session's exact
  /// program. `index` is an ordinal, never an address. The current inspection
  /// authority is required for every read, so a tightened job ceiling or a
  /// revoked tool grant cannot continue to use a copied ticket. nil when the
  /// session, context, authority or ordinal is not exact, or the device does
  /// not answer.
  public mutating func readState(
    _ session: KMetalShaderDebugSession, index: UInt64,
    context: borrowing KMetalContext, inspector: UInt64, inspectionAuthority: Bool
  ) -> UInt64? {
    guard index < facts.stateWords,
      let slot = usable(
        session, context: context, inspector: inspector,
        inspectionAuthority: inspectionAuthority),
      let program = slots[slot].program
    else { return nil }
    return device.readShaderDebugWord(program: program, index: index)
  }

  /// Install a breakpoint at one instruction offset inside the frozen
  /// verified program bytes. The offset is not memory evidence and cannot
  /// leave the program extent; it must be naturally aligned to the family's
  /// instruction boundary. false when authority, session or offset is not
  /// exact, the breakpoint already exists, the hardware slots are full or
  /// the device refuses installation.
  public mutating func setBreakpoint(
    _ session: KMetalShaderDebugSession, offset: UInt64,
    context: borrowing KMetalContext, inspector: UInt64, inspectionAuthority: Bool
  ) -> Bool {
    guard let slot = usable(
      session, context: context, inspector: inspector,
      inspectionAuthority: inspectionAuthority),
      let program = slots[slot].program,
      offset < program.bytes, offset & (facts.instructionAlignment - 1) == 0,
      slots[slot].breakpointCount < facts.breakpointsPerProgram
    else { return false }
    let base = breakpointPosition(slot, 0)
    var free = -1
    for breakpoint in 0..<facts.breakpointsPerProgram {
      let position = base + breakpoint
      if breakpoints[position].occupied {
        if breakpoints[position].offset == offset { return false }
      } else if free < 0 {
        free = position
      }
    }
    guard free >= 0,
      device.setShaderBreakpoint(program: program, offset: offset, enabled: true)
    else { return false }
    breakpoints[free].occupied = true
    breakpoints[free].offset = offset
    slots[slot].breakpointCount += 1
    return true
  }

  /// Remove the exact breakpoint previously installed at `offset`. false
  /// when no such live breakpoint exists or the device cannot prove removal;
  /// in the latter case the breakpoint record remains live, so uncertainty
  /// is never rewritten as removal.
  public mutating func clearBreakpoint(
    _ session: KMetalShaderDebugSession, offset: UInt64,
    context: borrowing KMetalContext, inspector: UInt64, inspectionAuthority: Bool
  ) -> Bool {
    guard let slot = usable(
      session, context: context, inspector: inspector,
      inspectionAuthority: inspectionAuthority),
      let program = slots[slot].program
    else { return false }
    let base = breakpointPosition(slot, 0)
    for breakpoint in 0..<facts.breakpointsPerProgram {
      let position = base + breakpoint
      guard breakpoints[position].occupied, breakpoints[position].offset == offset
      else { continue }
      guard device.setShaderBreakpoint(program: program, offset: offset, enabled: false)
      else { return false }
      breakpoints[position].occupied = false
      breakpoints[position].offset = 0
      slots[slot].breakpointCount -= 1
      return true
    }
    return false
  }

  /// Whether the exact breakpoint is currently recorded for this session.
  public func hasBreakpoint(
    _ session: KMetalShaderDebugSession, offset: UInt64
  ) -> Bool {
    guard let slot = held(session.raw), slots[slot].attached,
      !slots[slot].detachOutstanding
    else { return false }
    let base = breakpointPosition(slot, 0)
    for breakpoint in 0..<facts.breakpointsPerProgram {
      let position = base + breakpoint
      if breakpoints[position].occupied && breakpoints[position].offset == offset { return true }
    }
    return false
  }

  private mutating func release(_ index: Int, programs: inout KMetalProgramTable) {
    if slots[index].program != nil {
      programs.endUse(KMetalProgram(raw: slots[index].programRaw))
    }
    let base = breakpointPosition(index, 0)
    for breakpoint in 0..<facts.breakpointsPerProgram {
      let position = base + breakpoint
      breakpoints[position].occupied = false
      breakpoints[position].offset = 0
    }
    let programIndex = Int(slots[index].programRaw & kMetalShaderDebugIndexMask)
    if programIndex < programSessions.count,
      programSessions[programIndex] == Int32(index)
    {
      programSessions[programIndex] = -1
    }
    let generation = slots[index].generation
    slots[index] = KMetalShaderDebugSessionSlot()
    slots[index].generation = generation
    count -= 1
    if generation < kMetalShaderDebugMaximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].nextFree = -1
    }
  }

  /// Close the session. From the first call it admits no further operation,
  /// even if the device cannot yet prove detachment. false when the ticket
  /// is not live or detachment is still unproven; a false detachment leaves
  /// the slot occupied so its generation and hardware state cannot be
  /// reused, and a later close retries the exact detach.
  public mutating func close(
    _ session: KMetalShaderDebugSession, programs: inout KMetalProgramTable
  ) -> Bool {
    guard let index = held(session.raw), let program = slots[index].program
    else { return false }
    slots[index].attached = false
    slots[index].detachOutstanding = true
    guard device.detachShaderDebugger(program: program) else { return false }
    release(index, programs: &programs)
    return true
  }

  /// End every debug session of a context whose epoch ended through reset,
  /// device loss, driver restart or process death. Sessions close to new
  /// operations immediately. Any detach the device cannot prove remains
  /// occupied-but-inactive; it is never reused with uncertain breakpoints,
  /// watchpoints or halted execution state. The owner serializes this with
  /// the context registry's epoch transition.
  public mutating func contextEnded(
    context: UInt64, epoch: UInt64, programs: inout KMetalProgramTable
  ) {
    for index in slots.indices
    where slots[index].live && slots[index].context == context
      && slots[index].epoch == epoch
    {
      slots[index].attached = false
      slots[index].detachOutstanding = true
      guard let program = slots[index].program,
        device.detachShaderDebugger(program: program)
      else { continue }
      release(index, programs: &programs)
    }
  }

  /// The frozen program identity of one live session, for family accounting
  /// and diagnostics. It remains available while detach evidence is
  /// outstanding, but does not authorize further debugging operations.
  public func program(of session: KMetalShaderDebugSession) -> KMetalProgramDescription? {
    guard let index = held(session.raw) else { return nil }
    return slots[index].program
  }

  /// The family backend for device operations the table does not perform.
  public mutating func withDevice<R>(_ body: (inout Device) -> R) -> R {
    body(&device)
  }
}
