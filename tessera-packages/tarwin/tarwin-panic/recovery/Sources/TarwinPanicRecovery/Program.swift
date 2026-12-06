import TarwinBoot
import TarwinPanic
import TarwinUpdate

// Tarwin §30.3: the program the recovery boot set's kernel runs. It holds
// the one `RecoverySession`, the device's parts and the link to a host, and
// performs what the host asks through this module's operations (decision
// PN-053). It offers nothing else: no shell, no read or write of memory or
// storage by address, no request that reaches user data other than erasing
// it.

/// The parts of a device the recovery program works on. The recovery boot
/// set's composition supplies them.
public protocol RecoveryMachine {
  associatedtype Authority: TrainAuthority
  associatedtype Drivers: RequiredDriverInventory
  associatedtype Images: SlotSystemInspector
  associatedtype Snapshots: SystemVolumeInspector
  associatedtype BootSets: BootSetStore
  associatedtype Slots: ProtectedSlotStore
  associatedtype Element: EraseDevice
  associatedtype Diagnostics: DiagnosticSource
  associatedtype Carried: SlotTrainSource
  associatedtype Audit: RecoveryAudit

  var authority: Authority { get }
  var drivers: Drivers { get }
  var images: Images { get set }
  var snapshots: Snapshots { get set }
  var bootSets: BootSets { get set }
  var slots: Slots { get set }
  /// The secure element and the user-data volume.
  var element: Element { get set }
  var diagnostics: Diagnostics { get set }
  /// Whether the hardware watchdog says the previous boot ended in its
  /// reset, preserved by the boot composition for recovery. Nil means no
  /// dependable indication exists; it must never mean "no reset".
  var watchdogResetIndication: Bool? { get }
  /// The trains the device carries (`NoCarriedTrains` when it has none); a
  /// slot it has none for is fetched from the host.
  var carried: Carried { get set }
  /// The recovery kernel's bounded operation audit. The program records the
  /// requests it accepts and their outcomes here; the composition normally
  /// makes the same memory the recovery-log diagnostic artifact.
  var audit: Audit { get set }
}

extension RecoveryMachine {
  /// A composition that has not yet preserved the indication exports the
  /// fact as unknown rather than as a false negative.
  public var watchdogResetIndication: Bool? { nil }
}

/// What one call of `RecoveryProgram.serve` did.
public enum RecoveryServed: Equatable, Sendable {
  /// A request was performed and answered; this is the request.
  case answered(RecoveryFrameKind)
  /// A frame was refused and the host told why.
  case rejected(RecoveryRejection)
  /// The host asked for a restart and was answered: reset the machine.
  case restart
  /// Nothing arrived, or an answer could not be sent.
  case linkLost
}

/// Bytes of the answers to `status`, `recover`, `erase` and `export`.
public var recoveryStatusAnswerBytes: Int { 8 + slotStateArtifactBytes }
public var recoveryRecoverAnswerBytes: Int { 20 }
public var recoveryEraseAnswerBytes: Int { 4 }
public var recoveryExportAnswerBytes: Int { 4 }

/// The least frame memory a program runs in.
public var recoveryProgramFrameBytes: Int {
  recoveryFrameHeaderBytes + 64 + controlAreaBytes
}

public struct RecoveryProgram<M: RecoveryMachine, L: RecoveryLink>: ~Copyable {
  public var machine: M
  public var link: L
  var session: RecoverySession
  var recovery = DeviceRecovery()
  var download: TrainDownload
  var fromHost: UInt8 = 0
  /// Requests, answers and export data.
  let data: FrameArea
  /// What the device sends and awaits in the middle of a request.
  let control: FrameArea

  /// Nil unless the kernel was booted from the recovery boot set, `frame`
  /// holds at least `recoveryProgramFrameBytes` and `staging` a manifest and
  /// its signature. `staging` holds one train while it is authenticated;
  /// `frame` bounds the payload of every frame in either direction.
  // Invariant: staging and frame memory is caller-owned, valid for its count and non-overlapping, and every bounded payload range is checked before use.
  public init?(
    bootSlot: TarwinPanic.BootSlot, image: KernelImageKind, machine: consuming M,
    link: consuming L, staging: UnsafeMutableRawBufferPointer,
    frame: UnsafeMutableRawBufferPointer
  ) {
    guard let session = RecoverySession(bootSlot: bootSlot, image: image),
      frame.count >= recoveryProgramFrameBytes,
      UInt64(frame.count) <= UInt64(UInt32.max),
      let download = unsafe TrainDownload(staging: staging)
    else { return nil }
    self.session = session
    self.download = download
    self.machine = machine
    self.link = link
    let split = frame.count - controlAreaBytes
    data = unsafe FrameArea(memory: UnsafeMutableRawBufferPointer(rebasing: frame[0..<split]))
    control = unsafe FrameArea(memory: UnsafeMutableRawBufferPointer(rebasing: frame[split...]))
    self.machine.audit.note(
      RecoveryAuditEvent(
        kind: .boot, outcome: .started, subject: UInt64(bootSlot.rawValue),
        detail: UInt64(image.rawValue)))
  }

