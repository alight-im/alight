/// The form one firmware image was offered in (Tarwin.md section 22.5 rule 2).
/// Device firmware is part of the trusted computing base of the adapter, so
/// the same no-compiler rule applies with even stronger force: only a frozen,
/// verified image is ever admitted. The other forms exist so a refusal is
/// exact rather than a misinterpreted byte string.
public enum KMetalFirmwareForm: UInt8 {
  case verifiedImage = 1
  case sourceText
  case intermediate
  case unverifiedMachineCode
}

/// A 256-bit digest as four words. The verified-module path owns how it is
/// computed; the driver compares it exactly and never recomputes it over
/// mutable memory.
public struct KMetalFirmwareDigest: Equatable {
  public let a: UInt64, b: UInt64, c: UInt64, d: UInt64
  public init(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64) {
    self.a = a
    self.b = b
    self.c = c
    self.d = d
  }

  internal var isZero: Bool { a | b | c | d == 0 }
}

/// Trusted adapter facts a firmware controller belongs to. They are exact for
/// one device epoch. `preservesExecutionState` is positive hardware/firmware
/// evidence that executing work can be frozen and restored bit-exactly across
/// a suspended low-power state; without it a running adapter may suspend only
/// after its work has drained.
public struct KMetalFirmwareAdapter: Equatable {
  public let adapter: UInt64
  public let family: UInt16
  public let hardwareRevision: UInt32
  public private(set) var epoch: UInt64
  public let preservesExecutionState: Bool

  public init?(
    adapter: UInt64, family: UInt16, hardwareRevision: UInt32, epoch: UInt64,
    preservesExecutionState: Bool
  ) {
    guard adapter != 0, family != 0, epoch != 0 else { return nil }
    self.adapter = adapter
    self.family = family
    self.hardwareRevision = hardwareRevision
    self.epoch = epoch
    self.preservesExecutionState = preservesExecutionState
  }

  internal mutating func resetEpoch(_ freshEpoch: UInt64) {
    epoch = freshEpoch
  }
}

/// The verified-module path's record for one firmware image. It is built from
/// the loader or secure-boot verifier's result, never from bytes supplied by
/// a client or from mutable shared memory. `interface` is the nonzero
/// family-private firmware interface revision the image was built for;
/// `hardwareRevision` must exactly match the adapter revision. `firmwareRevision`
/// is recorded for exact diagnosis and rollback policy by the family, but is
/// not ordered by this generic controller because firmware versioning is not
/// a cross-family ordering contract.
public struct KMetalFirmwareEvidence: Equatable {
  public let form: KMetalFirmwareForm
  public let verifier: UInt64
  public let family: UInt16
  public let hardwareRevision: UInt32
  public let firmwareRevision: UInt32
  public let interface: UInt64
  public let digest: KMetalFirmwareDigest
  public let bytes: UInt64

  public init(
    form: KMetalFirmwareForm, verifier: UInt64, family: UInt16,
    hardwareRevision: UInt32, firmwareRevision: UInt32, interface: UInt64,
    digest: KMetalFirmwareDigest, bytes: UInt64
  ) {
    self.form = form
    self.verifier = verifier
    self.family = family
    self.hardwareRevision = hardwareRevision
    self.firmwareRevision = firmwareRevision
    self.interface = interface
    self.digest = digest
    self.bytes = bytes
  }
}

/// Trusted memory evidence for the frozen bytes of one firmware image.
///
/// This is proof supplied by the driver composition's memory owner, not a
/// client-supplied address. The image is a device-read source: even when the
/// firmware is machine code, it is loaded by the adapter or firmware boot
/// engine rather than exposed as a shader executable, so device-write and
/// device-execute access are both wrong for the image extent. `frozen` means
/// the bytes the verifier digested cannot be mutated afterwards; without that
/// proof a digest is only a fact about bytes as they used to be.
public struct KMetalFirmwareMemoryProof: Equatable {
  /// Kernel or memory-manager allocation identity of the whole allocation.
  public let allocation: UInt64
  /// The exact device translation binding installed for the image extent.
  public let translation: UInt64
  /// First device-visible address of the image extent.
  public let address: UInt64
  /// Offset of the image in its allocation.
  public let offset: UInt64
  /// Exact bytes of the frozen image.
  public let bytes: UInt64
  /// Device translation access. Admission requires exactly device-read.
  public let access: UInt64
  /// Device slot epoch the translation belongs to.
  public let slotEpoch: UInt64
  /// Positive evidence that the verified bytes are immutable.
  public let frozen: Bool

