import TarwinABI
import TarwinHV
import TarwinHVCalls
import TarwinObject
import TarwinSyscall

enum MachineEvent: Equatable {
  case lookup, pinOutput, write, unpin
  case createVM, map, unmap, dirty, inject, assign, createCPU, run, request
}

/// Hosted test composition for the typed hypervisor calls. The user buffer is
/// sixty-four words beginning at VA 0x2000; a successful pin proves direction
/// and the whole span, then the write hook copies through that pin.
struct MachineFixture: VirtualMachineCallContext {
  typealias Pin = Int

  let table: UnsafeMutablePointer<HandleTable>
  let object: UnsafePointer<ObjectHeader>
  let memory: UnsafeMutableBufferPointer<UInt64>
  var userRange: Range<UInt64> = 0x1000..<0x4000
  var writable = true
  var failPin = false
  var createOutcome: VirtualObjectCreateOutcome = .created(77)
  var operationStatus: HvError = .ok
  var runOutcome: Result<ExitRecord, HvError> = .success(
    ExitRecord(reason: .shutdown, address: 0, width: 0, write: false, data: 0, registerIndex: 0))
  var dirtyPattern: UInt64 = 0x1357_9bdf_2468_ace0
  var events: [MachineEvent] = []
  var retired = 0
  var mapArguments: (UInt64, UInt64, UInt64, UInt64, UInt64)?
  var unmapArguments: (UInt64, UInt64)?
  var dirtyArguments: (UInt64, UInt64, Int)?
  var injectArguments: (UInt64, UInt64, UInt64, UInt64)?
  var assignSlot: UInt64?
  var cpuIndex: UInt64?
  var configurationFacts: (UInt64, UInt64, Bool, Bool)?

  mutating func inCallerEpoch(_ lookup: (HandleReadView) -> PinResult) -> PinResult {
    events.append(.lookup)
    return lookup(table.pointee.reader)
  }

  mutating func retire(_ object: UnsafePointer<ObjectHeader>) {
    precondition(object == self.object)
    retired += 1
  }

  mutating func createVirtualMachine(
    _ configuration: VirtualMachineConfiguration
  ) -> VirtualObjectCreateOutcome {
    events.append(.createVM)
    configurationFacts = (
      configuration.addressBits, configuration.cpuFeatures,
      configuration.nested, configuration.confidential
    )
    return createOutcome
  }

  mutating func mapVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, memoryName: UInt64, offset: UInt64,
    length: UInt64, guestAddress: UInt64, permissions: UInt64
  ) -> HvError {
    precondition(vm == object)
    events.append(.map)
    mapArguments = (memoryName, offset, length, guestAddress, permissions)
    return operationStatus
  }

  mutating func unmapVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, guestAddress: UInt64, length: UInt64
  ) -> HvError {
    precondition(vm == object)
    events.append(.unmap)
    unmapArguments = (guestAddress, length)
    return operationStatus
  }

  mutating func dirtyLogVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, guestAddress: UInt64, length: UInt64,
    into words: UnsafeMutableBufferPointer<UInt64>
  ) -> HvError {
    precondition(vm == object)
    events.append(.dirty)
    dirtyArguments = (guestAddress, length, words.count)
    guard operationStatus == .ok else { return operationStatus }
    for index in words.indices { words[index] = dirtyPattern &+ UInt64(index) }
    return .ok
  }

  mutating func injectVirtualMachineInterrupt(
    _ vm: UnsafePointer<ObjectHeader>, kind: UInt64,
    first: UInt64, second: UInt64, third: UInt64
  ) -> HvError {
    precondition(vm == object)
    events.append(.inject)
    injectArguments = (kind, first, second, third)
    return operationStatus
  }

  mutating func assignDeviceToVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, slotName: UInt64
  ) -> HvError {
    precondition(vm == object)
    events.append(.assign)
    assignSlot = slotName
    return operationStatus
  }

  mutating func createVirtualCpu(
    _ vm: UnsafePointer<ObjectHeader>, index: UInt64
  ) -> VirtualObjectCreateOutcome {
    precondition(vm == object)
    events.append(.createCPU)
    cpuIndex = index
    return createOutcome
  }

  mutating func runVirtualCpu(_ cpu: UnsafePointer<ObjectHeader>) -> Result<ExitRecord, HvError> {
    precondition(cpu == object)
    events.append(.run)
    return runOutcome
  }

  mutating func requestVirtualCpuExit(_ cpu: UnsafePointer<ObjectHeader>) -> HvError {
    precondition(cpu == object)
    events.append(.request)
    return operationStatus
  }

  mutating func pinWords(at address: UInt64, count: Int, access: RegisterBufferAccess) -> Int? {
    precondition(access == .writeToCaller)
    events.append(.pinOutput)
    guard !failPin, writable, address == 0x2000, count <= memory.count else { return nil }
    return count
  }

  mutating func write(_ pin: Int, from words: UnsafeBufferPointer<UInt64>) {
    precondition(pin == words.count)
    events.append(.write)
    for index in words.indices { memory[index] = words[index] }
  }

  mutating func unpin(_ pin: Int) { events.append(.unpin) }
}

func withMachineFixture(
  kind: UInt32 = TarwinKind.virtualMachine,
  rights: UInt64 = TarwinRights.read | TarwinRights.signal | TarwinRights.manage,
  _ body: (inout VirtualMachineCalls<MachineFixture>, UInt64) -> Void
) {
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  var table = HandleTable(storage: cells, salt: 13)!
  let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  header.initialize(
    to: ObjectHeader(source: KoidSource(), ownerJob: 1, kind: kind, maximumRights: rights)!)
  guard case .installed(let name) = table.install(header, rights: rights) else {
    preconditionFailure()
  }
  precondition(header.pointee.release() == .stillLive)
  defer {
    table.drain { _ in }
    precondition(header.pointee.release() == .alreadyReleased)
    header.deinitialize(count: 1)
    header.deallocate()
    cells.deinitialize()
    cells.deallocate()
  }

  var backing = Array(repeating: UInt64(0xeeee), count: 64)
  backing.withUnsafeMutableBufferPointer { memory in
    withUnsafeMutablePointer(to: &table) { tablePointer in
      let fixture = MachineFixture(
        table: tablePointer, object: UnsafePointer(header), memory: memory)
      var provider = VirtualMachineCalls(fixture)
      body(&provider, name)
    }
  }
}

func invokeMachineCall(
  _ provider: inout VirtualMachineCalls<MachineFixture>, number: UInt64,
  _ arguments: [UInt64]
) -> CallResult {
  var registers = CallRegisters()
  for index in arguments.indices { registers[index] = arguments[index] }
  return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 8) { scratch in
    let dispatched = dispatchCall(
      isa: .aarch64, savedPC: 0x8004, libraryCode: 0x8000..<0x9000,
      userRange: provider.context.userRange, number: number,
      registers: registers, scratch: scratch, provider: &provider)
    guard case .returned(let result) = dispatched else { preconditionFailure() }
    return result
  }
}
