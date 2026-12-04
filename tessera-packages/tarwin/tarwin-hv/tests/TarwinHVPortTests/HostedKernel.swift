import Foundation
import TVMM
import TarwinABI
import TarwinHV
import TarwinHVCalls
import TarwinObject
import TarwinSyscall

// The kernel side of the §23.3 calls as one process sees it: the real call
// dispatch, the real handle table and the real register, completion and run
// state machines, composed over test-owned storage. User memory is this
// process's own address space, so a user address is a host pointer.
//
// What is modelled, not real: guest execution (a vCPU replays a script of
// exits) and stage-2 memory (a list of mapped ranges and a set of dirty
// pages).

struct GuestMapping: Equatable {
  var memory, offset, length, guestAddress, permissions: UInt64
}

final class HostedCpu {
  let header: UnsafeMutablePointer<ObjectHeader>
  let architecture: GuestArchitecture
  /// 0..<32 integer storage, 32 stack pointer, 33 pc, 34 flags, 35..<59
  /// x64 system state.
  let words: UnsafeMutableBufferPointer<UInt64>
  var state: VirtualCpuState
  var completion = ExitCompletion()
  var script: [ExitRecord] = [] { didSet { scriptNext = 0 } }
  private var scriptNext = 0
  /// The script's next exit, nil once it has been replayed.
  func nextScripted() -> ExitRecord? {
    guard scriptNext < script.count else { return nil }
    scriptNext += 1
    return script[scriptNext - 1]
  }
  var lastRegister: UInt64 = 0
  var entries = 0
  /// The in-kernel controller has something deliverable to this vCPU.
  var interruptPending = false
  var interruptsTaken = 0
  /// With an empty script the guest computes until it is kicked out,
  /// instead of shutting down.
  var computesWhenScriptEnds = false
  /// Wakes this vCPU's thread from its sleep in `run`; latches, so a wake
  /// posted before the sleep ends it at once.
  let wake = DispatchSemaphore(value: 0)
  /// The kick that forces this vCPU out of the guest.
  let kick = DispatchSemaphore(value: 0)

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
  var system: [UInt64] { Array(words[35..<59]) }

  /// The integer bank in the call's register order.
  func integers() -> [UInt64] {
    var out = [UInt64](repeating: 0, count: bank.count)
    let status = out.withUnsafeMutableBufferPointer {
      bank.transfer(TarwinCall.virtualCpuGetRegisters, cpu: VirtualCpuState(creator: 0), words: $0)
    }
    precondition(status == .ok)
    return out
  }
}

final class HostedWorld {
  static let rights = TarwinRights.read | TarwinRights.signal | TarwinRights.manage
  let cells: UnsafeMutableBufferPointer<HandleCell>
  let table: UnsafeMutablePointer<HandleTable>
  let source = KoidSource()
  var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  var machine: UnsafeMutablePointer<ObjectHeader>?
  var configuration: VirtualMachineConfiguration?
  var cpus: [HostedCpu] = []
  var thread: UInt64 = 1
  /// The calling thread's identity when calls come from several threads;
  /// nil: every call is from `thread`.
  var threadIdentity: (() -> UInt64)?
  var caller: UInt64 { threadIdentity?() ?? thread }
  /// The kernel's own serialization, held across every call and given up
  /// while a thread sleeps or is in the guest.
  let lock = NSLock()
  var mappings: [GuestMapping] = []
  var dirty = Set<UInt64>()
  var dirtyCalls = 0
  var lines: [UInt64] = []
  var messages: [[UInt64]] = []
  var slots: [UInt64] = []
  /// What the next object operation answers instead of succeeding.
  var refusal: HvError?
  /// What happens elsewhere in the system while a vCPU's thread sleeps in
  /// `run`. Nil: nothing would ever wake it.
  var whileAsleep: (() -> Void)?
  var sleeps = 0
  let pageSize: UInt64 = 4096

