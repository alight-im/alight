/// The kind of work one pipeline was validated for (Tarwin.md sections
/// 22.5 and 22.6). A classic render pipeline executes admitted primitive
/// render programs; a mesh render pipeline executes the admitted object,
/// mesh and fragment programs of a mesh render pipeline; a compute pipeline
/// executes exactly one admitted compute program. The family backend owns
/// stage-role validation; this kind keeps primitive and mesh work distinct
/// for every later command.
public enum KMetalPipelineKind: UInt8 {
  case render = 1
  case compute
  case mesh
}

/// The most programs one pipeline binds. A compute pipeline holds exactly
/// one; a mesh pipeline holds object, mesh and fragment programs, never more
/// than three; a classic render pipeline holds its vertex, fragment and
/// further stage programs, never more than four.
public enum KMetalPipelineLimits {
  public static let maximumPrograms = 4
  public static let maximumMeshPrograms = 3
}

/// The programs a pipeline is built from, as a fixed caller-assembled list.
/// It allocates nothing and copies the tickets it is given.
public struct KMetalPipelineProgramList {
  internal var entries: (KMetalProgram?, KMetalProgram?, KMetalProgram?, KMetalProgram?) =
    (nil, nil, nil, nil)
  public private(set) var count = 0

  public init() {}

  /// Add one admitted program ticket. false when the list is full.
  public mutating func append(_ program: KMetalProgram) -> Bool {
    switch count {
    case 0: entries.0 = program
    case 1: entries.1 = program
    case 2: entries.2 = program
    case 3: entries.3 = program
    default: return false
    }
    count += 1
    return true
  }

  internal func entry(_ index: Int) -> KMetalProgram? {
    switch index {
    case 0: return entries.0
    case 1: return entries.1
    case 2: return entries.2
    default: return entries.3
    }
  }
}

/// What one program of a pipeline was admitted as. These facts are captured
/// when the pipeline is created; they stay exact for the pipeline's life
/// because the pipeline holds the program's memory against reuse, whether or
/// not the client keeps its own program reference open.
public struct KMetalPipelineStage: Equatable {
  public let binding: UInt64
  public let address: UInt64
  public let offset: UInt64
  public let bytes: UInt64
  public let digest: KMetalProgramDigest
  public let debugInformation: Bool
}

/// What a pipeline resolves to for a family executor: its exact kind, the
/// operation class and the one engine every stage was admitted for, the
/// family's immutable-state token and each stage's frozen admission facts.
public struct KMetalPipelineDescription {
  public let kind: KMetalPipelineKind
  public let operation: UInt64
  public let engine: UInt64
  /// The nonzero family-private identity of the validated immutable state
  /// the pipeline was built with. The table compares it exactly and never
  /// interprets it; the family backend owns its meaning.
  public let state: UInt64
  public let programCount: Int
  public let stages: (KMetalPipelineStage?, KMetalPipelineStage?, KMetalPipelineStage?, KMetalPipelineStage?)
}

/// A client reference to one admitted pipeline. It names a slot and a
/// generation of one table; it resolves only in the context that admitted it.
public struct KMetalPipeline: Equatable {
  internal let raw: UInt64
}

/// Caller-owned storage of one admitted pipeline.
public struct KMetalPipelineSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  /// The client's reference is closed; execution and translation drains
  /// decide when this slot and the programs it holds may leave.
  internal var closed = false
  internal var context: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var kind: UInt8 = 0
  internal var operation: UInt64 = 0
  internal var engine: UInt64 = 0
  internal var state: UInt64 = 0
  internal var programCount: Int = 0
  internal var programs: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
  internal var stages: (
    KMetalPipelineStage?, KMetalPipelineStage?, KMetalPipelineStage?, KMetalPipelineStage?
  ) = (nil, nil, nil, nil)
  /// Submitted GPU work that names the pipeline and has not completed.
  internal var uses: UInt32 = 0

  public init() {}
}

/// What closing a pipeline came to.
public enum KMetalPipelineRelease: Equatable {
  /// The pipeline is gone and its admission slot can be reused.
  case released
  /// The reference is closed and names nothing any more, but submitted work
  /// or a device translation of the pipeline has not drained. Ask again.
  case draining
  /// Not a pipeline of this table.
  case refused
}

