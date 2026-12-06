import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate

// What a device in recovery answers, as the host reads it. The layouts are
// the device's (`RecoveryProgram`, "Answers"); an answer that is not one of
// them is refused whole, never guessed at.

/// The answer to `status`.
public struct RecoveryDeviceStatus: Equatable, Sendable {
  /// The recovery kernel is a debug image.
  public var debugImage: Bool
  /// The erase step that is due, when an erase is unfinished.
  public var pendingEraseStep: EraseStep?
  /// A recovery of the slots was interrupted and waits for its train.
  public var recoveryWaiting: Bool
  /// The longest payload the device accepts and sends.
  public var payloadLimit: Int
  public var slotState: SlotStateReport

  init?(_ bytes: UnsafeRawBufferPointer) {
    // Revision 1 answers carried the 48-byte revision-1 slot-state artifact;
    // revision 2 carries the current artifact with its watchdog evidence.
    let artifactBytes = bytes.count > 8 && bytes[0] == 1 ? 48 : slotStateArtifactBytes
    guard bytes.count == 8 + artifactBytes, bytes[0] == 1 || bytes[0] == 2, bytes[1] <= 1,
      bytes[3] & ~1 == 0,
      let slotState = readSlotStateArtifact(UnsafeRawBufferPointer(rebasing: bytes[8...]))
    else { return nil }
    if bytes[2] == 0xff {
      pendingEraseStep = nil
    } else {
      guard let step = EraseStep(rawValue: bytes[2]) else { return nil }
      pendingEraseStep = step
    }
    debugImage = bytes[1] == 1
    recoveryWaiting = bytes[3] == 1
    payloadLimit = Int(word(bytes, 4, 4))
    self.slotState = slotState
  }
}

/// What became of one slot in a recovery.
public enum HostSlotOutcome: Equatable, Sendable {
  /// It held what its boot set signs and was made bootable as it is.
  case repaired
  /// It was written from its train; which parts were.
  case restored(systemImage: Bool, bootSet: Bool)
  /// It is as it was: why repair refused it and why no train restored it.
  case unrecovered(repair: RecoveryReason, restore: RecoveryReason)
}

/// The answer to `recover`.
public enum HostRecovery: Equatable, Sendable {
  /// Both slots have their outcome. `next` is the slot the device boots
  /// (0 A, 1 B), nil when it still boots recovery.
  case finished(a: HostSlotOutcome, b: HostSlotOutcome, next: UInt8?, slotStateRebuilt: Bool)
  /// A slot's train stopped arriving; the next `recover` continues the
  /// fetch from here.
  case interrupted(slot: UInt8, artifact: TrainArtifact, offset: UInt64)
  /// The session refused the recovery: an `recoveryCode(_: RecoveryRefusal)`.
  case refused(code: UInt8)

  init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count == recoveryRecoverAnswerBytes else { return nil }
    switch bytes[0] {
    case 0:
      guard bytes[1] <= 1 || bytes[1] == 0xff, bytes[2] <= 1,
        let a = HostSlotOutcome(bytes, at: 4), let b = HostSlotOutcome(bytes, at: 12)
      else { return nil }
      self = .finished(
        a: a, b: b, next: bytes[1] == 0xff ? nil : bytes[1], slotStateRebuilt: bytes[2] == 1)
    case 1:
      guard bytes[1] <= 1, let artifact = TrainArtifact(rawValue: bytes[2]) else { return nil }
      self = .interrupted(slot: bytes[1], artifact: artifact, offset: word(bytes, 4, 8))
    case 2:
      self = .refused(code: bytes[2])
    default:
      return nil
    }
  }
}

extension HostSlotOutcome {
  init?(_ bytes: UnsafeRawBufferPointer, at offset: Int) {
    switch bytes[offset] {
    case 0: self = .repaired
    case 1:
      guard bytes[offset + 1] & ~3 == 0 else { return nil }
      self = .restored(
        systemImage: bytes[offset + 1] & 1 != 0, bootSet: bytes[offset + 1] & 2 != 0)
    case 2:
      self = .unrecovered(
        repair: RecoveryReason(class: bytes[offset + 2], code: bytes[offset + 3]),
        restore: RecoveryReason(
          class: bytes[offset + 4], code: bytes[offset + 5], artifact: bytes[offset + 6]))
    default: return nil
    }
  }
}

/// The answer to `erase` and `continueErase`.
public enum HostErase: Equatable, Sendable {
  case erased
  /// The secure element did not confirm the credential.
  case credentialRejected
  /// The secure element takes no more attempts for now.
  case lockedOut
  /// The session refused the erase: a `recoveryCode(_: RecoveryRefusal)`.
  case refused(code: UInt8)
  /// A step failed; the erase stays unfinished and `continueErase` resumes it.
  case stopped(EraseStep)

  init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count == recoveryEraseAnswerBytes else { return nil }
    switch (bytes[0], bytes[1]) {
    case (0, _): self = .erased
    case (1, 1): self = .credentialRejected
    case (1, 2): self = .lockedOut
    case (2, let code): self = .refused(code: code)
    case (3, let raw):
      guard let step = EraseStep(rawValue: raw) else { return nil }
      self = .stopped(step)
    default: return nil
    }
  }
}

/// The answer to `export`, with what the host kept. Each field is a set of
/// `1 << DiagnosticArtifact.rawValue`.
public struct HostExport: Equatable, Sendable {
  /// What the device counts as exported: sent whole and kept by the host.
  public var exported: UInt8
  /// The device holds none.
  public var absent: UInt8
  /// The device's session does not let it leave.
  public var withheld: UInt8
  /// Reading or sending it failed, or the host did not keep it.
  public var failed: UInt8
  /// What the host's store kept: whole, of the size announced, with the
  /// digest the device gave.
  public var kept: UInt8

  public func contains(_ set: UInt8, _ artifact: DiagnosticArtifact) -> Bool {
    set & (1 << artifact.rawValue) != 0
  }
}

func word(_ bytes: UnsafeRawBufferPointer, _ offset: Int, _ count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[offset + index]) << (UInt64(index) * 8) }
  return value
}
