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

  /// A minimal hardware-outer CPU contract implementation: the first entry
  /// stops at `enterGuest`, the composition completes it, and the next entry
  /// reports the outer hypercall after one completed outer instruction.
  private struct ScriptedOuterCPU: NestedOuterHardwareCPU {
    var nestedEntryCompleted = false

    mutating func enter(instructionBudget: UInt64) -> NestedOuterHardwareRun {
      if nestedEntryCompleted {
        return NestedOuterHardwareRun(exit: .hypercall(9), outerInstructionsExecuted: 1)
      }
      return NestedOuterHardwareRun(exit: .nestedEntry, outerInstructionsExecuted: 0)
    }

    mutating func completeNestedEntry() {
      nestedEntryCompleted = true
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

    /// The same arena viewed as eight AArch64 16 KiB table pages.
    func makeArmTables() -> ArmStageTwo? {
      let words = UnsafeMutableBufferPointer<UInt64>(
        start: allocation.assumingMemoryBound(to: UInt64.self),
        count: Self.arenaFrames * 512)
      return unsafe ArmStageTwo(arena: words, physicalBase: Self.physicalBase)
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

  /// Writes the register-page control record of an inner vCPU at IPA `pc`
  /// with the given intercept mask. The register page is at IPA `ipa`.
  private func writeControl(
    _ machine: PhysicalMachine, architecture: NestedArchitecture,
    interceptMask: UInt64, pc: UInt64, ipa: UInt64 = 0x1000
  ) {
    let page = PhysicalMachine.ramPA + ipa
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
    XCTAssertEqual(
      machine.readWord(ram + 0x1000 + NestedRegisterLayout.exitQualification * 8),
      (8 << 8) | (6 << 16) | (8 << 25),
      "the exit record carries the access shape and the stage-two-missing fault kind")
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

  /// Writes the register-page control record of an inner vCPU that runs
  /// through stage-one translation. Every stage-one table is itself a guest
  /// IPA page, so the walk reads and marks them through the real stage-two
  /// radix tables exactly as hardware does.
  private func writeStageOneControl(
    _ machine: PhysicalMachine, architecture: NestedArchitecture,
    interceptMask: UInt64, pc: UInt64, description: NestedStageOneDescription,
    ipa: UInt64 = 0x1000
  ) {
    writeControl(machine, architecture: architecture, interceptMask: interceptMask, pc: pc, ipa: ipa)
    let page = PhysicalMachine.ramPA + ipa
    machine.writeWord(page + NestedRegisterLayout.translationMode * 8, description.mode)
    machine.writeWord(
      page + NestedRegisterLayout.stage1Configuration * 8, description.packedConfiguration)
    machine.writeWord(
      page + NestedRegisterLayout.stage1Root * 8, description.rootIntermediateAddress)
  }

  /// The aarch64 16 KiB stage-one table shape used by the Arm integration
  /// guest: level one at IPA 0x10000, level two at 0x14000 and level three at
  /// 0x18000. A 37-bit virtual width starts the walk architecturally at level
  /// one. `dirtyBitManagedReadOnly` uses a user read-only DBM leaf so a write
  /// must clear AP[2] atomically before the access proceeds.
  private func writeArmStageOneTables(
    _ machine: PhysicalMachine,
    leaves: [(va: UInt64, ipa: UInt64, dirtyBitManagedReadOnly: Bool)],
    level1IPA: UInt64 = 0x1_0000, level2IPA: UInt64 = 0x1_4000,
    level3IPA: UInt64 = 0x1_8000
  ) {
    let backing = PhysicalMachine.ramPA
    func index(_ va: UInt64, _ level: Int) -> UInt64 { (va >> UInt64(14 + 11 * (3 - level))) & 2047 }
    func table(_ ipa: UInt64) -> UInt64 { ipa | 3 }
    func leaf(_ ipa: UInt64, dirtyBitManagedReadOnly: Bool) -> UInt64 {
      let accessPermissions: UInt64 = dirtyBitManagedReadOnly ? 3 << 6 : 1 << 6
      let dirtyBitModifier: UInt64 = dirtyBitManagedReadOnly ? UInt64(1) << 51 : 0
      return ipa | 3 | accessPermissions | dirtyBitModifier
    }
    for leafEntry in leaves {
      machine.writeWord(backing + level1IPA + index(leafEntry.va, 1) * 8, table(level2IPA))
      machine.writeWord(backing + level2IPA + index(leafEntry.va, 2) * 8, table(level3IPA))
      machine.writeWord(
        backing + level3IPA + index(leafEntry.va, 3) * 8,
        leaf(leafEntry.ipa, dirtyBitManagedReadOnly: leafEntry.dirtyBitManagedReadOnly))
    }
  }

  func testArmStageOneInnerAccessesThroughRealStageTwoTables() {
    guard let machine = PhysicalMachine(),
      var tables = machine.makeArmTables()
    else {
      XCTFail("machine construction failed")
      return
    }
    let ram = PhysicalMachine.ramPA
    // AArch64 stage two admits no read-write-execute leaf. Put outer and
    // inner code in two RX granules, then control, data and stage-one tables
    // in RW granules. The IPA offsets remain non-identical to host physical
    // addresses because ramPA itself is nonzero.
    guard tables.install(ipa: 0, bytes: 0x8000, pinnedPA: ram, permissions: 5),
      tables.install(ipa: 0x8000, bytes: 0x1_4000, pinnedPA: ram + 0x8000, permissions: 3)
    else {
      XCTFail("stage-two construction failed")
      return
    }
    let view = tables.makeNestedStageTwoView()
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 16, .hypercall(9))
    writeArmStageOneTables(
      machine,
      leaves: [(va: 0x10_0000, ipa: 0x4000, dirtyBitManagedReadOnly: false),
        (va: 0x20_0000, ipa: 0xc000, dirtyBitManagedReadOnly: true)])
    machine.writeWord(ram + 0xc000, 0x1234)
    machine.writeInstruction(ram + 0x4000, .move(register: 5, value: 0x20_0000))
    machine.writeInstruction(ram + 0x4010, .load(register: 6, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4020, .move(register: 7, value: 0xbeef))
    machine.writeInstruction(ram + 0x4030, .store(register: 7, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4040, .hypercall(3))
    let configuration = ArmStageOneConfiguration(
      virtualBits: 37, physicalBits: 40, granuleShift: 14)
    let description = NestedStageOneDescription.arm(
      configuration: configuration, rootIntermediateAddress: 0x1_0000)
    writeStageOneControl(
      machine, architecture: .aarch64,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x10_0000, description: description, ipa: 0x8000)

    var state = TVISAGuestState()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterCoordinator(architecture: .aarch64, registerPageBase: 0x8000)
    let result = coordinator.run(
      state: &state, stage2: view, memory: machine.memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(state.pc, 32)
    XCTAssertEqual(machine.readWord(ram + 0xc000), 0xbeef)
    let page = ram + 0x8000
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitCause * 8), NestedExitCause.hypercall)
    XCTAssertEqual(
      machine.readWord(page + (NestedRegisterLayout.firstGeneralRegister + 6) * 8), 0x1234)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.programCounter * 8), 0x10_0050)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.executed * 8), 5)
    // The table walk itself went through the RW stage-two granules. Hardware
    // access-flag update set AF on both leaves; the data leaf began as a
    // read-only DBM leaf, so its write atomically cleared AP[2] before the
    // store. DBM itself remains published as descriptor state.
    func index(_ va: UInt64, _ level: Int) -> UInt64 { (va >> UInt64(14 + 11 * (3 - level))) & 2047 }
    let dataLeaf = machine.readWord(ram + 0x1_8000 + index(0x20_0000, 3) * 8)
    XCTAssertTrue(dataLeaf & 1 << 10 != 0)
    XCTAssertTrue(dataLeaf & 1 << 7 == 0)
    XCTAssertTrue(dataLeaf & UInt64(1) << 51 != 0)
    let codeLeaf = machine.readWord(ram + 0x1_8000 + index(0x10_0000, 3) * 8)
    XCTAssertTrue(codeLeaf & 1 << 10 != 0)
  }

  /// TTBR0 and TTBR1 are independent stage-one address spaces over the same
  /// outer stage-two machine. The low bank is deliberately an empty valid
  /// table, so reaching either inner instruction or data proves that the
  /// canonical high-half form selected the independent TTBR1 bank.
  func testArmHighHalfStageOneSelectsTTBR1ThroughRealStageTwoTables() {
    guard let machine = PhysicalMachine(),
      var tables = machine.makeArmTables()
    else {
      XCTFail("machine construction failed")
      return
    }
    let ram = PhysicalMachine.ramPA
    guard tables.install(ipa: 0, bytes: 0x8000, pinnedPA: ram, permissions: 5),
      tables.install(ipa: 0x8000, bytes: 0x2_4000, pinnedPA: ram + 0x8000, permissions: 3)
    else {
      XCTFail("stage-two construction failed")
      return
    }
    let view = tables.makeNestedStageTwoView()
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 16, .hypercall(9))

    // TTBR1 width 38 means bits 63...38 are one. The architectural input
    // bits are the low 38, so the table indexes below are the same shape as
    // the low-half integration test while the selected bank is different.
    let highBase = UInt64.max << 38
    let codeVA = highBase | 0x10_0000
    let dataVA = highBase | 0x20_0000
    writeArmStageOneTables(
      machine,
      leaves: [(va: 0x10_0000, ipa: 0x4000, dirtyBitManagedReadOnly: false),
        (va: 0x20_0000, ipa: 0xc000, dirtyBitManagedReadOnly: true)],
      level1IPA: 0x1_c000, level2IPA: 0x2_0000, level3IPA: 0x2_4000)
    machine.writeWord(ram + 0xc000, 0x1234)
    machine.writeInstruction(ram + 0x4000, .move(register: 5, value: dataVA))
    machine.writeInstruction(ram + 0x4010, .load(register: 6, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4020, .move(register: 7, value: 0xbeef))
    machine.writeInstruction(ram + 0x4030, .store(register: 7, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4040, .hypercall(3))

    let lowConfiguration = ArmStageOneConfiguration(
      virtualBits: 37, physicalBits: 40, granuleShift: 14)
    let lowDescription = NestedStageOneDescription.arm(
      configuration: lowConfiguration, rootIntermediateAddress: 0x2_8000)
    let highConfiguration = ArmStageOneConfiguration(
      virtualBits: 38, physicalBits: 40, granuleShift: 14)
    let highDescription = NestedStageOneDescription.arm(
      configuration: highConfiguration, rootIntermediateAddress: 0x1_c000)
    writeStageOneControl(
      machine, architecture: .aarch64,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: codeVA, description: lowDescription, ipa: 0x8000)
    let page = ram + 0x8000
    machine.writeWord(page, machine.readWord(page) | NestedRegisterLayout.stage1HighHalf)
    machine.writeWord(
      page + NestedRegisterLayout.stage1HighHalfConfiguration * 8,
      highDescription.packedConfiguration)
    machine.writeWord(
      page + NestedRegisterLayout.stage1HighHalfRoot * 8,
      highDescription.rootIntermediateAddress)

    var state = TVISAGuestState()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterCoordinator(architecture: .aarch64, registerPageBase: 0x8000)
    let result = coordinator.run(
      state: &state, stage2: view, memory: machine.memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(state.pc, 32)
    XCTAssertEqual(machine.readWord(ram + 0xc000), 0xbeef)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitCause * 8), NestedExitCause.hypercall)
    XCTAssertEqual(
      machine.readWord(page + (NestedRegisterLayout.firstGeneralRegister + 6) * 8), 0x1234)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.programCounter * 8), codeVA + 0x50)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.executed * 8), 5)
    // TTBR1 hardware access state reached the independent high tables through
    // the outer stage-two mapping. The empty TTBR0 root remains exactly zero:
    // it was a valid fallback trap, not a participant in this translation.
    func index(_ va: UInt64, _ level: Int) -> UInt64 { (va >> UInt64(14 + 11 * (3 - level))) & 2047 }
    let dataLeaf = machine.readWord(ram + 0x2_4000 + index(0x20_0000, 3) * 8)
    XCTAssertTrue(dataLeaf & 1 << 10 != 0)
    XCTAssertTrue(dataLeaf & 1 << 7 == 0)
    XCTAssertTrue(dataLeaf & UInt64(1) << 51 != 0)
    XCTAssertEqual(machine.readWord(ram + 0x2_8000), 0)
  }

  /// The x64 stage-one table shape the integration guests share: root at IPA
  /// 0x8000, then pdpt, pd and pt at the following pages. `leaves` maps page
  /// virtual addresses to the IPA they translate to; a false `writable` leaf
  /// is read-only. Entries are user, present and executable.
  private func writeX64StageOneTables(
    _ machine: PhysicalMachine, leaves: [(va: UInt64, ipa: UInt64, writable: Bool)]
  ) {
    let backing = PhysicalMachine.ramPA
    func index(_ va: UInt64, _ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    func entry(_ ipa: UInt64, write: Bool = true) -> UInt64 {
      ipa | 1 | (write ? 2 : 0) | 4
    }
    for leaf in leaves {
      machine.writeWord(backing + 0x8000 + index(leaf.va, 3) * 8, entry(0x9000))
      machine.writeWord(backing + 0x9000 + index(leaf.va, 2) * 8, entry(0xa000))
      machine.writeWord(backing + 0xa000 + index(leaf.va, 1) * 8, entry(0xb000))
      machine.writeWord(backing + 0xb000 + index(leaf.va, 0) * 8, entry(leaf.ipa, write: leaf.writable))
    }
  }

  func testX64StageOneInnerAccessesThroughRealEPTTables() {
    guard let machine = PhysicalMachine(),
      let tables = buildOuterMachine(machine, format: .ept)
    else {
      XCTFail("machine construction failed")
      return
    }
    let view = tables.makeNestedStageTwoView()
    let ram = PhysicalMachine.ramPA
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 16, .hypercall(9))
    // Inner code lives at IPA 0x4000 but runs at virtual 0x10_0000; the data
    // page is IPA 0x7000 behind virtual 0x20_0000. Non-identity at both
    // translation levels, so only a real two-level walk can satisfy it.
    writeX64StageOneTables(
      machine, leaves: [(va: 0x10_0000, ipa: 0x4000, writable: true),
        (va: 0x20_0000, ipa: 0x7000, writable: true)])
    machine.writeWord(ram + 0x7000, 0x1234)
    machine.writeInstruction(ram + 0x4000, .move(register: 5, value: 0x20_0000))
    machine.writeInstruction(ram + 0x4010, .load(register: 6, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4020, .move(register: 7, value: 0xbeef))
    machine.writeInstruction(ram + 0x4030, .store(register: 7, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4040, .hypercall(3))
    let description = NestedStageOneDescription.x64(
      configuration: X64StageOneConfiguration(), rootIntermediateAddress: 0x8000)
    writeStageOneControl(
      machine, architecture: .x64VMX,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x10_0000, description: description)

    var state = TVISAGuestState()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: view, memory: machine.memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(state.pc, 32)
    // The load read the seeded data through both translation levels; the
    // store overwrote it in machine memory at the non-identity backing.
    XCTAssertEqual(machine.readWord(ram + 0x7000), 0xbeef)
    let page = ram + 0x1000
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitCause * 8), NestedExitCause.hypercall)
    XCTAssertEqual(
      machine.readWord(page + (NestedRegisterLayout.firstGeneralRegister + 6) * 8), 0x1234)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.programCounter * 8), 0x10_0050)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.executed * 8), 5)
    // Hardware access state reached the stage-one tables themselves through
    // the outer stage-two translation: accessed on every level of both
    // walks, dirty only on the written data leaf.
    func index(_ va: UInt64, _ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    XCTAssertTrue(machine.readWord(ram + 0x8000 + index(0x20_0000, 3) * 8) & 1 << 5 != 0)
    XCTAssertTrue(machine.readWord(ram + 0x9000 + index(0x20_0000, 2) * 8) & 1 << 5 != 0)
    XCTAssertTrue(machine.readWord(ram + 0xa000 + index(0x20_0000, 1) * 8) & 1 << 5 != 0)
    let dataLeaf = machine.readWord(ram + 0xb000 + index(0x20_0000, 0) * 8)
    XCTAssertTrue(dataLeaf & 1 << 5 != 0)
    XCTAssertTrue(dataLeaf & 1 << 6 != 0)
    let codeLeaf = machine.readWord(ram + 0xb000 + index(0x10_0000, 0) * 8)
    XCTAssertTrue(codeLeaf & 1 << 5 != 0)
    XCTAssertTrue(codeLeaf & 1 << 6 == 0)
  }

  func testX64StageOnePermissionFaultReflectsWithVirtualAddress() {
    guard let machine = PhysicalMachine(),
      let tables = buildOuterMachine(machine, format: .ept)
    else {
      XCTFail("machine construction failed")
      return
    }
    let view = tables.makeNestedStageTwoView()
    let ram = PhysicalMachine.ramPA
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 16, .hypercall(9))
    writeX64StageOneTables(
      machine, leaves: [(va: 0x10_0000, ipa: 0x4000, writable: true),
        (va: 0x20_0000, ipa: 0x7000, writable: false)])
    machine.writeWord(ram + 0x7000, 0x1234)
    machine.writeInstruction(ram + 0x4000, .move(register: 5, value: 0x20_0000))
    machine.writeInstruction(ram + 0x4010, .move(register: 7, value: 0xbeef))
    machine.writeInstruction(ram + 0x4020, .store(register: 7, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4030, .hypercall(3))
    let description = NestedStageOneDescription.x64(
      configuration: X64StageOneConfiguration(), rootIntermediateAddress: 0x8000)
    writeStageOneControl(
      machine, architecture: .x64VMX,
      interceptMask: UInt64(1) << NestedExitCause.memoryFault,
      pc: 0x10_0000, description: description)

    var state = TVISAGuestState()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: view, memory: machine.memory, hardware: &hardware)

    // The guest hypervisor intercepts memory faults, so the fault is
    // reflected: enterGuest completes and the outer hypercall ends the run.
    // The exit record names the faulting virtual address, never an
    // intermediate or host address.
    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(state.pc, 32)
    let page = ram + 0x1000
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitCause * 8), NestedExitCause.memoryFault)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitAddress * 8), 0x20_0000)
    // Qualification: write operation, width eight, transfer register seven,
    // permission fault, stage-one-permission fault kind.
    XCTAssertEqual(
      machine.readWord(page + NestedRegisterLayout.exitQualification * 8),
      1 | (8 << 8) | (7 << 16) | (1 << 24) | (5 << 25))
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitInstructionRegister * 8), 7)
    // A faulting store writes nothing, and the denied leaf gains accessed
    // but never dirty state.
    XCTAssertEqual(machine.readWord(ram + 0x7000), 0x1234)
    func index(_ va: UInt64, _ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    let dataLeaf = machine.readWord(ram + 0xb000 + index(0x20_0000, 0) * 8)
    XCTAssertTrue(dataLeaf & 1 << 5 != 0)
    XCTAssertTrue(dataLeaf & 1 << 6 == 0)
  }

  func testX64ProtectionKeyRegisterReachesStageOneWriteFault() {
    guard let machine = PhysicalMachine(),
      let tables = buildOuterMachine(machine, format: .ept)
    else {
      XCTFail("machine construction failed")
      return
    }
    let view = tables.makeNestedStageTwoView()
    let ram = PhysicalMachine.ramPA
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 16, .hypercall(9))
    writeX64StageOneTables(
      machine, leaves: [(va: 0x10_0000, ipa: 0x4000, writable: true),
        (va: 0x20_0000, ipa: 0x7000, writable: true)])
    machine.writeWord(ram + 0x7000, 0x1234)
    func index(_ va: UInt64, _ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    let leafAddress = ram + 0xb000 + index(0x20_0000, 0) * 8
    // Give the data leaf key one. PKRU bit three is that key's WD bit: reads
    // remain permitted while every data write faults.
    machine.writeWord(leafAddress, machine.readWord(leafAddress) | UInt64(1) << 59)
    machine.writeInstruction(ram + 0x4000, .move(register: 5, value: 0x20_0000))
    machine.writeInstruction(ram + 0x4010, .move(register: 7, value: 0xbeef))
    machine.writeInstruction(ram + 0x4020, .store(register: 7, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4030, .hypercall(3))
    let description = NestedStageOneDescription.x64(
      configuration: X64StageOneConfiguration(protectionKeys: true),
      rootIntermediateAddress: 0x8000)
    writeStageOneControl(
      machine, architecture: .x64VMX,
      interceptMask: UInt64(1) << NestedExitCause.memoryFault,
      pc: 0x10_0000, description: description)
    let page = ram + 0x1000
    machine.writeWord(page + NestedRegisterLayout.x64ProtectionKey * 8, 1 << 3)

    var state = TVISAGuestState()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: view, memory: machine.memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitCause * 8), NestedExitCause.memoryFault)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitAddress * 8), 0x20_0000)
    XCTAssertEqual(
      machine.readWord(page + NestedRegisterLayout.exitQualification * 8),
      1 | (8 << 8) | (7 << 16) | (1 << 24) | (5 << 25))
    XCTAssertEqual(machine.readWord(ram + 0x7000), 0x1234)
    XCTAssertEqual(
      machine.readWord(page + NestedRegisterLayout.x64ProtectionKey * 8), 1 << 3,
      "PKRU survives the atomic inner-state writeback unchanged")
    let dataLeaf = machine.readWord(leafAddress)
    XCTAssertTrue(dataLeaf & 1 << 5 != 0)
    XCTAssertTrue(dataLeaf & 1 << 6 == 0)
  }

  func testX64ShadowStackLeafRefusesInnerStoreThroughRealTables() {
    guard let machine = PhysicalMachine(),
      let tables = buildOuterMachine(machine, format: .ept)
    else {
      XCTFail("machine construction failed")
      return
    }
    let view = tables.makeNestedStageTwoView()
    let ram = PhysicalMachine.ramPA
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 16, .hypercall(9))
    writeX64StageOneTables(
      machine, leaves: [(va: 0x10_0000, ipa: 0x4000, writable: true),
        (va: 0x20_0000, ipa: 0x7000, writable: false)])
    machine.writeWord(ram + 0x7000, 0x1234)
    func index(_ va: UInt64, _ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    let leafAddress = ram + 0xb000 + index(0x20_0000, 0) * 8
    // R/W clear with D set is the CR4.CET shadow-stack encoding. The inner
    // vCPU runs as a supervisor with CR0.WP clear, so nothing but the
    // encoding itself can refuse the store: an ordinary read-only page in
    // this exact shape would be writable here.
    machine.writeWord(leafAddress, machine.readWord(leafAddress) | 1 << 6)
    machine.writeInstruction(ram + 0x4000, .move(register: 5, value: 0x20_0000))
    machine.writeInstruction(ram + 0x4010, .move(register: 7, value: 0xbeef))
    machine.writeInstruction(ram + 0x4020, .store(register: 7, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4030, .hypercall(3))
    let description = NestedStageOneDescription.x64(
      configuration: X64StageOneConfiguration(writeProtect: false, shadowStack: true),
      rootIntermediateAddress: 0x8000)
    writeStageOneControl(
      machine, architecture: .x64VMX,
      interceptMask: UInt64(1) << NestedExitCause.memoryFault,
      pc: 0x10_0000, description: description)
    let page = ram + 0x1000
    machine.writeWord(page, machine.readWord(page) | NestedRegisterLayout.supervisor)

    var state = TVISAGuestState()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterCoordinator(architecture: .x64VMX, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: view, memory: machine.memory, hardware: &hardware)

    // The store faults exactly as a stage-one permission refusal: reflected
    // to the intercepting guest hypervisor with its virtual address and
    // write qualification, never a write to the shadow-stack backing.
    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitCause * 8), NestedExitCause.memoryFault)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitAddress * 8), 0x20_0000)
    XCTAssertEqual(
      machine.readWord(page + NestedRegisterLayout.exitQualification * 8),
      1 | (8 << 8) | (7 << 16) | (1 << 24) | (5 << 25))
    XCTAssertEqual(machine.readWord(ram + 0x7000), 0x1234)
    // The leaf's set D was the encoding all along: the faulting store added
    // accessed state exactly as any permission-faulting walk does and left
    // the encoding bit itself untouched.
    let dataLeaf = machine.readWord(leafAddress)
    XCTAssertTrue(dataLeaf & 1 << 5 != 0)
    XCTAssertTrue(dataLeaf & 1 << 6 != 0)
  }

  /// The rv64 stage-one table shape: root at IPA 0x8000, then one table per
  /// level beneath it. Pointers carry only the valid bit; leaves carry
  /// valid, read, write, execute and user.
  private func writeRVStageOneTables(
    _ machine: PhysicalMachine, leaves: [(va: UInt64, ipa: UInt64)]
  ) {
    let backing = PhysicalMachine.ramPA
    func index(_ va: UInt64, _ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    func pointer(_ ipa: UInt64) -> UInt64 { ipa >> 2 | 1 }
    func leaf(_ ipa: UInt64) -> UInt64 { ipa >> 2 | 0x1f }
    for leafEntry in leaves {
      machine.writeWord(backing + 0x8000 + index(leafEntry.va, 3) * 8, pointer(0x9000))
      machine.writeWord(backing + 0x9000 + index(leafEntry.va, 2) * 8, pointer(0xa000))
      machine.writeWord(backing + 0xa000 + index(leafEntry.va, 1) * 8, pointer(0xb000))
      machine.writeWord(backing + 0xb000 + index(leafEntry.va, 0) * 8, leaf(leafEntry.ipa))
    }
  }

  func testRVStageOneInnerAccessesThroughRealSv48x4Tables() {
    guard let machine = PhysicalMachine(),
      let tables = buildOuterMachine(machine, format: .sv48x4)
    else {
      XCTFail("machine construction failed")
      return
    }
    let view = tables.makeNestedStageTwoView()
    let ram = PhysicalMachine.ramPA
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 16, .hypercall(9))
    writeRVStageOneTables(
      machine, leaves: [(va: 0x10_0000, ipa: 0x4000), (va: 0x20_0000, ipa: 0x7000)])
    machine.writeWord(ram + 0x7000, 0x1234)
    machine.writeInstruction(ram + 0x4000, .move(register: 5, value: 0x20_0000))
    machine.writeInstruction(ram + 0x4010, .load(register: 6, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4020, .move(register: 7, value: 0xbeef))
    machine.writeInstruction(ram + 0x4030, .store(register: 7, base: 5, offset: 0, width: 8))
    machine.writeInstruction(ram + 0x4040, .hypercall(3))
    let description = NestedStageOneDescription.rv64(
      configuration: RVStageOneConfiguration(), rootIntermediateAddress: 0x8000)
    writeStageOneControl(
      machine, architecture: .rv64,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x10_0000, description: description)

    var state = TVISAGuestState()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterCoordinator(architecture: .rv64, registerPageBase: 0x1000)
    let result = coordinator.run(
      state: &state, stage2: view, memory: machine.memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertEqual(machine.readWord(ram + 0x7000), 0xbeef)
    let page = ram + 0x1000
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.exitCause * 8), NestedExitCause.hypercall)
    XCTAssertEqual(
      machine.readWord(page + (NestedRegisterLayout.firstGeneralRegister + 6) * 8), 0x1234)
    // RISC-V hardware A/D updates touch the leaf alone: accessed bit 6 and,
    // for the store, dirty bit 7. Non-leaf pointers architecturally carry no
    // access state and must be exactly what the guest hypervisor wrote.
    func index(_ va: UInt64, _ level: Int) -> UInt64 { (va >> UInt64(12 + 9 * level)) & 511 }
    XCTAssertEqual(machine.readWord(ram + 0x8000 + index(0x20_0000, 3) * 8), 0x9000 >> 2 | 1)
    XCTAssertEqual(machine.readWord(ram + 0x9000 + index(0x20_0000, 2) * 8), 0xa000 >> 2 | 1)
    XCTAssertEqual(machine.readWord(ram + 0xa000 + index(0x20_0000, 1) * 8), 0xb000 >> 2 | 1)
    let dataLeaf = machine.readWord(ram + 0xb000 + index(0x20_0000, 0) * 8)
    XCTAssertTrue(dataLeaf & 1 << 6 != 0)
    XCTAssertTrue(dataLeaf & 1 << 7 != 0)
    let codeLeaf = machine.readWord(ram + 0xb000 + index(0x10_0000, 0) * 8)
    XCTAssertTrue(codeLeaf & 1 << 6 != 0)
    XCTAssertTrue(codeLeaf & 1 << 7 == 0)
  }

  /// Hardware outer composition uses the exact nested engine while the outer
  /// CPU remains a hardware implementation. Here that composition is driven
  /// through every real x64/rv64 stage-two radix format rather than a flat
  /// memory model: the reflected inner hypercall completes the hardware
  /// outer `enterGuest`, the inner control record is written through the
  /// table-backed mapping, and the following outer hypercall is the one exit
  /// the VMM consumes.
  func testHardwareOuterComposesThroughRealRadixTables() {
    for format in [GuestRadixFormat.sv48x4, .npt, .ept] {
      guard let machine = PhysicalMachine(),
        let tables = buildOuterMachine(machine, format: format)
      else {
        XCTFail("machine construction failed")
        continue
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

      var cpu = ScriptedOuterCPU()
      var hardware = HarnessHardware()
      let coordinator = NestedOuterHardwareCoordinator(
        architecture: architecture, registerPageBase: 0x1000)
      let result = coordinator.run(
        cpu: &cpu, stage2: view, memory: machine.memory, hardware: &hardware)

      XCTAssertEqual(result, .exit(.hypercall(9)))
      XCTAssertTrue(cpu.nestedEntryCompleted)
      let page = ram + 0x1000
      XCTAssertEqual(
        machine.readWord(page + NestedRegisterLayout.exitCause * 8), NestedExitCause.hypercall)
      XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.programCounter * 8), 0x4010)
      XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.executed * 8), 1)
    }
  }

  /// The same hardware-outer composition over AArch64's real 16 KiB
  /// stage-two radix tables. The split RX/RW mappings are required by the
  /// format itself, so this also proves that inner instruction fetch uses
  /// the executable granule while control writeback uses the writable one.
  func testHardwareOuterComposesThroughArmStageTwoTables() {
    guard let machine = PhysicalMachine(),
      var tables = machine.makeArmTables()
    else {
      XCTFail("machine construction failed")
      return
    }
    let ram = PhysicalMachine.ramPA
    guard tables.install(ipa: 0, bytes: 0x8000, pinnedPA: ram, permissions: 5),
      tables.install(ipa: 0x8000, bytes: 0x4000, pinnedPA: ram + 0x8000, permissions: 3)
    else {
      XCTFail("stage-two construction failed")
      return
    }
    let view = tables.makeNestedStageTwoView()
    machine.writeInstruction(ram, .enterGuest)
    machine.writeInstruction(ram + 16, .hypercall(9))
    machine.writeInstruction(ram + 0x4000, .hypercall(3))
    writeControl(
      machine, architecture: .aarch64,
      interceptMask: UInt64(1) << NestedExitCause.hypercall,
      pc: 0x4000, ipa: 0x8000)

    var cpu = ScriptedOuterCPU()
    var hardware = HarnessHardware()
    let coordinator = NestedOuterHardwareCoordinator(
      architecture: .aarch64, registerPageBase: 0x8000, registerPageBytes: 16_384)
    let result = coordinator.run(
      cpu: &cpu, stage2: view, memory: machine.memory, hardware: &hardware)

    XCTAssertEqual(result, .exit(.hypercall(9)))
    XCTAssertTrue(cpu.nestedEntryCompleted)
    let page = ram + 0x8000
    XCTAssertEqual(
      machine.readWord(page + NestedRegisterLayout.exitCause * 8), NestedExitCause.hypercall)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.programCounter * 8), 0x4010)
    XCTAssertEqual(machine.readWord(page + NestedRegisterLayout.executed * 8), 1)
  }
}
