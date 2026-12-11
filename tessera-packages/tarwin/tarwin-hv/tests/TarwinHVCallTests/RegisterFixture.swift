import TarwinABI
import TarwinHV
import TarwinHVCalls
import TarwinObject
import TarwinSyscall

enum RegisterEvent { case lookup, pinInput, pinOutput, read, lock, unlock, write, unpin }

// One test mapping split across two pages. VA 0x1ff8 is the final word
// of page one. Both the mapping and register bank are test-owned storage.
struct RegisterFixture: RegisterCallContext {
  let table: UnsafeMutablePointer<HandleTable>
  let cpu: UnsafePointer<ObjectHeader>
  let bank: GuestIntegerRegisters
  let memory: UnsafeMutableBufferPointer<UInt64>
  var state = VirtualCpuState(creator: 7)
  var userRange: Range<UInt64> = 0x1000..<0x3000
  var readable = true, writable = true, secondPage = true, runAtPin = false
  var lockStatus: HvError = .ok
  var revokeAtPin: UInt64 = 0
  #if !hasFeature(Embedded)
    var events: [RegisterEvent] = []
  #endif
  var retired = 0
  /// Program-state slots (pc, flags); nil models a backing without them.
  var program: UnsafeMutablePointer<UInt64>?
  var programArchitecture = GuestProgramRegisters.Architecture.arm64
  var completion = ExitCompletion()
  /// x64 system save area (24 words); nil models another architecture.
  var system: UnsafeMutablePointer<UInt64>?
  /// x64 context storage: 24 words of set 4, 512 of set 6, then 512 the
  /// fixture stages a write in; nil models a backing without the sets.
  var context: UnsafeMutablePointer<UInt64>?
  var apic: X64LocalApicRegisters?
  /// rv64 interrupt-file backing for register set 5; mutually exclusive
  /// with the x64 local APIC fixture in any one test.
  var interruptFile: GuestInterruptFile?
  /// aarch64 vGIC backing for register set 5, per vCPU zero. Mutually
  /// exclusive with the other interrupt-controller fixtures.
  var gic: VGicv3?
  /// aarch64 context storage: 32 words of extended state then 66 of
  /// AdvSIMD/floating-point state; nil models a backing without those sets.
  var armContext: UnsafeMutablePointer<UInt64>?
  /// aarch64 scalable-vector backing for register set 7; nil models a
  /// machine without SVE2 or a backing that has not implemented the surface.
  var armScalableVector: UnsafeMutablePointer<UInt64>?
  var armScalableConfiguration: ArmScalableVectorConfiguration?
  /// Machine facts the aarch64 validation is run against.
  var armPhysicalBits: UInt8 = 40
  var armFeatures: ArmGuestFeatures = .all
  /// rv64 context storage: 16 words of extended state then 34 of vector
  /// state; nil models a backing without the rv64 sets.
  var rvContext: UnsafeMutablePointer<UInt64>?
  /// Length-variable rv64 vector-unit backing for register set 7; nil
  /// models a backing that has not implemented the mandatory rv64 surface.
  var rvVectorUnit: UnsafeMutablePointer<UInt64>?
  /// Machine facts the rv64 validation is run against.
  var rvVectorVlenb = 16
  var rvVectorElen: UInt64 = 64
  var rvPhysicalBits: UInt8 = 40
  var rvSv57 = false
  var rvSTimecmp = true
  var rvPmm = false
  var rvAsidBits: UInt8 = 0
  private mutating func event(_ id: RegisterEvent) {
    #if !hasFeature(Embedded)
      events.append(id)
    #endif
  }

