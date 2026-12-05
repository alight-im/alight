import XCTest
@testable import TarwinHV
import TarwinHVNested

// End-to-end nested-virtualization integration evidence: the nested outer
// coordinator runs over the machine's real guest radix tables (the same
// hardware-walked sv48x4, NPT and EPT formats the builder publishes) and the
// atomic kernel direct-map memory, never over a flat test double. Mappings
// are deliberately non-identity so a translation mistake cannot hide behind
// IPA == PA.
final class NestedIntegrationTests: XCTestCase {
  private struct HarnessHardware: TVISAHardware {
    var counter: UInt64 = 0
    var cancel = false
    var physicalInterrupt = false
    var fileInterrupts: [UInt32] = []
    var bufferData: UInt64 = 0
    var predictorTarget: UInt64 = 0

    mutating func machineCounter() -> UInt64 { counter }
    mutating func trainPredictor(guest: UInt64, target: UInt64) {}
    mutating func leaveDataInBuffers(_ value: UInt64, guest: UInt64) { bufferData = value }
    mutating func sampleBuffers(guest: UInt64) -> UInt64 { bufferData }
    mutating func samplePredictor(guest: UInt64) -> UInt64 { predictorTarget }
    mutating func physicalInterruptPending() -> Bool { physicalInterrupt }
    mutating func consumeCancelRequest() -> Bool {
      let value = cancel
      cancel = false
      return value
    }
    mutating func hasFileInterrupt() -> Bool { !fileInterrupts.isEmpty }
    mutating func claimFileInterrupt() -> UInt32? {
      fileInterrupts.isEmpty ? nil : fileInterrupts.removeFirst()
    }
  }

  /// One contiguous physical machine: a radix-table arena at its base and
  /// guest RAM after it, both inside one direct-map window.
  private final class PhysicalMachine {
    /// Physical base of the whole window. 1 MiB is aligned for every root
    /// format and far enough into the space to catch truncation mistakes.
    static let physicalBase: UInt64 = 0x10_0000
    static let arenaFrames = 32
    static let ramBytes = 0x30_000
    /// Total window: arena plus RAM.
    static let windowBytes = arenaFrames * 4096 + ramBytes
    /// First physical address the guest may own, past the table arena.
    static let ramPA = physicalBase + UInt64(arenaFrames * 4096)

    let allocation: UnsafeMutableRawPointer
    let memory: NestedDirectMapMemory<NestedKernelAtomicOperations>

    init?() {
      let allocation = UnsafeMutableRawPointer.allocate(
        byteCount: Self.windowBytes, alignment: 16384)
      allocation.initializeMemory(as: UInt8.self, repeating: 0, count: Self.windowBytes)
      self.allocation = allocation
      guard let memory = unsafe NestedDirectMapMemory(
        directMapBase: UInt(bitPattern: allocation),
        physicalBase: Self.physicalBase,
        physicalEnd: Self.physicalBase + UInt64(Self.windowBytes),
        atomics: NestedKernelAtomicOperations())
      else { return nil }
      self.memory = memory
    }

    deinit {
      allocation.deallocate()
    }

    /// Builds the outer machine's stage-two tables in this machine's arena.
    /// The returned value is copyable-free table ownership; the view for the
    /// nested engine comes from `makeNestedStageTwoView` while it lives.
    func makeTables(_ format: GuestRadixFormat) -> GuestRadixTables? {
      let words = UnsafeMutableBufferPointer<UInt64>(
        start: allocation.assumingMemoryBound(to: UInt64.self),
        count: Self.arenaFrames * 512)
      return unsafe GuestRadixTables(
        format: format, arena: words, physicalBase: Self.physicalBase)
    }

    private func directPointer(_ hostAddress: UInt64) -> UnsafeMutableRawPointer {
      allocation.advanced(by: Int(hostAddress - Self.physicalBase))
    }

    func writeInstruction(_ hostAddress: UInt64, _ instruction: TVISAInstruction) {
      let (low, high) = instruction.encoded
      directPointer(hostAddress).storeBytes(of: low.littleEndian, as: UInt64.self)
      directPointer(hostAddress + 8).storeBytes(of: high.littleEndian, as: UInt64.self)
    }

