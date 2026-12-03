import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// A kernel's driver for the secure element's mailbox: it writes a
/// message, submits it, waits for the answer and takes it, knowing the
/// registers and nothing of the part behind them.
struct SecureElementKernel {
  typealias Status = HostedSecureElementStatus
  let mailbox: HostedSecureElementMailbox
  /// The longest the driver waits for an answer, in microseconds.
  var longestWait: UInt64 = 100_000

  struct Answer: Equatable {
    var status: Status
    var body: [UInt8]
  }

  static func word(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
  static func value(_ bytes: [UInt8], _ at: Int = 0, _ count: Int = 4) -> UInt64 {
    (0..<count).reduce(0) { $0 | UInt64(bytes[at + $1]) << UInt64(8 * $1) }
  }

  /// Writes the message and submits it, leaving the part busy with it.
  func start(_ message: [UInt8]) {
    var padded = message
    while padded.count % 4 != 0 { padded.append(0) }
    for offset in stride(from: 0, to: padded.count, by: 4) {
      mailbox.setWord(at: offset, UInt32(Self.value(padded, offset)))
    }
    mailbox.setLength(UInt32(message.count))
    mailbox.setControl(HostedSecureElement.submit)
  }

  /// Waits for the answer, takes it and acknowledges it. Nil when the part
  /// did not take the message, did not answer in time or is not there.
  func finish() -> Answer? {
    var waited: UInt64 = 0
    while true {
      let status = mailbox.status()
      if status == .max || status & HostedSecureElement.refused != 0 { return nil }
      if status & HostedSecureElement.busy == 0 {
        guard status & HostedSecureElement.ready != 0 else { return nil }
        break
      }
      if waited >= longestWait { return nil }
      mailbox.stall(microseconds: 25)
      waited += 25
    }
    let length = Int(mailbox.length())
    guard length >= 4, length <= mailbox.bufferBytes else { return nil }
    var bytes: [UInt8] = []
    for offset in stride(from: 0, to: length, by: 4) { bytes += Self.word(mailbox.word(at: offset)) }
    bytes.removeLast(bytes.count - length)
    mailbox.setControl(HostedSecureElement.acknowledge)
    guard let status = Status(rawValue: UInt32(Self.value(bytes))) else { return nil }
    return Answer(status: status, body: Array(bytes[4...]))
  }

  func call(_ command: HostedSecureElementCommand, _ operands: [UInt8] = []) -> Answer? {
    start(Self.word(command.rawValue) + operands)
    return finish()
  }

  func status(_ command: HostedSecureElementCommand, _ operands: [UInt8] = []) -> Status? {
    call(command, operands)?.status
  }

  func counter(_ index: UInt32) -> UInt64? {
    guard let answer = call(.readCounter, Self.word(index)), answer.status == .done else { return nil }
    return Self.value(answer.body, 0, 8)
  }

  func advance(_ index: UInt32, to value: UInt64) -> Status? {
    status(
      .advanceCounter,
      Self.word(index) + Self.word(UInt32(truncatingIfNeeded: value)) + Self.word(UInt32(value >> 32)))
  }

  var chain: [UInt8]? { call(.readState).map { Array($0.body.prefix(32)) } }
  var derivationLocked: Bool? { call(.readState).map { Self.value($0.body, 36) != 0 } }

  func seal(_ slot: UInt32, to policies: [[UInt8]], _ bytes: [UInt8]) -> Status? {
    status(
      .seal,
      Self.word(slot) + Self.word(UInt32(policies.count)) + policies.flatMap { $0 }
        + Self.word(UInt32(bytes.count)) + bytes)
  }

  func unseal(_ slot: UInt32) -> Answer? { call(.unseal, Self.word(slot)) }
  func key(_ label: String) -> [UInt8]? { call(.deriveKey, Array(label.utf8))?.body }
}

/// The SoC secure element implementing DICE (section 5.2), behind its
/// mailbox (section 4.2).
final class SecureElementTests: XCTestCase {
  typealias Kernel = SecureElementKernel
  private let loader = [UInt8](repeating: 0x11, count: 32)
  private let kernelA = [UInt8](repeating: 0xA0, count: 64)
  private let kernelB = [UInt8](repeating: 0xB0, count: 64)