  /// The erase step that is due, when an erase is unfinished.
  public var pendingEraseStep: EraseStep? { session.pendingEraseStep }

  // MARK: The operations

  /// Recover both slots (`recoverSlots`). A recovery a source interrupted is
  /// continued by the next call.
  public mutating func recoverBothSlots() -> DeviceRecoveryResult {
    let authority = machine.authority
    let drivers = machine.drivers
    var images = machine.images
    var snapshots = machine.snapshots
    var bootSets = machine.bootSets
    var slots = machine.slots
    var trains = ProgramTrains(
      carried: machine.carried,
      host: HostTrains(link: link, control: control, most: data.capacity), fromHost: fromHost)
    let result = recoverSlots(
      &recovery, session: &session, trains: &trains, download: &download, chunk: data.capacity,
      authority: authority, drivers: drivers, images: &images, snapshots: &snapshots,
      bootSets: &bootSets, slots: &slots)
    machine.images = images
    machine.snapshots = snapshots
    machine.bootSets = bootSets
    machine.slots = slots
    machine.carried = trains.carried
    link = trains.host.link
    fromHost = trains.fromHost
    if case .finished = result { recovery = DeviceRecovery() }
    return result
  }

  /// Erase the device after the secure element confirms `credential`
  /// (`eraseDevice`).
  // Invariant: staging and frame memory is caller-owned, valid for its count and non-overlapping, and every bounded payload range is checked before use.
  public mutating func erase(credential: UnsafeRawBufferPointer) -> EraseResult {
    var element = machine.element
    let result = unsafe eraseDevice(session: &session, credential: credential, device: &element)
    machine.element = element
    return result
  }

  /// Run what is left of an erase a failed step stopped (`continueErase`).
  public mutating func resumeErase() -> EraseResult {
    var element = machine.element
    let result = continueErase(session: &session, device: &element)
    machine.element = element
    return result
  }

  /// Export the permitted diagnostics to `sink` (`exportDiagnostics`).
  // Invariant: staging and frame memory is caller-owned, valid for its count and non-overlapping, and every bounded payload range is checked before use.
  public mutating func export<K: DiagnosticSink>(
    to sink: inout K, scratch: UnsafeMutableRawBufferPointer
  ) -> DiagnosticExportReport {
    var source = machine.diagnostics
    var bootSets = machine.bootSets
    var slots = machine.slots
    let report = unsafe exportDiagnostics(
      session: session, source: &source, sink: &sink, authority: machine.authority,
      bootSets: &bootSets, slots: &slots,
      watchdogResetIndication: machine.watchdogResetIndication, scratch: scratch)
    machine.diagnostics = source
    machine.bootSets = bootSets
    machine.slots = slots
    return report
  }

  // MARK: The host's requests

