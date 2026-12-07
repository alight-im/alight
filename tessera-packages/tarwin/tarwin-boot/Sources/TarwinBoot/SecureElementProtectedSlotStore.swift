/// The secure-element counter that carries Tarwin's anti-rollback floor.
///
/// This is installation and wire policy of the secure-element root-of-trust
/// interface (decision BO-080), not a transport detail a caller may choose.
public let secureElementSecurityFloorCounter: UInt32 = 0

/// The secure-element counter that carries Tarwin's protected slot state.
///
/// Counter zero remains the anti-rollback floor. Counter one's low sixteen
/// bits carry the typed slot state and its upper bits count writes, so one
/// monotonic advance atomically publishes a complete replacement state and no
/// earlier state can ever be re-established.
public let secureElementProtectedSlotCounter: UInt32 = 1

/// Protected slot state held in counter one of a DICE secure element.
///
/// The store is the runtime-owner counterpart of tarboot's loader-side use of
/// the same machine object. It implements `ProtectedSlotStore` so exactly the
/// same selection, recovery-request, developer-mode, confirmation and update-
/// arming state machines run on TPM and secure-element machines. Counter one
/// is not a general integer encoding of the byte variable: the low nine bits
/// carry every state bit defined by the boot contract, bits nine through
/// fifteen are zero, and the upper forty-eight bits are a write generation.
/// Every write reads the current counter and advances it to the next
/// generation with the new low bits. Monotonicity is therefore the atomicity
/// and rollback proof: a power cut either leaves the old counter or the whole
/// new one, and neither firmware nor later software can put an earlier slot
/// state back.
///
/// A counter whose generation is zero has never been provisioned and reads as
/// no state, matching an undefined TPM NV index. A nonzero generation with
/// reserved low bits set is corruption evidence and also reads as no state;
/// writing a valid new state is still permitted because the monotonic
/// transition does not depend on trusting the old low bits. As with every
/// protected-store transport, a false write can mean the advance committed
/// while its acknowledgement was lost. Callers must use the selection layer's
/// mandatory fresh readback rather than blindly retrying.
///
/// The mailbox is borrowed by unsafe pointer because the same exclusively
/// held element commonly also performs floor, entropy and measurement
/// commands while slot state is stored. The caller must keep the pointed-to
/// mailbox alive and exclusively owned for the store's whole use. This type
/// itself performs no concurrent access and allocates nothing.
public struct SecureElementProtectedSlotStore<R: SecureElementRegisters>: ProtectedSlotStore {
  private let element: UnsafeMutablePointer<SecureElementMailbox<R>>

  /// Borrow the exclusively held secure-element mailbox for the store's use.
  ///
  /// - Parameter element: Pointer to a live mailbox whose register transport
  ///   is the machine's secure element. The caller retains ownership and must
  ///   not let the mailbox move or outlive the store.
  @unsafe public init(element: UnsafeMutablePointer<SecureElementMailbox<R>>) {
    self.element = element
  }

  private static func encodedBits(_ configuration: ProtectedSlotConfiguration) -> UInt64? {
    guard configuration.active <= 1, configuration.a.tries <= 3, configuration.b.tries <= 3
    else { return nil }
    var bits = UInt64(configuration.active)
    bits |= UInt64(configuration.a.tries) << 1
    bits |= (configuration.a.confirmed ? UInt64(1) : 0) << 3
    bits |= UInt64(configuration.b.tries) << 4
    bits |= (configuration.b.confirmed ? UInt64(1) : 0) << 6
    bits |= (configuration.recoveryRequested ? UInt64(1) : 0) << 7
    bits |= (configuration.developerMode ? UInt64(1) : 0) << 8
    return bits
  }

  private static func decoded(_ counter: UInt64) -> ProtectedSlotConfiguration? {
    // The upper bits are the write generation. Generation zero means the
    // device has never been provisioned; bits nine through fifteen are not
    // state and their presence means the counter was written by something
    // other than this contract.
    guard counter >> 16 != 0, counter & 0xfe00 == 0 else { return nil }
    return ProtectedSlotConfiguration(
      active: UInt8(counter & 1),
      a: SlotState(
        tries: UInt8((counter >> 1) & 3), confirmed: (counter >> 3) & 1 != 0),
      b: SlotState(
        tries: UInt8((counter >> 4) & 3), confirmed: (counter >> 6) & 1 != 0),
      recoveryRequested: (counter >> 7) & 1 != 0,
      developerMode: (counter >> 8) & 1 != 0)
  }

  /// Read the current persistent state directly from the monotonic counter.
  ///
  /// This is never a cache: it is one secure-element counter transaction.
  /// Failure of the transport, an unprovisioned counter and reserved-bit
  /// corruption all produce nil, which the selection layer treats fail-
  /// closed as recovery rather than as exhausted tries.
  public mutating func read() -> ProtectedSlotConfiguration? {
    guard let counter = element.pointee.counter(secureElementProtectedSlotCounter) else {
      return nil
    }
    return Self.decoded(counter)
  }

  /// Publish a complete replacement state in one monotonic counter advance.
  ///
  /// Invalid typed states write nothing. A false result may still mean the
  /// counter advanced while the answer was lost; only a fresh `read` can
  /// establish the persistent outcome. If the counter's generation is
  /// exhausted the machine can no longer transition protected slot state and
  /// this returns false without attempting a write.
  public mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    guard let bits = Self.encodedBits(configuration),
      let current = element.pointee.counter(secureElementProtectedSlotCounter),
      current >> 16 < (UInt64(1) << 48) - 1
    else { return false }
    return element.pointee.advanceCounter(
      secureElementProtectedSlotCounter,
      to: ((current >> 16) + 1) << 16 | bits)
  }
}

/// Whether a secure element satisfies the root-of-trust capability contract
/// used by Tarwin boot composition.
///
/// `SecureElementMailbox` construction already proves the fixed identity word
/// and this operation additionally requires a successful `describe` answer
/// for interface version one with at least the floor and protected-slot
/// counters. Sealed slots are not required for protected slot state itself:
/// decision BO-080 deliberately uses a monotonic counter because slot state
/// needs integrity, atomic replacement and no replay rather than secrecy.
/// Sealed storage remains available for secrets bound to measurements and is
/// reported in the returned description rather than inferred here.
///
/// - Parameter element: Exclusively held mailbox to interrogate.
/// - Returns: The element's description when it is a usable Tarwin root of
///   trust, or nil for transport failure, wrong interface version or too few
///   counters.
public func admitSecureElementRootOfTrust<R: SecureElementRegisters>(
  _ element: inout SecureElementMailbox<R>
) -> SecureElementDescription? {
  guard let description = element.describe() else { return nil }
  return description.interfaceVersion == SecureElementRegister.interfaceVersion
    && description.counters > max(secureElementSecurityFloorCounter, secureElementProtectedSlotCounter)
    ? description : nil
}

/// The anti-rollback floor currently held by the secure element, or nil when
/// it cannot be read. This is the runtime spelling of the same counter-zero
/// evidence tarboot reads before boot-set admission.
public func readSecureElementSecurityFloor<R: SecureElementRegisters>(
  _ element: inout SecureElementMailbox<R>
) -> UInt64? {
  element.counter(secureElementSecurityFloorCounter)
}
