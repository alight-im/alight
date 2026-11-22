#if os(Linux) && arch(x86_64)
import Glibc
import TVMM
import TarwinABI
import TarwinSyscall

// tvmm on a Linux host: the §23.3 calls, in the train's word layout
// (HV-015), answered by KVM instead of Tarwin's hypervisor. Everything above
// `TvmmCallGate` (the call binding, the vCPU backend, the machine owner, the
// runtime and every device model) is the code that runs on Tarwin; only this
// file and the embedder beside it are host-specific.
//
// Where KVM and the Tarwin contract differ, the gate presents the contract:
//   - the in-kernel controller is the local APIC alone (a split irqchip: no
//     PIC, no I/O APIC, no PIT), so the only interrupts are messages;
//   - a vCPU belongs to the thread that created it;
//   - a load exit is completed through register set 2 before the next run;
//   - `requestExit` latches and returns a canceled exit.
// KVM completes MMIO instructions itself and does not report the target
// register: the exit record's register word is zero, which the native vCPU
// backend never reads.

/// Status codes of HV-015.
private enum Status {
  static let invalidArgument: UInt64 = 1
  static let invalidHandle: UInt64 = 2
  static let wrongType: UInt64 = 3
  static let unsupported: UInt64 = 10
  static let badState: UInt64 = 23
  static let outOfMemory: UInt64 = 30
  static let limit: UInt64 = 32
}

private func fail(_ status: UInt64) -> CallResult { CallResult(status: status) }
private func done(_ first: UInt64 = 0) -> CallResult { CallResult(first: first) }

/// Guest RAM is registered with KVM in pieces of at most this many bytes,
/// each on a boundary of it, so that reading the dirty state of any 4,096
/// pages reads one bounded bitmap however large the guest is.
private let slotSpan: UInt64 = 1 << 30
private let page: UInt64 = 4096

private final class Memory {
  let base: UnsafeMutableRawPointer
  let length: UInt64
  init(base: UnsafeMutableRawPointer, length: UInt64) {
    self.base = base
    self.length = length
  }
  deinit { munmap(base, Int(length)) }
}

private final class Slot {
  let id: UInt32
  let guest: UInt64
  let length: UInt64
  let host: UnsafeMutableRawPointer
  let flags: UInt32
  let memory: Memory
  /// Pages KVM reported dirty that no `dirtyLog` call has returned yet.
  var dirty: [UInt64]
  init(
    id: UInt32, guest: UInt64, length: UInt64, host: UnsafeMutableRawPointer, flags: UInt32,
    memory: Memory
  ) {
    self.id = id
    self.guest = guest
    self.length = length
    self.host = host
    self.flags = flags
    self.memory = memory
    dirty = [UInt64](repeating: 0, count: Int((length / page + 63) / 64))
  }
}

private final class Machine {
  let fd: Int32
  var slots: [Slot] = []
  var freeSlotIds: [UInt32] = []
  var nextSlotId: UInt32 = 0
  var logging = false
  var cpus: [UInt64: Cpu] = [:]
  init(fd: Int32) { self.fd = fd }
  deinit { close(fd) }
}

private final class Cpu {
  let fd: Int32
  let machine: Machine
  let owner: pthread_t
  let state: UnsafeMutableRawPointer
  let stateLength: Int
  /// A load exit whose value has not been supplied (set 2) yet.
  var loadPending = false
  var loadSupplied = false
  var loadIsPort = false
  var loadWidth = 0
  init(fd: Int32, machine: Machine, state: UnsafeMutableRawPointer, stateLength: Int) {
    self.fd = fd
    self.machine = machine
    self.state = state
    self.stateLength = stateLength
    owner = pthread_self()
  }
  deinit {
    munmap(state, stateLength)
    close(fd)
  }
}

private enum Object {
  case memory(Memory)
  case machine(Machine)
  case cpu(Cpu)
}

/// The signal that takes a vCPU thread out of the guest. Its handler does
/// nothing: delivery alone ends `KVM_RUN`.
private let kickSignal = SIGUSR1

public final class KvmCallGate: TvmmCallGate, @unchecked Sendable {
  private let kvm: Int32
  private let runStateLength: Int
  private var lock = pthread_mutex_t()
  private var objects: [UInt64: Object] = [:]
  private var nextHandle: UInt64 = 1

