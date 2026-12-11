public struct Measurement256: Equatable, Sendable {
  public let w0: UInt64, w1: UInt64, w2: UInt64, w3: UInt64

  public init(w0: UInt64, w1: UInt64, w2: UInt64, w3: UInt64) {
    self.w0 = w0
    self.w1 = w1
    self.w2 = w2
    self.w3 = w3
  }
}

public enum KernelKeyKind: Equatable, Sendable {
  case hardwareRoot
  case sealedBoot
  case user
  case filesystem
}

public enum KernelKeyState: Equatable, Sendable {
  case ready
  case sealed
  case locked
  case retired
}

/// A kernel key object. `reference` is an opaque hardware or kernel keyring
/// reference, never clear key bytes. Operations are supplied by the crypto or
/// secure-element backend and receive only that reference; their result may
/// leave the object, the key material may not.
///
/// The object is non-copyable because its state is authority. Copying it
/// would fork lock/seal/retirement state: retiring or relocking one copy
/// could leave another copy able to use the same backend reference. The
/// kernel object layer stores and lends exactly one value; wrappers that
/// need key operations must borrow it and expose operations, never copies.
public struct KernelKey: ~Copyable {
  public let id: UInt64
  public let kind: KernelKeyKind
  public private(set) var state: KernelKeyState
  private let bootMeasurements: BootMeasurements?
  private var reference: UInt64

  public init?(
    id: UInt64, kind: KernelKeyKind, reference: UInt64,
    sealedTo bootMeasurements: BootMeasurements? = nil
  ) {
    guard id != 0, reference != 0 else { return nil }
    self.id = id
    self.kind = kind
    self.reference = reference
    self.bootMeasurements = bootMeasurements
    switch kind {
    case .hardwareRoot, .filesystem: state = .ready
    case .sealedBoot: state = bootMeasurements == nil ? .retired : .sealed
    case .user: state = .locked
    }
  }

  /// A boot-measurement-sealed key whose hardware unseal and transfer into
  /// kernel custody have already succeeded.
  ///
  /// This is the object form produced by a root-of-trust adapter after it
  /// has unsealed a hardware slot under exactly `bootMeasurements`, locked
  /// the slot against a second extraction in this boot and installed the
  /// bytes as keyring key `reference`. It is not a way to bypass unseal:
  /// calling it without that completed hardware proof would make an
  /// arbitrary reference appear measurement-bound. The measurement binding
  /// remains recorded in the object so later attestation, retirement and
  /// audit paths can distinguish it from an ordinary kernel-generated key.
  public init?(
    unsealedBootKey id: UInt64, reference: UInt64, sealedTo bootMeasurements: BootMeasurements
  ) {
    guard id != 0, reference != 0 else { return nil }
    self.id = id
    kind = .sealedBoot
    state = .ready
    self.bootMeasurements = bootMeasurements
    self.reference = reference
  }

  /// Unseal only against the complete measured-boot state, and only when the
  /// trusted TPM/DICE or secure-element backend proves the unseal operation
  /// for this object's opaque reference. Comparing measurements in portable
  /// code is necessary but not sufficient: without the backend proof a caller
  /// could turn sealed state into a usable key without the hardware-backed
  /// unseal ever succeeding. The backend receives no clear key bytes.
  public mutating func unseal(
    boot measurements: BootMeasurements,
    backendUnseal: (UInt64, BootMeasurements) -> Bool
  ) -> Bool {
    guard kind == .sealedBoot, state == .sealed, bootMeasurements == measurements,
      backendUnseal(reference, measurements)
    else { return false }
    state = .ready
    return true
  }

  /// Unlock a per-user key only through the security service's proof for this
  /// exact key object. The proof callback is trusted service/kernel code and
  /// receives the opaque reference, never key material; a boolean produced
  /// for another key or no key is not unlock evidence.
  public mutating func unlockUser(credentialProof: (UInt64) -> Bool) -> Bool {
    guard kind == .user, state == .locked, credentialProof(reference) else { return false }
    state = .ready
    return true
  }

  public mutating func lockUser() -> Bool {
    guard kind == .user, state != .retired else { return false }
    state = .locked
    return true
  }

  /// Lock a per-user key and have the backend drop its clear key material
  /// (`KernelKeyring.lock`). The object is locked on return whatever the
  /// backend reports; false means the backend did not confirm that the clear
  /// bytes are gone.
  public mutating func lockUser(relock: (UInt64) -> Bool) -> Bool {
    guard kind == .user, state != .retired else { return false }
    state = .locked
    return relock(reference)
  }

  /// The operation closure is trusted kernel or secure-element code. It must
  /// not copy the reference into user-visible storage; only its result returns.
  public func operate<Result>(_ operation: (UInt64) -> Result?) -> Result? {
    guard state == .ready else { return nil }
    return operation(reference)
  }

  /// Retire the object even when backend zeroization is uncertain. Returning
  /// false means the backend did not prove destruction of its key material;
  /// it must never mean this kernel object remains usable after a retirement
  /// attempt. The trusted backend receives the reference before it is cleared
  /// and owns any retry or hardware-error escalation for the uncertain case.
  public mutating func retire(zeroizeReference: (UInt64) -> Bool) -> Bool {
    guard state != .retired else { return false }
    let zeroized = zeroizeReference(reference)
    reference = 0
    state = .retired
    return zeroized
  }
}