    func writeWord(_ hostAddress: UInt64, _ value: UInt64) {
      directPointer(hostAddress).storeBytes(of: value.littleEndian, as: UInt64.self)
    }

    func readWord(_ hostAddress: UInt64) -> UInt64 {
      directPointer(hostAddress).load(as: UInt64.self)
    }
  }

  private func controlWord(architecture: NestedArchitecture) -> UInt64 {
    NestedRegisterLayout.version | NestedRegisterLayout.interruptsMasked
      | (UInt64(architecture.rawValue) + 1) << NestedRegisterLayout.architectureShift
  }

  /// The shared outer machine shape: IPA 0...0xffff backed by non-identity
  /// RAM, outer code at IPA 0, the register page at IPA 0x1000 and the inner
  /// guest at IPA 0x4000. The tables are noncopyable, so every test builds
  /// them in its own scope and the copyable view outlives nothing but the
  /// arena the machine owns.
  private func buildOuterMachine(
    _ machine: PhysicalMachine, format: GuestRadixFormat
  ) -> GuestRadixTables? {
    guard var tables = machine.makeTables(format) else { return nil }
    guard tables.install(
      ipa: 0, bytes: 0x1_0000, pinnedPA: PhysicalMachine.ramPA, permissions: 7)
    else { return nil }
    return tables
  }

  /// Writes the register-page control record for an inner vCPU at IPA `pc`
  /// with the given intercept mask. The register page backs IPA 0x1000.
  private func writeControl(
    _ machine: PhysicalMachine, architecture: NestedArchitecture,
    interceptMask: UInt64, pc: UInt64
  ) {
    let page = PhysicalMachine.ramPA + 0x1000
    machine.writeWord(page, controlWord(architecture: architecture))
    machine.writeWord(page + 8, interceptMask)
    machine.writeWord(page + 16, pc)
    machine.writeWord(page + 56, 1 << 32)
  }

  private func nestedArchitecture(_ format: GuestRadixFormat) -> NestedArchitecture {
    switch format {
    case .sv48x4: return .rv64
    case .npt: return .x64SVM
    case .ept: return .x64VMX
    }
  }

  private func reflectedHypercallRoundTrip(_ format: GuestRadixFormat) {
    guard let machine = PhysicalMachine(),
      let tables = buildOuterMachine(machine, format: format)
    else {
      XCTFail("machine construction failed")
      return
    }
    let view = tables.makeNestedStageTwoView()
    let architecture = nestedArchitecture(format)
    let ram = PhysicalMachine.ramPA
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 16, .hypercall(9))
    machine.writeInstruction(ram + 0x4000, .hypercall(3))
    writeControl(
      machine, architecture: architecture,
      interceptMask: UInt64(1) << NestedExitCause.hypercall, pc: 0x4000)

