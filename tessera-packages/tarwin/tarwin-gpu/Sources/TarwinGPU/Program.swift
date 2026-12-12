import TarwinObject

/// What a client offered for execution on a device engine (Tarwin.md
/// sections 22.5 and 22.11). Only a binary in the device's verified format is
/// ever admitted; the other forms exist so a refusal is exact.
public enum GpuProgramForm: Equatable {
  case verifiedBinary
  case sourceText
  case intermediate
  case unverifiedMachineCode
}

/// Trusted family identity of one adapter, from the device registry. The
/// family code identifies the compiler backend whose binaries the device
/// runs; `engines` is the adapter's engine set, one bit per engine class.
public struct GpuAdapterFamily: Equatable {
  public let device: UInt64, slotEpoch: UInt64
  public let family: UInt16
  public let revision: UInt32
  public let engines: UInt64

  public init?(
    adapter: GpuAdapterFacts, family: UInt16, revision: UInt32, engines: UInt64
  ) {
    guard family != 0, engines != 0 else { return nil }
    device = adapter.device
    slotEpoch = adapter.slotEpoch
    self.family = family
    self.revision = revision
    self.engines = engines
  }
}

/// The verified-module path's record for one program binary. It is built by
/// the kernel composition from the loader's verification result, never from
/// bytes a client wrote: `verifier` is the nonzero kernel identity of the
/// verification that produced it and `digest` is the digest of the exact
/// frozen bytes that were verified.
public struct GpuProgramEvidence: Equatable {
  public let form: GpuProgramForm
  public let verifier: UInt64
  public let family: UInt16
  public let revision: UInt32
  /// Exactly one engine class bit.
  public let engine: UInt64
  public let digest: GpuProgramDigest
  public let bytes: UInt64
  /// Whether the verified binary was built with debug information (Tarwin.md
  /// section 22.10). Shader debugging is offered for no other binary.
  public let debugInformation: Bool

  public init(
    form: GpuProgramForm, verifier: UInt64, family: UInt16, revision: UInt32,
    engine: UInt64, digest: GpuProgramDigest, bytes: UInt64, debugInformation: Bool = false
  ) {
    self.debugInformation = debugInformation
    self.form = form
    self.verifier = verifier
    self.family = family
    self.revision = revision
    self.engine = engine
    self.digest = digest
    self.bytes = bytes
  }
}

/// A 256-bit digest as four words.
public struct GpuProgramDigest: Equatable {
  public let a: UInt64, b: UInt64, c: UInt64, d: UInt64
  public init(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64) {
    self.a = a
    self.b = b
    self.c = c
    self.d = d
  }
  var isZero: Bool { a | b | c | d == 0 }
}

/// Caller-owned storage of one admitted program.
public struct GpuProgramSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var process: ProcessKey?
  internal var context: UInt64 = 0
  internal var device: UInt64 = 0
  internal var slotEpoch: UInt64 = 0
  internal var allocation: UInt64 = 0
  internal var operation: UInt64 = 0
  internal var engine: UInt64 = 0
  internal var digest = GpuProgramDigest(0, 0, 0, 0)
  internal var bytes: UInt64 = 0
  internal var debugInformation = false

  public init() {}
}

/// Non-owning evidence that one program may run for one context on one
/// engine. It is resolved again for every command that names the program.
public struct GpuProgramProof: Equatable {
  public let process: ProcessKey
  public let context: UInt64
  public let program: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let allocation: UInt64
  public let operation: UInt64
  public let engine: UInt64
  public let digest: GpuProgramDigest
  public let bytes: UInt64
  public let debugInformation: Bool
}

/// Admission of GPU, NPU and other accelerator programs. A driver holds no
/// compiler and executes nothing unverified: a program exists for a context
/// only after this registry composed the verified-module record, the
/// adapter's family and engine set, the context's operation class with the
/// process's current entitlements, and a charged allocation of the owning
/// process holding the binary. Create, per-use proof and removal are
/// constant-time: a direct index plus a generation.
public struct GpuProgramRegistry: ~Copyable {
  private static let indexMask: UInt64 = 0xfff
  private static let maximumGeneration: UInt64 = (1 << 48) - 1
  private static let tag: UInt64 = 0x7000_0000_0000_0000

  private let slots: UnsafeMutableBufferPointer<GpuProgramSlot>
  private var freeHead: Int32 = -1
  public private(set) var count: Int = 0

