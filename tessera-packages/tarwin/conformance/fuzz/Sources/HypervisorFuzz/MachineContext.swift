import TarwinABI
import TarwinHV
import TarwinHVCalls
import TarwinObject
import TarwinSyscall

/// What the kernel side of a machine call was asked to do.
enum MachineOperation: Equatable {
  case createMachine(bits: UInt64, features: UInt64, nested: Bool, confidential: Bool)
  case map(memory: UInt64, offset: UInt64, length: UInt64, guest: UInt64, permissions: UInt64)
  case unmap(guest: UInt64, length: UInt64)
  case dirtyLog(guest: UInt64, length: UInt64, words: Int)
  case inject(kind: UInt64, first: UInt64, second: UInt64, third: UInt64)
  case assign(slot: UInt64)
  case createCpu(index: UInt64)
  case run
  case requestExit
}

/// The object layer behind the hypervisor calls, as a recorder. It trusts
/// nothing the provider hands it: every operation notes which object it was
/// given, and every pin notes the range it was asked to make accessible.
struct MachineRecorder: VirtualMachineCallContext {
  typealias Pin = Int

  static let bufferBase: UInt64 = 0x2000
  let table: UnsafeMutablePointer<HandleTable>
  let machine: UnsafePointer<ObjectHeader>
  let cpu: UnsafePointer<ObjectHeader>
  let memory: UnsafeMutableBufferPointer<UInt64>
  var userRange: Range<UInt64> = 0x1000..<0x4000

  var failPin = false
  var status: HvError = .ok
  var createOutcome: VirtualObjectCreateOutcome = .created(0x4d00_0000_0000_0077)
  var runOutcome: Result<ExitRecord, HvError> = .failure(.busy)

  var operations: [MachineOperation] = []
  var wrongObject = false
  var lookups = 0
  var pinsHeld = 0
  var pinsTaken = 0
  var pinOutsideUserRange = false
  var writes: [(offset: Int, count: Int)] = []
  var wroteWithoutPin = false
  var operationWithoutPin = false

  private var nextPin = 0
  private var pinned: [Int: (offset: Int, count: Int)] = [:]

  init(
    table: UnsafeMutablePointer<HandleTable>, machine: UnsafePointer<ObjectHeader>,
    cpu: UnsafePointer<ObjectHeader>, memory: UnsafeMutableBufferPointer<UInt64>
  ) {
    self.table = table
    self.machine = machine
    self.cpu = cpu
    self.memory = memory
  }

  mutating func inCallerEpoch(_ lookup: (HandleReadView) -> PinResult) -> PinResult {
    lookups += 1
    return lookup(table.pointee.reader)
  }
  mutating func retire(_ object: UnsafePointer<ObjectHeader>) {}

  private mutating func note(_ operation: MachineOperation, _ object: UnsafePointer<ObjectHeader>?, _ expected: UnsafePointer<ObjectHeader>?) {
    operations.append(operation)
    if object != expected { wrongObject = true }
  }

