import LibTesseraTarwin
import TarwinABI
import TarwinHV
import TarwinHVCalls
import TarwinObject
import TarwinSyscall

// The kernel side of the section 23.3 calls as one process sees it: the
// kernel's entry dispatcher, its two hypervisor call providers
// (`VirtualMachineCalls`, `IntegerRegisterCalls`), its handle table and its
// register, completion and run state machines, over storage the test owns.
// User memory is this process's address space, so a user address is a host
// pointer.
//
// What stands in for hardware: a virtual CPU replays a script of exits, and
// stage-two memory is a list of mapped ranges and a set of dirty pages.
// This file does not import LibTesseraNative, whose domain types carry the
// same names as the kernel's.

struct HvMapping: Equatable {
  var memory, offset, length, guestAddress, permissions: UInt64
}

final class HvCpu {
  let header: UnsafeMutablePointer<ObjectHeader>
  let architecture: GuestArchitecture
  /// 0..<32 integer storage, 32 stack pointer, 33 pc, 34 flags, 35..<59
  /// x64 system state.
  let words: UnsafeMutableBufferPointer<UInt64>
  var state: VirtualCpuState
  var completion = ExitCompletion()
  var script: [ExitRecord] = []
  var lastRegister: UInt64 = 0
  var entries = 0
  var interruptPending = false
  var interruptsTaken = 0

  init(header: UnsafeMutablePointer<ObjectHeader>, architecture: GuestArchitecture, thread: UInt64)
  {
    self.header = header
    self.architecture = architecture
    words = .allocate(capacity: 59)
    words.initialize(repeating: 0)
    state = VirtualCpuState(creator: thread)
    if architecture == .x64 {
      X64SystemRegisters.reset(into: UnsafeMutableBufferPointer(rebasing: words[35..<59]))
      words[34] = 2
    }
  }
  deinit { words.deallocate() }

  var bank: GuestIntegerRegisters {
    let base = words.baseAddress!
    switch architecture {
    case .aarch64:
      return GuestIntegerRegisters.arm64(
        x0Through30: UnsafeMutableBufferPointer(start: base, count: 31), spEL1: base + 32)!
    case .rv64:
      return GuestIntegerRegisters.rv64(
        x0Through31: UnsafeMutableBufferPointer(start: base, count: 32))!
    case .x64:
      return GuestIntegerRegisters.x64(
        spills: UnsafeMutableBufferPointer(start: base + 1, count: 14), rax: base, rsp: base + 32)!
    }
  }
  var program: GuestProgramRegisters {
    let kind: GuestProgramRegisters.Architecture
    switch architecture {
    case .aarch64: kind = .arm64
    case .x64: kind = .x64
    case .rv64: kind = .rv64
    }
    return GuestProgramRegisters(
      architecture: kind, pc: words.baseAddress! + 33, flags: words.baseAddress! + 34)
  }
  var pc: UInt64 { words[33] }
  /// The register the guest's last completed load filled.
  var loaded: UInt64 { words[architecture == .x64 ? 0 : Int(lastRegister)] }
}

final class HvWorld {
  static let rights = TarwinRights.read | TarwinRights.signal | TarwinRights.manage
  let cells: UnsafeMutableBufferPointer<HandleCell>
  let table: UnsafeMutablePointer<HandleTable>
  let source = KoidSource()
  var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  var named: [UInt64: UnsafeMutablePointer<ObjectHeader>] = [:]
  var machine: UnsafeMutablePointer<ObjectHeader>?
  var configuration: VirtualMachineConfiguration?
  var cpus: [HvCpu] = []
  /// The calling thread.
  var thread: UInt64 = 1
  var mappings: [HvMapping] = []
  var dirty = Set<UInt64>()
  var dirtyCalls = 0
  var lines: [UInt64] = []
  var messages: [[UInt64]] = []
  var slots: [UInt64] = []
  /// What the next object operation answers instead of succeeding.
  var refusal: HvError?
  /// Fails the dirty-log call with this ordinal, counting from one.
  var failDirtyCall: Int?
  /// What happens elsewhere in the system while a vCPU's thread sleeps in
  /// `run`.
  var whileAsleep: (() -> Void)?
  var sleeps = 0
  /// Kernel entries, whatever their outcome.
  var entries = 0
  let pageSize: UInt64 = 4096

  init(handles: Int = 64) {
    cells = .allocate(capacity: handles)
    table = .allocate(capacity: 1)
    table.initialize(to: HandleTable(storage: cells, salt: 5)!)
  }
  deinit {
    table.pointee.drain { _ in }
    for header in headers {
      header.deinitialize(count: 1)
      header.deallocate()
    }
    table.deinitialize(count: 1)
    table.deallocate()
    cells.deinitialize()
    cells.deallocate()
  }