  /// Take one frame from the host and act on it.
  ///
  /// Bytes that are not a frame are passed over until one begins. A frame
  /// that cannot be acted on is answered `rejected` and changes nothing.
  // Invariant: staging and frame memory is caller-owned, valid for its count and non-overlapping, and every bounded payload range is checked before use.
  public mutating func serve() -> RecoveryServed {
    guard unsafe link.receive(into: data.header) else { return .linkLost }
    var header = unsafe readRecoveryFrameHeader(UnsafeRawBufferPointer(data.header))
    while header == nil {
      let bytes = unsafe data.header
      for index in 1..<bytes.count { unsafe bytes[index - 1] = unsafe bytes[index] }
      guard
        unsafe link.receive(
          into: UnsafeMutableRawBufferPointer(rebasing: bytes[(bytes.count - 1)...]))
      else { return .linkLost }
      header = unsafe readRecoveryFrameHeader(UnsafeRawBufferPointer(bytes))
    }
    guard let header else { return .linkLost }
    guard header.wellFormed else { return reject(.malformed) }
    guard UInt64(header.payloadBytes) <= UInt64(data.capacity) else { return reject(.tooLong) }
    let count = Int(header.payloadBytes)
    let payload = unsafe UnsafeMutableRawBufferPointer(rebasing: data.payload[0..<count])
    guard unsafe link.receive(into: payload) else { return .linkLost }
    let sound =
      unsafe recoveryFrameChecksum(
        header: UnsafeRawBufferPointer(data.header), payload: UnsafeRawBufferPointer(payload))
      == header.checksum
    guard let kind = RecoveryFrameKind(rawValue: header.kind) else {
      unsafe scrub(payload)
      return reject(sound ? .unknownKind : .checksum)
    }
    let request: Bool
    switch kind {
    case .status, .recover, .erase, .continueErase, .export, .restart: request = true
    default: request = false
    }
    guard sound, !request || kind == .erase || count == 0 else {
      // Whatever it was, it may have been a credential.
      unsafe scrub(payload)
      return reject(sound ? .malformed : .checksum)
    }

    machine.audit.note(
      RecoveryAuditEvent(
        kind: auditKind(kind), outcome: .started, subject: UInt64(kind.rawValue),
        detail: UInt64(count)))
    switch kind {
    case .status:
      machine.audit.note(RecoveryAuditEvent(kind: .status, outcome: .answered))
      return answer(kind, .statusAnswer, statusAnswer())
    case .recover:
      let result = recoverBothSlots()
      noteRecovery(result)
      return answer(kind, .recoverAnswer, encode(result))
    case .erase:
      let result = unsafe erase(credential: UnsafeRawBufferPointer(payload))
      unsafe scrub(payload)
      noteErase(result)
      return answer(kind, .eraseAnswer, encode(result))
    case .continueErase:
      let result = resumeErase()
      noteErase(result)
      return answer(kind, .eraseAnswer, encode(result))
    case .export:
      var sink = HostSink(link: link, data: data, control: control)
      let report = unsafe export(to: &sink, scratch: data.payload)
      link = sink.link
      machine.audit.note(
        RecoveryAuditEvent(
          kind: .export, outcome: report.failed == 0 ? .finished : .failed,
          subject: UInt64(report.exported) | (UInt64(report.absent) << 8),
          detail: UInt64(report.withheld) | (UInt64(report.failed) << 8)))
      let out = unsafe data.payload
      unsafe out[0] = report.exported
      unsafe out[1] = report.absent
      unsafe out[2] = report.withheld
      unsafe out[3] = report.failed
      return answer(kind, .exportAnswer, recoveryExportAnswerBytes)
    case .restart:
      // A device restarted in the middle of an erase would look erased to
      // nothing that asks and hold user data blocks still.
      let refused = session.pendingEraseStep != nil
      machine.audit.note(
        RecoveryAuditEvent(
          kind: .restart, outcome: refused ? .refused : .answered,
          subject: refused ? 1 : 0))
      unsafe data.payload[0] = refused ? 1 : 0
      guard data.send(.restartAnswer, 1, on: &link) else { return .linkLost }
      return refused ? .answered(kind) : .restart
    case .trainData, .trainUnavailable, .artifactVerdict:
      unsafe scrub(payload)
      return reject(.unexpected)
    case .statusAnswer, .recoverAnswer, .eraseAnswer, .exportAnswer, .restartAnswer, .rejected,
      .trainRead, .artifactBegin, .artifactData, .artifactEnd, .artifactAbandon:
      unsafe scrub(payload)
      return reject(.unknownKind)
    }
  }

  // Invariant: staging and frame memory is caller-owned, valid for its count and non-overlapping, and every bounded payload range is checked before use.
  private func scrub(_ bytes: UnsafeMutableRawBufferPointer) {
    for index in 0..<bytes.count { unsafe bytes[index] = 0 }
  }

  // Invariant: staging and frame memory is caller-owned, valid for its count and non-overlapping, and every bounded payload range is checked before use.
  private mutating func reject(_ why: RecoveryRejection) -> RecoveryServed {
    machine.audit.note(
      RecoveryAuditEvent(kind: .rejected, outcome: .refused, subject: UInt64(why.rawValue)))
    unsafe data.payload[0] = why.rawValue
    return data.send(.rejected, 1, on: &link) ? .rejected(why) : .linkLost
  }

  private func auditKind(_ kind: RecoveryFrameKind) -> RecoveryAuditKind {
    switch kind {
    case .status: return .status
    case .recover: return .recover
    case .erase, .continueErase: return .erase
    case .export: return .export
    case .restart: return .restart
    default: return .rejected
    }
  }

