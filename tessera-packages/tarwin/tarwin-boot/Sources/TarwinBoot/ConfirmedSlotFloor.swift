/// Advance the rollback floor only for an authenticated, confirmed slot.
///
/// The caller must obtain `slot` from protected persistent state and must
/// authenticate the same slot's boot set and security version under the
/// active policy. The confirmation must apply to that exact boot set; a
/// replacement must not inherit a previous boot set's success flag.
/// The TPM, its command buffer and authorization must remain
/// exclusive and protected as required by `advanceTPMSecurityFloor`.
///
/// A false result after an attempted increment does not prove that the TPM
/// counter was unchanged. Reread and reauthorize before any retry.
public func advanceConfirmedSlotSecurityFloor<P: TpmPort>(
  _ port: inout P, slot: SlotState, authenticated: Bool, version: UInt64,
  index: UInt32, name: UnsafeRawBufferPointer, platformAuthorization: UnsafeRawBufferPointer,
  incrementBudget: UInt64, writer: TPMCounterWriter = .platformHierarchy
) -> Bool {
  guard slot.tries <= 3, slot.confirmed, authenticated else { return false }
  return advanceTPMSecurityFloor(
    &port, index: index, name: name, platformAuthorization: platformAuthorization,
    confirmedVersion: version, incrementBudget: incrementBudget, writer: writer)
}

/// `advanceConfirmedSlotSecurityFloor` where the floor is a monotonic
/// counter of a SoC secure element (decision BO-080). The counter is read
/// first: one already at `version` needs no write, and one past it is a
/// boot set that should have been refused, so nothing is written either.
///
/// A false result after an attempted advance does not prove the counter
/// was unchanged. Read it again before any retry.
public func advanceConfirmedSlotSecurityFloor<R: SecureElementRegisters>(
  secureElement element: inout SecureElementMailbox<R>, counter: UInt32, slot: SlotState,
  authenticated: Bool, version: UInt64
) -> Bool {
  guard slot.tries <= 3, slot.confirmed, authenticated,
    let floor = element.counter(counter), floor <= version
  else { return false }
  return floor == version || element.advanceCounter(counter, to: version)
}