  /// A new object of `kind` and a handle to it with `rights`.
  func install(kind: UInt32, rights: UInt64 = HvWorld.rights) -> (
    UnsafeMutablePointer<ObjectHeader>, UInt64
  )? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: source, ownerJob: 1, kind: kind, maximumRights: HvWorld.rights)!)
    headers.append(header)
    guard case .installed(let name) = table.pointee.install(header, rights: rights) else {
      return nil
    }
    precondition(header.pointee.release() == .stillLive)
    named[name] = header
    return (header, name)
  }

  /// A second name for the object behind `name`, holding only `rights`.
  func weakened(_ name: UInt64, rights: UInt64) -> UInt64 {
    guard let header = named[name],
      case .installed(let other) = table.pointee.install(header, rights: rights)
    else { preconditionFailure() }
    named[other] = header
    return other
  }

  /// What the kernel understood of the machine's configuration.
  var configured: String? {
    guard let configuration else { return nil }
    return "\(configuration.architecture) \(configuration.interruptController) "
      + "\(configuration.addressBits) \(configuration.cpuFeatures)"
  }

  /// A handle to an object that is neither a machine nor a virtual CPU.
  func foreignHandle() -> UInt64 { install(kind: TarwinKind.event)!.1 }

  func cpu(_ header: UnsafePointer<ObjectHeader>) -> HvCpu {
    cpus.first { UnsafePointer($0.header) == header }!
  }

  // Exits a script is written from, so a test names no kernel type.
  static func mmioRead(_ address: UInt64, width: UInt64, register: UInt64) -> ExitRecord {
    ExitRecord(
      reason: .mmio, address: address, width: width, write: false, data: 0,
      registerIndex: register)
  }
  static func mmioWrite(_ address: UInt64, width: UInt64, data: UInt64) -> ExitRecord {
    ExitRecord(
      reason: .mmio, address: address, width: width, write: true, data: data, registerIndex: 0)
  }
  static func portOut(_ port: UInt16, width: UInt8, data: UInt64) -> ExitRecord {
    ExitRecord(
      reason: .portIo, address: UInt64(port), width: UInt64(width), write: true, data: data,
      registerIndex: 0,
      portIO: X64PortIOInfo(
        port: port, width: width, input: false, string: false, repeated: false,
        immediatePort: false, count: 1, memoryAddress: 0, data: data))
  }
  static func portStringIn(_ port: UInt16, width: UInt8, count: UInt64, memory: UInt64)
    -> ExitRecord
  {
    ExitRecord(
      reason: .portIo, address: UInt64(port), width: UInt64(width), write: false, data: 0,
      registerIndex: 0,
      portIO: X64PortIOInfo(
        port: port, width: width, input: true, string: true, repeated: true,
        immediatePort: false, count: count, memoryAddress: memory, data: 0))
  }
  static func hvc(immediate: UInt64) -> ExitRecord {
    ExitRecord(
      reason: .hypercall, address: 0, width: 0, write: false, data: 0, registerIndex: 0,
      hypercall: HypercallInfo(kind: .hvc, immediate: immediate))
  }
  static func sbi() -> ExitRecord {
    ExitRecord(
      reason: .hypercall, address: 0, width: 0, write: false, data: 0, registerIndex: 0,
      hypercall: HypercallInfo(kind: .sbiEcall, immediate: 0))
  }
  static func waitForInterrupt() -> ExitRecord {
    ExitRecord(reason: .wait, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
  }
  static func reset() -> ExitRecord {
    ExitRecord(reason: .reset, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
  }
}

struct HvContext: VirtualMachineCallContext, RegisterCallContext {
  typealias Pin = UnsafeMutablePointer<UInt64>
  let world: HvWorld
  var userRange: Range<UInt64> { 0x1000..<(1 << 48) }

  mutating func inCallerEpoch(_ lookup: (HandleReadView) -> PinResult) -> PinResult {
    lookup(world.table.pointee.reader)
  }
  mutating func retire(_ object: UnsafePointer<ObjectHeader>) {}

  private func answer(_ body: () -> HvError) -> HvError {
    if let refusal = world.refusal { return refusal }
    return body()
  }

  mutating func createVirtualMachine(
    _ configuration: VirtualMachineConfiguration
  ) -> VirtualObjectCreateOutcome {
    switch world.refusal {
    case .accessDenied: return .accessDenied
    case .featureUnavailable: return .featureUnavailable
    case .limit: return .limit
    case .busy: return .busy
    case .outOfMemory: return .outOfMemory
    case .some: return .invalid
    case nil: break
    }
    // The hardware of this kernel has neither optional mode.
    guard !configuration.nested, !configuration.confidential else { return .featureUnavailable }
    guard world.machine == nil else { return .limit }
    guard let (header, name) = world.install(kind: TarwinKind.virtualMachine) else {
      return .outOfMemory
    }
    world.machine = header
    world.configuration = configuration
    return .created(name)
  }

  private func aligned(_ value: UInt64) -> Bool { value % world.pageSize == 0 }

  mutating func mapVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, memoryName: UInt64, offset: UInt64,
    length: UInt64, guestAddress: UInt64, permissions: UInt64
  ) -> HvError {
    answer {
      guard aligned(offset), aligned(length), aligned(guestAddress), length != 0 else {
        return .invalid
      }
      let end = guestAddress + length
      guard
        !world.mappings.contains(where: {
          $0.guestAddress < end && guestAddress < $0.guestAddress + $0.length
        })
      else { return .busy }
      world.mappings.append(
        HvMapping(
          memory: memoryName, offset: offset, length: length, guestAddress: guestAddress,
          permissions: permissions))
      return .ok
    }
  }

  mutating func unmapVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, guestAddress: UInt64, length: UInt64
  ) -> HvError {
    answer {
      guard
        let index = world.mappings.firstIndex(where: {
          $0.guestAddress == guestAddress && $0.length == length
        })
      else { return .invalid }
      world.mappings.remove(at: index)
      return .ok
    }
  }

  mutating func dirtyLogVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, guestAddress: UInt64, length: UInt64,
    into words: UnsafeMutableBufferPointer<UInt64>
  ) -> HvError {
    answer {
      guard aligned(guestAddress), aligned(length), length != 0,
        UInt64(words.count) == (length / world.pageSize + 63) / 64
      else { return .invalid }
      world.dirtyCalls += 1
      if world.failDirtyCall == world.dirtyCalls { return .invalid }
      let first = guestAddress / world.pageSize
      let count = length / world.pageSize
      for index in words.indices { words[index] = 0 }
      for page in world.dirty where page >= first && page - first < count {
        words[Int((page - first) / 64)] |= 1 << ((page - first) % 64)
        world.dirty.remove(page)
      }
      return .ok
    }
  }

  mutating func injectVirtualMachineInterrupt(
    _ vm: UnsafePointer<ObjectHeader>, kind: UInt64,
    first: UInt64, second: UInt64, third: UInt64
  ) -> HvError {
    answer {
      if kind == 0 {
        world.lines.append(first)
      } else {
        world.messages.append([first, second, third])
      }
      // The model controller routes everything to vCPU 0.
      if let target = world.cpus.first {
        target.interruptPending = true
        _ = target.state.interruptArrived()
      }
      return .ok
    }
  }

  mutating func assignDeviceToVirtualMachine(
    _ vm: UnsafePointer<ObjectHeader>, slotName: UInt64
  ) -> HvError {
    answer {
      guard !world.slots.contains(slotName) else { return .busy }
      world.slots.append(slotName)
      return .ok
    }
  }

  mutating func createVirtualCpu(
    _ vm: UnsafePointer<ObjectHeader>, index: UInt64
  ) -> VirtualObjectCreateOutcome {
    guard let configuration = world.configuration else { return .invalid }
    switch admitVcpu(
      index, world.cpus.indices.contains(Int(index)), UInt64(world.cpus.count))
    {
    case .ok: break
    case .busy: return .busy
    default: return .limit
    }
    guard index == UInt64(world.cpus.count),
      let (header, name) = world.install(kind: TarwinKind.virtualCpu)
    else { return .invalid }
    world.cpus.append(
      HvCpu(header: header, architecture: configuration.architecture, thread: world.thread))
    return .created(name)
  }

  mutating func runVirtualCpu(_ cpu: UnsafePointer<ObjectHeader>) -> Result<ExitRecord, HvError> {
    let cpu = world.cpu(cpu)
    // An instruction left incomplete is found before the vCPU is armed.
    if case .load(_, nil) = cpu.completion.pending, cpu.state.creator == world.thread {
      return .failure(.invalid)
    }
    let world = self.world
    let result = runIdleAwareCpu(
      TarwinCall.virtualCpuRun, thread: world.thread,
      arm: { cpu.state.begin($0, interruptPending: cpu.interruptPending) },
      block: {
        // Nothing else runs while this kernel is in a call, so the sleep is
        // the test's cue to make something happen.
        world.sleeps += 1
        guard let whileAsleep = world.whileAsleep else {
          preconditionFailure("an idle vCPU would sleep forever")
        }
        whileAsleep()
      },
      enter: {
        switch cpu.completion.resume() {
        case .enter: break
        case .advance(let length): cpu.words[33] += UInt64(length)
        case .load(let value, let length):
          cpu.words[cpu.architecture == .x64 ? 0 : Int(cpu.lastRegister)] = value
          cpu.words[33] += UInt64(length)
        case .incomplete: preconditionFailure()
        }
        cpu.entries += 1
        if cpu.interruptPending {
          cpu.interruptPending = false
          cpu.interruptsTaken += 1
        }
        if !cpu.script.isEmpty { return cpu.script.removeFirst() }
        return ExitRecord(
          reason: .shutdown, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
      }, finish: { cpu.state.finish($0) })
    if case .success(let record) = result, record.reason != .canceled {
      cpu.lastRegister = record.registerIndex
      cpu.completion.exited(record, instructionLength: cpu.architecture == .x64 ? 3 : 4)
    }
    return result
  }

  mutating func requestVirtualCpuExit(_ cpu: UnsafePointer<ObjectHeader>) -> HvError {
    _ = world.cpu(cpu).state.requestExitEffect()
    return .ok
  }

  func integerCount(of cpu: UnsafePointer<ObjectHeader>) -> Int? { world.cpu(cpu).bank.count }

  func offersRegisterSet(_ cpu: UnsafePointer<ObjectHeader>, set: UInt64) -> Bool {
    switch set {
    case GuestRegisterSet.integer, GuestRegisterSet.program, GuestRegisterSet.completion:
      return true
    case GuestRegisterSet.system:
      return world.cpu(cpu).architecture == .x64
    default:
      return false
    }
  }

  mutating func withStateLocked(
    _ cpu: UnsafePointer<ObjectHeader>, _ body: (VirtualCpuState, GuestIntegerRegisters) -> HvError
  ) -> HvError {
    let cpu = world.cpu(cpu)
    return body(cpu.state, cpu.bank)
  }

  mutating func withProgramStateLocked(
    _ cpu: UnsafePointer<ObjectHeader>,
    _ body: (VirtualCpuState, GuestProgramRegisters, inout ExitCompletion) -> HvError
  ) -> HvError {
    let cpu = world.cpu(cpu)
    return body(cpu.state, cpu.program, &cpu.completion)
  }

  mutating func withSystemStateLocked(
    _ cpu: UnsafePointer<ObjectHeader>, _ body: (VirtualCpuState, X64SystemRegisters) -> HvError
  ) -> HvError {
    let cpu = world.cpu(cpu)
    guard cpu.architecture == .x64,
      let registers = X64SystemRegisters(
        words: cpu.words.baseAddress! + 35, cr4Allowed: 0x0037_07ff, physicalBits: 40)
    else { return .featureUnavailable }
    return body(cpu.state, registers)
  }

  mutating func pinWords(at address: UInt64, count: Int, access: RegisterBufferAccess) -> Pin? {
    guard address % 8 == 0 else { return nil }
    return UnsafeMutablePointer<UInt64>(bitPattern: UInt(address))
  }
  mutating func read(_ pin: Pin, into words: UnsafeMutableBufferPointer<UInt64>) {
    for i in words.indices { words[i] = pin[i] }
  }
  mutating func write(_ pin: Pin, from words: UnsafeBufferPointer<UInt64>) {
    for i in words.indices { pin[i] = words[i] }
  }
  mutating func unpin(_ pin: Pin) {}
}

/// The trap of the hosted kernel: what LibTessera's gate reaches on Tarwin.
struct HypervisorGate: NativeGate {
  let isa: CallISA
  let world: HvWorld

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    world.entries += 1
    let context = HvContext(world: world)
    return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 16) { scratch in
      let dispatched: DispatchResult
      if number == TarwinCall.virtualCpuGetRegisters || number == TarwinCall.virtualCpuSetRegisters
      {
        var provider = IntegerRegisterCalls(context)
        dispatched = dispatchCall(
          isa: isa, savedPC: 0x8004, libraryCode: 0x8000..<0x9000,
          userRange: context.userRange, number: number, registers: registers, scratch: scratch,
          provider: &provider)
      } else {
        var provider = VirtualMachineCalls(context)
        dispatched = dispatchCall(
          isa: isa, savedPC: 0x8004, libraryCode: 0x8000..<0x9000,
          userRange: context.userRange, number: number, registers: registers, scratch: scratch,
          provider: &provider)
      }
      guard case .returned(let result) = dispatched else { return CallResult(status: 90 | 1 << 32) }
      return result
    }
  }
}
