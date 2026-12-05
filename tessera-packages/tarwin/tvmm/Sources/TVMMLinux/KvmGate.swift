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
  static let busy: UInt64 = 22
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
  let features: TvmmX64Features
  init(fd: Int32, features: TvmmX64Features) {
    self.fd = fd
    self.features = features
  }
  deinit { close(fd) }
}

private final class Cpu {
  enum RunAdmission {
    case admitted, running, closed
  }

  let fd: Int32
  let machine: Machine
  let owner: pthread_t
  let state: UnsafeMutableRawPointer
  let stateLength: Int
  private var lifetimeLock = pthread_mutex_t()
  private var inRun = false
  private var closed = false
  /// A load exit whose value has not been supplied (set 2) yet.
  var loadPending = false
  var loadSupplied = false
  var loadIsPort = false
  var loadWidth = 0
  /// For a port input, the byte in KVM's packed I/O buffer the completion
  /// writes. Nil means the buffer base; string iterations advance it.
  var loadByteOffset: Int?
  /// The state of a string I/O instruction KVM reports once but tvmm's
  /// device lane services one element at a time.
  var stringIOActive = false
  var stringIOInput = false
  var stringIOPort: UInt16 = 0
  var stringIOWidth = 0
  var stringIOCount = 0
  var stringIOIndex = 0
  var stringIODataOffset = 0
  /// The last exit was an instruction KVM completes at the next entry.
  var owed = false
  init(fd: Int32, machine: Machine, state: UnsafeMutableRawPointer, stateLength: Int) {
    self.fd = fd
    self.machine = machine
    self.state = state
    self.stateLength = stateLength
    owner = pthread_self()
    pthread_mutex_init(&lifetimeLock, nil)
  }

  /// Admit one execution of this vCPU, or report whether the admission was
  /// refused because one is already executing or the handle was closed.
  /// `run` and `close` can meet on different threads even though only the
  /// owner may execute the vCPU; the object reference `owned` returns keeps
  /// the memory alive, but a successful close must still be exact ownership:
  /// once it succeeds the machine's owner may close the machine and drop its
  /// device state, so the vCPU must already be out of the kernel.
  func admitRun() -> RunAdmission {
    pthread_mutex_lock(&lifetimeLock)
    defer { pthread_mutex_unlock(&lifetimeLock) }
    if closed { return .closed }
    if inRun { return .running }
    inRun = true
    return .admitted
  }

  func endRun() {
    pthread_mutex_lock(&lifetimeLock)
    inRun = false
    pthread_mutex_unlock(&lifetimeLock)
  }

  /// Close the vCPU while no execution owns it. Once closed, a stale handle
  /// or an execution whose lookup raced the close cannot enter it later.
  func closeWhenIdle() -> Bool {
    pthread_mutex_lock(&lifetimeLock)
    defer { pthread_mutex_unlock(&lifetimeLock) }
    guard !inRun else { return false }
    closed = true
    return true
  }

