import Tarboot
import TarwinBoot
import TarwinLoader

/// An independently protected confirmation binding for a specific W0 boot set.
///
/// Implementations must authenticate durable confirmation for the exact slot,
/// version and archive digest, established only after that boot succeeds.
/// Replacing a slot must not inherit an earlier boot set's confirmation.
/// This protocol does not define a persistent representation.
public protocol ConfirmedW0Store: ProtectedSlotStore {
  mutating func confirms(slot: BootSlot, version: UInt64, archiveDigest: BlakeCv) -> Bool
}

private func confirmedSlot<S: ConfirmedW0Store>(_ store: inout S, kernel: W0Kernel) -> SlotState? {
  guard let state = store.read(), state.active == kernel.slot, state.active <= 1,
    state.a.tries <= 3, state.b.tries <= 3, let identity = BootSlot(rawValue: state.active)
  else { return nil }
  let slot = state.active == 0 ? state.a : state.b
  guard slot.confirmed, store.confirms(
    slot: identity, version: kernel.securityVersion, archiveDigest: kernel.archiveDigest)
  else { return nil }
  return slot
}

/// Advance the floor for the authenticated W0 set in the confirmed active slot.
///
/// Hold the protected store and TPM exclusively, pin the authorized archive,
/// protect the complete TPM access path, and supply independent counter and
/// authorization policy. False after an increment may mean it committed;
/// reread and reauthorize before any retry. This is the QEMU W0 policy, not a
/// release boot-set verifier.
public func advanceConfirmedW0SecurityFloor<P: TpmPort, S: ConfirmedW0Store>(
  _ port: inout P, store: inout S, kernel: W0Kernel, index: UInt32,
  name: UnsafeRawBufferPointer, platformAuthorization: UnsafeRawBufferPointer,
  incrementBudget: UInt64
) -> Bool {
  guard let slot = confirmedSlot(&store, kernel: kernel) else { return false }
  return advanceConfirmedSlotSecurityFloor(
    &port, slot: slot, authenticated: true, version: kernel.securityVersion, index: index,
    name: name, platformAuthorization: platformAuthorization, incrementBudget: incrementBudget)
}

#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  /// UEFI TCG2 variant; valid only while firmware boot services are live.
  @available(macOS 26, *)
  @unsafe public func advanceConfirmedW0SecurityFloor<S: ConfirmedW0Store>(
    firmware: borrowing FirmwareBootServices, store: inout S, kernel: W0Kernel, index: UInt32,
    name: UnsafeRawBufferPointer, platformAuthorization: UnsafeRawBufferPointer,
    incrementBudget: UInt64
  ) -> Bool {
    guard let slot = confirmedSlot(&store, kernel: kernel) else { return false }
    return firmware.advanceConfirmedSecurityFloor(
      slot: slot, authenticated: true, version: kernel.securityVersion, index: index,
      name: name, platformAuthorization: platformAuthorization, incrementBudget: incrementBudget)
  }
#endif