/// The pipelines of one KMetal driver context set (Tarwin.md sections 22.5,
/// 22.6 and 22.7).
///
/// A pipeline exists only as validated programs of the same live context
/// plus the family's immutable-state token. The driver holds no compiler:
/// construction, linking and fixed-function validation remain the loader and
/// family backend's work, and the table records admission only. Admission
/// composes the context's live epoch and exactly the operation class of the
/// pipeline's kind — render for a render pipeline, compute for a compute
/// pipeline — the matching operation class of every constituent program,
/// and one engine every program was admitted for. A compute pipeline binds
/// exactly one program. Each program is held for the pipeline's whole life,
/// so closing the client's program reference cannot release memory the
/// pipeline still executes, and the pipeline's admission facts stay exact.
///
/// Every operation is a direct index plus a generation. Closing ends the
/// client reference at once, so it admits no new work, while the slot and
/// its program holds stay until submitted uses ended and the driver reports
/// the device translation of the pipeline drained.
public struct KMetalPipelineTable: ~Copyable {
  private static let indexBits: UInt64 = 20
  private static let indexMask: UInt64 = (1 << 20) - 1
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  private let slots: UnsafeMutableBufferPointer<KMetalPipelineSlot>
  private var freeHead: Int32 = -1
  /// Pipelines whose admission is held, closed ones included.
  public private(set) var count = 0

