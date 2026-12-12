import Dispatch
import Foundation
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinGPUMemory
import TarwinKernelRandom
import TarwinObject
import TarwinObjectCalls
import TarwinRandomCore
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

private struct DeadCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? { fatalError() }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { fatalError() }
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    fatalError()
  }
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool { fatalError() }
}

private struct DeadWord: PinnedWaitWord {
  var physical: WaitAddress { fatalError() }
  func load() -> UInt64? { fatalError() }
}

private struct DeadConfig: SlotConfigSpace {
  func policy(offset: UInt32, width: UInt32) -> ConfigPolicy { fatalError() }
  mutating func read(offset: UInt32, width: UInt32) -> ConfigReply { fatalError() }
  mutating func write(offset: UInt32, width: UInt32, value: UInt32) -> Bool { fatalError() }
}

private struct DeadHardware: DevicePowerHardware, DeviceResetHardware {
  mutating func configurePowerDomain(for target: DevicePowerState) -> DeviceControlCompletion {
    fatalError()
  }
  mutating func writeBusPower(_ target: DevicePowerState) -> DeviceControlCompletion {
    fatalError()
  }
  mutating func readBusPower() -> DevicePowerRead { fatalError() }
  mutating func startReset(_ kind: DeviceResetKind) -> DeviceControlCompletion { fatalError() }
  mutating func pollReset(_ kind: DeviceResetKind) -> DeviceControlCompletion { fatalError() }
}

private struct DeadTeardown: GroupTeardown {
  mutating func maskInterrupts(group: UInt64) -> Bool { fatalError() }
  mutating func revokeMaps(group: UInt64) -> Bool { fatalError() }
  mutating func retireDma(group: UInt64) -> Bool { fatalError() }
  mutating func reset(group: UInt64) -> Bool { fatalError() }
}

/// Test evidence for the mask/generation ordering the machine hook
/// contract requires. The meter is itself locked because host test draws run on
/// independent threads rather than behind interrupt masking.
private final class InterruptMeter {
  private let gate = NSLock()
  private(set) var masked = 0
  private(set) var violations = 0
  private(set) var generationReads = 0
  private var nextToken: UInt64 = 0

  func mask() -> UInt64 {
    gate.lock()
    masked += 1
    nextToken += 1
    let token = nextToken
    gate.unlock()
    return token
  }

  func restore(_ token: UInt64) {
    gate.lock()
    masked -= 1
    gate.unlock()
  }

  func generationRead() {
    gate.lock()
    generationReads += 1
    if masked == 0 { violations += 1 }
    gate.unlock()
  }
}

/// Pinned generator storage and the machine random gate, in the same shape a
/// kernel image uses. Both are deliberately independent heap storage here so
/// the tests exercise the pinned composition rather than temporary values.
private final class AddressRandomRig {
  let random: UnsafeMutablePointer<KernelRandom>
  let gate: UnsafeMutablePointer<KernelSpinLock>
  let interrupts = InterruptMeter()
  var generation: RandomEpoch? = .physical
  var generationReads: Int { interrupts.generationReads }

  static func makeGenerator() -> UnsafeMutablePointer<KernelRandom>? {
    let random = UnsafeMutablePointer<KernelRandom>.allocate(capacity: 1)
    var made = false
    [UInt8](0..<64).withUnsafeBytes { boot in
      let sample = UnsafeRawBufferPointer(rebasing: boot[..<32])
      if let generator = KernelRandom(
        policy: .certified, bootSeed: boot, hardware: sample,
        source: .physicalHardware, generation: .physical)
      {
        random.initialize(to: generator)
        made = true
      }
    }
    guard made else {
      random.deallocate()
      return nil
    }
    return random
  }

  init?() {
    guard let generator = Self.makeGenerator() else { return nil }
    random = generator
    gate = UnsafeMutablePointer<KernelSpinLock>.allocate(capacity: 1)
    gate.initialize(to: KernelSpinLock())
  }

  deinit {
    gate.deinitialize(count: 1)
    gate.deallocate()
    random.deinitialize(count: 1)
    random.deallocate()
  }
}

/// The smallest machine needed to exercise the inherited production witness.
/// Every unrelated hook fatal-errors: these tests prove randomness service
/// composition, not the rest of the device call layer.
private final class AddressMachine: GpuAddressReservationServiceMachine {
  typealias Copy = DeadCopy
  typealias Word = DeadWord
  typealias Config = DeadConfig
  typealias Hardware = DeadHardware
  typealias Teardown = DeadTeardown
  typealias Dma = NoDeviceDma
  typealias Interrupts = NoDeviceInterrupts
  typealias Firmware = NoDeviceFirmware
  typealias Doorbells = NoDeviceDoorbells

