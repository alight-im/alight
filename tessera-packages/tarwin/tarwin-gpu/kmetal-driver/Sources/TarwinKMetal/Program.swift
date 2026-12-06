/// The form a client offered for execution on a device engine (Tarwin.md
/// sections 22.5 and 22.11). Only a binary in the device's verified format
/// is ever admitted; the other forms exist so a refusal is exact.
public enum KMetalProgramForm: UInt8 {
  case verifiedBinary = 1
  case sourceText
  case intermediate
  case unverifiedMachineCode
}

/// A 256-bit digest as four words. The loader's verified-module path owns
/// how it is computed; the driver compares it exactly.
public struct KMetalProgramDigest: Equatable {
  public let a: UInt64, b: UInt64, c: UInt64, d: UInt64
  public init(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64) {
    self.a = a
    self.b = b
    self.c = c
    self.d = d
  }

  internal var isZero: Bool { a | b | c | d == 0 }
}

/// Trusted family identity of one adapter, from the device registry. The
/// family code identifies the compiler backend whose binaries the device
/// runs; `engines` is the adapter's engine set, one bit per engine class.
public struct KMetalProgramAdapter: Equatable {
  public let adapter: UInt64
  public let family: UInt16
  public let revision: UInt32
  public let engines: UInt64

  public init?(adapter: UInt64, family: UInt16, revision: UInt32, engines: UInt64) {
    guard adapter != 0, family != 0, engines != 0 else { return nil }
    self.adapter = adapter
    self.family = family
    self.revision = revision
    self.engines = engines
  }
}

/// The verified-module path's record for one program binary. It is built by
/// the driver composition from the loader's verification result, never from
/// bytes a client wrote: `verifier` is the nonzero identity of the
/// verification that produced it and `digest` is the digest of the exact
/// frozen bytes that were verified.
public struct KMetalProgramEvidence: Equatable {
  public let form: KMetalProgramForm
  public let verifier: UInt64
  public let family: UInt16
  public let revision: UInt32
  /// Exactly one engine class bit.
  public let engine: UInt64
  public let digest: KMetalProgramDigest
  public let bytes: UInt64
  /// Whether the verified binary was built with debug information (Tarwin.md
  /// section 22.10). Shader debugging is offered for no other binary.
  public let debugInformation: Bool

  public init(
    form: KMetalProgramForm, verifier: UInt64, family: UInt16, revision: UInt32,
    engine: UInt64, digest: KMetalProgramDigest, bytes: UInt64, debugInformation: Bool = false
  ) {
    self.form = form
    self.verifier = verifier
    self.family = family
    self.revision = revision
    self.engine = engine
    self.digest = digest
    self.bytes = bytes
    self.debugInformation = debugInformation
  }
}

/// A client reference to one admitted program. It names a slot and a
/// generation of one table; it resolves only in the context that admitted it.
public struct KMetalProgram: Equatable {
  internal let raw: UInt64
}

/// Caller-owned storage of one admitted program.
public struct KMetalProgramSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  /// The client's reference is closed; execution and translation drains
  /// decide when this slot and the binary's admission evidence may leave.
  internal var closed = false
  internal var context: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var range = KMetalBufferRange(
    buffer: KMetalBuffer(raw: 0), binding: 0, offset: 0, address: 0, bytes: 0)
  internal var operation: UInt64 = 0
  internal var engine: UInt64 = 0
  internal var digest = KMetalProgramDigest(0, 0, 0, 0)
  internal var debugInformation = false
  /// Submitted GPU work that names the program and has not completed.
  internal var uses: UInt32 = 0

  public init() {}
}

/// What a program resolves to for a family executor: the validated binary
/// extent in its GPU address space and the exact verified identity it was
/// admitted from.
public struct KMetalProgramDescription: Equatable {
  public let binding: UInt64
  public let address: UInt64
  /// Offset of the binary in the buffer that holds it.
  public let offset: UInt64
  public let bytes: UInt64
  public let operation: UInt64
  public let engine: UInt64
  public let digest: KMetalProgramDigest
  public let debugInformation: Bool

  /// Construct resolution evidence. This initializer is for the program
  /// table and trusted family composition that already validated the binary;
  /// the value itself is evidence to recheck, never authority by construction.
  public init(
    binding: UInt64, address: UInt64, offset: UInt64, bytes: UInt64,
    operation: UInt64, engine: UInt64, digest: KMetalProgramDigest,
    debugInformation: Bool
  ) {
    self.binding = binding
    self.address = address
    self.offset = offset
    self.bytes = bytes
    self.operation = operation
    self.engine = engine
    self.digest = digest
    self.debugInformation = debugInformation
  }
}

/// What closing a program came to.
public enum KMetalProgramRelease: Equatable {
  /// The program is gone and its admission slot can be reused.
  case released
  /// The reference is closed and names nothing any more, but submitted work
  /// or a device translation of the binary has not drained. Ask again.
  case draining
  /// Not a program of this table.
  case refused
}