  public init?(slots: UnsafeMutableBufferPointer<KMetalPipelineSlot>) {
    guard !slots.isEmpty, slots.count <= 1 << 20 else { return nil }
    for index in slots.indices where slots[index].live || slots[index].generation != 0 {
      return nil
    }
    for index in slots.indices {
      slots[index].generation = 1
      slots[index].nextFree = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    self.slots = slots
    freeHead = 0
  }

  private func held(_ raw: UInt64) -> Int? {
    let index = Int(raw & Self.indexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == raw >> Self.indexBits
    else { return nil }
    return index
  }

  private func open(_ raw: UInt64, context: borrowing KMetalContext) -> Int? {
    guard context.acceptsWork, let index = held(raw), !slots[index].closed,
      slots[index].context == context.id, slots[index].epoch == context.epoch
    else { return nil }
    return index
  }

  private func program(_ slotIndex: Int, _ programIndex: Int) -> KMetalProgram {
    let raw: UInt64
    switch programIndex {
    case 0: raw = slots[slotIndex].programs.0
    case 1: raw = slots[slotIndex].programs.1
    case 2: raw = slots[slotIndex].programs.2
    default: raw = slots[slotIndex].programs.3
    }
    return KMetalProgram(raw: raw)
  }

  /// Admit one pipeline of `kind` from the programs of `list` in `context`.
  /// `state` is the nonzero family-private identity of the validated
  /// immutable pipeline state. nil when the context, operation authority,
  /// programs, engine or state do not compose; nothing is kept then, and no
  /// program is left held. Each admitted program is held until the pipeline
  /// is released.
  public mutating func create(
    context: borrowing KMetalContext, programs: inout KMetalProgramTable,
    kind: KMetalPipelineKind, state: UInt64, list: borrowing KMetalPipelineProgramList
  ) -> KMetalPipeline? {
    let operation: UInt64
    let maximumPrograms: Int
    switch kind {
    case .render:
      operation = KMetalOperation.render
      maximumPrograms = KMetalPipelineLimits.maximumPrograms
    case .mesh:
      operation = KMetalOperation.render
      maximumPrograms = KMetalPipelineLimits.maximumMeshPrograms
    case .compute:
      operation = KMetalOperation.compute
      maximumPrograms = 1
    }
    guard context.acceptsWork, context.permits(operation), state != 0,
      list.count >= 1, list.count <= maximumPrograms, freeHead >= 0
    else { return nil }

    var descriptions: (
      KMetalProgramDescription?, KMetalProgramDescription?, KMetalProgramDescription?,
      KMetalProgramDescription?
    ) = (nil, nil, nil, nil)
    var held = 0
    var engine: UInt64 = 0
    var composes = true
    for position in 0..<list.count {
      guard let ticket = list.entry(position),
        let description = programs.resolve(ticket, context: context),
        description.operation == operation,
        programs.beginUse(ticket, context: context)
      else {
        composes = false
        break
      }
      if position == 0 {
        engine = description.engine
      } else if description.engine != engine {
        programs.endUse(ticket)
        composes = false
        break
      }
      switch position {
      case 0: descriptions.0 = description
      case 1: descriptions.1 = description
      case 2: descriptions.2 = description
      default: descriptions.3 = description
      }
      held += 1
    }
    guard composes else {
      for position in 0..<held {
        if let ticket = list.entry(position) { programs.endUse(ticket) }
      }
      return nil
    }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else {
      for position in 0..<held {
        if let ticket = list.entry(position) { programs.endUse(ticket) }
      }
      return nil
    }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].closed = false
    slots[index].context = context.id
    slots[index].epoch = context.epoch
    slots[index].kind = kind.rawValue
    slots[index].operation = operation
    slots[index].engine = engine
    slots[index].state = state
    slots[index].programCount = list.count
    slots[index].uses = 0
    var stageEntries: (
      KMetalPipelineStage?, KMetalPipelineStage?, KMetalPipelineStage?, KMetalPipelineStage?
    ) = (nil, nil, nil, nil)
    for position in 0..<list.count {
      guard let ticket = list.entry(position) else { continue }
      let description: KMetalProgramDescription?
      switch position {
      case 0: description = descriptions.0
      case 1: description = descriptions.1
      case 2: description = descriptions.2
      default: description = descriptions.3
      }
      guard let admitted = description else { continue }
      let stage = KMetalPipelineStage(
        binding: admitted.binding, address: admitted.address, offset: admitted.offset,
        bytes: admitted.bytes, digest: admitted.digest,
        debugInformation: admitted.debugInformation)
      switch position {
      case 0:
        slots[index].programs.0 = ticket.raw
        stageEntries.0 = stage
      case 1:
        slots[index].programs.1 = ticket.raw
        stageEntries.1 = stage
      case 2:
        slots[index].programs.2 = ticket.raw
        stageEntries.2 = stage
      default:
        slots[index].programs.3 = ticket.raw
        stageEntries.3 = stage
      }
    }
    slots[index].stages = stageEntries
    count += 1
    return KMetalPipeline(raw: slots[index].generation << Self.indexBits | UInt64(index))
  }

  /// Resolve a pipeline for use in `context`. A pipeline of another context,
  /// of an ended epoch or with a closed reference does not resolve.
  public func resolve(
    _ pipeline: KMetalPipeline, context: borrowing KMetalContext
  ) -> KMetalPipelineDescription? {
    guard let index = open(pipeline.raw, context: context) else { return nil }
    let slot = slots[index]
    let kind: KMetalPipelineKind
    switch slot.kind {
    case KMetalPipelineKind.compute.rawValue: kind = .compute
    case KMetalPipelineKind.mesh.rawValue: kind = .mesh
    default: kind = .render
    }
    return KMetalPipelineDescription(
      kind: kind, operation: slot.operation, engine: slot.engine, state: slot.state,
      programCount: slot.programCount, stages: slot.stages)
  }

  /// Count submitted GPU work that names the pipeline. The family backend
  /// calls it for every pipeline of a command it publishes, and `endUse`
  /// when that work completed or was discarded. false when the pipeline is
  /// closed or not this context's.
  public mutating func beginUse(
    _ pipeline: KMetalPipeline, context: borrowing KMetalContext
  ) -> Bool {
    guard let index = open(pipeline.raw, context: context), slots[index].uses != .max
    else { return false }
    slots[index].uses += 1
    return true
  }

  /// One use ended. It is counted for a closed pipeline too, since work
  /// submitted before the close still completes.
  public mutating func endUse(_ pipeline: KMetalPipeline) {
    guard let index = held(pipeline.raw), slots[index].uses != 0 else { return }
    slots[index].uses -= 1
  }

  /// Whether submitted GPU work still names the pipeline.
  public func inUse(_ pipeline: KMetalPipeline) -> Bool {
    guard let index = held(pipeline.raw) else { return false }
    return slots[index].uses != 0
  }

  /// Close the client's reference and retire the admission when it can be
  /// (Tarwin.md section 22.6 rule 1). From the first call the pipeline names
  /// nothing in new work, whatever the answer. The slot leaves, and every
  /// program it held is released, once no submitted work names it and
  /// `translationDrained` says the device and its IOMMU hold no translation
  /// of the pipeline state.
  public mutating func close(
    _ pipeline: KMetalPipeline, programs: inout KMetalProgramTable,
    translationDrained: () -> Bool
  ) -> KMetalPipelineRelease {
    guard let index = held(pipeline.raw) else { return .refused }
    slots[index].closed = true
    guard slots[index].uses == 0, translationDrained() else { return .draining }
    for position in 0..<slots[index].programCount {
      programs.endUse(program(index, position))
    }
    let generation = slots[index].generation
    slots[index] = KMetalPipelineSlot()
    slots[index].generation = generation
    count -= 1
    if generation < Self.maximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].nextFree = -1
    }
    return .released
  }
}