  init(handles: Int) {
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
  func install(kind: UInt32, rights: UInt64 = HostedWorld.rights) -> (
    UnsafeMutablePointer<ObjectHeader>, UInt64
  )? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: source, ownerJob: 1, kind: kind, maximumRights: HostedWorld.rights)!)
    headers.append(header)
    guard case .installed(let name) = table.pointee.install(header, rights: rights) else {
      return nil
    }
    precondition(header.pointee.release() == .stillLive)
    return (header, name)
  }

  func cpu(_ header: UnsafePointer<ObjectHeader>) -> HostedCpu {
    cpus.first { UnsafePointer($0.header) == header }!
  }
}

struct HostedContext: VirtualMachineCallContext, RegisterCallContext {
  typealias Pin = UnsafeMutablePointer<UInt64>
  let world: HostedWorld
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
      guard !world.mappings.contains(where: {
        $0.guestAddress < end && guestAddress < $0.guestAddress + $0.length
      }) else { return .busy }
      world.mappings.append(
        GuestMapping(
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
      if kind == 0 { world.lines.append(first) } else { world.messages.append([first, second, third]) }
      // The model controller routes everything to vCPU 0.
      if let target = world.cpus.first {
        target.interruptPending = true
        if target.state.interruptArrived() { target.wake.signal() }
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
      HostedCpu(header: header, architecture: configuration.architecture, thread: world.caller))
    return .created(name)
  }

  mutating func runVirtualCpu(_ cpu: UnsafePointer<ObjectHeader>) -> Result<ExitRecord, HvError> {
    let cpu = world.cpu(cpu)
    // An instruction left incomplete is found before the vCPU is armed.
    if case .load(_, nil) = cpu.completion.pending, cpu.state.creator == world.caller {
      return .failure(.invalid)
    }
    let world = self.world
    let result = runIdleAwareCpu(
      TarwinCall.virtualCpuRun, thread: world.caller,
      arm: { cpu.state.begin($0, interruptPending: cpu.interruptPending) },
      block: {
        // Nothing else runs while this test kernel is in a call, so the
        // sleep is the test's cue to make something happen.
        world.sleeps += 1
        if let whileAsleep = world.whileAsleep {
          whileAsleep()
        } else if world.threadIdentity != nil {
          world.lock.unlock()
          cpu.wake.wait()
          world.lock.lock()
        } else {
          preconditionFailure("an idle vCPU would sleep forever")
        }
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
        if let record = cpu.nextScripted() { return record }
        if cpu.computesWhenScriptEnds {
          world.lock.unlock()
          cpu.kick.wait()
          world.lock.lock()
          // The host event that ended the entry; `finish` names it.
          return ExitRecord(
            reason: .canceled, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
        }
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
    let cpu = world.cpu(cpu)
    switch cpu.state.requestExitEffect() {
    case .latched: break
    case .kick: cpu.kick.signal()
    case .wake: cpu.wake.signal()
    }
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

/// The system-call entry of the hosted kernel: what LibTessera's gate is on
/// Tarwin. One lock stands for the kernel's own serialization.
final class HostedKernel: TvmmCallGate, @unchecked Sendable {
  let world: HostedWorld
  private(set) var calls = 0

  init(handles: Int = 64) { world = HostedWorld(handles: handles) }

  func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    world.lock.lock()
    defer { world.lock.unlock() }
    calls += 1
    let context = HostedContext(world: world)
    return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 8) { scratch in
      let dispatched: DispatchResult
      if number == TarwinCall.virtualCpuGetRegisters || number == TarwinCall.virtualCpuSetRegisters
      {
        var provider = IntegerRegisterCalls(context)
        dispatched = dispatchCall(
          isa: .aarch64, savedPC: 0x8004, libraryCode: 0x8000..<0x9000,
          userRange: context.userRange, number: number, registers: registers, scratch: scratch,
          provider: &provider)
      } else {
        var provider = VirtualMachineCalls(context)
        dispatched = dispatchCall(
          isa: .aarch64, savedPC: 0x8004, libraryCode: 0x8000..<0x9000,
          userRange: context.userRange, number: number, registers: registers, scratch: scratch,
          provider: &provider)
      }
      guard case .returned(let result) = dispatched else { preconditionFailure() }
      return result
    }
  }
}