  public init(
    allocation: UInt64, translation: UInt64, address: UInt64, offset: UInt64,
    bytes: UInt64, access: UInt64, slotEpoch: UInt64, frozen: Bool
  ) {
    self.allocation = allocation
    self.translation = translation
    self.address = address
    self.offset = offset
    self.bytes = bytes
    self.access = access
    self.slotEpoch = slotEpoch
    self.frozen = frozen
  }
}

/// A reference to one admitted firmware image. It names a slot and generation
/// of one controller and is never a capability independent of that controller.
public struct KMetalFirmwareImage: Equatable {
  internal let raw: UInt64
}

/// Caller-owned storage of one admitted firmware image.
public struct KMetalFirmwareImageSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var closed = false
  internal var epoch: UInt64 = 0
  internal var allocation: UInt64 = 0
  internal var translation: UInt64 = 0
  internal var address: UInt64 = 0
  internal var offset: UInt64 = 0
  internal var bytes: UInt64 = 0
  internal var interface: UInt64 = 0
  internal var firmwareRevision: UInt32 = 0
  internal var digest = KMetalFirmwareDigest(0, 0, 0, 0)
  /// One count per start transaction whose device or IOMMU reference has not
  /// yet had positive drain evidence. This is deliberately independent of
  /// whether the image is currently the running firmware.
  internal var uses: UInt32 = 0

  public init() {}
}

/// The validated firmware image facts a family backend programs from.
public struct KMetalFirmwareDescription: Equatable {
  public let allocation: UInt64
  public let translation: UInt64
  public let address: UInt64
  public let offset: UInt64
  public let bytes: UInt64
  public let interface: UInt64
  public let firmwareRevision: UInt32
  public let digest: KMetalFirmwareDigest
}

/// Firmware and adapter-power phase. `.lost` is terminal for this device
/// epoch: it means state became uncertain or power was removed outside the
/// admitted power transaction, never merely that a request was refused.
public enum KMetalFirmwarePhase: UInt8, Equatable {
  case off = 1
  case stopped = 2
  case starting = 3
  case running = 4
  case stopping = 5
  case suspending = 6
  case suspended = 7
  case resuming = 8
  case resetting = 9
  case poweringOn = 10
  case poweringOff = 11
  case lost = 12
}

/// The exact state the family backend observed after a firmware transaction.
/// `.unknown` is not executable evidence: it makes the controller lost rather
/// than allowing an indefinite retry loop.
public enum KMetalFirmwareObservedState: UInt8, Equatable {
  case off = 1
  case stopped = 2
  case running = 3
  case suspended = 4
  case lost = 5
  case unknown = 6
}

/// Completion evidence for one firmware transaction. The family backend must
/// distinguish an operation that completed into its requested final state from
/// an exact refusal that left the adapter in an honestly observed state: when
/// both states are the same value, as a reset from stopped firmware is, state
/// alone cannot prove the operation ran.
public enum KMetalFirmwareTransactionEvidence: Equatable {
  /// The requested operation completed and the device positively observed this
  /// whole state afterwards.
  case completed(KMetalFirmwareObservedState)
  /// The device exactly refused or did not perform the operation, and the
  /// device positively observed this whole state afterwards.
  case refused(KMetalFirmwareObservedState)
}

