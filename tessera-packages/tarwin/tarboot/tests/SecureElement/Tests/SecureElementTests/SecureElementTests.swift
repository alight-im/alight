import KCore
import Tarboot
import TarwinArchHostedMachine
import TarwinBoot
import XCTest

/// The hosted machine's mailbox as the driver's registers.
struct HostedRegisters: SecureElementRegisters {
  let mailbox: HostedSecureElementMailbox
  var pauses = 0

  mutating func load(_ offset: UInt32) -> UInt32 {
    switch offset {
    case SecureElementRegister.identity: mailbox.identity()
    case SecureElementRegister.status: mailbox.status()
    case SecureElementRegister.length: mailbox.length()
    default: mailbox.word(at: Int(offset - SecureElementRegister.buffer))
    }
  }

  mutating func store(_ offset: UInt32, _ value: UInt32) {
    switch offset {
    case SecureElementRegister.control: mailbox.setControl(value)
    case SecureElementRegister.length: mailbox.setLength(value)
    default: mailbox.setWord(at: Int(offset - SecureElementRegister.buffer), value)
    }
  }

  mutating func pause() {
    pauses += 1
    mailbox.stall(microseconds: 25)
  }
}

typealias Element = SecureElementMailbox<HostedRegisters>

/// One boot of a platform: a machine on its reset domain and tarboot's
/// driver on that machine's mailbox.
final class Boot {
  let machine: HostedMachine
  let scratch: UnsafeMutableRawBufferPointer
  let element: UnsafeMutablePointer<Element>

  init?(_ domain: HostedResetDomain, pollLimit: Int = 100_000) {
    guard let machine = HostedMachine(cpuCount: 1, counter: .manual(start: 1_000), resetDomain: domain),
      let mailbox = HostedSecureElementMailbox(machine: machine)
    else { return nil }
    self.machine = machine
    scratch = .allocate(byteCount: mailbox.bufferBytes, alignment: 8)
    guard
      let opened = Element(
        registers: HostedRegisters(mailbox: mailbox), scratch: scratch, pollLimit: pollLimit)
    else {
      scratch.deallocate()
      return nil
    }
    element = .allocate(capacity: 1)
    element.initialize(to: opened)
  }

  /// Resets the machine; the platform is ready for its next boot.
  func end(_ kind: HostedResetKind = .warm) {
    _ = machine.reset(kind)
    machine.powerOff()
  }

  deinit {
    element.deinitialize(count: 1)
    element.deallocate()
    scratch.deallocate()
  }
}

func bytes(_ value: InlineArray<32, UInt8>) -> [UInt8] { (0..<32).map { value[$0] } }

func sha256(_ input: [UInt8]) -> [UInt8] {
  input.withUnsafeBytes { bootMeasurementSHA256($0) }.map(bytes) ?? []
}

/// The one derivation input section 6.4 gives a DICE platform for a boot
/// set and its configuration.
func bootMeasurement(_ bootSet: [UInt8], _ configuration: [UInt8]) -> [UInt8] {
  Array("Tarwin DICE CDI 1".utf8) + sha256(bootSet) + sha256(configuration)
}