  /// Nil when this host has no usable KVM.
  public init?() {
    let fd = open("/dev/kvm", O_RDWR | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    let size = KVM.call(fd, KVM.getVcpuMmapSize)
    guard KVM.call(fd, KVM.getApiVersion) == 12, size > 0 else {
      Glibc.close(fd)
      return nil
    }
    kvm = fd
    runStateLength = Int(size)
    pthread_mutex_init(&lock, nil)
    var action = sigaction()
    action.__sigaction_handler.sa_handler = { _ in }
    sigaction(kickSignal, &action, nil)
  }

  deinit {
    objects.removeAll()
    Glibc.close(kvm)
    pthread_mutex_destroy(&lock)
  }

  private func locked<T>(_ body: () -> T) -> T {
    pthread_mutex_lock(&lock)
    defer { pthread_mutex_unlock(&lock) }
    return body()
  }

  private func insert(_ object: Object) -> UInt64 {
    let handle = nextHandle
    nextHandle += 1
    objects[handle] = object
    return handle
  }

  // MARK: Memory objects and handles (the embedder's side)

  /// A new anonymous, zero-filled memory object of `length` bytes: guest
  /// RAM (§24.2). Nil when the host cannot provide it.
  public func createMemory(length: UInt64) -> UInt64? {
    guard length != 0, length % page == 0, length <= UInt64(Int.max) else { return nil }
    let base = mmap(
      nil, Int(length), PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1,
      0)
    guard let base, base != MAP_FAILED else { return nil }
    return locked { insert(.memory(Memory(base: base, length: length))) }
  }

  /// The memory object's bytes in this process, valid until it is closed.
  public func bytes(ofMemory handle: UInt64) -> UnsafeMutableRawBufferPointer? {
    locked {
      guard case .memory(let memory)? = objects[handle] else { return nil }
      return UnsafeMutableRawBufferPointer(start: memory.base, count: Int(memory.length))
    }
  }

  /// Close a handle. A machine's vCPUs must have left `run` and be closed
  /// first; a mapped memory object lives until its mappings are gone.
  @discardableResult
  public func close(handle: UInt64) -> Bool {
    locked {
      guard let object = objects[handle] else { return false }
      if case .machine(let machine) = object, !machine.cpus.isEmpty { return false }
      if case .cpu(let cpu) = object {
        cpu.machine.cpus = cpu.machine.cpus.filter { $0.value !== cpu }
      }
      objects[handle] = nil
      return true
    }
  }

  // MARK: The system-call entry

  public func enter(number: UInt64, registers r: CallRegisters) -> CallResult {
    switch number {
    case TarwinCall.virtualMachineCreate: return createMachine(r)
    case TarwinCall.virtualMachineMap: return locked { map(r) }
    case TarwinCall.virtualMachineUnmap: return locked { unmap(r) }
    case TarwinCall.virtualMachineDirtyLog: return locked { dirtyLog(r) }
    case TarwinCall.virtualMachineInjectInterrupt: return inject(r)
    case TarwinCall.virtualMachineAssignDevice:
      // The host has no DeviceSlot objects to assign.
      return locked { machine(r.a0).map { _ in fail(Status.unsupported) } ?? bad(r.a0) }
    case TarwinCall.virtualCpuCreate: return locked { createCpu(r) }
    case TarwinCall.virtualCpuGetRegisters: return registers(r, write: false)
    case TarwinCall.virtualCpuSetRegisters: return registers(r, write: true)
    case TarwinCall.virtualCpuRun: return run(r)
    case TarwinCall.virtualCpuRequestExit: return requestExit(r)
    default: return fail(Status.unsupported)
    }
  }

  private func bad(_ handle: UInt64) -> CallResult {
    fail(objects[handle] == nil ? Status.invalidHandle : Status.wrongType)
  }
  private func machine(_ handle: UInt64) -> Machine? {
    if case .machine(let machine)? = objects[handle] { return machine }
    return nil
  }
  private func cpu(_ handle: UInt64) -> Cpu? {
    if case .cpu(let cpu)? = objects[handle] { return cpu }
    return nil
  }

  private func createMachine(_ r: CallRegisters) -> CallResult {
    // x64 with its local APIC; neither optional mode exists here (§23.6).
    guard r.a0 >= 1, r.a0 <= 3, r.a1 == r.a0, r.a2 != 0, r.a2 <= 63, r.a4 >> 2 == 0 else {
      return fail(Status.invalidArgument)
    }
    guard r.a0 == 2, r.a4 == 0 else { return fail(Status.unsupported) }
    let fd = KVM.call(kvm, KVM.createVM)
    guard fd >= 0 else { return fail(errno == ENOMEM ? Status.outOfMemory : Status.limit) }
    // Local APIC in the kernel and nothing else. The task-state and
    // identity-map pages Intel hosts need go just below the APIC.
    var capability = [UInt64](repeating: 0, count: 13)
    capability[0] = UInt64(KVM.capSplitIrqchip)
    var identityMap: UInt64 = 0xfeff_c000
    let ok = capability.withUnsafeMutableBytes {
      KVM.call(fd, KVM.enableCap, $0.baseAddress!) == 0
    }
    guard ok, KVM.call(fd, KVM.setIdentityMapAddress, &identityMap) == 0,
      KVM.call(fd, KVM.setTssAddress, 0xfeff_d000) == 0
    else {
      Glibc.close(fd)
      return fail(Status.unsupported)
    }
    return locked { done(insert(.machine(Machine(fd: fd)))) }
  }

  private func register(_ machine: Machine, _ slot: Slot, remove: Bool = false) -> Bool {
    var region = [UInt64](repeating: 0, count: 4)
    let flags = slot.flags | (machine.logging ? KVM.memLogDirtyPages : 0)
    region[0] = UInt64(slot.id) | UInt64(flags) << 32
    region[1] = slot.guest
    region[2] = remove ? 0 : slot.length
    region[3] = UInt64(UInt(bitPattern: slot.host))
    return region.withUnsafeMutableBytes {
      KVM.call(machine.fd, KVM.setUserMemoryRegion, $0.baseAddress!) == 0
    }
  }

  private func map(_ r: CallRegisters) -> CallResult {
    guard let machine = machine(r.a0) else { return bad(r.a0) }
    guard case .memory(let memory)? = objects[r.a1] else { return bad(r.a1) }
    let (offset, length, guest, permissions) = (r.a2, r.a3, r.a4, r.a5)
    guard length != 0, offset % page == 0, length % page == 0, guest % page == 0,
      offset <= memory.length, length <= memory.length - offset, length <= UInt64.max - guest,
      permissions != 0, permissions >> 3 == 0
    else { return fail(Status.invalidArgument) }
    // KVM has no write-only or execute-only guest mapping.
    guard permissions & 1 != 0 else { return fail(Status.unsupported) }
    for slot in machine.slots where guest < slot.guest + slot.length && slot.guest < guest + length {
      return fail(Status.badState)
    }
    var made: [Slot] = []
    var at = guest
    while at < guest + length {
      let end = min(guest + length, (at / slotSpan + 1) * slotSpan)
      let id = machine.freeSlotIds.popLast() ?? {
        machine.nextSlotId += 1
        return machine.nextSlotId - 1
      }()
      let slot = Slot(
        id: id, guest: at, length: end - at, host: memory.base + Int(offset + at - guest),
        flags: permissions & 2 == 0 ? KVM.memReadOnly : 0, memory: memory)
      guard register(machine, slot) else {
        machine.freeSlotIds.append(id)
        for slot in made {
          _ = register(machine, slot, remove: true)
          machine.freeSlotIds.append(slot.id)
        }
        return fail(errno == ENOMEM ? Status.outOfMemory : Status.limit)
      }
      made.append(slot)
      at = end
    }
    machine.slots += made
    return done()
  }

  private func unmap(_ r: CallRegisters) -> CallResult {
    guard let machine = machine(r.a0) else { return bad(r.a0) }
    let (guest, length) = (r.a1, r.a2)
    guard length != 0, guest % page == 0, length % page == 0, length <= UInt64.max - guest else {
      return fail(Status.invalidArgument)
    }
    // KVM removes whole registrations: the range must cover exactly the
    // pieces of earlier maps.
    let inside = machine.slots.filter { $0.guest >= guest && $0.guest + $0.length <= guest + length }
    let touched = machine.slots.filter { $0.guest < guest + length && guest < $0.guest + $0.length }
    guard inside.count == touched.count, inside.reduce(0, { $0 + $1.length }) == length else {
      return fail(inside.count == touched.count ? Status.badState : Status.unsupported)
    }
    for slot in inside {
      guard register(machine, slot, remove: true) else { return fail(Status.badState) }
      machine.slots.removeAll { $0 === slot }
      machine.freeSlotIds.append(slot.id)
    }
    return done()
  }

  private func dirtyLog(_ r: CallRegisters) -> CallResult {
    guard let machine = machine(r.a0) else { return bad(r.a0) }
    let (guest, length, user, count) = (r.a1, r.a2, r.a3, r.a4)
    guard length != 0, guest % page == 0, length % page == 0, length <= UInt64.max - guest,
      count == (length / page + 63) / 64, count <= 64,
      let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(user))
    else { return fail(Status.invalidArgument) }
    // Validate the whole range before any dirty state is consumed.
    var covered: UInt64 = 0
    let slots = machine.slots.filter { $0.guest < guest + length && guest < $0.guest + $0.length }
    for slot in slots {
      covered += min(guest + length, slot.guest + slot.length) - max(guest, slot.guest)
    }
    guard covered == length else { return fail(Status.invalidArgument) }
    if !machine.logging {
      // Writes are tracked from the first read on; until then nothing is
      // known, which a first read reports as every page dirty.
      machine.logging = true
      for slot in machine.slots {
        guard register(machine, slot) else { return fail(Status.badState) }
        for index in slot.dirty.indices { slot.dirty[index] = .max }
      }
    }
    for slot in slots {
      var fresh = [UInt64](repeating: 0, count: slot.dirty.count)
      let ok = fresh.withUnsafeMutableBytes { bitmap -> Bool in
        var request: [UInt64] = [UInt64(slot.id), UInt64(UInt(bitPattern: bitmap.baseAddress))]
        return request.withUnsafeMutableBytes {
          KVM.call(machine.fd, KVM.getDirtyLog, $0.baseAddress!) == 0
        }
      }
      guard ok else { return fail(Status.badState) }
      for index in fresh.indices { slot.dirty[index] |= fresh[index] }
    }
    for index in 0..<Int(count) { words[index] = 0 }
    for slot in slots {
      let first = max(guest, slot.guest)
      let last = min(guest + length, slot.guest + slot.length)
      var address = first
      while address < last {
        let inSlot = Int((address - slot.guest) / page)
        if slot.dirty[inSlot / 64] >> (inSlot % 64) & 1 != 0 {
          slot.dirty[inSlot / 64] &= ~(1 << (inSlot % 64))
          let out = Int((address - guest) / page)
          words[out / 64] |= 1 << (out % 64)
        }
        address += page
      }
    }
    return done()
  }