/// What submitting firmware work proved about execution state. `.preserved`
/// is positive bit-exact save/restore evidence for work that remains owned by
/// execution objects; `.drained` means no executing work remained when the
/// transition began. `.noWork` means the adapter had not been given work in
/// this epoch.
public enum KMetalFirmwareWorkState: UInt8, Equatable {
  case noWork = 1
  case drained = 2
  case preserved = 3
}

/// Ticket of the one outstanding firmware transaction. A ticket is consumed
/// exactly once; a stale ticket can never mutate a later transaction.
public struct KMetalFirmwareTicket: Equatable {
  internal let raw: UInt64
}

/// How one transaction completion was handled.
public enum KMetalFirmwareCompletionStatus: Equatable {
  /// The completion named the outstanding transaction and was exact, whether
  /// its outcome was the requested transition or an honest negative state.
  case accepted
  /// The ticket was well formed for another generation or no longer live.
  case wrongTicket
  /// No transaction was outstanding.
  case noOperation
  /// The completion named the outstanding transaction but contradicted the
  /// transaction or reported uncertain state. The controller is lost.
  case faulted
}

/// What retiring an image came to.
public enum KMetalFirmwareImageRelease: Equatable {
  case released
  case draining
  case refused
}

/// Snapshot of the controller's externally useful state.
public struct KMetalFirmwareState: Equatable {
  public let phase: KMetalFirmwarePhase
  public let epoch: UInt64
  public let active: KMetalFirmwareImage?
  public let transactionInProgress: Bool
}

internal enum KMetalFirmwareOperation: UInt8 {
  case none = 0
  case powerOn = 1
  case start = 2
  case stop = 3
  case suspend = 4
  case resume = 5
  case reset = 6
  case powerOff = 7
}

/// Firmware, reset and adapter-power ownership for one GPU or accelerator
/// epoch (Tarwin.md sections 22.5 rule 2, 22.10 rule 1 and 22.11 rule 2).
///
/// The controller is deliberately small and exact: it does not parse firmware,
/// guess a reset protocol or treat a completion message as trustworthy because
/// it arrived on a family pipe. The family backend performs the device
/// transaction and reports the whole state it positively observed. This type
/// owns admission of immutable verified images, the one-at-a-time transaction
/// order, exact ticket consumption, epoch freshness and the rule that uncertain
/// or contradictory firmware state is loss rather than a silent retry.
///
/// Images are direct-index generation tickets in caller-owned fixed storage.
/// Starting firmware counts one device reference even when the start is
/// refused after the family may have installed a translation. That count is
/// removed only by `imageReferenceDrained`, which the family calls only with
/// positive device/IOMMU drain evidence. Closing an image therefore cannot
/// release memory merely because the firmware stopped executing.
///
/// Power management is ordered through explicit transactions. Power-off is
/// admitted only from stopped firmware. Suspending running firmware requires
/// either drained work or positive bit-exact preservation evidence, and an
/// adapter whose trusted facts lack preservation may not use the latter.
/// Unexpected power loss invalidates the outstanding transaction and ends the
/// epoch; recovery is a fresh epoch, not reuse of ambiguous state.
///
/// The owning driver serializes the controller. It deliberately takes no lock:
/// firmware transactions are already serialized device operations, and locking
/// here would only hide an incorrect concurrent composition.
public struct KMetalFirmwareController: ~Copyable {
  private static let indexBits: UInt64 = 20
  private static let indexMask: UInt64 = (1 << 20) - 1
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  private let slots: UnsafeMutableBufferPointer<KMetalFirmwareImageSlot>
  private var freeHead: Int32 = -1
  public private(set) var adapter: KMetalFirmwareAdapter
  public private(set) var phase: KMetalFirmwarePhase
  /// Images whose admission evidence is held, closed ones included.
  public private(set) var imageCount = 0

  private var operation: KMetalFirmwareOperation = .none
  private var operationTicket: UInt64 = 0
  private var nextTicket: UInt64 = 1
  private var pendingImageRaw: UInt64 = 0
  private var activeImageRaw: UInt64 = 0
  private var phaseBeforeOperation: KMetalFirmwarePhase = .off
  private var suspendedReturnPhase: KMetalFirmwarePhase = .stopped
  private var suspendedWorkWasPreserved = false
  private var resetFreshEpoch: UInt64 = 0