final class SecureElementTests: XCTestCase {
  private let loader = [UInt8](repeating: 0x11, count: 32)
  private let bootSet = (0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 7) }
  private let configuration = Array("{\"securityVersion\":7,\"slot\":\"A\"}".utf8)

  private func platform(
    _ configuration: HostedSecureElementConfiguration? = nil
  ) throws -> (HostedResetDomain, HostedSecureElement) {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let configuration = configuration ?? HostedSecureElementConfiguration(firmwareMeasurement: loader)
    return (domain, try XCTUnwrap(domain.installSecureElement(configuration)))
  }

  private func measure(
    _ boot: Boot, developerMode: Bool = false, bootSet: [UInt8]? = nil
  ) -> (ok: Bool, log: [UInt8]) {
    var log = [UInt8](repeating: 0xEE, count: 4096)
    let set = bootSet ?? self.bootSet
    let ok = log.withUnsafeMutableBytes { log in
      guard var state = beginSoCEventLog(log) else { return false }
      return set.withUnsafeBytes { set in
        configuration.withUnsafeBytes { configuration in
          measureSoCBootSet(
            secureElement: &boot.element.pointee, state: &state, log: log, bootSet: set,
            configuration: configuration, developerMode: developerMode)
        }
      }
    }
    return (ok, Array(log[..<Int(socBootEventLogBytes(developerMode: developerMode))]))
  }

  private func attestation(_ boot: Boot, nonce: [UInt8]) -> [UInt8]? {
    var statement = [UInt8](repeating: 0, count: 128)
    let count = statement.withUnsafeMutableBytes { statement in
      nonce.withUnsafeBytes { boot.element.pointee.attest(nonce: $0, into: statement) }
    }
    return count.map { Array(statement[..<$0]) }
  }

  // MARK: The mailbox driver

  func testAPlatformWithoutASecureElementHasNoDriver() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    XCTAssertNil(Boot(domain))
  }

  func testThePartDescribesItselfAndIsARootOfTrustOnlyWithBothCounters() throws {
    let (domain, _) = try platform(
      HostedSecureElementConfiguration(firmwareMeasurement: loader, counterCount: 5, slotCount: 3))
    let boot = try XCTUnwrap(Boot(domain))
    let description = try XCTUnwrap(boot.element.pointee.describe())
    XCTAssertEqual(description.counters, 5)
    XCTAssertEqual(description.slots, 3)
    XCTAssertTrue(socSecureElementIsRootOfTrust(&boot.element.pointee))

    let (small, _) = try platform(
      HostedSecureElementConfiguration(firmwareMeasurement: loader, counterCount: 1))
    let poor = try XCTUnwrap(Boot(small))
    XCTAssertFalse(socSecureElementIsRootOfTrust(&poor.element.pointee))
  }

  func testCountersOnlyRiseAndSurviveAColdReset() throws {
    let (domain, part) = try platform()
    var boot = try XCTUnwrap(Boot(domain))
    XCTAssertEqual(boot.element.pointee.counter(3), 0)
    XCTAssertTrue(boot.element.pointee.advanceCounter(3, to: 0x1_0000_0005))
    XCTAssertFalse(boot.element.pointee.advanceCounter(3, to: 4))
    XCTAssertEqual(boot.element.pointee.incrementCounter(3), 0x1_0000_0006)
    XCTAssertNil(boot.element.pointee.counter(99))
    XCTAssertFalse(boot.element.pointee.stopped)
    boot.end(.cold)
    boot = try XCTUnwrap(Boot(domain))
    XCTAssertEqual(boot.element.pointee.counter(3), 0x1_0000_0006)
    XCTAssertEqual(part.counterValue(3), 0x1_0000_0006)
  }

  func testAWornStoreRefusesAnAdvanceAndChangesNothing() throws {
    let (domain, part) = try platform()
    let boot = try XCTUnwrap(Boot(domain))
    part.setStorageFailing(true)
    XCTAssertFalse(boot.element.pointee.advanceCounter(0, to: 9))
    part.setStorageFailing(false)
    XCTAssertEqual(boot.element.pointee.counter(0), 0)
  }

  func testAHungPartStopsTheDriverWithinItsPollLimit() throws {
    let (domain, part) = try platform()
    let boot = try XCTUnwrap(Boot(domain, pollLimit: 200))
    part.setHung(true)
    XCTAssertNil(boot.element.pointee.counter(0))
    XCTAssertTrue(boot.element.pointee.stopped)
    // Nothing more is sent, even once the part would answer again.
    part.setHung(false)
    XCTAssertNil(boot.element.pointee.counter(0))
    XCTAssertEqual(part.counterValue(0), 0)
  }

  func testEntropyIsFreshAndAFailedSourceGivesNone() throws {
    let (domain, part) = try platform()
    let boot = try XCTUnwrap(Boot(domain))
    var first = InlineArray<32, UInt8>(repeating: 0)
    var second = InlineArray<32, UInt8>(repeating: 0)
    XCTAssertTrue(boot.element.pointee.entropy32(into: &first))
    XCTAssertTrue(boot.element.pointee.entropy32(into: &second))
    XCTAssertNotEqual(bytes(first), bytes(second))
    part.setEntropyFailing(true)
    XCTAssertFalse(boot.element.pointee.entropy32(into: &second))
    XCTAssertEqual(bytes(second), [UInt8](repeating: 0, count: 32))
  }

  func testASecretSealedToThisBootUnsealsOnlyOnTheSameMeasurements() throws {
    let (domain, _) = try platform()
    var boot = try XCTUnwrap(Boot(domain))
    XCTAssertTrue(measure(boot).ok)
    let chain = bytes(try XCTUnwrap(boot.element.pointee.state()).chain)
    let secret: [UInt8] = Array("disk key".utf8)
    let sealed = chain.withUnsafeBytes { chain in
      secret.withUnsafeBytes { boot.element.pointee.seal(slot: 2, policies: chain, secret: $0) }
    }
    XCTAssertEqual(sealed, .done)
    var out = [UInt8](repeating: 0, count: 64)
    func unseal(_ boot: Boot) -> Result<Int, SecureElementRefusal>? {
      out.withUnsafeMutableBytes { boot.element.pointee.unseal(slot: 2, into: $0) }
    }
    XCTAssertEqual(unseal(boot), .success(secret.count))
    XCTAssertEqual(Array(out[..<secret.count]), secret)
    XCTAssertTrue(boot.element.pointee.lockSlot(2))
    XCTAssertEqual(try XCTUnwrap(unseal(boot)).failureStatus, .locked)

    // Another boot set: the secret stays sealed.
    boot.end()
    boot = try XCTUnwrap(Boot(domain))
    XCTAssertTrue(measure(boot, bootSet: [1, 2, 3]).ok)
    XCTAssertEqual(try XCTUnwrap(unseal(boot)).failureStatus, .policyMismatch)

    // The same boot set again: it opens.
    boot.end()
    boot = try XCTUnwrap(Boot(domain))
    XCTAssertTrue(measure(boot).ok)
    XCTAssertEqual(unseal(boot), .success(secret.count))
    XCTAssertEqual(boot.element.pointee.erase(slot: 2), .done)
    XCTAssertEqual(try XCTUnwrap(unseal(boot)).failureStatus, .empty)
  }

  // MARK: Section 6.4 rule 1

  func testTheElementDerivesItsIdentifierFromTheBootSetAndConfiguration() throws {
    let (domain, part) = try platform()
    let boot = try XCTUnwrap(Boot(domain))
    let measured = measure(boot)
    XCTAssertTrue(measured.ok)

    // The chain anyone can recompute, and the identifier only the
    // manufacturer can: both say exactly one derivation, with the input
    // `deriveDiceCompoundID` defines.
    let input = bootMeasurement(bootSet, configuration)
    let state = try XCTUnwrap(boot.element.pointee.state())
    XCTAssertEqual(state.derivations, 1)
    XCTAssertEqual(
      bytes(state.chain), HostedSecureElement.measurementChain(firmware: loader, inputs: [input]))
    let nonce = [UInt8](repeating: 0x5A, count: 32)
    let statement = try XCTUnwrap(attestation(boot, nonce: nonce))
    XCTAssertTrue(part.verifies(attestation: statement, nonce: nonce, firmware: loader, inputs: [input]))
    XCTAssertFalse(
      part.verifies(
        attestation: statement, nonce: nonce, firmware: loader,
        inputs: [bootMeasurement(configuration, bootSet)]))

    // The log is the one a TPM platform hands over.
    XCTAssertTrue(
      measured.log.withUnsafeBytes { log in
        bootSet.withUnsafeBytes { eventLogRecordsBootSet(log, bootSet: $0) }
      })
    XCTAssertEqual(measured.log.withUnsafeBytes { eventLogDeveloperMode($0) }, false)
  }

  func testDeveloperModeIsASecondDerivationAndAnEvent() throws {
    let (domain, part) = try platform()
    let boot = try XCTUnwrap(Boot(domain))
    let measured = measure(boot, developerMode: true)
    XCTAssertTrue(measured.ok)
    let statement = sha256(
      Array(String(describing: developerModeMeasurementLabel).utf8))
    let inputs = [bootMeasurement(bootSet, configuration), statement]
    XCTAssertEqual(
      bytes(try XCTUnwrap(boot.element.pointee.state()).chain),
      HostedSecureElement.measurementChain(firmware: loader, inputs: inputs))
    let nonce = [UInt8](repeating: 7, count: 32)
    let answer = try XCTUnwrap(attestation(boot, nonce: nonce))
    XCTAssertTrue(part.verifies(attestation: answer, nonce: nonce, firmware: loader, inputs: inputs))
    XCTAssertEqual(measured.log.withUnsafeBytes { eventLogDeveloperMode($0) }, true)
  }

  func testAMeasurementThePartDoesNotTakeIsTerminal() throws {
    let (domain, part) = try platform()
    let boot = try XCTUnwrap(Boot(domain, pollLimit: 200))
    part.setHung(true)
    XCTAssertFalse(measure(boot).ok)
    part.setHung(false)
    XCTAssertFalse(measure(boot).ok)
  }

  // MARK: Section 6.5

  func testSlotStateIsNoStateUntilProvisionedAndThenSurvivesPowerLoss() throws {
    let (domain, _) = try platform()
    var boot = try XCTUnwrap(Boot(domain))
    var store = SoCSecureElementSlotStore(element: boot.element)
    XCTAssertNil(store.read())
    XCTAssertEqual(selectProtectedBootSlot(&store, recoveryRequested: false), .recovery)
    let provisioned = ProtectedSlotConfiguration(
      active: 1, a: SlotState(tries: 0, confirmed: true), b: SlotState(tries: 3, confirmed: false),
      recoveryRequested: true, developerMode: true)
    XCTAssertTrue(store.write(provisioned))
    XCTAssertEqual(store.read(), provisioned)
    boot.end(.cold)
    boot = try XCTUnwrap(Boot(domain))
    store = SoCSecureElementSlotStore(element: boot.element)
    XCTAssertEqual(store.read(), provisioned)
    // A state no slot object has is not written.
    XCTAssertFalse(
      store.write(
        ProtectedSlotConfiguration(
          active: 2, a: SlotState(tries: 0, confirmed: true), b: SlotState(tries: 0, confirmed: true))))
    XCTAssertEqual(store.read(), provisioned)
  }

  func testEveryStateRoundTripsAndNoEarlierStateCanBePutBack() throws {
    let (domain, _) = try platform()
    let boot = try XCTUnwrap(Boot(domain))
    var store = SoCSecureElementSlotStore(element: boot.element)
    var earlier: [UInt64] = []
    for index in 0..<512 {
      let state = ProtectedSlotConfiguration(
        active: UInt8(index & 1),
        a: SlotState(tries: UInt8(index >> 1 & 3), confirmed: index >> 3 & 1 != 0),
        b: SlotState(tries: UInt8(index >> 4 & 3), confirmed: index >> 6 & 1 != 0),
        recoveryRequested: index >> 7 & 1 != 0, developerMode: index >> 8 & 1 != 0)
      XCTAssertTrue(store.write(state))
      XCTAssertEqual(store.read(), state)
      earlier.append(try XCTUnwrap(boot.element.pointee.counter(socSecureElementSlotCounter)))
    }
    let last = try XCTUnwrap(store.read())
    for value in earlier.dropLast() {
      XCTAssertFalse(boot.element.pointee.advanceCounter(socSecureElementSlotCounter, to: value))
    }
    XCTAssertEqual(store.read(), last)
  }

  func testAnUpdatedSlotIsTriedThreeTimesAcrossResetsAndThenLeft() throws {
    let (domain, _) = try platform()
    var boot = try XCTUnwrap(Boot(domain))
    var store = SoCSecureElementSlotStore(element: boot.element)
    XCTAssertTrue(
      store.write(
        ProtectedSlotConfiguration(
          active: 1, a: SlotState(tries: 0, confirmed: true), b: SlotState(tries: 3, confirmed: false))))
    var selected: [BootSlot] = []
    for _ in 0..<5 {
      boot.end()
      boot = try XCTUnwrap(Boot(domain))
      store = SoCSecureElementSlotStore(element: boot.element)
      guard case .slot(let slot) = selectProtectedBootSlot(&store, recoveryRequested: false)
      else { return XCTFail("no slot selected") }
      selected.append(slot)
    }
    XCTAssertEqual(selected, [.b, .b, .b, .a, .a])
    XCTAssertEqual(store.read()?.active, 0)
  }

  func testTheFloorRisesOnlyForAConfirmedSlotAndNeverFalls() throws {
    let (domain, part) = try platform()
    var boot = try XCTUnwrap(Boot(domain))
    let floor = socSecureElementFloorCounter
    XCTAssertEqual(readSecureElementSecurityFloor(&boot.element.pointee), 0)
    func advance(_ slot: SlotState, _ version: UInt64, authenticated: Bool = true) -> Bool {
      advanceConfirmedSlotSecurityFloor(
        secureElement: &boot.element.pointee, counter: floor, slot: slot,
        authenticated: authenticated, version: version)
    }
    let confirmed = SlotState(tries: 0, confirmed: true)
    XCTAssertFalse(advance(SlotState(tries: 2, confirmed: false), 7))
    XCTAssertFalse(advance(confirmed, 7, authenticated: false))
    XCTAssertEqual(part.counterValue(Int(floor)), 0)
    XCTAssertTrue(advance(confirmed, 7))
    XCTAssertTrue(advance(confirmed, 7))
    XCTAssertFalse(advance(confirmed, 6))
    boot.end(.cold)
    boot = try XCTUnwrap(Boot(domain))
    XCTAssertEqual(readSecureElementSecurityFloor(&boot.element.pointee), 7)
    part.setStorageFailing(true)
    XCTAssertFalse(advance(confirmed, 8))
    part.setStorageFailing(false)
    XCTAssertEqual(readSecureElementSecurityFloor(&boot.element.pointee), 7)
  }

  // MARK: Cost

  /// What the element adds to a boot: the commands of one boot (describe,
  /// entropy, slot selection, floor, measurement) against the part's own
  /// command times, and how the slot store's cost holds as its write count
  /// grows.
  func testBenchmarkOneBootOfCommandsAndSlotWritesAtScale() throws {
    let (domain, _) = try platform(
      HostedSecureElementConfiguration(
        firmwareMeasurement: loader, operationMicroseconds: 1, writeMicroseconds: 1))
    let boot = try XCTUnwrap(Boot(domain))
    var store = SoCSecureElementSlotStore(element: boot.element)
    XCTAssertTrue(
      store.write(
        ProtectedSlotConfiguration(
          active: 0, a: SlotState(tries: 3, confirmed: false), b: SlotState(tries: 0, confirmed: true))))
    let clock = ContinuousClock()
    func writes(_ count: Int) -> Duration {
      clock.measure {
        for index in 0..<count {
          _ = store.write(
            ProtectedSlotConfiguration(
              active: UInt8(index & 1), a: SlotState(tries: 1, confirmed: false),
              b: SlotState(tries: 0, confirmed: true)))
        }
      }
    }
    let early = writes(2_000)
    _ = writes(20_000)
    let late = writes(2_000)
    print("secure element slot store: 2000 writes \(early) at first, \(late) after 22000 more")
    // A write costs the same however many came before it.
    XCTAssertLessThan(late, early * 10)

    var sample = InlineArray<32, UInt8>(repeating: 0)
    let before = boot.element.pointee.state()?.derivations
    let commands = clock.measure {
      for _ in 0..<1_000 {
        _ = socSecureElementIsRootOfTrust(&boot.element.pointee)
        _ = boot.element.pointee.entropy32(into: &sample)
        _ = store.read()
        _ = readSecureElementSecurityFloor(&boot.element.pointee)
      }
    }
    print("secure element: 1000 boots of describe, entropy, slot read and floor read in \(commands)")
    XCTAssertEqual(boot.element.pointee.state()?.derivations, before)
    let measurement = clock.measure { XCTAssertTrue(measure(boot).ok) }
    print("secure element: one measurement of a \(bootSet.count)-byte boot set in \(measurement)")
  }
}

extension Result where Failure == SecureElementRefusal {
  var failureStatus: SecureElementStatus? {
    if case .failure(let refusal) = self { return refusal.status }
    return nil
  }
}
