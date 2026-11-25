import TarwinPanic

// Tarwin §30.3: "erase the device after confirming the user's credential".
// `RecoverySession` holds the rule (no erase without the secure element's
// confirmation in this session) and the order of the steps; this performs
// them against the secure element and the user-data volume.

/// The secure element and the user-data volume, as an erase uses them. Every
/// step is idempotent: repeating one that completed, or that was cut short,
/// completes it.
public protocol EraseDevice {
  /// Ask the secure element whether `credential` is the user's. It counts
  /// attempts and enforces delays itself; the bytes go nowhere else.
  mutating func checkCredential(_ credential: UnsafeRawBufferPointer) -> CredentialVerdict
  /// Destroy the volume and class keys held by the secure element.
  mutating func destroyKeys() -> Bool
  /// Remove the user's credential enrollment.
  mutating func removeCredential() -> Bool
  /// Discard every block of the user-data volume.
  mutating func discardUserData() -> Bool
}

public enum EraseResult: Equatable, Sendable {
  /// Every step completed. The slots must be reinstalled before one boots.
  case erased
  /// The secure element rejected the credential or is locked out. Nothing
  /// was erased.
  case notConfirmed(CredentialVerdict)
  /// The session's rules refused. Nothing was erased by this call.
  case refused(RecoveryRefusal)
  /// `step` failed; the steps before it are done. `continueErase` resumes.
  case stopped(at: EraseStep)
}

/// Erase the device: confirm `credential` with the secure element, then
/// destroy the keys, remove the enrollment and discard the user data, in
/// that order. A device on which no credential is enrolled has none to
/// confirm and is erased (decision PN-023).
// Invariant: the credential buffer is valid for this call and is never retained by the device.
public func eraseDevice<D: EraseDevice>(
  session: inout RecoverySession, credential: UnsafeRawBufferPointer, device: inout D
) -> EraseResult {
  guard session.pendingEraseStep == nil else { return .refused(.busy) }
  let verdict = unsafe device.checkCredential(credential)
  guard session.credentialChecked(verdict) else { return .notConfirmed(verdict) }
  if case .failure(let refusal) = session.beginErase() { return .refused(refusal) }
  return continueErase(session: &session, device: &device)
}

/// Run the steps of the session's erase that are still due. An erase that
/// was cut by a reset is not resumed this way: its session is gone, the keys
/// it destroyed are gone, and the device is erased again from the start.
public func continueErase<D: EraseDevice>(
  session: inout RecoverySession, device: inout D
) -> EraseResult {
  guard var step = session.pendingEraseStep else { return .refused(.credentialNotConfirmed) }
  while step != .finished {
    let done: Bool
    switch step {
    case .destroyKeys: done = device.destroyKeys()
    case .removeCredential: done = device.removeCredential()
    case .discardUserData: done = device.discardUserData()
    case .finished: done = true
    }
    guard done, let next = session.eraseStepCompleted(step) else { return .stopped(at: step) }
    step = next
  }
  return .erased
}
