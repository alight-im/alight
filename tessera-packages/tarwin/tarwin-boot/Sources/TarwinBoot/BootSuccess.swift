/// Confirm the normal-slot boot described by the kernel's boot information
/// block after `tessera.init` has brought up the required system services.
///
/// This is the runtime half of Tarwin §6.5. The boot information block is the
/// kernel's immutable evidence of which slot tarboot selected; validating it
/// here binds the success write to that boot path rather than to an unrelated
/// caller-supplied slot number. Recovery boots (slot value 2) are never marked
/// as normal-slot successes. The protected store must be exclusively held for
/// the operation.
///
/// This function deliberately does not advance the TPM rollback floor. Tarwin
/// assigns that irreversible transition to tarboot after a later boot has
/// selected and authenticated the same confirmed slot's boot set; performing
/// it in init would move both the actor and the power-loss ordering away from
/// the specification.
public func confirmRuntimeBootSuccess<S: ProtectedSlotStore>(
  info: BootInfo, store: inout S
) -> ProtectedBootConfirmation {
  guard validBootInfo(info), let slot = BootSlot(rawValue: info.slot)
  else { return .rejected }
  return confirmProtectedBootSuccess(&store, slot: slot)
}