  private func inject(_ r: CallRegisters) -> CallResult {
    let target: Machine? = locked { machine(r.a0) }
    guard let target else { return locked { bad(r.a0) } }
    // Kind 1 is an x64 message: address, data, requester. The local APIC
    // has no lines.
    guard r.a1 == 1 else {
      return fail(r.a1 == 0 && r.a3 == 0 && r.a4 == 0 ? Status.unsupported : Status.invalidArgument)
    }
    guard r.a2 >> 32 == 0, r.a2 >> 20 == 0xfee, r.a3 >> 32 == 0 else {
      return fail(Status.invalidArgument)
    }
    var message = [UInt32](repeating: 0, count: 8)
    message[0] = UInt32(r.a2)
    message[2] = UInt32(r.a3)
    let result = message.withUnsafeMutableBytes {
      KVM.call(target.fd, KVM.signalMsi, $0.baseAddress!)
    }
    return result >= 0 ? done() : fail(Status.invalidArgument)
  }

  private func createCpu(_ r: CallRegisters) -> CallResult {
    guard let machine = machine(r.a0) else { return bad(r.a0) }
    guard r.a1 < 512 else { return fail(Status.limit) }
    guard machine.cpus[r.a1] == nil else { return fail(Status.badState) }
    let fd = KVM.call(machine.fd, KVM.createVcpu, UInt(r.a1))
    guard fd >= 0 else { return fail(errno == ENOMEM ? Status.outOfMemory : Status.limit) }
    let state = mmap(nil, runStateLength, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
    guard let state, state != MAP_FAILED, identify(cpu: fd, index: UInt32(r.a1)) else {
      Glibc.close(fd)
      return fail(Status.outOfMemory)
    }
    // An exit request reaches a vCPU blocked in the kernel as a signal to
    // its owner, so the owner must take that signal whatever mask its
    // thread was started with (worker-pool threads block most signals).
    var kick = sigset_t()
    sigemptyset(&kick)
    sigaddset(&kick, kickSignal)
    pthread_sigmask(SIG_UNBLOCK, &kick, nil)
    let cpu = Cpu(fd: fd, machine: machine, state: state, stateLength: runStateLength)
    machine.cpus[r.a1] = cpu
    return done(insert(.cpu(cpu)))
  }

  /// Give the vCPU the host's processor identification, with its own APIC
  /// identifier and the in-kernel APIC's features.
  private func identify(cpu fd: Int32, index: UInt32) -> Bool {
    let capacity = 256
    var table = [UInt32](repeating: 0, count: 2 + capacity * 10)
    table[0] = UInt32(capacity)
    return table.withUnsafeMutableBytes { bytes -> Bool in
      guard KVM.call(kvm, KVM.getSupportedCpuid, bytes.baseAddress!) == 0 else { return false }
      let words = bytes.bindMemory(to: UInt32.self)
      for entry in 0..<Int(words[0]) {
        let at = 2 + entry * 10
        switch words[at] {
        case 1:
          words[at + 4] = words[at + 4] & 0x00ff_ffff | index << 24
          words[at + 5] |= 1 << 21 | 1 << 24 | 1 << 31  // x2APIC, TSC deadline, hypervisor
        case 0xb, 0x1f: words[at + 6] = index
        default: break
        }
      }
      return KVM.call(fd, KVM.setCpuid2, bytes.baseAddress!) == 0
    }
  }

  /// The vCPU, when the calling thread is the one that created it.
  private enum Owned {
    case success(Cpu)
    case failure(CallResult)
  }
  private func owned(_ handle: UInt64) -> Owned {
    locked {
      guard let cpu = cpu(handle) else { return .failure(bad(handle)) }
      guard pthread_equal(cpu.owner, pthread_self()) != 0 else {
        return .failure(fail(Status.badState))
      }
      return .success(cpu)
    }
  }

  /// Integer bank position (ModRM order) to `kvm_regs` position.
  private static let bank = [0, 2, 3, 1, 6, 7, 4, 5, 8, 9, 10, 11, 12, 13, 14, 15]

  private func registers(_ r: CallRegisters, write: Bool) -> CallResult {
    let cpu: Cpu
    switch owned(r.a0) {
    case .failure(let result): return result
    case .success(let found): cpu = found
    }
    let expected: UInt64
    switch r.a1 {
    case 0: expected = 16
    case 1: expected = 2
    case 2: expected = 1
    case 3: expected = 24
    default: return fail(Status.unsupported)
    }
    guard r.a3 == expected, let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(r.a2))
    else { return fail(Status.invalidArgument) }

    if r.a1 == 2 {
      if !write {
        words[0] = 0
        return done()
      }
      guard cpu.loadPending else { return fail(Status.badState) }
      // KVM applies the value when the vCPU is next entered.
      var value = words[0]
      let target =
        cpu.loadIsPort
        ? cpu.state + Int(cpu.state.load(fromByteOffset: 40, as: UInt64.self)) : cpu.state + 40
      withUnsafeBytes(of: &value) {
        target.copyMemory(from: $0.baseAddress!, byteCount: cpu.loadWidth)
      }
      cpu.loadSupplied = true
      return done()
    }

    if r.a1 == 3 { return system(cpu, words, write: write) }

    var regs = [UInt64](repeating: 0, count: 18)
    let got = regs.withUnsafeMutableBytes { KVM.call(cpu.fd, KVM.getRegs, $0.baseAddress!) == 0 }
    guard got else { return fail(Status.badState) }
    if !write {
      if r.a1 == 0 {
        for index in 0..<16 { words[index] = regs[Self.bank[index]] }
      } else {
        words[0] = regs[16]
        words[1] = regs[17]
      }
      return done()
    }
    if r.a1 == 0 {
      for index in 0..<16 { regs[Self.bank[index]] = words[index] }
    } else {
      // Bit 1 set, no reserved bit, no virtual-8086 mode (HV-021).
      let flags = words[1]
      guard flags & 2 != 0, flags & 0xffff_ffff_ffc0_802a == 2, flags & (1 << 17) == 0 else {
        return fail(Status.invalidArgument)
      }
      regs[16] = words[0]
      regs[17] = flags
      // Writing the program state abandons a pending completion.
      cpu.loadPending = false
      cpu.loadSupplied = false
    }
    let set = regs.withUnsafeMutableBytes { KVM.call(cpu.fd, KVM.setRegs, $0.baseAddress!) == 0 }
    return set ? done() : fail(Status.invalidArgument)
  }