  /// The recovery log's stable encoding of `RecoveryRefusal`, which is not
  /// itself a raw-valued wire enum. These numbers are part of the log format.
  private func auditRefusalCode(_ refusal: RecoveryRefusal) -> UInt64 {
    switch refusal {
    case .notASystemSlot: return 1
    case .signatureInvalid: return 2
    case .belowRollbackVersion: return 3
    case .wrongTarget: return 4
    case .slotDamaged: return 5
    case .credentialNotConfirmed: return 6
    case .busy: return 7
    }
  }

  private func auditVerdictCode(_ verdict: CredentialVerdict) -> UInt64 {
    switch verdict {
    case .confirmed: return 0
    case .rejected: return 1
    case .lockedOut: return 2
    case .notEnrolled: return 3
    }
  }

  private func auditSlotOutcomeCode(_ outcome: SlotRecoveryOutcome) -> UInt64 {
    switch outcome {
    case .repaired: return 0
    case .restored: return 1
    case .unrecovered: return 2
    }
  }

  private mutating func noteRecovery(_ result: DeviceRecoveryResult) {
    switch result {
    case .finished(let a, let b, let bootsNext, let rebuilt):
      machine.audit.note(
        RecoveryAuditEvent(
          kind: .recover, outcome: .finished, subject: UInt64(bootsNext?.rawValue ?? 0xff),
          detail: auditSlotOutcomeCode(a) | (auditSlotOutcomeCode(b) << 8)
            | ((rebuilt ? UInt64(1) : UInt64(0)) << 16)))
    case .interrupted(let slot, let artifact, let offset):
      machine.audit.note(
        RecoveryAuditEvent(
          kind: .recover, outcome: .interrupted,
          subject: UInt64(slot.rawValue) | (UInt64(artifact.rawValue) << 8), detail: offset))
    case .refused(let refusal):
      machine.audit.note(
        RecoveryAuditEvent(
          kind: .recover, outcome: .refused, detail: auditRefusalCode(refusal)))
    }
  }

  private mutating func noteErase(_ result: EraseResult) {
    switch result {
    case .erased:
      machine.audit.note(RecoveryAuditEvent(kind: .erase, outcome: .finished, subject: 0))
    case .notConfirmed(let verdict):
      machine.audit.note(
        RecoveryAuditEvent(
          kind: .erase, outcome: .refused, subject: 1, detail: auditVerdictCode(verdict)))
    case .refused(let refusal):
      machine.audit.note(
        RecoveryAuditEvent(
          kind: .erase, outcome: .refused, subject: 2, detail: auditRefusalCode(refusal)))
    case .stopped(let step):
      machine.audit.note(
        RecoveryAuditEvent(
          kind: .erase, outcome: .interrupted, subject: 3, detail: UInt64(step.rawValue)))
    }
  }

  private mutating func answer(
    _ request: RecoveryFrameKind, _ kind: RecoveryFrameKind, _ count: Int
  ) -> RecoveryServed {
    data.send(kind, count, on: &link) ? .answered(request) : .linkLost
  }

  // MARK: Answers
  //
  // `statusAnswer`, 64 bytes:
  //      0  u8   answer revision, 2 (revision 1 was 56 bytes and carried the
  //             48-byte slot-state artifact without watchdog evidence)
  //      1  u8   image kind: 0 release, 1 debug
  //      2  u8   the erase step that is due, 0xff when no erase is unfinished
  //      3  u8   bit 0: a recovery of the slots is waiting for its train
  //      4  u32  the longest payload the device accepts and sends
  //      8  the slot-state artifact (`writeSlotStateArtifact`)
  // Invariant: staging and frame memory is caller-owned, valid for its count and non-overlapping, and every bounded payload range is checked before use.
  private mutating func statusAnswer() -> Int {
    let out = unsafe data.payload
    unsafe out[0] = 2
    unsafe out[1] = session.image.rawValue
    unsafe out[2] = session.pendingEraseStep?.rawValue ?? 0xff
    unsafe out[3] = recovery == DeviceRecovery() ? 0 : 1
    unsafe put32(out, 4, UInt32(data.capacity))
    var bootSets = machine.bootSets
    var slots = machine.slots
    _ = unsafe writeSlotStateArtifact(
      authority: machine.authority, bootSets: &bootSets, slots: &slots,
      watchdogResetIndication: machine.watchdogResetIndication,
      into: UnsafeMutableRawBufferPointer(rebasing: out[8..<recoveryStatusAnswerBytes]))
    machine.bootSets = bootSets
    machine.slots = slots
    return recoveryStatusAnswerBytes
  }