    var state = TVISAGuestState()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterCoordinator(
      architecture: architecture, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: view, memory: machine.memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(state.pc, 32, "enterGuest completed; the outer hypercall is behind its instruction")
    XCTAssertEqual(state.executed, 2)
    let page = ram + 0x1000
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitCause * 8), NestedExitCause.hypercall)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.programCounter * 8), 0x4010)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.executed * 8), 1)
  }

  func testReflectedHypercallRoundTripThroughRealRadixTables() {
    reflectedHypercallRoundTrip(.sv48x4)
    reflectedHypercallRoundTrip(.npt)
    reflectedHypercallRoundTrip(.ept)
  }

  func testUnmappedInnerAccessIsStageTwoMissingFault() {
    guard let machine = PhysicalMachine(),
      let tables = buildOuterMachine(machine, format: .ept)
    else {
      XCTFail("machine construction failed")
      return
    }
    let view = tables.makeNestedStageTwoView()
    let ram = PhysicalMachine.ramPA
    // Inner guest: load from IPA 0x20000, past every leaf of the outer
    // machine, then a hypercall that must never run.
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 0x4000, .move(register: 5, value: 0x2_0000))
    machine.writeInstruction(ram + 0x4010, .load(register: 6, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4020, .hypercall(1))
    writeControl(machine, architecture: .x64VMX, interceptMask: 0, pc: 0x4000)

    var state = TVISAGuestState()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: view, memory: machine.memory, hardware: &hardware)

    guard case .exit(.memoryFault(let fault)) = result else {
      XCTFail("expected memory fault, got \(result)")
      return
    }
    XCTAssertEqual(fault.address, 0x2_0000)
    XCTAssertEqual(fault.operation, .read)
    XCTAssertFalse(fault.isPermission)
    XCTAssertEqual(fault.width, 8)
    XCTAssertEqual(fault.register, 6)
    guard case .stage2Missing(let missing) = fault.cause else {
      XCTFail("expected stage-two missing, got \(fault.cause)")
      return
    }
    XCTAssertEqual(missing, 0x2_0000)
    XCTAssertEqual(state.pc, 0, "the unintercepted fault belongs to the outer VMM; enterGuest is not completed")
  }

  func testReadOnlyLeafRejectsInnerStoreAsPermissionFault() {
    guard let machine = PhysicalMachine(),
      var tables = machine.makeTables(.npt)
    else {
      XCTFail("table construction failed")
      return
    }
    // Executable outer code and register page read-write-execute; a second
    // region read-only for the inner store target.
    XCTAssertTrue(tables.install(
      ipa: 0, bytes: 0x1_0000, pinnedPA: PhysicalMachine.ramPA, permissions: 7))
    XCTAssertTrue(tables.install(
      ipa: 0x2_0000, bytes: 0x1000, pinnedPA: PhysicalMachine.ramPA + 0x2_0000,
      permissions: 5))
    let view = tables.makeNestedStageTwoView()
    let ram = PhysicalMachine.ramPA
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 0x4000, .move(register: 5, value: 0x2_0000))
    machine.writeInstruction(ram + 0x4010, .move(register: 6, value: 0xaa))
    machine.writeInstruction(ram + 0x4020, .store(register: 6, base: 5, offset: 0, width: 8))
    writeControl(machine, architecture: .x64SVM, interceptMask: 0, pc: 0x4000)

    var state = TVISAGuestState()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64SVM, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: view, memory: machine.memory, hardware: &hardware)

    guard case .exit(.memoryFault(let fault)) = result else {
      XCTFail("expected memory fault, got \(result)")
      return
    }
    XCTAssertEqual(fault.address, 0x2_0000)
    XCTAssertEqual(fault.operation, .write)
    XCTAssertTrue(fault.isPermission)
    guard case .stage2Permission = fault.cause else {
      XCTFail("expected stage-two permission fault, got \(fault.cause)")
      return
    }
    // A faulting store writes nothing, proven in the machine's own memory.
    XCTAssertEqual(machine.readWord(PhysicalMachine.ramPA + 0x2_0000), 0)
  }

  func testInnerStoreDataReachesMachineMemoryThroughRealTables() {
    guard let machine = PhysicalMachine(),
      let tables = buildOuterMachine(machine, format: .sv48x4)
    else {
      XCTFail("machine construction failed")
      return
    }
    let view = tables.makeNestedStageTwoView()
    let ram = PhysicalMachine.ramPA
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 16, .shutdown)
    // Inner: store 0xfeed at IPA 0x3000 (backing PA ramPA + 0x3000), then stop.
    machine.writeInstruction(ram + 0x4000, .move(register: 5, value: 0x3000))
    machine.writeInstruction(ram + 0x4010, .move(register: 6, value: 0xfeed))
    machine.writeInstruction(ram + 0x4020, .store(register: 6, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4030, .hypercall(7))
    writeControl(
      machine, architecture: .rv64,
      interceptMask: UInt64(1) << NestedExitCause.hypercall, pc: 0x4000)

    var state = TVISAGuestState()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterCoordinator(architecture: .rv64, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: view, memory: machine.memory, hardware: &hardware)

    // The inner hypercall is reflected to the guest hypervisor, completing
    // enterGuest; the outer guest's own shutdown then stops the run. The
    // register page therefore records the reflected hypercall, and the
    // inner store has already reached machine memory through the real
    // tables.
    XCTAssertEqual(result, .exit(.shutdown))
    XCTAssertEqual(machine.readWord(ram + 0x3000), 0xfeed)
    let page = ram + 0x1000
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitCause * 8), NestedExitCause.hypercall)
  }
}