  private func platform(
    _ configuration: HostedSecureElementConfiguration? = nil
  ) throws -> (HostedResetDomain, HostedSecureElement) {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let configuration = configuration ?? HostedSecureElementConfiguration(firmwareMeasurement: loader)
    return (domain, try XCTUnwrap(domain.installSecureElement(configuration)))
  }

  private func boot(_ domain: HostedResetDomain) throws -> (HostedMachine, Kernel) {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 2, counter: .manual(start: 1_000), resetDomain: domain))
    return (machine, Kernel(mailbox: try XCTUnwrap(HostedSecureElementMailbox(machine: machine))))
  }

  /// Resets the machine and boots the next one on the domain.
  private func reboot(
    _ machine: HostedMachine, _ kind: HostedResetKind = .warm
  ) throws -> (HostedMachine, Kernel) {
    XCTAssertTrue(machine.reset(kind))
    machine.powerOff()
    return try boot(machine.resetDomain)
  }

  func testAPlatformNeverGivenASecureElementHasNone() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    XCTAssertNil(domain.secureElement)
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    XCTAssertNil(HostedSecureElementMailbox(machine: machine))
    // A part that cannot be made is not installed.
    typealias Configuration = HostedSecureElementConfiguration
    XCTAssertNil(domain.installSecureElement(Configuration(uniqueDeviceSecret: [1, 2, 3])))
    XCTAssertNil(domain.installSecureElement(Configuration(counterCount: -1)))
    XCTAssertNil(domain.installSecureElement(Configuration(slotBytes: 2_000, bufferBytes: 1_024)))
    XCTAssertNil(domain.installSecureElement(Configuration(bufferBytes: 1_001)))
    XCTAssertNil(domain.secureElement)
    // Installed under a running machine, it is there at once.
    let element = try XCTUnwrap(domain.installSecureElement())
    XCTAssertTrue(domain.secureElement === element)
    XCTAssertNil(domain.installSecureElement(), "a platform has one")
    let kernel = Kernel(mailbox: try XCTUnwrap(HostedSecureElementMailbox(machine: machine)))
    XCTAssertEqual(kernel.status(.describe), .done)
  }

  func testThePartSaysWhatItHas() throws {
    let configuration = HostedSecureElementConfiguration(
      counterCount: 3, slotCount: 5, slotBytes: 100, bufferBytes: 512)
    let (domain, element) = try platform(configuration)
    let (_, kernel) = try boot(domain)
    XCTAssertEqual(kernel.mailbox.identity(), HostedSecureElement.identityValue)
    XCTAssertEqual(kernel.mailbox.bufferBytes, configuration.bufferBytes)
    let described = try XCTUnwrap(kernel.call(.describe))
    XCTAssertEqual(described.status, .done)
    XCTAssertEqual(
      (0..<5).map { Int(Kernel.value(described.body, $0 * 4)) },
      [
        Int(HostedSecureElement.interfaceVersion), configuration.counterCount,
        configuration.slotCount, configuration.slotBytes, configuration.bufferBytes,
      ])
    // What it says is true of it.
    XCTAssertEqual(kernel.counter(2), 0)
    XCTAssertNil(kernel.counter(3))
    XCTAssertEqual(kernel.status(.readCounter, Kernel.word(3)), .outOfRange)
    XCTAssertEqual(kernel.seal(4, to: [try XCTUnwrap(kernel.chain)], [UInt8](repeating: 1, count: 100)), .done)
    XCTAssertEqual(kernel.seal(5, to: [try XCTUnwrap(kernel.chain)], [1]), .outOfRange)
    XCTAssertEqual(kernel.seal(3, to: [try XCTUnwrap(kernel.chain)], [UInt8](repeating: 1, count: 101)), .tooLarge)
    XCTAssertTrue(element.isSealed(slot: 4))
    XCTAssertFalse(element.isSealed(slot: 3))
  }

  func testACounterOnlyCountsUpAndOutlivesEveryReset() throws {
    let (domain, element) = try platform()
    var (machine, kernel) = try boot(domain)
    XCTAssertEqual(kernel.counter(0), 0)
    XCTAssertEqual(kernel.call(.incrementCounter, Kernel.word(0))?.body, Kernel.word(1) + Kernel.word(0))
    XCTAssertEqual(kernel.advance(0, to: 7), .done)
    XCTAssertEqual(kernel.advance(0, to: 6), .wouldDecrease)
    XCTAssertEqual(kernel.advance(0, to: 7), .done, "raising to what it is changes nothing")
    XCTAssertEqual(kernel.advance(1, to: 1 << 40), .done)
    XCTAssertEqual(kernel.advance(99, to: 1), .outOfRange)
    XCTAssertEqual(kernel.counter(0), 7)
    XCTAssertEqual(kernel.counter(1), 1 << 40)

    (machine, kernel) = try reboot(machine, .warm)
    XCTAssertEqual(kernel.counter(0), 7)
    (machine, kernel) = try reboot(machine, .cold)
    XCTAssertEqual(kernel.counter(0), 7)
    XCTAssertEqual(kernel.counter(1), 1 << 40)
    XCTAssertEqual(kernel.advance(0, to: 3), .wouldDecrease, "no boot can take it back")

    // A counter at its end counts no further and does not wrap.
    XCTAssertEqual(kernel.advance(2, to: .max), .done)
    XCTAssertEqual(kernel.status(.incrementCounter, Kernel.word(2)), .exhausted)
    XCTAssertEqual(element.counterValue(2), .max)
    XCTAssertNil(element.counterValue(99))
  }

  func testTheIdentifierFollowsWhatWasMeasured() throws {
    let (domain, element) = try platform()
    var (machine, kernel) = try boot(domain)
    let atReset = try XCTUnwrap(kernel.key("volume"))
    XCTAssertEqual(atReset.count, HostedSecureElement.digestBytes)
    XCTAssertEqual(kernel.status(.derive, kernelA), .done)
    let underA = try XCTUnwrap(kernel.key("volume"))
    XCTAssertNotEqual(underA, atReset)
    XCTAssertNotEqual(kernel.key("other"), underA, "a key per label")
    XCTAssertEqual(kernel.key("volume"), underA, "asking changes nothing")
    XCTAssertEqual(
      kernel.chain, HostedSecureElement.measurementChain(firmware: loader, inputs: [kernelA]))

    // The same boot again has the same keys; another kernel has others.
    (machine, kernel) = try reboot(machine)
    XCTAssertEqual(kernel.key("volume"), atReset)
    XCTAssertEqual(kernel.status(.derive, kernelA), .done)
    XCTAssertEqual(kernel.key("volume"), underA)
    (machine, kernel) = try reboot(machine, .cold)
    XCTAssertEqual(kernel.status(.derive, kernelB), .done)
    let underB = try XCTUnwrap(kernel.key("volume"))
    XCTAssertNotEqual(underB, underA)

    // Order matters, and so does the firmware the boot ROM measured.
    XCTAssertEqual(kernel.status(.derive, kernelA), .done)
    let underBA = try XCTUnwrap(kernel.key("volume"))
    (machine, kernel) = try reboot(machine)
    XCTAssertEqual(kernel.status(.derive, kernelA), .done)
    XCTAssertEqual(kernel.status(.derive, kernelB), .done)
    XCTAssertNotEqual(kernel.key("volume"), underBA)
    XCTAssertTrue(element.updateFirmware(measurement: [9, 9]))
    XCTAssertFalse(element.updateFirmware(measurement: [UInt8](repeating: 0, count: 500)))
    (machine, kernel) = try reboot(machine)
    XCTAssertEqual(kernel.status(.derive, kernelA), .done)
    XCTAssertNotEqual(kernel.key("volume"), underA)
    XCTAssertEqual(
      kernel.chain, HostedSecureElement.measurementChain(firmware: [9, 9], inputs: [kernelA]))

    // Another device, the same boot: its keys are its own.
    let (otherDomain, _) = try platform()
    let (_, other) = try boot(otherDomain)
    XCTAssertNotEqual(other.key("volume"), atReset)
    // The same device secret is the same device.
    let secret = [UInt8](repeating: 0x5E, count: 32)
    var keys: [[UInt8]] = []
    for _ in 0..<2 {
      let (twin, _) = try platform(
        HostedSecureElementConfiguration(uniqueDeviceSecret: secret, firmwareMeasurement: loader))
      keys.append(try XCTUnwrap(try boot(twin).1.key("volume")))
    }
    XCTAssertEqual(keys[0], keys[1])
  }

  func testDerivationIsClosedUntilTheNextReset() throws {
    let (domain, _) = try platform()
    var (machine, kernel) = try boot(domain)
    XCTAssertEqual(kernel.status(.derive, kernelA), .done)
    XCTAssertEqual(kernel.derivationLocked, false)
    XCTAssertEqual(kernel.status(.lockDerivation), .done)
    let key = try XCTUnwrap(kernel.key("k"))
    let chain = try XCTUnwrap(kernel.chain)
    XCTAssertEqual(kernel.status(.derive, kernelB), .locked)
    XCTAssertEqual(kernel.key("k"), key, "a refused derivation changes nothing")
    XCTAssertEqual(kernel.chain, chain)
    XCTAssertEqual(kernel.status(.derive, []), .malformed)
    XCTAssertEqual(kernel.status(.derive, [UInt8](repeating: 0, count: 129)), .malformed)

    // A soft reboot is not a reset: no boot ROM ran.
    let refusal = machine.run(cpu: 0) {
      _ = machine.maskInterrupts()
      return machine.enterKernel(blockAddress: 1, quiesceStarted: 0)
    }
    XCTAssertEqual(refusal, .some(nil))
    XCTAssertTrue(machine.powerOff())
    (machine, kernel) = try boot(domain)
    XCTAssertEqual(kernel.derivationLocked, true)
    XCTAssertEqual(kernel.key("k"), key)
    XCTAssertEqual(kernel.status(.derive, kernelB), .locked)

    (machine, kernel) = try reboot(machine)
    XCTAssertEqual(kernel.derivationLocked, false)
    XCTAssertEqual(kernel.status(.derive, kernelB), .done)
  }

  func testTheManufacturerChecksWhatBooted() throws {
    let (domain, element) = try platform()
    let (_, kernel) = try boot(domain)
    XCTAssertEqual(kernel.status(.derive, kernelA), .done)
    let nonce = [UInt8](repeating: 0x77, count: 32)
    let statement = try XCTUnwrap(kernel.call(.attest, nonce)).body
    XCTAssertTrue(element.verifies(attestation: statement, nonce: nonce, firmware: loader, inputs: [kernelA]))
    // The statement carries the chain the kernel can read.
    XCTAssertEqual(Array(statement.prefix(32)), kernel.chain)

    XCTAssertFalse(
      element.verifies(attestation: statement, nonce: nonce, firmware: loader, inputs: [kernelB]))
    XCTAssertFalse(element.verifies(attestation: statement, nonce: nonce, firmware: loader, inputs: []))
    XCTAssertFalse(
      element.verifies(attestation: statement, nonce: nonce, firmware: [1], inputs: [kernelA]))
    var replayed = nonce
    replayed[0] ^= 1
    XCTAssertFalse(
      element.verifies(attestation: statement, nonce: replayed, firmware: loader, inputs: [kernelA]))
    var forged = statement
    forged[forged.count - 1] ^= 1
    XCTAssertFalse(element.verifies(attestation: forged, nonce: nonce, firmware: loader, inputs: [kernelA]))
    XCTAssertFalse(
      element.verifies(attestation: Array(statement.dropLast()), nonce: nonce, firmware: loader, inputs: [kernelA]))
    // Another device that booted the same is another device.
    let (_, other) = try platform()
    XCTAssertFalse(other.verifies(attestation: statement, nonce: nonce, firmware: loader, inputs: [kernelA]))
    XCTAssertEqual(kernel.status(.attest, [1, 2, 3]), .malformed)
  }

  func testSealedBytesComeBackOnlyToTheBootTheyWereSealedTo() throws {
    let (domain, element) = try platform()
    var (machine, kernel) = try boot(domain)
    XCTAssertEqual(kernel.unseal(0)?.status, .empty)
    XCTAssertEqual(kernel.status(.derive, kernelA), .done)
    let chainA = try XCTUnwrap(kernel.chain)
    let secret = Array("the volume key".utf8)
    XCTAssertEqual(kernel.seal(0, to: [chainA], secret), .done)
    XCTAssertEqual(kernel.unseal(0), Kernel.Answer(status: .done, body: secret))
    XCTAssertEqual(kernel.seal(0, to: [chainA], [1]), .occupied)
    XCTAssertEqual(kernel.unseal(0)?.body, secret, "a refused seal changes nothing")

    // Whatever runs next is not what it was sealed to.
    XCTAssertEqual(kernel.status(.derive, [1]), .done)
    XCTAssertEqual(kernel.unseal(0), Kernel.Answer(status: .policyMismatch, body: []))

    // Another kernel does not get it, on either side of a cold reset.
    (machine, kernel) = try reboot(machine, .cold)
    XCTAssertEqual(kernel.unseal(0)?.status, .policyMismatch, "before the kernel is measured")
    XCTAssertEqual(kernel.status(.derive, kernelB), .done)
    XCTAssertEqual(kernel.unseal(0)?.status, .policyMismatch)
    (machine, kernel) = try reboot(machine)
    XCTAssertEqual(kernel.status(.derive, kernelA), .done)
    XCTAssertEqual(kernel.unseal(0)?.body, secret)

    // An update: sealed to the kernel that runs and the one that replaces it.
    let chainB = HostedSecureElement.measurementChain(firmware: loader, inputs: [kernelB])
    XCTAssertEqual(kernel.seal(1, to: [chainA, chainB], [42]), .done)
    (machine, kernel) = try reboot(machine)
    XCTAssertEqual(kernel.status(.derive, kernelB), .done)
    XCTAssertEqual(kernel.unseal(1)?.body, [42])
    XCTAssertEqual(kernel.unseal(0)?.status, .policyMismatch)

    // Erasing needs no measurement: it gives nothing away.
    XCTAssertEqual(kernel.status(.erase, Kernel.word(0)), .done)
    XCTAssertEqual(kernel.status(.erase, Kernel.word(0)), .empty)
    XCTAssertEqual(kernel.unseal(0)?.status, .empty)
    XCTAssertFalse(element.isSealed(slot: 0))
    XCTAssertTrue(element.isSealed(slot: 1))
    XCTAssertEqual(kernel.seal(0, to: [chainB], [7, 7]), .done)
    XCTAssertEqual(kernel.unseal(0)?.body, [7, 7])

    // What is not a seal command stores nothing.
    XCTAssertEqual(kernel.seal(2, to: [], [1]), .malformed)
    XCTAssertEqual(kernel.seal(2, to: [chainA, chainB, chainA], [1]), .malformed)
    XCTAssertEqual(kernel.seal(2, to: [chainA], []), .malformed)
    XCTAssertEqual(
      kernel.status(.seal, Kernel.word(2) + Kernel.word(1) + chainA + Kernel.word(9) + [1]), .malformed,
      "a length that lies")
    XCTAssertFalse(element.isSealed(slot: 2))
  }

  func testALockedSlotStaysShutUntilTheNextReset() throws {
    let (domain, _) = try platform()
    var (machine, kernel) = try boot(domain)
    let chain = try XCTUnwrap(kernel.chain)
    XCTAssertEqual(kernel.seal(0, to: [chain], [1]), .done)
    XCTAssertEqual(kernel.seal(1, to: [chain], [2]), .done)
    XCTAssertEqual(kernel.status(.lockSlot, Kernel.word(0)), .done)
    XCTAssertEqual(kernel.unseal(0), Kernel.Answer(status: .locked, body: []))
    XCTAssertEqual(kernel.unseal(1)?.body, [2], "only the slot locked")
    XCTAssertEqual(kernel.status(.lockSlot, Kernel.word(64)), .outOfRange)
    (machine, kernel) = try reboot(machine)
    XCTAssertEqual(kernel.unseal(0)?.body, [1])
    _ = machine
  }

  func testACommandTakesThePartsTimeAndAWriteLonger() throws {
    let (domain, element) = try platform(
      HostedSecureElementConfiguration(operationMicroseconds: 100, writeMicroseconds: 5_000))
    let (machine, kernel) = try boot(domain)
    let ready = HostedSecureElement.ready, busy = HostedSecureElement.busy
    kernel.start(Kernel.word(HostedSecureElementCommand.readCounter.rawValue) + Kernel.word(0))
    XCTAssertEqual(kernel.mailbox.status(), busy)
    XCTAssertEqual(kernel.mailbox.length(), 0, "nothing to read yet")
    XCTAssertEqual(kernel.mailbox.word(at: 0), 0, "the buffer is the part's meanwhile")
    machine.advanceCounter(by: 99_999)
    XCTAssertTrue(element.isBusy)
    machine.advanceCounter(by: 1)
    XCTAssertEqual(kernel.mailbox.status(), ready)
    XCTAssertEqual(kernel.finish()?.status, .done)
    XCTAssertEqual(kernel.mailbox.status(), 0, "acknowledged")
    XCTAssertEqual(kernel.mailbox.word(at: 4), 0, "and the answer is gone from the buffer")

    kernel.start(Kernel.word(HostedSecureElementCommand.incrementCounter.rawValue) + Kernel.word(0))
    machine.advanceCounter(by: 4_999_999)
    XCTAssertEqual(kernel.mailbox.status(), busy)
    XCTAssertEqual(element.counterValue(0), 0, "nothing changes before it is done")
    machine.advanceCounter(by: 1)
    XCTAssertEqual(element.counterValue(0), 1)
    XCTAssertEqual(kernel.finish()?.status, .done)

    // A kernel that does not wait: what it writes meanwhile is lost.
    kernel.start(Kernel.word(HostedSecureElementCommand.incrementCounter.rawValue) + Kernel.word(0))
    kernel.start(Kernel.word(HostedSecureElementCommand.incrementCounter.rawValue) + Kernel.word(1))
    XCTAssertGreaterThan(element.ignoredWriteCount, 0)
    machine.advanceCounter(by: 5_000_000)
    XCTAssertEqual(element.counterValue(0), 2)
    XCTAssertEqual(element.counterValue(1), 0)
    XCTAssertEqual(element.executedCommandCount, 3)

    // The part can be slower than it was.
    XCTAssertEqual(kernel.finish()?.status, .done)
    element.setCommandTime(microseconds: 1_000_000, writeMicroseconds: 1_000_000)
    XCTAssertNil(kernel.call(.readState), "the driver gives up")
    machine.advanceCounter(by: 1_000_000_000)
    XCTAssertEqual(kernel.finish()?.status, .done, "the answer was only late")
  }

  func testACommandTheMachineResetsUnderNeverHappened() throws {
    let (domain, element) = try platform(HostedSecureElementConfiguration(writeMicroseconds: 1_000))
    var (machine, kernel) = try boot(domain)
    XCTAssertEqual(kernel.advance(0, to: 5), .done)
    kernel.start(Kernel.word(HostedSecureElementCommand.incrementCounter.rawValue) + Kernel.word(0))
    machine.advanceCounter(by: 400_000)
    (machine, kernel) = try reboot(machine)
    XCTAssertEqual(element.interruptedCommandCount, 1)
    XCTAssertEqual(kernel.mailbox.status(), 0, "the part starts over idle")
    XCTAssertEqual(kernel.counter(0), 5)

    // One that had its time before the reset did.
    kernel.start(Kernel.word(HostedSecureElementCommand.incrementCounter.rawValue) + Kernel.word(0))
    machine.advanceCounter(by: 1_000_000)
    (machine, kernel) = try reboot(machine)
    XCTAssertEqual(element.interruptedCommandCount, 1)
    XCTAssertEqual(kernel.counter(0), 6)
    XCTAssertEqual(kernel.mailbox.status(), 0, "its answer went with the reset")
  }

  func testAPartThatIsBroken() throws {
    let (domain, element) = try platform()
    var (machine, kernel) = try boot(domain)
    let chain = try XCTUnwrap(kernel.chain)
    XCTAssertEqual(kernel.seal(0, to: [chain], [1]), .done)

    element.setStorageFailing(true)
    XCTAssertEqual(kernel.advance(0, to: 9), .storageFailure)
    XCTAssertEqual(kernel.status(.incrementCounter, Kernel.word(0)), .storageFailure)
    XCTAssertEqual(kernel.seal(1, to: [chain], [1]), .storageFailure)
    XCTAssertEqual(kernel.status(.erase, Kernel.word(0)), .storageFailure)
    XCTAssertEqual(kernel.counter(0), 0, "what it held is still read")
    XCTAssertEqual(kernel.unseal(0)?.body, [1])
    XCTAssertFalse(element.isSealed(slot: 1))
    element.setStorageFailing(false)
    XCTAssertEqual(kernel.advance(0, to: 9), .done)

    element.setEntropyFailing(true)
    XCTAssertEqual(kernel.call(.random, Kernel.word(16)), Kernel.Answer(status: .noEntropy, body: []))
    element.setEntropyFailing(false)

    element.setHung(true)
    XCTAssertNil(kernel.call(.readState), "bounded by the driver's patience")
    machine.advanceCounter(by: 3_600_000_000_000)
    XCTAssertTrue(element.isBusy)
    element.setHung(false)
    XCTAssertTrue(element.isBusy, "what hung stays hung")
    (machine, kernel) = try reboot(machine)
    XCTAssertEqual(kernel.status(.readState), .done)
    XCTAssertEqual(kernel.counter(0), 9)
  }

  func testEntropyIsAsMuchAsAskedForAndNeverTheSame() throws {
    let (domain, _) = try platform()
    let (_, kernel) = try boot(domain)
    let first = try XCTUnwrap(kernel.call(.random, Kernel.word(48)))
    let second = try XCTUnwrap(kernel.call(.random, Kernel.word(48)))
    XCTAssertEqual(first.status, .done)
    XCTAssertEqual(first.body.count, 48)
    XCTAssertNotEqual(first.body, second.body)
    XCTAssertEqual(kernel.call(.random, Kernel.word(0)), Kernel.Answer(status: .done, body: []))
    let most = UInt32(kernel.mailbox.bufferBytes - 4)
    XCTAssertEqual(kernel.call(.random, Kernel.word(most))?.body.count, Int(most))
    XCTAssertEqual(kernel.status(.random, Kernel.word(most + 1)), .tooLarge)
  }

  func testWhatIsNotACommandIsRefused() throws {
    let (domain, element) = try platform()
    let (_, kernel) = try boot(domain)
    kernel.start(Kernel.word(0xDEAD))
    XCTAssertEqual(kernel.finish()?.status, .unknownCommand)
    for command: HostedSecureElementCommand in [.describe, .lockDerivation, .readState] {
      XCTAssertEqual(kernel.status(command, [0]), .malformed, "\(command)")
    }
    XCTAssertEqual(kernel.derivationLocked, false, "a malformed lock locks nothing")
    for command: HostedSecureElementCommand in [
      .readCounter, .incrementCounter, .unseal, .lockSlot, .erase, .random,
    ] {
      XCTAssertEqual(kernel.status(command), .malformed, "\(command)")
      XCTAssertEqual(kernel.status(command, [0, 0, 0, 0, 0]), .malformed, "\(command)")
    }
    XCTAssertEqual(kernel.status(.advanceCounter, Kernel.word(0)), .malformed)
    XCTAssertEqual(kernel.status(.deriveKey, [UInt8](repeating: 1, count: 65)), .malformed)

    // A length no message has is not taken at all.
    let taken = element.executedCommandCount
    for length in [0, 3, UInt32(kernel.mailbox.bufferBytes) + 4] {
      kernel.mailbox.setLength(length)
      kernel.mailbox.setControl(HostedSecureElement.submit)
      XCTAssertEqual(kernel.mailbox.status(), HostedSecureElement.refused, "length \(length)")
      XCTAssertNil(kernel.finish())
    }
    XCTAssertEqual(element.executedCommandCount, taken)
    XCTAssertEqual(kernel.status(.readState), .done, "and the next message is")
    XCTAssertEqual(kernel.mailbox.status(), 0)
  }

  func testTheMailboxIsGoneWithTheMapping() throws {
    let (domain, element) = try platform()
    let (_, kernel) = try boot(domain)
    XCTAssertEqual(kernel.advance(0, to: 1), .done)
    XCTAssertTrue(kernel.mailbox.unmap())
    XCTAssertFalse(kernel.mailbox.unmap())
    XCTAssertEqual(kernel.mailbox.identity(), .max)
    XCTAssertNil(kernel.call(.incrementCounter, Kernel.word(0)))
    XCTAssertEqual(element.counterValue(0), 1)
  }

  func testThePartIsReachedFromEveryCPUAndOnTheHostCounter() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let element = try XCTUnwrap(
      domain.installSecureElement(
        HostedSecureElementConfiguration(operationMicroseconds: 10, writeMicroseconds: 30)))
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, resetDomain: domain))
    let kernel = Kernel(mailbox: try XCTUnwrap(HostedSecureElementMailbox(machine: machine)))
    for cpu in 0..<2 {
      machine.run(cpu: cpu) {
        XCTAssertEqual(kernel.status(.incrementCounter, Kernel.word(UInt32(cpu))), .done)
        XCTAssertEqual(kernel.counter(UInt32(cpu)), 1)
      }
    }
    XCTAssertEqual(element.ignoredWriteCount, 0)
  }
}