  /// Register set 3 (HV-022) against `kvm_sregs`.
  private func system(_ cpu: Cpu, _ words: UnsafeMutablePointer<UInt64>, write: Bool) -> CallResult
  {
    let state = UnsafeMutableRawPointer.allocate(byteCount: 312, alignment: 8)
    defer { state.deallocate() }
    guard KVM.call(cpu.fd, KVM.getSregs, state) == 0 else { return fail(Status.badState) }
    // CR0, CR3, CR4, EFER at their `kvm_sregs` offsets.
    let control = [224, 240, 248, 264]
    if !write {
      for index in 0..<4 { words[index] = state.load(fromByteOffset: control[index], as: UInt64.self) }
      for table in 0..<2 {
        words[4 + table * 2] = state.load(fromByteOffset: 192 + table * 16, as: UInt64.self)
        words[5 + table * 2] = UInt64(
          state.load(fromByteOffset: 200 + table * 16, as: UInt16.self))
      }
      for segment in 0..<8 {
        let at = segment * 24
        func flag(_ offset: Int, _ bit: UInt64) -> UInt64 {
          UInt64(state.load(fromByteOffset: at + offset, as: UInt8.self) & 1) << bit
        }
        var attributes = UInt64(state.load(fromByteOffset: at + 14, as: UInt8.self) & 15)
        attributes |= flag(18, 4) | UInt64(state.load(fromByteOffset: at + 16, as: UInt8.self) & 3) << 5
        attributes |= flag(15, 7) | flag(21, 8) | flag(19, 9) | flag(17, 10) | flag(20, 11)
        if state.load(fromByteOffset: at + 22, as: UInt8.self) != 0 { attributes = 0 }
        words[8 + segment * 2] =
          UInt64(state.load(fromByteOffset: at + 12, as: UInt16.self)) | attributes << 16
          | UInt64(state.load(fromByteOffset: at + 8, as: UInt32.self)) << 32
        words[9 + segment * 2] = state.load(fromByteOffset: at, as: UInt64.self)
      }
      return done()
    }
    // The bits Tarwin's kernel owns are refused here too; the rest of the
    // entry checks are KVM's, which refuses the call the same way.
    guard words[3] & (1 << 12) == 0, words[2] & (1 << 13 | 1 << 14) == 0,
      words[5] <= 0xffff, words[7] <= 0xffff
    else { return fail(Status.invalidArgument) }
    for index in 0..<4 {
      state.storeBytes(of: words[index], toByteOffset: control[index], as: UInt64.self)
    }
    for table in 0..<2 {
      state.storeBytes(of: words[4 + table * 2], toByteOffset: 192 + table * 16, as: UInt64.self)
      state.storeBytes(
        of: UInt16(words[5 + table * 2]), toByteOffset: 200 + table * 16, as: UInt16.self)
    }
    for segment in 0..<8 {
      let at = segment * 24
      let word = words[8 + segment * 2]
      let attributes = word >> 16 & 0xffff
      guard attributes >> 12 == 0 else { return fail(Status.invalidArgument) }
      func bit(_ index: UInt64) -> UInt8 { UInt8(attributes >> index & 1) }
      state.storeBytes(of: words[9 + segment * 2], toByteOffset: at, as: UInt64.self)
      state.storeBytes(of: UInt32(word >> 32), toByteOffset: at + 8, as: UInt32.self)
      state.storeBytes(of: UInt16(word & 0xffff), toByteOffset: at + 12, as: UInt16.self)
      let fields: [(Int, UInt8)] = [
        (14, UInt8(attributes & 15)), (15, bit(7)), (16, UInt8(attributes >> 5 & 3)),
        (17, bit(10)), (18, bit(4)), (19, bit(9)), (20, bit(11)), (21, bit(8)),
        (22, bit(7) ^ 1), (23, 0),
      ]
      for (offset, value) in fields {
        state.storeBytes(of: value, toByteOffset: at + offset, as: UInt8.self)
      }
    }
    return KVM.call(cpu.fd, KVM.setSregs, state) == 0 ? done() : fail(Status.invalidArgument)
  }