  let rig: AddressRandomRig
  init(rig: AddressRandomRig) { self.rig = rig }

  var copy: DeadCopy { DeadCopy() }
  var userRange: Range<UInt64> { 0..<0x8000 }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }
  var waitPriority: UInt32 { 0 }

  func withGpuAddressReservationRandom<R>(
    _ body: (UnsafeMutablePointer<KernelRandom>, RandomEpoch?) -> R
  ) -> R {
    let ticket = rig.gate.pointee.lockInterrupts(mask: { rig.interrupts.mask() })
    rig.interrupts.generationRead()
    let generation = rig.generation
    let result = body(rig.random, generation)
    rig.gate.pointee.unlockInterrupts(ticket, restore: { rig.interrupts.restore($0) })
    return result
  }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (DeadWord) -> R) -> R? {
    fatalError()
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { fatalError() }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { fatalError() }
  func schedule(_ event: AddressChange, deadline: UInt64) { fatalError() }
  func park(_ ticket: SleepTicket) -> WaitEnd { fatalError() }
  func destroy(_ header: UnsafePointer<ObjectHeader>) { fatalError() }
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome { fatalError() }
  func lastHandleClosed(koid: UInt64, kind: UInt32) { fatalError() }
  func invalidated(process: UInt64, name: UInt64) { fatalError() }
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) { fatalError() }
  func kick(process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func exitCurrentThread(code: Int64) { fatalError() }
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation { fatalError() }
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    fatalError()
  }
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult { fatalError() }

  func configSpace(of node: RegistryNode) -> DeadConfig? { nil }
  func controlHardware(of node: RegistryNode) -> DeadHardware { DeadHardware() }
  func isolate(group: UInt64, epoch: UInt64) -> Bool { fatalError() }
  func teardown() -> DeadTeardown { fatalError() }
  func recordConfig(lease: GroupLease, payload: DeviceRecordingPayload) { fatalError() }
}

final class AddressReservationMachineServicesTests: XCTestCase {
  func testDefaultWitnessDrawsTheSameStreamAsThePinnedKernelRandom() throws {
    let rig = try XCTUnwrap(AddressRandomRig())
    let expectedRig = try XCTUnwrap(AddressRandomRig())
    let machine = AddressMachine(rig: rig)

    let first = machine.addressReservationWord()
    let expectedFirst = expectedRig.random.pointee.word(generation: .physical)
    XCTAssertNotNil(first)
    XCTAssertEqual(first, expectedFirst)
    XCTAssertEqual(rig.generationReads, 1)

    let second = machine.addressReservationWord()
    let expectedSecond = expectedRig.random.pointee.word(generation: .physical)
    XCTAssertNotNil(second)
    XCTAssertEqual(second, expectedSecond)
    XCTAssertNotEqual(first, second)
    XCTAssertEqual(rig.generationReads, 2)
    XCTAssertEqual(rig.interrupts.violations, 0)
    XCTAssertEqual(rig.interrupts.masked, 0)
  }

  func testUnavailableGenerationRefusesTheDrawWithoutSupplyingEntropy() throws {
    let rig = try XCTUnwrap(AddressRandomRig())
    let machine = AddressMachine(rig: rig)
    rig.generation = nil

    XCTAssertNil(machine.addressReservationWord())
    XCTAssertEqual(rig.generationReads, 1)

    // KernelRandom fails closed after unavailable or mismatched generation
    // evidence; the GPU witness deliberately propagates that refusal rather
    // than inventing another randomness source.
    rig.generation = .physical
    XCTAssertNil(machine.addressReservationWord())
    XCTAssertEqual(rig.generationReads, 2)
    XCTAssertEqual(rig.interrupts.violations, 0)
    XCTAssertEqual(rig.interrupts.masked, 0)
  }

  func testConcurrentDrawsAreSerializedThroughTheRandomJoin() throws {
    let rig = try XCTUnwrap(AddressRandomRig())
    let machine = AddressMachine(rig: rig)
    let results = NSLock()
    var words = Set<UInt64>()
    var failures = 0

    DispatchQueue.concurrentPerform(iterations: 64) { _ in
      if let word = machine.addressReservationWord() {
        results.lock()
        words.insert(word)
        results.unlock()
      } else {
        results.lock()
        failures += 1
        results.unlock()
      }
    }

    XCTAssertEqual(failures, 0)
    XCTAssertEqual(words.count, 64)
    XCTAssertEqual(rig.generationReads, 64)
    XCTAssertEqual(rig.interrupts.violations, 0)
    XCTAssertEqual(rig.interrupts.masked, 0)
  }
}