  mutating func createVirtualMachine(_ configuration: VirtualMachineConfiguration)
    -> VirtualObjectCreateOutcome
  {
    note(
      .createMachine(
        bits: configuration.addressBits, features: configuration.cpuFeatures,
        nested: configuration.nested, confidential: configuration.confidential), nil, nil)
    return createOutcome
  }
  mutating func mapVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, memoryName: UInt64, offset: UInt64, length: UInt64,
    guestAddress: UInt64, permissions: UInt64
  ) -> HvError {
    note(
      .map(memory: memoryName, offset: offset, length: length, guest: guestAddress, permissions: permissions),
      vm, machine)
    return status
  }
  mutating func unmapVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, guestAddress: UInt64, length: UInt64
  ) -> HvError {
    note(.unmap(guest: guestAddress, length: length), vm, machine)
    return status
  }
  mutating func dirtyLogVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, guestAddress: UInt64, length: UInt64,
    into words: UnsafeMutableBufferPointer<UInt64>
  ) -> HvError {
    note(.dirtyLog(guest: guestAddress, length: length, words: words.count), vm, machine)
    if pinsHeld == 0 { operationWithoutPin = true }
    // Scribble even when failing: a failed log must not reach the caller.
    for index in words.indices { words[index] = dirtyPattern(index) }
    return status
  }
  mutating func injectVirtualMachineInterrupt(
    _ vm: UnsafePointer<ObjectHeader>, kind: UInt64, first: UInt64, second: UInt64, third: UInt64
  ) -> HvError {
    note(.inject(kind: kind, first: first, second: second, third: third), vm, machine)
    return status
  }
  mutating func assignDeviceToVirtualMachine(_ vm: UnsafePointer<ObjectHeader>, slotName: UInt64)
    -> HvError
  {
    note(.assign(slot: slotName), vm, machine)
    return status
  }
  mutating func createVirtualCpu(_ vm: UnsafePointer<ObjectHeader>, index: UInt64)
    -> VirtualObjectCreateOutcome
  {
    note(.createCpu(index: index), vm, machine)
    return createOutcome
  }
  mutating func runVirtualCpu(_ cpu: UnsafePointer<ObjectHeader>) -> Result<ExitRecord, HvError> {
    note(.run, cpu, self.cpu)
    if pinsHeld == 0 { operationWithoutPin = true }
    return runOutcome
  }
  mutating func requestVirtualCpuExit(_ cpu: UnsafePointer<ObjectHeader>) -> HvError {
    note(.requestExit, cpu, self.cpu)
    return status
  }

  mutating func pinWords(at address: UInt64, count: Int, access: RegisterBufferAccess) -> Int? {
    let bytes = UInt64(max(count, 0)) &* 8
    if count <= 0 || address % 8 != 0 || address < userRange.lowerBound
      || address > userRange.upperBound || bytes > userRange.upperBound - address
    {
      pinOutsideUserRange = true
      return nil
    }
    // Only part of the user range is mapped.
    guard !failPin, access == .writeToCaller, address >= Self.bufferBase,
      (address - Self.bufferBase) / 8 + UInt64(count) <= UInt64(memory.count)
    else { return nil }
    pinsHeld += 1
    pinsTaken += 1
    nextPin += 1
    pinned[nextPin] = (Int((address - Self.bufferBase) / 8), count)
    return nextPin
  }
  mutating func write(_ pin: Int, from words: UnsafeBufferPointer<UInt64>) {
    guard let range = pinned[pin], words.count <= range.count else {
      wroteWithoutPin = true
      return
    }
    writes.append((range.offset, words.count))
    for index in words.indices { memory[range.offset + index] = UInt64(littleEndian: words[index]) }
  }
  mutating func unpin(_ pin: Int) {
    if pinned.removeValue(forKey: pin) != nil { pinsHeld -= 1 } else { wroteWithoutPin = true }
  }
}

func dirtyPattern(_ index: Int) -> UInt64 { 0x1357_9bdf_2468_ace0 &+ UInt64(index) &* 0x0101 }

/// A caller's handle table holding one VirtualMachine and one VirtualCpu.
func withMachines<R>(
  machineRights: UInt64, cpuRights: UInt64,
  _ body: (inout VirtualMachineCalls<MachineRecorder>, _ machine: UInt64, _ cpu: UInt64, UnsafeMutableBufferPointer<UInt64>) -> R
) -> R? {
  let all = TarwinRights.read | TarwinRights.signal | TarwinRights.manage
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  guard var table = HandleTable(storage: cells, salt: 13) else {
    cells.deallocate()
    return nil
  }
  let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
  let source = KoidSource()
  headers.initialize(
    to: ObjectHeader(source: source, ownerJob: 1, kind: TarwinKind.virtualMachine, maximumRights: all)!)
  (headers + 1).initialize(
    to: ObjectHeader(source: source, ownerJob: 1, kind: TarwinKind.virtualCpu, maximumRights: all)!)
  var machineName: UInt64 = 0
  var cpuName: UInt64 = 0
  if case .installed(let name) = table.install(headers, rights: machineRights) { machineName = name }
  if case .installed(let name) = table.install(headers + 1, rights: cpuRights) { cpuName = name }
  // The table now holds the objects; drop the creation references.
  _ = headers.pointee.release()
  _ = (headers + 1).pointee.release()
  defer {
    table.drain { _ in }
    _ = headers.pointee.release()
    _ = (headers + 1).pointee.release()
    headers.deinitialize(count: 2)
    headers.deallocate()
    cells.deinitialize()
    cells.deallocate()
  }
  var backing = [UInt64](repeating: 0xeeee_eeee_eeee_eeee, count: 64)
  return backing.withUnsafeMutableBufferPointer { memory in
    withUnsafeMutablePointer(to: &table) { tablePointer in
      var provider = VirtualMachineCalls(
        MachineRecorder(
          table: tablePointer, machine: UnsafePointer(headers), cpu: UnsafePointer(headers + 1),
          memory: memory))
      return body(&provider, machineName, cpuName, memory)
    }
  }
}