  private func run(_ r: CallRegisters) -> CallResult {
    let cpu: Cpu
    switch owned(r.a0) {
    case .failure(let result): return result
    case .success(let found): cpu = found
    }
    guard let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(r.a1)) else {
      return fail(Status.invalidArgument)
    }
    guard !cpu.loadPending || cpu.loadSupplied else { return fail(Status.badState) }
    cpu.loadPending = false
    cpu.loadSupplied = false

    var record = [UInt64](repeating: 0, count: TvmmExitWire.wordCount)
    while true {
      // Not retried over EINTR: a signal is how `requestExit` gets here.
      let result = ioctl(cpu.fd, KVM.run)
      if result == -1 {
        guard errno == EINTR || errno == EAGAIN else { return fail(Status.badState) }
        // A request latched in the run state is consumed by this exit; a
        // signal that was not a request is not an exit.
        guard cpu.state.load(fromByteOffset: 1, as: UInt8.self) != 0 else { continue }
        cpu.state.storeBytes(of: 0, toByteOffset: 1, as: UInt8.self)
        record[0] = 10
        break
      }
      switch cpu.state.load(fromByteOffset: 8, as: UInt32.self) {
      case KVM.Exit.mmio:
        let width = cpu.state.load(fromByteOffset: 48, as: UInt32.self)
        let write = cpu.state.load(fromByteOffset: 52, as: UInt8.self) != 0
        record[0] = 1
        record[1] = cpu.state.load(fromByteOffset: 32, as: UInt64.self)
        record[2] = UInt64(width)
        record[3] = write ? 1 : 0
        if write {
          var data: UInt64 = 0
          withUnsafeMutableBytes(of: &data) {
            $0.baseAddress!.copyMemory(from: cpu.state + 40, byteCount: Int(min(width, 8)))
          }
          record[4] = data
        } else {
          cpu.loadPending = true
          cpu.loadIsPort = false
          cpu.loadWidth = Int(min(width, 8))
        }
      case KVM.Exit.io:
        let input = cpu.state.load(fromByteOffset: 32, as: UInt8.self) == 0
        let width = Int(cpu.state.load(fromByteOffset: 33, as: UInt8.self))
        let count = UInt64(cpu.state.load(fromByteOffset: 36, as: UInt32.self))
        // The generic words repeat the port, width and direction.
        record[0] = 2
        record[6] = UInt64(cpu.state.load(fromByteOffset: 34, as: UInt16.self))
        record[1] = record[6]
        record[2] = UInt64(width)
        record[3] = input ? 0 : 1
        record[8] = count
        // KVM buffers string I/O itself and reports only the repetition.
        let string = count != 1
        record[7] = UInt64(width) | (input ? 1 << 8 : 0) | (string ? 1 << 9 | 1 << 10 : 0)
        if input {
          cpu.loadPending = !string
          cpu.loadIsPort = true
          cpu.loadWidth = width
        } else if !string {
          var data: UInt64 = 0
          let source = cpu.state + Int(cpu.state.load(fromByteOffset: 40, as: UInt64.self))
          withUnsafeMutableBytes(of: &data) {
            $0.baseAddress!.copyMemory(from: source, byteCount: width)
          }
          record[10] = data
          record[4] = data
        }
      case KVM.Exit.hlt: record[0] = 5
      case KVM.Exit.shutdown: record[0] = 8
      case KVM.Exit.intr: continue
      case KVM.Exit.systemEvent:
        // 1 is shutdown, 2 reset; anything else ends the machine as a reset.
        record[0] = cpu.state.load(fromByteOffset: 32, as: UInt32.self) == 1 ? 8 : 9
      default:
        return fail(Status.badState)
      }
      break
    }
    for index in record.indices { words[index] = record[index] }
    return done()
  }

  private func requestExit(_ r: CallRegisters) -> CallResult {
    let target: Cpu? = locked { cpu(r.a0) }
    guard let target else { return locked { bad(r.a0) } }
    // Latched: the vCPU returns at once if it is in the guest or blocked in
    // the kernel, or as soon as it is next entered.
    target.state.storeBytes(of: 1, toByteOffset: 1, as: UInt8.self)
    pthread_kill(target.owner, kickSignal)
    return done()
  }
}
#endif