/// The verified programs of one KMetal driver context set (Tarwin.md
/// sections 22.5, 22.6, 22.7 and 22.11).
///
/// A driver holds no compiler: source text, intermediate code and
/// unverified machine code are refused by form. Admission composes the
/// verified-module record, the adapter's exact family, revision and engine
/// set, the context's live epoch and exactly one of the render or compute
/// operation classes, and the executable binary extent in a buffer of that
/// same context. The extent must carry device-read and device-execute
/// access for exactly the evidence's byte count; write-and-execute memory
/// cannot exist because buffer creation refuses it.
///
/// Every operation is a direct index plus a generation. Closing ends the
/// client reference at once, so it admits no new work, while the slot and
/// its evidence stay until submitted uses ended and the driver reports the
/// device translation drained. The table does not compile, load or verify
/// bytes itself; those are the loader and family backend's work.
public struct KMetalProgramTable: ~Copyable {
  private static let indexBits: UInt64 = 20
  private static let indexMask: UInt64 = (1 << 20) - 1
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  private let slots: UnsafeMutableBufferPointer<KMetalProgramSlot>
  private var freeHead: Int32 = -1
  /// Programs whose admission evidence is held, closed ones included.
  public private(set) var count = 0

  public init?(slots: UnsafeMutableBufferPointer<KMetalProgramSlot>) {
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

  /// Admit one verified binary held in `buffer` at `offset`. `operation`
  /// must be exactly the render class or exactly the compute class, and the
  /// context must hold it. nil when the evidence, adapter, memory extent or
  /// authority does not compose; nothing is kept then. Admission holds one
  /// use of the binary buffer until the program is released, so closing that
  /// buffer cannot free memory the program still names.
  public mutating func create(
    context: borrowing KMetalContext, buffers: inout KMetalBufferTable,
    buffer: KMetalBuffer, offset: UInt64, adapter: KMetalProgramAdapter,
    evidence: KMetalProgramEvidence, operation: UInt64
  ) -> KMetalProgram? {
    guard context.acceptsWork, context.adapter == adapter.adapter,
      operation == KMetalOperation.render || operation == KMetalOperation.compute,
      context.permits(operation),
      evidence.form == .verifiedBinary, evidence.verifier != 0,
      evidence.family == adapter.family, evidence.revision == adapter.revision,
      evidence.engine != 0, evidence.engine & (evidence.engine - 1) == 0,
      adapter.engines & evidence.engine != 0,
      evidence.bytes != 0, !evidence.digest.isZero, freeHead >= 0,
      let range = buffers.range(
        of: buffer, offset: offset, bytes: evidence.bytes,
        access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceExecute,
        context: context),
      buffers.beginUse(buffer, context: context)
    else { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else {
      buffers.endUse(buffer)
      return nil
    }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].closed = false
    slots[index].context = context.id
    slots[index].epoch = context.epoch
    slots[index].range = range
    slots[index].operation = operation
    slots[index].engine = evidence.engine
    slots[index].digest = evidence.digest
    slots[index].debugInformation = evidence.debugInformation
    slots[index].uses = 0
    count += 1
    return KMetalProgram(raw: slots[index].generation << Self.indexBits | UInt64(index))
  }

  /// Resolve a program for use in `context`. A program of another context,
  /// of an ended epoch or with a closed reference does not resolve.
  public func resolve(
    _ program: KMetalProgram, context: borrowing KMetalContext
  ) -> KMetalProgramDescription? {
    guard let index = open(program.raw, context: context) else { return nil }
    let slot = slots[index]
    return KMetalProgramDescription(
      binding: slot.range.binding, address: slot.range.address, offset: slot.range.offset,
      bytes: slot.range.bytes, operation: slot.operation, engine: slot.engine,
      digest: slot.digest, debugInformation: slot.debugInformation)
  }

  /// Count submitted GPU work that names the program. The family backend
  /// calls it for every program of a command it publishes, and `endUse`
  /// when that work completed or was discarded. false when the program is
  /// closed or not this context's.
  public mutating func beginUse(
    _ program: KMetalProgram, context: borrowing KMetalContext
  ) -> Bool {
    guard let index = open(program.raw, context: context), slots[index].uses != .max
    else { return false }
    slots[index].uses += 1
    return true
  }

  /// One use ended. It is counted for a closed program too, since work
  /// submitted before the close still completes.
  public mutating func endUse(_ program: KMetalProgram) {
    guard let index = held(program.raw), slots[index].uses != 0 else { return }
    slots[index].uses -= 1
  }

  /// Whether submitted GPU work still names the program.
  public func inUse(_ program: KMetalProgram) -> Bool {
    guard let index = held(program.raw) else { return false }
    return slots[index].uses != 0
  }

  /// Close the client's reference and retire the admission when it can be
  /// (Tarwin.md section 22.6 rule 1). From the first call the program names
  /// nothing in new work, whatever the answer. The slot leaves once no
  /// submitted work names it and `translationDrained` says the device and
  /// its IOMMU hold no translation of the binary.
  public mutating func close(
    _ program: KMetalProgram, buffers: inout KMetalBufferTable,
    translationDrained: () -> Bool
  ) -> KMetalProgramRelease {
    guard let index = held(program.raw), buffers.holds(slots[index].range.buffer)
    else { return .refused }
    slots[index].closed = true
    guard slots[index].uses == 0, translationDrained() else { return .draining }
    buffers.endUse(slots[index].range.buffer)
    let generation = slots[index].generation
    slots[index] = KMetalProgramSlot()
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