  // `recoverAnswer`, 20 bytes; what is not named is zero:
  //      0  u8   0 finished, 1 interrupted, 2 refused
  //   finished:
  //      1  u8   the slot that boots next, 0xff when neither does
  //      2  u8   1 when protected slot state was written anew
  //      4  slot A's outcome, 8 bytes; 12 slot B's:
  //           0  u8  0 repaired, 1 restored, 2 unrecovered
  //           1  u8  restored: bit 0 the system image was written, bit 1 the
  //                  boot set
  //           2  why repair refused it (class, code), unrecovered only
  //           4  why its train did not restore it (class, code, artifact)
  //   interrupted:
  //      1  u8   the slot whose train stopped
  //      2  u8   the `TrainArtifact` being fetched
  //      4  u64  the offset the fetch continues from
  //   refused:
  //      1  why (class, code)
  // Invariant: staging and frame memory is caller-owned, valid for its count and non-overlapping, and every bounded payload range is checked before use.
  private func encode(_ result: DeviceRecoveryResult) -> Int {
    let out = unsafe data.payload
    for index in 0..<recoveryRecoverAnswerBytes { unsafe out[index] = 0 }
    switch result {
    case .finished(let a, let b, let next, let rebuilt):
      unsafe out[1] = next?.rawValue ?? 0xff
      unsafe out[2] = rebuilt ? 1 : 0
      encode(a, at: 4)
      encode(b, at: 12)
    case .interrupted(let slot, let artifact, let offset):
      unsafe out[0] = 1
      unsafe out[1] = slot.rawValue
      unsafe out[2] = artifact.rawValue
      unsafe put64(out, 4, offset)
    case .refused(let refusal):
      unsafe out[0] = 2
      unsafe out[1] = 1
      unsafe out[2] = recoveryCode(refusal)
    }
    return recoveryRecoverAnswerBytes
  }

  // Invariant: staging and frame memory is caller-owned, valid for its count and non-overlapping, and every bounded payload range is checked before use.
  private func encode(_ outcome: SlotRecoveryOutcome, at offset: Int) {
    let out = unsafe data.payload
    switch outcome {
    case .repaired: unsafe out[offset] = 0
    case .restored(let rewrote):
      unsafe out[offset] = 1
      unsafe out[offset + 1] = (rewrote.systemImage ? 1 : 0) | (rewrote.bootSet ? 2 : 0)
    case .unrecovered(let why):
      unsafe out[offset] = 2
      let repair = recoveryReason(why.repair)
      unsafe out[offset + 2] = repair.class
      unsafe out[offset + 3] = repair.code
      let restore: RecoveryReason
      switch why.restore {
      case .refused(let refusal): restore = recoveryReason(refusal)
      case .train(let refusal): restore = recoveryReason(refusal)
      }
      unsafe out[offset + 4] = restore.class
      unsafe out[offset + 5] = restore.code
      unsafe out[offset + 6] = restore.artifact
    }
  }

  // `eraseAnswer`, 4 bytes:
  //      0  u8   0 erased, 1 the credential was not confirmed, 2 refused,
  //              3 a step failed
  //      1  u8   not confirmed: 1 rejected, 2 locked out; refused: the
  //              session's refusal; a step failed: the `EraseStep`
  // Invariant: staging and frame memory is caller-owned, valid for its count and non-overlapping, and every bounded payload range is checked before use.
  private func encode(_ result: EraseResult) -> Int {
    let out = unsafe data.payload
    for index in 0..<recoveryEraseAnswerBytes { unsafe out[index] = 0 }
    switch result {
    case .erased: break
    case .notConfirmed(let verdict):
      unsafe out[0] = 1
      switch verdict {
      case .rejected: unsafe out[1] = 1
      case .lockedOut: unsafe out[1] = 2
      case .confirmed, .notEnrolled: unsafe out[1] = 0
      }
    case .refused(let refusal):
      unsafe out[0] = 2
      unsafe out[1] = recoveryCode(refusal)
    case .stopped(let step):
      unsafe out[0] = 3
      unsafe out[1] = step.rawValue
    }
    return recoveryEraseAnswerBytes
  }
}