  mutating func inCallerEpoch(_ lookup: (HandleReadView) -> PinResult) -> PinResult {
    event(.lookup)
    return lookup(table.pointee.reader)
  }
  mutating func retire(_ object: UnsafePointer<ObjectHeader>) {
    precondition(object == cpu)
    retired += 1
  }
  func integerCount(of object: UnsafePointer<ObjectHeader>) -> Int? {
    object == cpu ? bank.count : nil
  }
  func offersRegisterSet(_ object: UnsafePointer<ObjectHeader>, set: UInt64) -> Bool {
    precondition(object == cpu)
    switch set {
    case GuestRegisterSet.integer: return true
    case GuestRegisterSet.program, GuestRegisterSet.completion: return program != nil
    case GuestRegisterSet.system: return system != nil
    case GuestRegisterSet.extended, GuestRegisterSet.vector:
      return context != nil || rvContext != nil || armContext != nil
    case GuestRegisterSet.vectorUnit:
      return rvVectorUnit != nil || (armScalableVector != nil && armScalableConfiguration != nil)
    case GuestRegisterSet.interruptController:
      return interruptFile != nil || gic != nil || (context != nil && apic != nil)
    default: return false
    }
  }
  func registerSetWordCount(_ object: UnsafePointer<ObjectHeader>, set: UInt64) -> Int? {
    precondition(object == cpu)
    if set == GuestRegisterSet.interruptController, interruptFile != nil {
      return RVInterruptFileState.wordCount
    }
    if set == GuestRegisterSet.interruptController, gic != nil {
      return ArmGicv3CpuState.wordCount
    }
    switch set {
    case GuestRegisterSet.extended:
      if rvContext != nil { return RVExtendedRegisters.wordCount }
      if armContext != nil { return ArmExtendedRegisters.wordCount }
      return context == nil ? nil : X64ExtendedRegisters.wordCount
    case GuestRegisterSet.interruptController:
      return context == nil || apic == nil ? nil : X64ApicState.wordCount
    case GuestRegisterSet.vector:
      if rvContext != nil { return RVVectorState.wordCount }
      if armContext != nil { return ArmVectorState.wordCount }
      return context == nil ? nil : X64VectorState.wordCount
    case GuestRegisterSet.vectorUnit:
      if rvVectorUnit != nil { return RVVectorUnitState.wordCount(vlenb: rvVectorVlenb) }
      guard let configuration = armScalableConfiguration, armScalableVector != nil else { return nil }
      return ArmScalableVectorState.wordCount(configuration: configuration)
    default: return nil
    }
  }
  mutating func withStateLocked(
    _ object: UnsafePointer<ObjectHeader>,
    _ body: (VirtualCpuState, GuestIntegerRegisters) -> HvError
  ) -> HvError {
    precondition(object == cpu)
    event(.lock)
    guard lockStatus == .ok else {
      event(.unlock)
      return lockStatus
    }
    let result = body(state, bank)
    event(.unlock)
    return result
  }
  mutating func withProgramStateLocked(
    _ object: UnsafePointer<ObjectHeader>,
    _ body: (VirtualCpuState, GuestProgramRegisters, inout ExitCompletion) -> HvError
  ) -> HvError {
    precondition(object == cpu)
    guard let program else { return .featureUnavailable }
    event(.lock)
    let result = body(
      state,
      GuestProgramRegisters(architecture: programArchitecture, pc: program, flags: program + 1),
      &completion)
    event(.unlock)
    return result
  }
  mutating func withSystemStateLocked(
    _ object: UnsafePointer<ObjectHeader>,
    _ body: (VirtualCpuState, X64SystemRegisters) -> HvError
  ) -> HvError {
    precondition(object == cpu)
    guard let system,
      let registers = X64SystemRegisters(
        words: system, cr4Allowed: 0x0037_07ff, physicalBits: 40)
    else { return .featureUnavailable }
    event(.lock)
    let result = body(state, registers)
    event(.unlock)
    return result
  }
  mutating func transferContextState(
    _ object: UnsafePointer<ObjectHeader>, set: UInt64, write: Bool, pin: Int
  ) -> HvError {
    precondition(object == cpu)
    event(.lock)
    defer { event(.unlock) }
    guard !state.running, !completion.owed else { return .busy }
    if gic != nil, set == GuestRegisterSet.interruptController {
      guard pin == ArmGicv3CpuState.wordCount else { return .invalid }
      if write {
        event(.read)
        return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: ArmGicv3CpuState.wordCount) {
          storage in
          for index in storage.indices { storage[index] = memory[index] }
          guard let image = ArmGicv3CpuState(UnsafeBufferPointer(storage)),
            gic?.restoreCpuInterruptState(0, state: image) == true
          else { return .invalid }
          return .ok
        }
      }
      guard let image = gic?.captureCpuInterruptState(0) else { return .featureUnavailable }
      event(.write)
      for index in 0..<pin { memory[index] = image.words[index] }
      return .ok
    }
    if interruptFile != nil, set == GuestRegisterSet.interruptController {
      guard pin == RVInterruptFileState.wordCount else { return .invalid }
      if write {
        event(.read)
        return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: RVInterruptFileState.wordCount) {
          storage in
          for index in storage.indices { storage[index] = memory[index] }
          guard let image = RVInterruptFileState(UnsafeBufferPointer(storage)),
            interruptFile?.restore(image) == true
          else { return .invalid }
          return .ok
        }
      }
      guard let image = interruptFile?.capture() else { return .featureUnavailable }
      event(.write)
      for index in 0..<pin { memory[index] = image.words[index] }
      return .ok
    }
    if let rvVectorUnit, set == GuestRegisterSet.vectorUnit {
      if write {
        event(.read)
        return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: pin) { staging in
          for index in 0..<pin { staging[index] = memory[index] }
          guard
            RVVectorUnitState.valid(
              UnsafeBufferPointer(staging), vlenb: rvVectorVlenb, elen: rvVectorElen)
          else { return .invalid }
          for index in 0..<pin { rvVectorUnit[index] = staging[index] }
          return .ok
        }
      }
      event(.write)
      for index in 0..<pin { memory[index] = rvVectorUnit[index] }
      return .ok
    }
    if let armScalableVector, let configuration = armScalableConfiguration,
      set == GuestRegisterSet.vectorUnit
    {
      if write {
        event(.read)
        return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: pin) { staging in
          for index in 0..<pin { staging[index] = memory[index] }
          guard
            ArmScalableVectorState.valid(
              UnsafeBufferPointer(staging), configuration: configuration)
          else { return .invalid }
          for index in 0..<pin { armScalableVector[index] = staging[index] }
          return .ok
        }
      }
      event(.write)
      for index in 0..<pin { memory[index] = armScalableVector[index] }
      return .ok
    }
    if let armContext, set == GuestRegisterSet.extended || set == GuestRegisterSet.vector {
      let base = set == GuestRegisterSet.extended ? 0 : ArmExtendedRegisters.wordCount
      if write {
        event(.read)
        return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: pin) { staging in
          for index in 0..<pin { staging[index] = memory[index] }
          let words = UnsafeBufferPointer(staging)
          let accepted =
            set == GuestRegisterSet.extended
            ? ArmExtendedRegisters.valid(
              words, physicalBits: armPhysicalBits, features: armFeatures)
            : ArmVectorState.valid(words)
          guard accepted else { return .invalid }
          for index in 0..<pin { armContext[base + index] = staging[index] }
          return .ok
        }
      }
      event(.write)
      for index in 0..<pin { memory[index] = armContext[base + index] }
      return .ok
    }
    if let rvContext, set == GuestRegisterSet.extended || set == GuestRegisterSet.vector {
      let base = set == GuestRegisterSet.extended ? 0 : RVExtendedRegisters.wordCount
      if write {
        event(.read)
        return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: pin) { staging in
          for index in 0..<pin { staging[index] = memory[index] }
          let words = UnsafeBufferPointer(staging)
          let accepted =
            set == GuestRegisterSet.extended
            ? RVExtendedRegisters.valid(
              words, physicalBits: rvPhysicalBits, sv57: rvSv57, stimecmp: rvSTimecmp, pmm: rvPmm,
              asidBits: rvAsidBits)
            : RVVectorState.valid(words)
          guard accepted else { return .invalid }
          for index in 0..<pin { rvContext[base + index] = staging[index] }
          return .ok
        }
      }
      event(.write)
      for index in 0..<pin { memory[index] = rvContext[base + index] }
      return .ok
    }
    guard let context else { return .featureUnavailable }
    let staging = UnsafeMutableBufferPointer(start: context + 536, count: pin)
    if write {
      event(.read)
      for i in 0..<pin { staging[i] = memory[i] }
    }
    switch (set, write) {
    case (GuestRegisterSet.extended, true):
      guard
        X64ExtendedRegisters.valid(
          UnsafeBufferPointer(staging), physicalBits: 40, components: 7, rdtscp: true)
      else { return .invalid }
      for i in 0..<pin { context[i] = staging[i] }
    case (GuestRegisterSet.extended, false):
      for i in 0..<pin { staging[i] = context[i] }
    case (GuestRegisterSet.interruptController, true):
      guard let image = X64ApicState(UnsafeBufferPointer(staging)), apic?.restore(image) == true
      else { return .invalid }
    case (GuestRegisterSet.interruptController, false):
      guard let apic else { return .featureUnavailable }
      apic.capture().copy(into: staging)
    case (GuestRegisterSet.vector, true):
      guard
        X64VectorState.valid(
          UnsafeRawBufferPointer(staging), components: 7, areaBytes: 832, mxcsrMask: 0xffbf)
      else { return .invalid }
      for i in 0..<pin { context[24 + i] = staging[i] }
    case (GuestRegisterSet.vector, false):
      for i in 0..<pin { staging[i] = context[24 + i] }
    default: return .featureUnavailable
    }
    if !write {
      event(.write)
      for i in 0..<pin { memory[i] = staging[i] }
    }
    return .ok
  }
  mutating func pinWords(at address: UInt64, count: Int, access: RegisterBufferAccess) -> Int? {
    event(access == .readFromCaller ? .pinInput : .pinOutput)
    guard address == 0x1ff8, count <= memory.count, secondPage,
      access == .readFromCaller ? readable : writable
    else { return nil }
    if runAtPin { _ = state.begin(7) }
    if revokeAtPin != 0 {
      let closed = table.pointee.close(revokeAtPin) { _ in preconditionFailure("lost vCPU pin") }
      precondition(closed)
      revokeAtPin = 0
    }
    return count
  }
  mutating func read(_ pin: Int, into words: UnsafeMutableBufferPointer<UInt64>) {
    precondition(pin == words.count)
    event(.read)
    for i in words.indices { words[i] = memory[i] }
  }
  mutating func write(_ pin: Int, from words: UnsafeBufferPointer<UInt64>) {
    precondition(pin == words.count)
    event(.write)
    for i in words.indices { memory[i] = words[i] }
  }
  mutating func unpin(_ pin: Int) { event(.unpin) }
}