  public init?(slots: UnsafeMutableBufferPointer<GpuProgramSlot>) {
    guard !slots.isEmpty, slots.count <= 4096 else { return nil }
    for index in slots.indices {
      let slot = slots[index]
      guard !slot.live, slot.generation == 0, slot.process == nil, slot.context == 0,
        slot.device == 0, slot.slotEpoch == 0, slot.allocation == 0, slot.operation == 0,
        slot.engine == 0, slot.digest.isZero, slot.bytes == 0, !slot.debugInformation
      else { return nil }
    }
    for index in slots.indices {
      slots[index].generation = 1
      slots[index].nextFree = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    self.slots = slots
    freeHead = 0
  }

  /// The only translation access a program binary may be mapped with: the
  /// device reads and fetches it and nothing can write it.
  public static var translationAccess: GpuTranslationAccess? {
    GpuTranslationAccess(read: true, write: false, execute: true)
  }

  /// Admit one verified binary for `operation`, which is exactly the render
  /// class or exactly the compute class. Source text, intermediate code and
  /// unverified machine code are refused, as is a binary verified for another
  /// family, revision or an engine the adapter does not have.
  public mutating func admit(
    context: GpuContextProof, family: GpuAdapterFamily, evidence: GpuProgramEvidence,
    allocation: borrowing GpuAllocation, operation: UInt64,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> GpuProgramProof? {
    guard operation == GpuOperationClass.render || operation == GpuOperationClass.compute,
      evidence.form == .verifiedBinary, evidence.verifier != 0, !evidence.digest.isZero,
      evidence.bytes != 0,
      evidence.family == family.family, evidence.revision == family.revision,
      evidence.engine != 0, evidence.engine & (evidence.engine - 1) == 0,
      family.engines & evidence.engine != 0,
      family.device == context.device, family.slotEpoch == context.slotEpoch,
      context.permits(operation), context.process == client.member,
      GpuOperationClass.liveAndPermitted(operation, client: client, tree: tree),
      allocation.chargedProcess == context.process, evidence.bytes <= allocation.bytes,
      allocation.backing == .system || allocation.deviceMemoryDevice == context.device,
      freeHead >= 0
    else { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else { return nil }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].process = context.process
    slots[index].context = context.context
    slots[index].device = context.device
    slots[index].slotEpoch = context.slotEpoch
    slots[index].allocation = allocation.id
    slots[index].operation = operation
    slots[index].engine = evidence.engine
    slots[index].digest = evidence.digest
    slots[index].bytes = evidence.bytes
    slots[index].debugInformation = evidence.debugInformation
    count += 1
    return proofAt(index)
  }

  private func proofAt(_ index: Int) -> GpuProgramProof? {
    let slot = slots[index]
    guard let process = slot.process else { return nil }
    return GpuProgramProof(
      process: process, context: slot.context,
      program: Self.tag | slot.generation << 12 | UInt64(index),
      device: slot.device, slotEpoch: slot.slotEpoch, allocation: slot.allocation,
      operation: slot.operation, engine: slot.engine, digest: slot.digest, bytes: slot.bytes,
      debugInformation: slot.debugInformation)
  }

  private func unpack(_ ticket: UInt64) -> Int? {
    guard ticket & 0xf000_0000_0000_0000 == Self.tag else { return nil }
    let index = Int(ticket & Self.indexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == (ticket >> 12) & Self.maximumGeneration
    else { return nil }
    return index
  }

  /// Whether one exact program generation ticket is currently live. Memory
  /// lifetime teardown uses this as removal evidence: the execution reference
  /// of a still-admitted program must never be consumable merely because the
  /// caller stopped naming it.
  public func contains(_ ticket: UInt64) -> Bool {
    unpack(ticket) != nil
  }

  /// Resolve a program for one command on `engine`. The command's engine
  /// class must be the one the binary was verified for, the context must be
  /// the admitting context in its live epoch and the process must still hold
  /// the operation's entitlement.
  public func proof(
    for ticket: UInt64, context: GpuContextProof, engine: UInt64,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> GpuProgramProof? {
    guard let index = unpack(ticket) else { return nil }
    let slot = slots[index]
    guard slot.process == client.member, slot.process == context.process,
      slot.context == context.context, slot.device == context.device,
      slot.slotEpoch == context.slotEpoch, slot.engine == engine,
      context.permits(slot.operation),
      GpuOperationClass.liveAndPermitted(slot.operation, client: client, tree: tree)
    else { return nil }
    return proofAt(index)
  }

  /// Resolve a live program for shader inspection rather than execution
  /// (Tarwin.md section 22.10 rule 4). The program must belong to the exact
  /// context and device epoch in `context`; `GpuInspection.debugAdmits` then
  /// requires both debug information in the verified binary and current owner
  /// or inspect-tool authority. This proof does not authorize execution and
  /// does not expose the program's bytes or any other GPU memory. It is the
  /// resolution a driver debugging composition repeats for every debug
  /// operation, including for an external tool that cannot use the execution
  /// proof path because that path requires the owning client. Inspection does
  /// not require the program's render or compute entitlement: those classes
  /// authorize execution, while ownership or the inspect right authorizes
  /// debugging of a program that already exists.
  public func inspectionProof(
    for ticket: UInt64, context: GpuContextProof, inspector: GpuInspector
  ) -> GpuProgramProof? {
    guard let index = unpack(ticket) else { return nil }
    let slot = slots[index]
    guard slot.process == context.process, slot.context == context.context,
      slot.device == context.device, slot.slotEpoch == context.slotEpoch,
      let proof = proofAt(index),
      GpuInspection.debugAdmits(program: proof, inspector: inspector)
    else { return nil }
    return proof
  }

  /// Remove a program after every execution reference and translation of its
  /// binary drained.
  public mutating func remove(_ ticket: UInt64, referencesDrained: () -> Bool) -> Bool {
    guard let index = unpack(ticket), referencesDrained() else { return false }
    let generation = slots[index].generation
    slots[index] = GpuProgramSlot()
    slots[index].generation = generation
    count -= 1
    if generation < Self.maximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].nextFree = -1
    }
    return true
  }
}
