import KCore
import TarwinBoot

// The raw payload's root of trust on a platform with no TPM: a SoC secure
// element implementing DICE, with monotonic counters and sealed storage
// (Tarwin.md section 5.2; decision BO-080). What the TPM path keeps in two
// NV indices and two PCRs, this keeps in two of the element's counters and
// its compound device identifier:
//
//   counter 0  the anti-rollback floor (section 6.5 rule 3)
//   counter 1  the protected slot state (section 6.5 rules 1 and 2)
//   derive     the boot set's and boot configuration's measurement
//              (section 6.4 rule 1)

/// The element counter holding the anti-rollback floor.
public let socSecureElementFloorCounter: UInt32 = 0

/// The element counter holding the protected slot state.
public let socSecureElementSlotCounter: UInt32 = 1

/// The protected slot state in one monotonic counter of the secure element.
///
/// The counter's low 16 bits are the state and the bits above them count
/// its writes, so every new state is a larger value: one counter advance
/// publishes it, complete or not at all, and no earlier state can be put
/// back, by anyone. A counter never written is no state: a device is
/// provisioned by its first write.
public struct SoCSecureElementSlotStore<R: SecureElementRegisters>: ProtectedSlotStore {
  let element: UnsafeMutablePointer<SecureElementMailbox<R>>

  /// The element is borrowed for the store's life; the caller holds it
  /// exclusively.
  @unsafe public init(element: UnsafeMutablePointer<SecureElementMailbox<R>>) {
    self.element = element
  }

  private static func encoded(_ configuration: ProtectedSlotConfiguration) -> UInt64? {
    guard configuration.active <= 1, configuration.a.tries <= 3, configuration.b.tries <= 3
    else { return nil }
    var bits = UInt64(configuration.active)
    bits |= UInt64(configuration.a.tries) << 1
    bits |= (configuration.a.confirmed ? 1 : 0) << 3
    bits |= UInt64(configuration.b.tries) << 4
    bits |= (configuration.b.confirmed ? 1 : 0) << 6
    bits |= (configuration.recoveryRequested ? 1 : 0) << 7
    bits |= (configuration.developerMode ? 1 : 0) << 8
    return bits
  }

  private static func decoded(_ value: UInt64) -> ProtectedSlotConfiguration? {
    // Written at least once, and nothing set that no state has.
    guard value >> 16 != 0, value & 0xFE00 == 0 else { return nil }
    return ProtectedSlotConfiguration(
      active: UInt8(value & 1),
      a: SlotState(tries: UInt8(value >> 1 & 3), confirmed: value >> 3 & 1 != 0),
      b: SlotState(tries: UInt8(value >> 4 & 3), confirmed: value >> 6 & 1 != 0),
      recoveryRequested: value >> 7 & 1 != 0,
      developerMode: value >> 8 & 1 != 0)
  }

  public mutating func read() -> ProtectedSlotConfiguration? {
    element.pointee.counter(socSecureElementSlotCounter).flatMap(Self.decoded)
  }

  /// False may still mean the state was written: read before deciding.
  public mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    guard let bits = Self.encoded(configuration),
      let current = element.pointee.counter(socSecureElementSlotCounter),
      current >> 16 < (1 << 48) - 1
    else { return false }
    return element.pointee.advanceCounter(
      socSecureElementSlotCounter, to: ((current >> 16) + 1) << 16 | bits)
  }
}

/// Whether the part behind the mailbox is a root of trust this payload can
/// boot on: it speaks the interface this driver does and has the two
/// counters above.
public func socSecureElementIsRootOfTrust<R: SecureElementRegisters>(
  _ element: inout SecureElementMailbox<R>
) -> Bool {
  guard let description = element.describe() else { return false }
  return description.counters > max(socSecureElementFloorCounter, socSecureElementSlotCounter)
}

/// The anti-rollback floor the element holds; nil when it cannot be read.
public func readSecureElementSecurityFloor<R: SecureElementRegisters>(
  _ element: inout SecureElementMailbox<R>
) -> UInt64? {
  element.counter(socSecureElementFloorCounter)
}

/// Section 6.4 rule 1 on a DICE platform: the element derives its next
/// compound device identifier from the measurements a TPM platform extends
/// PCR 8 and PCR 9 with, in the one input `deriveDiceCompoundID` defines,
/// and the event log records them as it does there. In developer mode the
/// developer-mode statement is a second derivation and a third event
/// (decision BO-077). False is terminal for the boot: the identifier may
/// already have moved on.
@available(macOS 26, *)
public func measureSoCBootSet<R: SecureElementRegisters>(
  secureElement element: inout SecureElementMailbox<R>, state: inout MeasurementLog,
  log: UnsafeMutableRawBufferPointer, bootSet: UnsafeRawBufferPointer,
  configuration: UnsafeRawBufferPointer, developerMode: Bool = false
) -> Bool {
  // Every digest before any derivation, so a refusal here derives nothing.
  guard !state.stopped, var first = bootMeasurementSHA256(bootSet),
    var second = bootMeasurementSHA256(configuration),
    var statement = developerModeMeasurementDigest()
  else { return false }
  let domain: StaticString = "Tarwin DICE CDI 1"
  var input = InlineArray<81, UInt8>(repeating: 0)
  for i in 0..<17 { input[i] = domain.utf8Start[i] }
  for i in 0..<32 {
    input[17 + i] = first[i]
    input[49 + i] = second[i]
  }
  guard withUnsafeBytes(of: &input, { element.derive($0) }) else {
    state.stop()
    return false
  }
  var window = RawByteWindow(log)
  let recorded =
    withUnsafeBytes(of: &first) { digest in
      recordMeasurement(
        state: &state, log: &window, pcr: 8, digest: RawBytesView(bytes: digest),
        event: LabelBytes(text: "Tarwin boot set"))
    }
    && withUnsafeBytes(of: &second) { digest in
      recordMeasurement(
        state: &state, log: &window, pcr: 9, digest: RawBytesView(bytes: digest),
        event: LabelBytes(text: "Tarwin boot configuration"))
    }
  guard recorded else { return false }
  guard developerMode else { return true }
  let derived = withUnsafeBytes(of: &statement) { element.derive($0) }
  guard derived else {
    state.stop()
    return false
  }
  return withUnsafeBytes(of: &statement) { digest in
    recordMeasurement(
      state: &state, log: &window, pcr: 9, digest: RawBytesView(bytes: digest),
      event: LabelBytes(text: developerModeMeasurementLabel))
  }
}

/// `advanceConfirmedBootFloor` where the floor is the secure element's
/// counter: raised to the authenticated boot set's security version only
/// when protected state says this same slot was confirmed. A counter
/// already there needs no write.
@unsafe public func advanceConfirmedBootFloor<Store: ProtectedSlotStore, R: SecureElementRegisters>(
  for admission: ProtectedBootSetAdmission,
  store: inout Store,
  secureElement element: inout SecureElementMailbox<R>
) -> ConfirmedBootFloorAdvance {
  guard case .normal(let slot, let bootSet) = admission else { return .inadmissible }
  guard let current = store.read(), current.active == slot.rawValue,
    current.a.tries <= 3, current.b.tries <= 3
  else { return .slotStateUnavailable }
  let state = slot == .a ? current.a : current.b
  guard state.confirmed else { return .notConfirmed }
  return advanceConfirmedSlotSecurityFloor(
    secureElement: &element, counter: socSecureElementFloorCounter, slot: state,
    authenticated: true, version: bootSet.configuration.securityVersion)
    ? .floorAtConfirmedVersion : .advanceFailed
}