// The integer fixture already implements the identical table, pin and retire
// boundary needed by the machine-call provider. Its object operations fail
// closed here; the embedded compile check needs the concrete call path, not a
// virtual machine implementation.
extension RegisterFixture: VirtualMachineCallContext {
  mutating func createVirtualMachine(
    _ configuration: VirtualMachineConfiguration
  ) -> VirtualObjectCreateOutcome { .invalid }

  mutating func mapVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, memoryName: UInt64, offset: UInt64,
    length: UInt64, guestAddress: UInt64, permissions: UInt64
  ) -> HvError { .invalid }

  mutating func unmapVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, guestAddress: UInt64, length: UInt64
  ) -> HvError { .invalid }

  mutating func dirtyLogVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, guestAddress: UInt64, length: UInt64,
    into words: UnsafeMutableBufferPointer<UInt64>
  ) -> HvError { .invalid }

  mutating func injectVirtualMachineInterrupt(
    _ vm: UnsafePointer<ObjectHeader>, kind: UInt64,
    first: UInt64, second: UInt64, third: UInt64
  ) -> HvError { .invalid }

  mutating func assignDeviceToVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, slotName: UInt64
  ) -> HvError { .invalid }

  mutating func createVirtualCpu(
    _ vm: UnsafePointer<ObjectHeader>, index: UInt64
  ) -> VirtualObjectCreateOutcome { .invalid }

  mutating func runVirtualCpu(
    _ cpu: UnsafePointer<ObjectHeader>
  ) -> Result<ExitRecord, HvError> { .failure(.invalid) }

  mutating func requestVirtualCpuExit(_ cpu: UnsafePointer<ObjectHeader>) -> HvError {
    .invalid
  }
}