  /// `slots` is pinned caller storage. `initialPhase` must be the adapter's
  /// trusted power state at composition: `.off` or `.stopped` only. A driver
  /// that cannot prove which one applies must power-cycle or reset through its
  /// platform before composing this controller; it may not guess `.running`.
  public init?(
    slots: UnsafeMutableBufferPointer<KMetalFirmwareImageSlot>,
    adapter: KMetalFirmwareAdapter, initialPhase: KMetalFirmwarePhase
  ) {
    guard !slots.isEmpty, slots.count <= 1 << 20,
      initialPhase == .off || initialPhase == .stopped
    else { return nil }
    for index in slots.indices where slots[index].live || slots[index].generation != 0 {
      return nil
    }
    for index in slots.indices {
      slots[index].generation = 1
      slots[index].nextFree = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    self.slots = slots
    self.adapter = adapter
    phase = initialPhase
    phaseBeforeOperation = initialPhase
    freeHead = 0
  }

  private func imageIndex(held raw: UInt64) -> Int? {
    let index = Int(raw & Self.indexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == raw >> Self.indexBits
    else { return nil }
    return index
  }

  private func imageIndex(open raw: UInt64) -> Int? {
    guard let index = imageIndex(held: raw), !slots[index].closed,
      slots[index].epoch == adapter.epoch
    else { return nil }
    return index
  }

  private func imageDescription(_ index: Int) -> KMetalFirmwareDescription {
    let slot = slots[index]
    return KMetalFirmwareDescription(
      allocation: slot.allocation, translation: slot.translation,
      address: slot.address, offset: slot.offset, bytes: slot.bytes,
      interface: slot.interface, firmwareRevision: slot.firmwareRevision,
      digest: slot.digest)
  }

  private mutating func takeTicket(_ operation: KMetalFirmwareOperation) -> KMetalFirmwareTicket? {
    guard self.operation == .none, nextTicket != 0, nextTicket != UInt64.max else { return nil }
    let raw = nextTicket
    nextTicket += 1
    self.operation = operation
    operationTicket = raw
    phaseBeforeOperation = phase
    return KMetalFirmwareTicket(raw: raw)
  }

  /// Admit one frozen verified image for this adapter epoch. Nothing is kept
  /// when the evidence, exact adapter identity or memory composition refuses;
  /// a refused admission writes no slot. The memory extent must be exactly
  /// device-read, frozen, epoch-current and non-wrapping in both allocation
  /// offset and device address.
  public mutating func admit(
    memory: KMetalFirmwareMemoryProof, evidence: KMetalFirmwareEvidence
  ) -> KMetalFirmwareImage? {
    guard phase != .lost, freeHead >= 0,
      evidence.form == .verifiedImage, evidence.verifier != 0,
      evidence.family == adapter.family,
      evidence.hardwareRevision == adapter.hardwareRevision,
      evidence.firmwareRevision != 0, evidence.interface != 0,
      evidence.bytes != 0, !evidence.digest.isZero,
      memory.allocation != 0, memory.translation != 0, memory.bytes == evidence.bytes,
      memory.access == KMetalBufferAccess.deviceRead, memory.frozen,
      memory.slotEpoch == adapter.epoch,
      memory.offset <= UInt64.max - memory.bytes,
      memory.address <= UInt64.max - memory.bytes
    else { return nil }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else { return nil }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].closed = false
    slots[index].epoch = adapter.epoch
    slots[index].allocation = memory.allocation
    slots[index].translation = memory.translation
    slots[index].address = memory.address
    slots[index].offset = memory.offset
    slots[index].bytes = memory.bytes
    slots[index].interface = evidence.interface
    slots[index].firmwareRevision = evidence.firmwareRevision
    slots[index].digest = evidence.digest
    slots[index].uses = 0
    imageCount += 1
    return KMetalFirmwareImage(
      raw: slots[index].generation << Self.indexBits | UInt64(index))
  }

  /// Resolve an open image for the current epoch. A closed or old-epoch image
  /// resolves nowhere even while its memory is still draining.
  public func resolve(_ image: KMetalFirmwareImage) -> KMetalFirmwareDescription? {
    guard let index = imageIndex(open: image.raw) else { return nil }
    return imageDescription(index)
  }

  /// Current externally visible state.
  public func state() -> KMetalFirmwareState {
    let active = activeImageRaw == 0 ? nil : KMetalFirmwareImage(raw: activeImageRaw)
    return KMetalFirmwareState(
      phase: phase, epoch: adapter.epoch, active: active,
      transactionInProgress: operation != .none)
  }

  /// Begin adapter power-on. Positive completion evidence is `.stopped`:
  /// power being present does not imply firmware execution. Exact `.off` is
  /// an honest negative outcome; every other observation is loss.
  public mutating func beginPowerOn() -> KMetalFirmwareTicket? {
    guard phase == .off else { return nil }
    guard let ticket = takeTicket(.powerOn) else { return nil }
    phase = .poweringOn
    return ticket
  }

  /// Begin loading and starting one open image. The family backend uses
  /// `resolve` for the exact bytes and translation it may program. The image
  /// reference count increases before the transaction is visible; it is
  /// removed only by positive drain evidence, including after a refused or
  /// failed start that may have installed device state.
  public mutating func beginStart(_ image: KMetalFirmwareImage) -> KMetalFirmwareTicket? {
    guard phase == .stopped, operation == .none,
      let index = imageIndex(open: image.raw), slots[index].uses != .max,
      let ticket = takeTicket(.start)
    else { return nil }
    slots[index].uses += 1
    pendingImageRaw = image.raw
    phase = .starting
    return ticket
  }

  /// Begin an orderly firmware stop. Power-off and reset are separate
  /// transactions so a family cannot hide power removal inside a stop reply.
  public mutating func beginStop() -> KMetalFirmwareTicket? {
    guard phase == .running else { return nil }
    guard let ticket = takeTicket(.stop) else { return nil }
    phase = .stopping
    return ticket
  }

  /// Begin suspension. Running firmware may carry live execution into the
  /// low-power state only when both the trusted adapter fact and the caller's
  /// positive execution evidence say it is bit-exactly preserved. Otherwise
  /// execution must be drained first. Stopped firmware never carries a
  /// preserved-work claim.
  public mutating func beginSuspend(work: KMetalFirmwareWorkState) -> KMetalFirmwareTicket? {
    guard phase == .running || phase == .stopped else { return nil }
    if phase == .stopped, work == .preserved { return nil }
    if work == .preserved, !adapter.preservesExecutionState { return nil }
    guard let ticket = takeTicket(.suspend) else { return nil }
    suspendedReturnPhase = phase
    suspendedWorkWasPreserved = work == .preserved
    phase = .suspending
    return ticket
  }

  /// Begin resuming a positively suspended adapter. The only successful final
  /// state is the exact phase the adapter suspended from.
  public mutating func beginResume() -> KMetalFirmwareTicket? {
    guard phase == .suspended else { return nil }
    guard let ticket = takeTicket(.resume) else { return nil }
    phase = .resuming
    return ticket
  }

  /// Begin firmware reset. `freshEpoch` zero means exact state reconstruction
  /// within this device epoch. A nonzero value is positive recovery evidence
  /// of a replacement epoch and must be newer; it is adopted only after the
  /// reset completes to `.stopped`, never when the transaction begins.
  public mutating func beginReset(freshEpoch: UInt64 = 0) -> KMetalFirmwareTicket? {
    guard phase == .running || phase == .stopped else { return nil }
    guard freshEpoch == 0 || freshEpoch > adapter.epoch,
      let ticket = takeTicket(.reset)
    else { return nil }
    resetFreshEpoch = freshEpoch
    phase = .resetting
    return ticket
  }

  /// Begin adapter power-off. Running or suspended firmware must first reach
  /// stopped state through explicit evidence; removing power earlier is power
  /// loss, not power management.
  public mutating func beginPowerOff() -> KMetalFirmwareTicket? {
    guard phase == .stopped else { return nil }
    guard let ticket = takeTicket(.powerOff) else { return nil }
    phase = .poweringOff
    return ticket
  }

  private mutating func enterLost() {
    phase = .lost
    operation = .none
    operationTicket = 0
    pendingImageRaw = 0
    activeImageRaw = 0
    resetFreshEpoch = 0
    suspendedWorkWasPreserved = false
  }

  private mutating func finishOperation() {
    operation = .none
    operationTicket = 0
    pendingImageRaw = 0
    resetFreshEpoch = 0
  }

  /// Consume completion evidence for the outstanding transaction. Evidence is
  /// accepted exactly once and only for the live ticket. A legal refusal is an
  /// exact unchanged state (for example a stop request whose device positively
  /// reports it is still running); it is not success. A contradictory or
  /// unknown state is firmware-loss evidence and makes the controller `.lost`
  /// rather than retrying indeterminate work forever.
  public mutating func complete(
    _ ticket: KMetalFirmwareTicket, evidence: KMetalFirmwareTransactionEvidence
  ) -> KMetalFirmwareCompletionStatus {
    guard operation != .none else { return .noOperation }
    guard ticket.raw == operationTicket else { return .wrongTicket }
    let finished = operation
    let prior = phaseBeforeOperation
    let completed: Bool
    let observed: KMetalFirmwareObservedState
    switch evidence {
    case .completed(let state):
      completed = true
      observed = state
    case .refused(let state):
      completed = false
      observed = state
    }
    if observed == .unknown || observed == .lost {
      enterLost()
      return .faulted
    }

    switch finished {
    case .none:
      return .noOperation
    case .powerOn:
      let valid = completed ? observed == .stopped : observed == .off
      guard valid else {
        enterLost()
        return .faulted
      }
      phase = completed ? .stopped : .off
    case .start:
      let valid = completed ? observed == .running : observed == .stopped
      guard valid else {
        enterLost()
        return .faulted
      }
      if completed {
        activeImageRaw = pendingImageRaw
        phase = .running
      } else {
        phase = .stopped
      }
    case .stop:
      let valid = completed ? observed == .stopped : observed == .running
      guard valid else {
        enterLost()
        return .faulted
      }
      if completed {
        activeImageRaw = 0
        phase = .stopped
      } else {
        phase = .running
      }
    case .suspend:
      let priorObserved: KMetalFirmwareObservedState =
        prior == .running ? .running : .stopped
      let valid = completed ? observed == .suspended : observed == priorObserved
      guard valid else {
        enterLost()
        return .faulted
      }
      if completed {
        phase = .suspended
      } else {
        phase = prior
        suspendedWorkWasPreserved = false
      }
    case .resume:
      let expected: KMetalFirmwareObservedState =
        suspendedReturnPhase == .running ? .running : .stopped
      let valid = completed ? observed == expected : observed == .suspended
      guard valid else {
        enterLost()
        return .faulted
      }
      if completed {
        phase = suspendedReturnPhase
      } else {
        phase = .suspended
      }
    case .reset:
      let priorObserved: KMetalFirmwareObservedState =
        prior == .running ? .running : .stopped
      let valid = completed ? observed == .stopped : observed == priorObserved
      guard valid else {
        enterLost()
        return .faulted
      }
      if completed {
        activeImageRaw = 0
        if resetFreshEpoch != 0 { adapter.resetEpoch(resetFreshEpoch) }
        phase = .stopped
      } else {
        phase = prior
      }
    case .powerOff:
      let valid = completed ? observed == .off : observed == .stopped
      guard valid else {
        enterLost()
        return .faulted
      }
      phase = completed ? .off : .stopped
    }
    finishOperation()
    return .accepted
  }

  /// Discard an image admission before any start transaction or firmware
  /// transaction could publish it to the device. This is the rollback half of
  /// a memory-composition operation: admission itself only records immutable
  /// image evidence in driver storage, so a composition that cannot acquire
  /// the paired memory charge/reference can withdraw it without inventing
  /// device-drain evidence. A started, active, pending, closed or stale image
  /// is never discardable through this path.
  public mutating func discardAdmission(_ image: KMetalFirmwareImage) -> Bool {
    guard let index = imageIndex(held: image.raw), !slots[index].closed,
      slots[index].uses == 0, activeImageRaw != image.raw,
      pendingImageRaw != image.raw
    else { return false }
    let generation = slots[index].generation
    slots[index] = KMetalFirmwareImageSlot()
    slots[index].generation = generation
    imageCount -= 1
    if generation < Self.maximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].nextFree = -1
    }
    return true
  }

  /// The number of start-transaction references whose positive device/IOMMU
  /// drain is still outstanding for `image`, or nil for a stale image. This
  /// is serialized composition evidence used before paired memory-reference
  /// mutation; it is not client authority.
  public func undrainedStartReferences(of image: KMetalFirmwareImage) -> UInt32? {
    guard let index = imageIndex(held: image.raw) else { return nil }
    return slots[index].uses
  }

  /// Record one positive device/IOMMU drain of a reference created by a start
  /// transaction. It is refused while that image is the active or pending
  /// firmware or while any firmware transaction is in flight: neither state is
  /// positive drain evidence. Each start transaction needs exactly one such
  /// drain, even when the firmware refused to run after the family may have
  /// installed a translation.
  public mutating func imageReferenceDrained(_ image: KMetalFirmwareImage) -> Bool {
    guard operation == .none, activeImageRaw != image.raw, pendingImageRaw != image.raw,
      let index = imageIndex(held: image.raw), slots[index].uses != 0
    else { return false }
    slots[index].uses -= 1
    return true
  }

  /// Close admission of an image and retire its storage when every start
  /// reference drained and `translationDrained` positively says the device and
  /// IOMMU no longer translate its bytes. From the first call the image cannot
  /// start again, whatever the result; repeating the call with later positive
  /// drain evidence is how retirement completes.
  public mutating func retire(
    _ image: KMetalFirmwareImage, translationDrained: () -> Bool
  ) -> KMetalFirmwareImageRelease {
    guard let index = imageIndex(held: image.raw) else { return .refused }
    slots[index].closed = true
    guard activeImageRaw != image.raw, pendingImageRaw != image.raw,
      slots[index].uses == 0, translationDrained()
    else { return .draining }
    let generation = slots[index].generation
    slots[index] = KMetalFirmwareImageSlot()
    slots[index].generation = generation
    imageCount -= 1
    if generation < Self.maximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].nextFree = -1
    }
    return .released
  }

  /// Positive evidence that device power was removed outside the admitted
  /// power-off transaction. This invalidates any outstanding transaction and
  /// makes the epoch terminal. Execution objects own the exact timeline
  /// failure of their work; this controller owns only firmware and power
  /// state, and deliberately keeps image use counts until their drain proofs.
  public mutating func powerLost() {
    guard phase != .lost else { return }
    enterLost()
  }

  /// Positive firmware fault or hang evidence whose state cannot be exactly
  /// reconstructed. Like power loss this is terminal for the epoch; unlike a
  /// negative transaction completion it does not consume or authenticate the
  /// outstanding transaction.
  public mutating func firmwareFaulted() {
    guard phase != .lost else { return }
    enterLost()
  }

  /// Whether suspended execution state was positively preserved for the
  /// current suspended generation. The flag is cleared on resume, reset,
  /// negative suspension and loss.
  public func preservedExecutionWhileSuspended() -> Bool {
    phase == .suspended && suspendedWorkWasPreserved
  }
}