  deinit {
    pthread_mutex_destroy(&lifetimeLock)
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
/// nothing: delivery alone ends `KVM_RUN`. A real-time signal, so that the
/// two user signals are the operator's (`tvmm run` adds a processor on one
/// and takes a snapshot on the other).
private let kickSignal = __libc_current_sigrtmin() + 3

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

  /// Give the host back the storage of a range of the memory object: the
  /// pages leave this process and every guest mapping of them, and are
  /// zero-filled anew when next touched.
  public func discard(memory handle: UInt64, offset: UInt64, length: UInt64) -> Bool {
    locked {
      guard case .memory(let memory)? = objects[handle], length != 0, offset % page == 0,
        length % page == 0, offset <= memory.length, length <= memory.length - offset
      else { return false }
      return madvise(memory.base + Int(offset), Int(length), MADV_DONTNEED) == 0
    }
  }

  /// A memory object's range is the host's own mapping, which a file's
  /// pages can take the place of: KVM follows the change through the
  /// host's mapping, in every guest registration over the range.
  public var showsFiles: Bool { true }

  /// Whether the hosting kernel's clocksource is the invariant x86 counter.
  /// Only then can KVM pair kvmclock, realtime and the host counter at one
  /// instant, the input the gate needs for a truthful guest-counter
  /// cross-timestamp. This is Linux's clocksource interface, not a
  /// machine-local configuration path.
  public var offersCounterClockSamples: Bool {
    let fd = open("/sys/devices/system/clocksource/clocksource0/current_clocksource", O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return false }
    defer { Glibc.close(fd) }
    var bytes = [UInt8](repeating: 0, count: 16)
    let count = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
    guard count >= 4 else { return false }
    return bytes[0] == UInt8(ascii: "t") && bytes[1] == UInt8(ascii: "s")
      && bytes[2] == UInt8(ascii: "c") && bytes[3] == UInt8(ascii: "\n")
  }

  /// KVM's simultaneous kvmclock/realtime sample for the machine clock.
  /// Ordinary clock reads and alarms need no guest-counter translation.
  public func machineClockSample(machine handle: UInt64) -> TvmmHostTimeSample? {
    let machineFD: Int32? = locked {
      guard case .machine(let machine)? = objects[handle] else { return nil }
      return machine.fd
    }
    // Even without the stable-cross-sample flag this is CLOCK_MONOTONIC
    // plus the machine's kvmclock offset: a valid monotonic physical clock.
    // Only the counter pair itself needs the exact simultaneous form.
    guard let machineFD, let data = clockData(machineFD: machineFD) else { return nil }
    return TvmmHostTimeSample(realtime: data.realtime, monotonic: data.clock)
  }

  /// KVM's simultaneous kvmclock/realtime/host-TSC sample, with the host
  /// counter translated to the guest counter the first vCPU reads. KVM does
  /// not expose that translation at one instant: the vCPU's TSC MSR is read
  /// inside a host-TSC bracket and half the bracket is backed out, bounding
  /// the estimation error to half of the small ioctl window. This is a
  /// truthful approximate cross-timestamp in the virtio sense; using the
  /// host TSC itself would be wrong by the guest's whole TSC offset.
  public func counterClockSample(machine handle: UInt64) -> TvmmHostClockSample? {
    let found: (machine: Machine, cpu: Cpu)? = locked {
      guard case .machine(let machine)? = objects[handle], let cpu = machine.cpus[0] else {
        return nil
      }
      return (machine, cpu)
    }
    guard let found,
      let first = clockData(machineFD: found.machine.fd), first.stable, let firstCounter = first.hostCounter
    else { return nil }
    var counter = [UInt64](repeating: 0, count: 1)
    guard msrs(found.cpu, [0x10], &counter, write: false),
      let second = clockData(machineFD: found.machine.fd), second.stable,
      let secondCounter = second.hostCounter
    else { return nil }
    // The MSR sample is somewhere between the two host-counter samples. A
    // midpoint is the minimum-maximum-error estimate, and wrapping cycle
    // arithmetic preserves the counter's own modular domain.
    let estimate = counter[0] &- ((secondCounter &- firstCounter) / 2)
    // The time half belongs at the midpoint of the same bracket. Realtime is
    // the first simultaneous member because it is not a monotonic ruler from
    // which an intermediate adjustment can be interpolated.
    let monotonic = first.clock &+ ((second.clock &- first.clock) / 2)
    return TvmmHostClockSample(
      realtime: first.realtime, monotonic: monotonic, counterCycles: estimate)
  }

  public func show(
    file descriptor: Int32, fileOffset: UInt64, writable: Bool, inMemory handle: UInt64,
    offset: UInt64, length: UInt64
  ) -> Bool {
    locked {
      guard case .memory(let memory)? = objects[handle], length != 0, offset % page == 0,
        length % page == 0, fileOffset % page == 0, offset <= memory.length,
        length <= memory.length - offset, fileOffset <= UInt64(Int64.max),
        length <= UInt64(Int64.max) - fileOffset
      else { return false }
      // A range the guest may not write through is a private one: what
      // it writes there all the same stays its own and never reaches the
      // file, and the run goes on.
      let placed = mmap(
        memory.base + Int(offset), Int(length), PROT_READ | PROT_WRITE,
        MAP_FIXED | MAP_NORESERVE | (writable ? MAP_SHARED : MAP_PRIVATE), descriptor,
        off_t(fileOffset))
      return placed != nil && placed != MAP_FAILED
    }
  }

  public func showNothing(inMemory handle: UInt64, offset: UInt64, length: UInt64) -> Bool {
    locked {
      guard case .memory(let memory)? = objects[handle], length != 0, offset % page == 0,
        length % page == 0, offset <= memory.length, length <= memory.length - offset
      else { return false }
      let placed = mmap(
        memory.base + Int(offset), Int(length), PROT_READ | PROT_WRITE,
        MAP_FIXED | MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0)
      return placed != nil && placed != MAP_FAILED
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
        guard cpu.closeWhenIdle() else { return false }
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
    // The feature word names groups this host has, or the machine is not
    // made (HV-030).
    guard let features = TvmmX64Features(word: r.a3) else { return fail(Status.invalidArgument) }
    guard TvmmX64Features(rawValue: hostCpuFeatures).contains(features) else {
      return fail(Status.unsupported)
    }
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
    return locked { done(insert(.machine(Machine(fd: fd, features: features)))) }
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
    guard let state, state != MAP_FAILED,
      identify(cpu: fd, index: UInt32(r.a1), features: machine.features),
      publish(cpu: fd)
    else {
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

  /// Make a vCPU reachable by the other vCPUs' interprocessor messages.
  /// KVM builds the table it routes them by before the vCPU being created
  /// is one of the machine's, and builds it again only when a local APIC's
  /// identity or mode changes: a guest that set its processors' APIC modes
  /// before this vCPU existed (one added to a running machine, VM-063)
  /// would send its INIT and startup message nowhere. Writing the local
  /// APIC's own state back makes KVM build the table with it in.
  private func publish(cpu fd: Int32) -> Bool {
    guard var page = structure(fd, KVM.getLapic, 1024) else { return false }
    return page.withUnsafeMutableBytes { KVM.call(fd, KVM.setLapic, $0.baseAddress!) == 0 }
  }

  /// The host's processor identification as KVM gives it to guests: ten
  /// words an entry after a two-word header, the entry's leaf, subleaf and
  /// flags first and its four registers from the fourth word.
  private func supportedCpuid() -> [UInt32]? {
    let capacity = 256
    var table = [UInt32](repeating: 0, count: 2 + capacity * 10)
    table[0] = UInt32(capacity)
    let ok = table.withUnsafeMutableBytes {
      KVM.call(kvm, KVM.getSupportedCpuid, $0.baseAddress!) == 0
    }
    return ok ? table : nil
  }

  /// One vCPU for each processor the host has online.
  public var hostCpuCount: Int { max(1, Int(sysconf(Int32(_SC_NPROCESSORS_ONLN)))) }

  /// The feature groups KVM presents on every processor of this host.
  public var hostCpuFeatures: UInt64 {
    guard let table = supportedCpuid() else { return 0 }
    return TvmmX64Features.host { leaf, subleaf in
      for entry in 0..<Int(table[0]) {
        let at = 2 + entry * 10
        // An entry without the subleaf flag answers every subleaf.
        if table[at] == leaf, table[at + 1] == subleaf || table[at + 2] & 1 == 0 {
          return TvmmCpuidWords(table[at + 3], table[at + 4], table[at + 5], table[at + 6])
        }
      }
      return .zero
    }.rawValue
  }

  /// Give the vCPU the host's processor identification less the feature
  /// groups its machine was created without, with its own APIC identifier
  /// and the in-kernel APIC's features.
  private func identify(cpu fd: Int32, index: UInt32, features: TvmmX64Features) -> Bool {
    guard var table = supportedCpuid() else { return false }
    let count = Int(table[0])
    // The extended state the guest keeps, and the size of an area that
    // holds every component of it.
    let withheldState = UInt32(truncatingIfNeeded: features.withheldExtendedState)
    var area: UInt32 = 576
    for entry in 0..<count {
      let at = 2 + entry * 10
      let subleaf = table[at + 1]
      guard table[at] == 0xd, subleaf >= 2, subleaf < 32 else { continue }
      if withheldState >> subleaf & 1 != 0 {
        for word in 3...6 { table[at + word] = 0 }
      } else if table[at + 5] & 1 == 0 {
        area = max(area, table[at + 4] + table[at + 3])
      }
    }
    return table.withUnsafeMutableBytes { bytes -> Bool in
      let words = bytes.bindMemory(to: UInt32.self)
      for entry in 0..<count {
        let at = 2 + entry * 10
        let withheld = features.withheld(leaf: words[at], subleaf: words[at + 1])
        words[at + 3] &= ~withheld.eax
        words[at + 4] &= ~withheld.ebx
        words[at + 5] &= ~withheld.ecx
        words[at + 6] &= ~withheld.edx
        switch words[at] {
        case 0xd where words[at + 1] == 0:
          if words[at + 3] & withheldState != 0 {
            words[at + 3] &= ~withheldState
            words[at + 5] = area
          }
        case 1:
          words[at + 4] = words[at + 4] & 0x00ff_ffff | index << 24
          words[at + 5] |= 1 << 21 | 1 << 24 | 1 << 31  // x2APIC, TSC deadline, hypervisor
        case 0xb, 0x1f: words[at + 6] = index
        case 0x4000_0001:
          // Of KVM's paravirtual features, those the Tarwin contract has:
          // the clock, its stability and steal time. The others keep
          // state in MSRs no register set carries.
          words[at + 3] &= 1 << 3 | 1 << 5 | 1 << 24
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
    case 4: expected = 24
    case 5: expected = 36
    case 6: expected = 512
    default: return fail(Status.unsupported)
    }
    guard r.a3 == expected, let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(r.a2))
    else { return fail(Status.invalidArgument) }
    if r.a1 >= 4 {
      // A settled vCPU only (HV-028).
      guard !cpu.owed, !cpu.loadPending else { return fail(Status.busy) }
      let ok: Bool
      switch (r.a1, write) {
      case (4, false): ok = getExtended(cpu, words)
      case (4, true): ok = setExtended(cpu, words)
      case (5, false): ok = getApic(cpu, words)
      case (5, true): ok = setApic(cpu, words)
      case (6, false): ok = KVM.call(cpu.fd, KVM.getXsave, UnsafeMutableRawPointer(words)) == 0
      default: ok = KVM.call(cpu.fd, KVM.setXsave, UnsafeMutableRawPointer(words)) == 0
      }
      return ok ? done() : fail(write ? Status.invalidArgument : Status.badState)
    }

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
        ? cpu.state
          + (cpu.loadByteOffset ?? Int(cpu.state.load(fromByteOffset: 40, as: UInt64.self)))
        : cpu.state + 40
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
      // Writing the program state abandons a pending completion, including
      // the scalar elements of a string instruction KVM has not re-entered.
      cpu.loadPending = false
      cpu.loadSupplied = false
      cpu.loadByteOffset = nil
      cpu.stringIOActive = false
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

  // MARK: Register sets 4 and 5 (HV-028)

  /// The MSRs of set 4, in word order, then the time-stamp counter and
  /// KVM's clock and steal-time enable registers.
  private static let extendedMsrs: [(word: Int, msr: UInt32)] = [
    (0, 0x174), (1, 0x175), (2, 0x176), (3, 0xc000_0081), (4, 0xc000_0082), (5, 0xc000_0083),
    (6, 0xc000_0084), (7, 0xc000_0102), (8, 0x277), (9, 0xc000_0103), (18, 0x10),
    (21, 0x4b56_4d01), (22, 0x4b56_4d03),
  ]

  /// Read or write MSRs: `values` in and out, false unless KVM took all.
  private func msrs(_ cpu: Cpu, _ list: [UInt32], _ values: inout [UInt64], write: Bool) -> Bool {
    var block = [UInt64](repeating: 0, count: 1 + list.count * 2)
    block[0] = UInt64(list.count)
    for (index, msr) in list.enumerated() {
      block[1 + index * 2] = UInt64(msr)
      block[2 + index * 2] = values[index]
    }
    let taken = block.withUnsafeMutableBytes {
      KVM.call(cpu.fd, write ? KVM.setMsrs : KVM.getMsrs, $0.baseAddress!)
    }
    guard taken == Int32(list.count) else { return false }
    for index in list.indices { values[index] = block[2 + index * 2] }
    return true
  }

  /// A fixed-size KVM structure read into, or written from, zeroed bytes.
  private func structure(
    _ fd: Int32, _ request: UInt, _ size: Int, _ body: (UnsafeMutableRawPointer) -> Void = { _ in }
  ) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: size)
    let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
      body(raw.baseAddress!)
      return KVM.call(fd, request, raw.baseAddress!) == 0
    }
    return ok ? bytes : nil
  }

  /// One KVM clock-data read. Realtime and the host counter are present only
  /// when their flags say they belong to the same instant as `clock`.
  private func clockData(
    machineFD: Int32
  ) -> (clock: UInt64, realtime: UInt64?, hostCounter: UInt64?, stable: Bool)? {
    guard let bytes = structure(machineFD, KVM.getClock, 48) else { return nil }
    func word(_ at: Int) -> UInt64 {
      bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt64.self) }
    }
    let flags = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self) }
    // KVM_CLOCK_TSC_STABLE, KVM_CLOCK_REALTIME and KVM_CLOCK_HOST_TSC.
    return (
      word(0), flags & 4 != 0 ? word(16) : nil, flags & 8 != 0 ? word(24) : nil,
      flags & 2 != 0)
  }

  /// The guest's counter frequency in hertz.
  private func counterHertz(_ cpu: Cpu) -> UInt64? {
    let khz = KVM.call(cpu.fd, KVM.getTscKhz)
    return khz > 0 ? UInt64(khz) * 1000 : nil
  }

  private func getExtended(_ cpu: Cpu, _ words: UnsafeMutablePointer<UInt64>) -> Bool {
    var values = [UInt64](repeating: 0, count: Self.extendedMsrs.count)
    guard msrs(cpu, Self.extendedMsrs.map(\.msr), &values, write: false),
      let xcrs = structure(cpu.fd, KVM.getXcrs, 392),
      let sregs = structure(cpu.fd, KVM.getSregs, 312),
      let debug = structure(cpu.fd, KVM.getDebugRegs, 128),
      let events = structure(cpu.fd, KVM.getVcpuEvents, 64),
      let mp = structure(cpu.fd, KVM.getMpState, 4),
      let clock = structure(cpu.machine.fd, KVM.getClock, 48),
      let hertz = counterHertz(cpu)
    else { return false }
    func word(_ bytes: [UInt8], _ at: Int) -> UInt64 {
      bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt64.self) }
    }
    for index in 0..<24 { words[index] = 0 }
    for (index, entry) in Self.extendedMsrs.enumerated() { words[entry.word] = values[index] }
    words[10] = 1
    let count = Int(word(xcrs, 0) & 0xffff_ffff)
    for index in 0..<min(count, 16) where word(xcrs, 8 + index * 16) & 0xffff_ffff == 0 {
      words[10] = word(xcrs, 16 + index * 16)
    }
    words[11] = word(sregs, 232)
    for index in 0..<6 { words[12 + index] = word(debug, index * 8) }
    var activity: UInt64 = 0
    switch mp[0] {
    case 3: activity |= 1  // halted
    case 1, 2: activity |= 2  // waiting for startup
    default: break
    }
    if events[11] & 2 != 0 { activity |= 4 }  // STI
    if events[11] & 1 != 0 { activity |= 8 }  // MOV SS
    if events[14] != 0 { activity |= 16 }
    words[19] = activity
    // What KVM was about to deliver: an exception, an external interrupt
    // or an NMI. A software interrupt is not held: KVM re-executes it.
    if events[0] != 0 || events[3] != 0 {
      let code = UInt64(word(events, 0) >> 32)
      words[20] =
        1 << 31 | 3 << 8 | UInt64(events[1]) | (events[2] != 0 ? 1 << 11 | code << 32 : 0)
    } else if events[8] != 0, events[10] == 0 {
      words[20] = 1 << 31 | UInt64(events[9])
    } else if events[12] != 0 {
      words[20] = 1 << 31 | 2 << 8 | 2
    }
    // The counter value at which the machine's clock read zero.
    let elapsed = word(clock, 0).multipliedFullWidth(by: hertz)
    let cycles = (1_000_000_000 as UInt64).dividingFullWidth(
      (elapsed.high % 1_000_000_000, elapsed.low)
    ).quotient
    words[23] = words[18] &- cycles
    return true
  }

  private func setExtended(_ cpu: Cpu, _ words: UnsafeMutablePointer<UInt64>) -> Bool {
    let activity = words[19]
    let event = words[20]
    guard activity >> 5 == 0, activity & 3 != 3, let hertz = counterHertz(cpu) else { return false }
    var values = Self.extendedMsrs.map { words[$0.word] }
    guard msrs(cpu, Self.extendedMsrs.map(\.msr), &values, write: true) else { return false }
    var ok =
      structure(cpu.fd, KVM.setXcrs, 392) {
        $0.storeBytes(of: 1, as: UInt32.self)
        $0.storeBytes(of: words[10], toByteOffset: 16, as: UInt64.self)
      } != nil
    // CR2 is the one field of `kvm_sregs` that set 3 does not carry.
    if ok, var sregs = structure(cpu.fd, KVM.getSregs, 312) {
      sregs.withUnsafeMutableBytes { $0.storeBytes(of: words[11], toByteOffset: 232, as: UInt64.self) }
      ok = sregs.withUnsafeMutableBytes { KVM.call(cpu.fd, KVM.setSregs, $0.baseAddress!) == 0 }
    } else {
      ok = false
    }
    ok =
      ok
      && structure(cpu.fd, KVM.setDebugRegs, 128) {
        for index in 0..<6 { $0.storeBytes(of: words[12 + index], toByteOffset: index * 8, as: UInt64.self) }
      } != nil
    // A CPU waiting for startup is one KVM has not initialized.
    let mp: UInt32 = activity & 2 != 0 ? 1 : activity & 1 != 0 ? 3 : 0
    ok = ok && structure(cpu.fd, KVM.setMpState, 4) { $0.storeBytes(of: mp, as: UInt32.self) } != nil
    // The pending count of NMIs is set 5's; it is kept across this write.
    guard ok, var events = structure(cpu.fd, KVM.getVcpuEvents, 64) else { return false }
    let pendingNmi = events[13]
    for index in 0..<16 { events[index] = 0 }
    if event >> 31 & 1 != 0 {
      let vector = UInt8(event & 0xff)
      switch event >> 8 & 7 {
      case 3:
        events[0] = 1
        events[1] = vector
        events[2] = event >> 11 & 1 != 0 ? 1 : 0
        for index in 0..<4 { events[4 + index] = UInt8(truncatingIfNeeded: event >> UInt64(32 + 8 * index)) }
      case 0:
        events[8] = 1
        events[9] = vector
      case 2: events[12] = 1
      default: return false  // a software event: KVM takes none from outside
      }
    }
    events[11] = (activity & 4 != 0 ? 2 : 0) | (activity & 8 != 0 ? 1 : 0)
    events[13] = pendingNmi
    events[14] = activity & 16 != 0 ? 1 : 0
    events[20] = 1 | 4  // the NMI count and the interrupt shadow are valid
    events[21] = 0
    events[22] = 0
    events[23] = 0
    guard events.withUnsafeMutableBytes({ KVM.call(cpu.fd, KVM.setVcpuEvents, $0.baseAddress!) == 0 })
    else { return false }
    // The machine's clock, from the counter and the origin.
    let cycles = (words[18] &- words[23]).multipliedFullWidth(by: 1_000_000_000)
    guard cycles.high < hertz else { return false }
    let nanoseconds = hertz.dividingFullWidth(cycles).quotient
    return structure(cpu.machine.fd, KVM.setClock, 48) {
      $0.storeBytes(of: nanoseconds, as: UInt64.self)
    } != nil
  }

  /// Set 5 word to its register's offset in the xAPIC page.
  private static let apicRegisters: [(word: Int, offset: Int)] = [
    (1, 0x80), (2, 0xd0), (3, 0xe0), (4, 0xf0), (5, 0x280), (8, 0x320), (9, 0x2f0), (10, 0x330),
    (11, 0x340), (12, 0x350), (13, 0x360), (14, 0x370), (15, 0x3e0), (16, 0x380), (17, 0x390),
  ]

  private func getApic(_ cpu: Cpu, _ words: UnsafeMutablePointer<UInt64>) -> Bool {
    var values: [UInt64] = [0, 0]
    guard msrs(cpu, [0x1b, 0x6e0], &values, write: false),
      let page = structure(cpu.fd, KVM.getLapic, 1024),
      let events = structure(cpu.fd, KVM.getVcpuEvents, 64)
    else { return false }
    func register(_ offset: Int) -> UInt64 {
      UInt64(page.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
    }
    for index in 0..<36 { words[index] = 0 }
    words[0] = values[0]
    for entry in Self.apicRegisters { words[entry.word] = register(entry.offset) }
    words[7] = register(0x300) | register(0x310) << 32
    words[18] = values[1]
    words[19] = events[13] != 0 ? 1 : 0
    // IRR, ISR and TMR: eight registers each, two to a word.
    for (first, base) in [(20, 0x200), (24, 0x100), (28, 0x180)] {
      for index in 0..<4 {
        words[first + index] =
          register(base + index * 0x20) | register(base + index * 0x20 + 0x10) << 32
      }
    }
    return true
  }

  private func setApic(_ cpu: Cpu, _ words: UnsafeMutablePointer<UInt64>) -> Bool {
    guard words[19] <= 1, (32..<36).allSatisfy({ words[$0] == 0 }),
      Self.apicRegisters.allSatisfy({ words[$0.word] >> 32 == 0 })
    else { return false }
    // The mode first: it decides how KVM reads the page.
    var base = [words[0]]
    guard msrs(cpu, [0x1b], &base, write: true),
      var page = structure(cpu.fd, KVM.getLapic, 1024)
    else { return false }
    page.withUnsafeMutableBytes { raw in
      func store(_ offset: Int, _ value: UInt64) {
        raw.storeBytes(of: UInt32(truncatingIfNeeded: value), toByteOffset: offset, as: UInt32.self)
      }
      for entry in Self.apicRegisters { store(entry.offset, words[entry.word]) }
      store(0x300, words[7])
      store(0x310, words[7] >> 32)
      for (first, base) in [(20, 0x200), (24, 0x100), (28, 0x180)] {
        for index in 0..<4 {
          store(base + index * 0x20, words[first + index])
          store(base + index * 0x20 + 0x10, words[first + index] >> 32)
        }
      }
    }
    guard page.withUnsafeMutableBytes({ KVM.call(cpu.fd, KVM.setLapic, $0.baseAddress!) == 0 })
    else { return false }
    // The deadline after the timer's mode, which decides whether it arms.
    var deadline = [words[18]]
    guard msrs(cpu, [0x6e0], &deadline, write: true),
      var events = structure(cpu.fd, KVM.getVcpuEvents, 64)
    else { return false }
    events[13] = UInt8(words[19])
    events[20] = 1 | 4
    for index in 21..<24 { events[index] = 0 }
    return events.withUnsafeMutableBytes { KVM.call(cpu.fd, KVM.setVcpuEvents, $0.baseAddress!) == 0 }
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
    switch cpu.admitRun() {
    case .admitted: break
    case .running: return fail(Status.busy)
    case .closed: return fail(Status.badState)
    }
    defer { cpu.endRun() }
    cpu.loadPending = false
    cpu.loadSupplied = false
    cpu.loadByteOffset = nil

    var record = [UInt64](repeating: 0, count: TvmmExitWire.wordCount)
    if cpu.stringIOActive {
      cpu.stringIOIndex += 1
      if cpu.stringIOIndex < cpu.stringIOCount {
        // KVM reports a repeated string instruction once with the elements
        // packed in its run buffer. The tvmm device lane is scalar: expose
        // one iteration now, keep KVM's own memory and register update
        // pending, and re-enter the guest only after the last completion.
        cpu.owed = true
        record[0] = 2
        record[6] = UInt64(cpu.stringIOPort)
        record[1] = record[6]
        record[2] = UInt64(cpu.stringIOWidth)
        record[3] = cpu.stringIOInput ? 0 : 1
        record[7] = UInt64(cpu.stringIOWidth) | (cpu.stringIOInput ? 1 << 8 : 0)
        record[8] = 1
        let elementOffset = cpu.stringIODataOffset + cpu.stringIOIndex * cpu.stringIOWidth
        if cpu.stringIOInput {
          cpu.loadPending = true
          cpu.loadIsPort = true
          cpu.loadWidth = cpu.stringIOWidth
          cpu.loadByteOffset = elementOffset
        } else {
          var data: UInt64 = 0
          withUnsafeMutableBytes(of: &data) {
            $0.baseAddress!.copyMemory(from: cpu.state + elementOffset, byteCount: cpu.stringIOWidth)
          }
          record[10] = data
          record[4] = data
        }
        for index in record.indices { words[index] = record[index] }
        return done()
      }
      cpu.stringIOActive = false
    }
    // Whatever the last exit was owed, this entry completes first, even
    // one that an exit request ends before any guest code runs.
    cpu.owed = false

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
        cpu.owed = true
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
        let port = cpu.state.load(fromByteOffset: 34, as: UInt16.self)
        let dataOffsetWord = cpu.state.load(fromByteOffset: 40, as: UInt64.self)
        let packedBytes = UInt64(width) * count
        guard width == 1 || width == 2 || width == 4,
          count != 0,
          dataOffsetWord <= UInt64(cpu.stateLength),
          packedBytes <= UInt64(cpu.stateLength) - dataOffsetWord
        else { return fail(Status.badState) }
        let dataOffset = Int(dataOffsetWord)
        // KVM buffers string I/O itself and reports only the repetition.
        // The report to tvmm is scalar; KVM keeps ownership of the memory
        // iteration while the device lane services every element in turn.
        let split = count != 1
        if split {
          cpu.stringIOActive = true
          cpu.stringIOInput = input
          cpu.stringIOPort = port
          cpu.stringIOWidth = width
          cpu.stringIOCount = Int(count)
          cpu.stringIOIndex = 0
          cpu.stringIODataOffset = dataOffset
        }
        // The generic words repeat the port, width and direction.
        cpu.owed = true
        record[0] = 2
        record[6] = UInt64(port)
        record[1] = record[6]
        record[2] = UInt64(width)
        record[3] = input ? 0 : 1
        record[7] = UInt64(width) | (input ? 1 << 8 : 0)
        record[8] = 1
        if input {
          cpu.loadPending = true
          cpu.loadIsPort = true
          cpu.loadWidth = width
          cpu.loadByteOffset = dataOffset
        } else {
          var data: UInt64 = 0
          let source = cpu.state + dataOffset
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