#if hasFeature(Embedded)
  // Force concrete specialization of the providers, dispatcher, and fixture
  // under -no-allocations. These are harness-owned pointers, not user VAs.
  @_cdecl("tarwin_check_integer_call")
  func checkIntegerCall(_ fixture: UnsafeMutableRawPointer, _ name: UInt64, _ number: UInt64)
    -> UInt64
  {
    let f = fixture.assumingMemoryBound(to: RegisterFixture.self)
    var p = IntegerRegisterCalls(f.pointee)
    return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 4) { args in
      let d = dispatchCall(
        isa: .aarch64, savedPC: 0x8004, libraryCode: 0x8000..<0x9000,
        userRange: p.context.userRange, number: number,
        registers: CallRegisters(name, 0, 0x1ff8, UInt64(p.context.bank.count)), scratch: args,
        provider: &p)
      if case .returned(let r) = d { return r.status }
      return UInt64.max
    }
  }

  @_cdecl("tarwin_check_machine_call")
  func checkMachineCall(_ fixture: UnsafeMutableRawPointer, _ name: UInt64, _ number: UInt64)
    -> UInt64
  {
    let f = fixture.assumingMemoryBound(to: RegisterFixture.self)
    var p = VirtualMachineCalls(f.pointee)
    return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 8) { args in
      let d = dispatchCall(
        isa: .aarch64, savedPC: 0x8004, libraryCode: 0x8000..<0x9000,
        userRange: p.context.userRange, number: number,
        registers: CallRegisters(name, 0, 0x1ff8, 1, 0, 0), scratch: args,
        provider: &p)
      if case .returned(let r) = d { return r.status }
      return UInt64.max
    }
  }
#endif