/// Why something was refused, as an answer states it: a class and a code
/// within it, and for a train's download the artifact concerned.
///
/// Class 1, the session's rules: 1 not a system slot, 2 signature invalid,
/// 3 below the anti-rollback version, 4 wrong target, 5 slot damaged,
/// 6 credential not confirmed, 7 busy.
/// Class 2, protected slot state could not be written: code 0.
/// Class 3, the reinstallation: 1 not recovery, 2 not a whole image, 3 slot
/// state uncertain, 4 format failed, 5 download incomplete.
/// Class 4, the train was refused as an update's would be: the codes of
/// `recoveryCode(_: TrainInstallRefusal)`.
/// Class 5, the train's download: 1 manifest malformed, 2 manifest
/// signature, 3 not newer, 4 wrong slot, 5 staging too small, 6 truncated,
/// 7 corrupt, 8 transport fault, 9 base not held, 10 system image in use,
/// 11 a required driver blocks the train; 6 to 8 name the artifact.
public struct RecoveryReason: Equatable, Sendable {
  public var `class`: UInt8
  public var code: UInt8
  public var artifact: UInt8

  public init(class: UInt8, code: UInt8, artifact: UInt8 = 0) {
    self.class = `class`
    self.code = code
    self.artifact = artifact
  }
}

public func recoveryCode(_ refusal: RecoveryRefusal) -> UInt8 {
  switch refusal {
  case .notASystemSlot: return 1
  case .signatureInvalid: return 2
  case .belowRollbackVersion: return 3
  case .wrongTarget: return 4
  case .slotDamaged: return 5
  case .credentialNotConfirmed: return 6
  case .busy: return 7
  }
}

public func recoveryCode(_ refusal: TrainInstallRefusal) -> UInt8 {
  switch refusal {
  case .manifestMalformed: return 1
  case .manifestSignature: return 2
  case .trainNotNewer: return 3
  case .wrongSlot: return 4
  case .driverBlocks: return 5
  case .bootSetCorrupt: return 6
  case .bootSetSignature: return 7
  case .bootSetRollback: return 8
  case .bootSetMismatch: return 9
  case .deltaCorrupt: return 10
  case .deltaMalformed: return 11
  case .deltaMismatch: return 12
  case .slotStateUnreadable: return 13
  case .updatePending: return 14
  case .baseSnapshotMissing: return 15
  case .deltaApplyFailed: return 16
  case .snapshotRootMismatch: return 17
  case .snapshotPublishFailed: return 18
  case .bootSetWriteFailed: return 19
  case .slotArmRejected: return 20
  case .slotArmUncertain: return 21
  case .systemImageInUse: return 22
  case .formatFailed: return 23
  }
}

public func recoveryReason(_ refusal: SlotRecoveryRefusal) -> RecoveryReason {
  switch refusal {
  case .session(let refusal): return RecoveryReason(class: 1, code: recoveryCode(refusal))
  case .slotStateUncertain: return RecoveryReason(class: 2, code: 0)
  case .reinstall(let refusal):
    switch refusal {
    case .notRecovery: return RecoveryReason(class: 3, code: 1)
    case .notAWholeImage: return RecoveryReason(class: 3, code: 2)
    case .slotStateUncertain: return RecoveryReason(class: 3, code: 3)
    case .formatFailed: return RecoveryReason(class: 3, code: 4)
    case .downloadIncomplete: return RecoveryReason(class: 3, code: 5)
    case .train(let refusal): return RecoveryReason(class: 4, code: recoveryCode(refusal))
    }
  }
}

public func recoveryReason(_ refusal: TrainDownloadRefusal) -> RecoveryReason {
  switch refusal {
  case .manifestMalformed: return RecoveryReason(class: 5, code: 1)
  case .manifestSignature: return RecoveryReason(class: 5, code: 2)
  case .trainNotNewer: return RecoveryReason(class: 5, code: 3)
  case .wrongSlot: return RecoveryReason(class: 5, code: 4)
  case .stagingTooSmall: return RecoveryReason(class: 5, code: 5)
  case .truncated(let artifact):
    return RecoveryReason(class: 5, code: 6, artifact: artifact.rawValue)
  case .corrupt(let artifact): return RecoveryReason(class: 5, code: 7, artifact: artifact.rawValue)
  case .transportFault(let artifact):
    return RecoveryReason(class: 5, code: 8, artifact: artifact.rawValue)
  case .baseNotHeld: return RecoveryReason(class: 5, code: 9)
  case .systemImageInUse: return RecoveryReason(class: 5, code: 10)
  case .driverBlocks: return RecoveryReason(class: 5, code: 11)
  }
}
