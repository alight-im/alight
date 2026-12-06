import TarwinAttest
import TarwinBoot
import TarwinPanic
import TarwinSecurity

// Device erase over the platform secure element (Tarwin §30.3). SE-108 and
// SE-109 give key destruction exact custody and retry semantics; recovery
// must not reimplement those rules beside them. This file is the bridge from
// the erase session's one `destroyKeys` step to that canonical inventory,
// while keeping credential storage and user-data media as the separate
// device components they are.

/// The device-resident enrollment that authenticates the user's credential
/// for recovery erase.
///
/// Implementations are expected to be backed by the platform secure element
/// or by sealed storage whose unlocking key the secure element holds. The
/// credential bytes are evidence for one check only: an implementation must
/// not copy them into logs, recovery audit events or user-readable storage.
/// Attempt counting and lockout belong here because recovery itself is
/// restartable and must not reset the cost of guessing.
public protocol RecoveryCredentialEnrollment {
  /// Confirm `credential` for this recovery session. The answer is the
  /// erase session's tri-state verdict: confirmed, rejected, locked out or
  /// no credential enrolled.
  mutating func checkCredential(_ credential: UnsafeRawBufferPointer) -> CredentialVerdict
  /// Remove the enrollment after key destruction has completed. True means
  /// a later boot has no user credential enrollment to confirm against.
  mutating func removeCredential() -> Bool
}

/// The user-data volume whose blocks are discarded as the final erase step.
public protocol RecoveryUserDataVolume {
  /// Discard every user-data block. Implementations must be idempotent: a
  /// power cut or failed erase may ask the same volume again.
  mutating func discardUserData() -> Bool
}

/// An `EraseDevice` whose key-destruction step is the canonical
/// secure-element inventory destruction of `tarwin-security`.
///
/// The value is a borrowing composition view, not the owner of the objects
/// behind its pointers. The recovery kernel must keep the mailbox, keyring
/// and destruction inventory pinned, unaliased and mutually exclusive for
/// the view's life. Copying the view copies only those borrowing pointers;
/// it never copies key material or the inventory. Recovery's serialized
/// session supplies the necessary mutual exclusion.
///
/// Key destruction returns true only when every recorded binding is proved
/// absent in non-volatile storage and retired. If hardware refuses or a
/// transport answer is uncertain, the canonical inventory operation still
/// destroys exact live kernel copies where SE-108 requires it, leaves the
/// incomplete associations recorded and reports false; the erase session's
/// existing `continueErase` retry then repeats the hardware half without
/// inventing rollback. `lastKeyDestructionReport` preserves the exact counts
/// for diagnostics and tests.
public struct SecureElementEraseDevice<
  Registers: SecureElementRegisters,
  Enrollment: RecoveryCredentialEnrollment,
  UserData: RecoveryUserDataVolume
>: EraseDevice {
  private let secureElement: UnsafeMutablePointer<SecureElementMailbox<Registers>>
  private let keyring: UnsafeMutablePointer<KernelKeyring>
  private let inventory: UnsafeMutablePointer<SecureElementKeyInventory>
  private var enrollment: Enrollment
  private var userData: UserData
  private let elementDescription: SecureElementDescription

  /// Exact accounting of the most recent key-destruction pass, nil before
  /// the first one.
  public private(set) var lastKeyDestructionReport: SecureElementKeyInventoryEraseReport?

  /// Borrow the pinned secure-element custody objects and take the device's
  /// credential enrollment and user-data volume values.
  ///
  /// The pointed objects must already be initialized and must remain pinned,
  /// exclusively owned by the recovery composition and unmodified by any
  /// other code for as long as this value exists. That lifetime requirement
  /// is why the initializer is unsafe: Swift pointers cannot state it.
  @unsafe public init(
    secureElement: UnsafeMutablePointer<SecureElementMailbox<Registers>>,
    description: SecureElementDescription,
    keyring: UnsafeMutablePointer<KernelKeyring>,
    inventory: UnsafeMutablePointer<SecureElementKeyInventory>,
    enrollment: consuming Enrollment,
    userData: consuming UserData
  ) {
    self.secureElement = secureElement
    elementDescription = description
    self.keyring = keyring
    self.inventory = inventory
    self.enrollment = enrollment
    self.userData = userData
    lastKeyDestructionReport = nil
  }

  /// Ask the credential enrollment whether these bytes are the user's.
  /// The bytes are forwarded to that component and nowhere else.
  // Invariant: the credential buffer is valid for this call and is never retained.
  public mutating func checkCredential(_ credential: UnsafeRawBufferPointer) -> CredentialVerdict {
    unsafe enrollment.checkCredential(credential)
  }

  /// Destroy every secure-element key recorded for device erase.
  ///
  /// This method deliberately has no slot list parameter. Slots are accepted
  /// only from the fixed destruction inventory established by provisioning,
  /// so a caller cannot turn an integer into destruction authority. Empty
  /// inventory is complete because it is positive evidence that no known
  /// binding remains.
  // Invariant: the borrowed mailbox, keyring and inventory pointers name pinned initialized objects with exclusive access for this call, as established at initialization.
  public mutating func destroyKeys() -> Bool {
    let report = unsafe destroySecureElementKeyInventory(
      secureElement: &secureElement.pointee, description: elementDescription,
      keyring: &keyring.pointee, inventory: &inventory.pointee)
    lastKeyDestructionReport = report
    return report.complete
  }

  /// Remove the user's credential enrollment. Recovery ordering calls this
  /// only after `destroyKeys` has completed.
  public mutating func removeCredential() -> Bool {
    enrollment.removeCredential()
  }

  /// Discard every user-data block. Recovery ordering calls this last.
  public mutating func discardUserData() -> Bool {
    userData.discardUserData()
  }
}
