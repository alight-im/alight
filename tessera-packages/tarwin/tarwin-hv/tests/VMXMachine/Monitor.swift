import TarwinSyscall

// The VMX machine monitor: Tarwin's Intel vCPU run path (`VMXGuestCpu`,
// decision HV-025) on a real VMX processor, answering the §23.3 calls of a
// VMM that runs outside this image. The image is the whole "kernel" of a
// QEMU/KVM machine whose RAM is a file the VMM maps too: the calls arrive
// through a mailbox in that memory, in the train's word layout (HV-015),
// and guest RAM is a range of the same file.
//
// It is a test composition, not the kernel: one processor, one machine, no
// object layer (handles are small integers, memory objects are ranges the
// VMM names by physical address), no dirty logging, no device assignment.
// What it runs unchanged is everything between a call and the guest: the
// stage-two tables, the vCPU run admission, the run path, the local APICs.

@_silgen_name("cpu_rdmsr") func rdmsr(_ index: UInt32) -> UInt64
@_silgen_name("cpu_wrmsr") func wrmsr(_ index: UInt32, _ value: UInt64)
@_silgen_name("cpu_cr") func cr(_ index: UInt32) -> UInt64
@_silgen_name("cpu_set_cr") func setCr(_ index: UInt32, _ value: UInt64)
@_silgen_name("cpu_dr") func dr(_ index: UInt32) -> UInt64
@_silgen_name("cpu_set_dr") func setDr(_ index: UInt32, _ value: UInt64)
@_silgen_name("cpu_xsetbv") func xsetbv(_ value: UInt64)
@_silgen_name("cpu_xsave") func xsave(_ area: UnsafeMutableRawPointer, _ mask: UInt64)
@_silgen_name("cpu_xrstor") func xrstor(_ area: UnsafeMutableRawPointer, _ mask: UInt64)
@_silgen_name("cpu_cpuid")
func cpuidWords(_ leaf: UInt32, _ subleaf: UInt32, _ out: UnsafeMutablePointer<UInt32>)
@_silgen_name("cpu_rdtsc") func rdtsc() -> UInt64
@_silgen_name("cpu_out8") func out8(_ port: UInt32, _ value: UInt32)
@_silgen_name("cpu_in8") func in8(_ port: UInt32) -> UInt32
@_silgen_name("cpu_pause") func pause()
@_silgen_name("cpu_reschedule") func reschedule()
@_silgen_name("cpu_take_interrupts") func takeInterrupts()
@_silgen_name("cpu_exit") func leave(_ code: UInt32) -> Never
@_silgen_name("vmx_command") func vmxCommand(_ op: UInt32, _ physical: UInt64) -> UInt32
@_silgen_name("vmx_write") func vmwrite(_ field: UInt64, _ value: UInt64) -> UInt32
@_silgen_name("vmx_read") func vmread(_ field: UInt64) -> UInt64
@_silgen_name("vmx_invept") func invept(_ pointer: UInt64) -> UInt32
@_silgen_name("tarwin_x64_vmx_run")
func vmxRun(
  _ spills: UnsafeMutablePointer<UInt64>, _ rax: UnsafeMutablePointer<UInt64>, _ launched: UInt64,
  _ speculation: UInt64
) -> UInt64

func cpuid(_ leaf: UInt32, _ subleaf: UInt32 = 0) -> X64CpuidResult {
  var words: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
  withUnsafeMutablePointer(to: &words) {
    cpuidWords(leaf, subleaf, UnsafeMutableRawPointer($0).assumingMemoryBound(to: UInt32.self))
  }
  return X64CpuidResult(words.0, words.1, words.2, words.3)
}

// MARK: The serial line

func log(_ text: StaticString) {
  text.withUTF8Buffer {
    for byte in $0 {
      while in8(0x3fd) & 0x20 == 0 {}
      out8(0x3f8, UInt32(byte))
    }
  }
}
func log(_ text: StaticString, _ value: UInt64) {
  log(text)
  var shift: UInt64 = 60
  while true {
    let digit = UInt32(value >> shift & 15)
    while in8(0x3fd) & 0x20 == 0 {}
    out8(0x3f8, digit < 10 ? 48 + digit : 87 + digit)
    if shift == 0 { break }
    shift -= 4
  }
  log("\n")
}

@_cdecl("monitor_trap")
public func monitorTrap(_ vector: UInt64, _ frame: UnsafePointer<UInt64>, _ address: UInt64) {
  log("monitor trap vector ", vector)
  for index in 0..<4 { log("  frame ", frame[index]) }
  log("  cr2 ", address)
}

// MARK: The mailbox

enum Mailbox {
  /// Physical address of the mailbox, and of the first byte the VMM may
  /// hand out as guest memory.
  static let base: UInt = 64 << 20
  static let poolBase: UInt64 = 128 << 20
  static let ready: UInt64 = 0x5441_5257_494e_0001
  static let slotCount = 64
  static let slotWords = 128
  static let payloadWords = 64
  // Header words.
  static let stateWord = 0, stopWord = 1, tscHzWord = 2, poolEndWord = 3
  // Slot words.
  static let number = 1, arguments = 2, status = 8, first = 9, thread = 10
  static let extra = 11, payload = 16
  // Slot states.
  static let free: UInt64 = 0, posted: UInt64 = 1, done: UInt64 = 2, accepted: UInt64 = 3

  static var words: UnsafeMutablePointer<UInt64> { UnsafeMutablePointer(bitPattern: base)! }
  static func slot(_ index: Int) -> UnsafeMutablePointer<UInt64> {
    words + 64 + index * slotWords
  }
}

/// A store the other side must see exactly here in the program's order.
@inline(never) func publish(_ word: UnsafeMutablePointer<UInt64>, _ value: UInt64) {
  word.pointee = value
}
@inline(never) func observe(_ word: UnsafePointer<UInt64>) -> UInt64 { word.pointee }

enum Status {
  static let invalidArgument: UInt64 = 1, invalidHandle: UInt64 = 2, wrongType: UInt64 = 3
  static let unsupported: UInt64 = 10, busy: UInt64 = 22, badState: UInt64 = 23
  static let outOfMemory: UInt64 = 30, limit: UInt64 = 32
}

// MARK: The processor

struct Extent {
  var guest: UInt64
  var length: UInt64
  var physical: UInt64
  var writable: Bool
}

struct Processor: VMXProcessor {
  var extents: [Extent] = []
  var loadedXcr0: UInt64
  var failedField: UInt32?

  mutating func read(_ field: UInt32) -> UInt64 { vmread(UInt64(field)) }
  mutating func write(_ field: UInt32, _ value: UInt64) {
    if vmwrite(UInt64(field), value) == 0, failedField == nil { failedField = field }
  }
  mutating func enter(
    launched: Bool, registers: UnsafeMutablePointer<UInt64>, state: inout VMXVolatileState
  ) -> Bool {
    if let field = failedField {
      log("monitor: VMWRITE refused for field ", UInt64(field))
      return false
    }
    if state.xcr0 != loadedXcr0 {
      xsetbv(state.xcr0)
      loadedXcr0 = state.xcr0
    }
    setCr(2, state.cr2)
    let result = vmxRun(registers + 1, registers, launched ? 1 : 0, 0)
    state.cr2 = cr(2)
    if result != 0 { log("monitor: VM entry failed, instruction error ", vmread(0x4400)) }
    return result == 0
  }
  func cpuid(_ leaf: UInt32, _ subleaf: UInt32) -> X64CpuidResult {
    var words: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
    withUnsafeMutablePointer(to: &words) {
      cpuidWords(leaf, subleaf, UnsafeMutableRawPointer($0).assumingMemoryBound(to: UInt32.self))
    }
    return X64CpuidResult(words.0, words.1, words.2, words.3)
  }
  func timestamp() -> UInt64 { rdtsc() }

  func translate(_ physical: UInt64, _ length: UInt64, write: Bool) -> UnsafeMutableRawPointer? {
    for extent in extents
    where physical >= extent.guest && length <= extent.length
      && physical - extent.guest <= extent.length - length
    {
      guard extent.writable || !write else { return nil }
      return UnsafeMutableRawPointer(bitPattern: UInt(extent.physical + physical - extent.guest))
    }
    return nil
  }
  func readGuest(physical: UInt64, width: Int) -> UInt64? {
    guard width >= 1, width <= 8, let bytes = translate(physical, UInt64(width), write: false)
    else { return nil }
    var value: UInt64 = 0
    for index in 0..<width {
      value |= UInt64(bytes.load(fromByteOffset: index, as: UInt8.self)) << UInt64(8 * index)
    }
    return value
  }
  func guestRecord(physical: UInt64, length: Int) -> UnsafeMutableRawPointer? {
    translate(physical, UInt64(length), write: true)
  }
  func isDevice(physical: UInt64, width: UInt64) -> Bool {
    translate(physical, width, write: false) == nil
  }
  mutating func resolve(violation physical: UInt64, write: Bool) -> Bool { false }
}

// MARK: The machine

/// What one vCPU owns besides its `VMXGuestCpu`.
struct CpuSlot {
  var cpu: VMXGuestCpu
  var state: VirtualCpuState
  let registers: UnsafeMutablePointer<UInt64>
  let system: UnsafeMutablePointer<UInt64>
  let vmcs: UInt64
  let extended: UnsafeMutableRawPointer
  var debug: (UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0)
  /// The mailbox slot of the `run` call in progress, or -1.
  var call = -1
  /// That call has entered the guest (it is not waiting for an interrupt).
  var active = false
}

struct Effects {
  var items: (VMXGuestEffect?, VMXGuestEffect?, VMXGuestEffect?, VMXGuestEffect?) =
    (nil, nil, nil, nil)
  var count = 0
  /// The reschedule interrupt was raised, for this vCPU's sake.
  var raised = false
  var target = -1
  mutating func add(_ effect: VMXGuestEffect) {
    switch count {
    case 0: items.0 = effect
    case 1: items.1 = effect
    case 2: items.2 = effect
    case 3: items.3 = effect
    default: return
    }
    count += 1
  }
  func item(_ index: Int) -> VMXGuestEffect? {
    switch index {
    case 0: items.0
    case 1: items.1
    case 2: items.2
    default: items.3
    }
  }
}

func page(_ count: Int = 1) -> UnsafeMutableRawPointer? {
  var out: UnsafeMutableRawPointer?
  guard monitorAllocate(&out, 4096, 4096 * count) == 0, let out else { return nil }
  _ = monitorFill(out, 0, 4096 * count)
  return out
}

struct Monitor: ~Copyable {
  static let capacity = 16
  static let machineHandle: UInt64 = 1
  static let cpuHandleBase: UInt64 = 0x100

  let controls: VMXGuestControls
  let hostExtended: UInt64
  let tscHz: UInt64
  let poolEnd: UInt64
  /// TSC ticks one vCPU runs before the mailbox is looked at again.
  let slice: UInt64
  var tables: GuestRadixTables
  var processor: Processor
  var bus: X64ApicBus
  var cpus: [CpuSlot?]
  var machine = false
  var features: X64GuestFeatures = .all
  var clockOrigin: UInt64 = 0
  var wallClock: UInt64 = 0
  var loaded = -1
  var turn = 0
  /// The vCPU the last turn made work for: it runs next if it can.
  var preferred = -1

  var tablePointer: UInt64 { tables.rootPA | 0x1e }

  // MARK: Processor state of the vCPU that is loaded

  mutating func load(_ index: Int) {
    guard loaded != index else { return }
    if loaded >= 0, cpus[loaded] != nil {
      cpus[loaded]!.cpu.volatile.star = rdmsr(0xc000_0081)
      cpus[loaded]!.cpu.volatile.lstar = rdmsr(0xc000_0082)
      cpus[loaded]!.cpu.volatile.cstar = rdmsr(0xc000_0083)
      cpus[loaded]!.cpu.volatile.sfmask = rdmsr(0xc000_0084)
      cpus[loaded]!.cpu.volatile.kernelGsBase = rdmsr(0xc000_0102)
      if controls.rdtscp { cpus[loaded]!.cpu.volatile.tscAux = rdmsr(0xc000_0103) }
      cpus[loaded]!.debug = (dr(0), dr(1), dr(2), dr(3), dr(6))
      xsetbv(hostExtended)
      processor.loadedXcr0 = hostExtended
      xsave(cpus[loaded]!.extended, hostExtended)
    }
    loaded = index
    guard let slot = cpus[index] else { return }
    _ = vmxCommand(2, slot.vmcs)
    wrmsr(0xc000_0081, slot.cpu.volatile.star)
    wrmsr(0xc000_0082, slot.cpu.volatile.lstar)
    wrmsr(0xc000_0083, slot.cpu.volatile.cstar)
    wrmsr(0xc000_0084, slot.cpu.volatile.sfmask)
    wrmsr(0xc000_0102, slot.cpu.volatile.kernelGsBase)
    if controls.rdtscp { wrmsr(0xc000_0103, slot.cpu.volatile.tscAux) }
    setDr(0, slot.debug.0)
    setDr(1, slot.debug.1)
    setDr(2, slot.debug.2)
    setDr(3, slot.debug.3)
    setDr(6, slot.debug.4)
    if processor.loadedXcr0 != hostExtended {
      xsetbv(hostExtended)
      processor.loadedXcr0 = hostExtended
    }
    xrstor(slot.extended, hostExtended)
  }

  // MARK: Calls

  func complete(_ slot: Int, _ status: UInt64, _ first: UInt64 = 0) {
    let words = Mailbox.slot(slot)
    words[Mailbox.status] = status
    words[Mailbox.first] = first
    publish(words, Mailbox.done)
  }

  func completeRun(_ slot: Int, _ record: ExitRecord) {
    let words = UnsafeMutableBufferPointer(
      start: Mailbox.slot(slot) + Mailbox.payload, count: exitRecordWordCount)
    complete(slot, encodeExit(record, into: words) ? 0 : Status.badState)
  }

  func cpuIndex(_ handle: UInt64) -> Int? {
    guard handle >= Self.cpuHandleBase, handle < Self.cpuHandleBase + UInt64(Self.capacity),
      cpus[Int(handle - Self.cpuHandleBase)] != nil
    else { return nil }
    return Int(handle - Self.cpuHandleBase)
  }
  /// The status for a handle that is not the kind the call wants.
  func mismatch(_ handle: UInt64) -> UInt64 {
    (handle == Self.machineHandle && machine) || cpuIndex(handle) != nil
      ? Status.wrongType : Status.invalidHandle
  }

  mutating func dispatch(_ slot: Int) {
    let words = Mailbox.slot(slot)
    let a = words + Mailbox.arguments
    let number = words[Mailbox.number]
    switch number {
    case TarwinCall.virtualMachineCreate:
      guard a[0] >= 1, a[0] <= 3, a[1] == a[0], a[2] != 0, a[2] <= 63, a[4] >> 2 == 0 else {
        return complete(slot, Status.invalidArgument)
      }
      guard a[0] == 2, a[4] == 0 else { return complete(slot, Status.unsupported) }
      guard !machine else { return complete(slot, Status.limit) }
      // The feature word, against this processor's groups (HV-030).
      switch X64GuestFeatures.admit(word: a[3], host: .host { cpuid($0, $1) }) {
      case .success(let admitted): features = admitted
      case .failure(let error):
        return complete(slot, error == .invalid ? Status.invalidArgument : Status.unsupported)
      }
      machine = true
      clockOrigin = rdtsc()
      wallClock = words[Mailbox.extra]
      complete(slot, 0, Self.machineHandle)
    case TarwinCall.virtualMachineMap: map(slot)
    case TarwinCall.virtualMachineUnmap: unmap(slot)
    case TarwinCall.virtualMachineDirtyLog, TarwinCall.virtualMachineAssignDevice:
      complete(slot, a[0] == Self.machineHandle && machine ? Status.unsupported : mismatch(a[0]))
    case TarwinCall.virtualMachineInjectInterrupt:
      guard a[0] == Self.machineHandle, machine else { return complete(slot, mismatch(a[0])) }
      guard a[1] == 1 else {
        return complete(
          slot, a[1] == 0 && a[3] == 0 && a[4] == 0 ? Status.unsupported : Status.invalidArgument)
      }
      guard a[2] >> 32 == 0, a[2] >> 20 == 0xfee, a[3] >> 32 == 0,
        bus.deliver(address: a[2], data: a[3], effect: { _ in })
      else { return complete(slot, Status.invalidArgument) }
      complete(slot, 0)
    case TarwinCall.virtualCpuCreate: createCpu(slot)
    case TarwinCall.virtualCpuGetRegisters: registers(slot, write: false)
    case TarwinCall.virtualCpuSetRegisters: registers(slot, write: true)
    case TarwinCall.virtualCpuRun:
      guard let index = cpuIndex(a[0]) else { return complete(slot, mismatch(a[0])) }
      guard cpus[index]!.state.creator == words[Mailbox.thread] else {
        return complete(slot, Status.badState)
      }
      guard cpus[index]!.call < 0 else { return complete(slot, Status.busy) }
      cpus[index]!.call = slot
      publish(words, Mailbox.accepted)
      arm(index)
    case TarwinCall.virtualCpuRequestExit:
      guard let index = cpuIndex(a[0]) else { return complete(slot, mismatch(a[0])) }
      if case .kick = cpus[index]!.state.requestExitEffect() {
        // In `run` but not in the guest: this processor is here.
        _ = cpus[index]!.state.finish(.canceled)
        finishRun(index, canceledExit())
      } else {
        arm(index)
      }
      complete(slot, 0)
    default:
      complete(slot, Status.unsupported)
    }
  }

  mutating func map(_ slot: Int) {
    let words = Mailbox.slot(slot)
    let a = words + Mailbox.arguments
    guard a[0] == Self.machineHandle, machine else { return complete(slot, mismatch(a[0])) }
    // The VMM names the memory object by where it lies in this machine.
    let (object, objectLength) = (words[Mailbox.extra], words[Mailbox.extra + 1])
    let (offset, length, guest, permissions) = (a[2], a[3], a[4], a[5])
    guard length != 0, (offset | length | guest | object | objectLength) & 0xfff == 0,
      object >= Mailbox.poolBase, object <= poolEnd, objectLength <= poolEnd - object,
      offset <= objectLength, length <= objectLength - offset, length <= UInt64.max - guest,
      permissions != 0, permissions >> 3 == 0
    else { return complete(slot, Status.invalidArgument) }
    guard permissions & 1 != 0 else { return complete(slot, Status.unsupported) }
    for extent in processor.extents
    where guest < extent.guest + extent.length && extent.guest < guest + length {
      return complete(slot, Status.badState)
    }
    guard
      tables.install(
        ipa: guest, bytes: length, pinnedPA: object + offset, permissions: permissions)
    else { return complete(slot, Status.outOfMemory) }
    processor.extents.append(
      Extent(
        guest: guest, length: length, physical: object + offset, writable: permissions & 2 != 0))
    complete(slot, 0)
  }

  mutating func unmap(_ slot: Int) {
    let a = Mailbox.slot(slot) + Mailbox.arguments
    guard a[0] == Self.machineHandle, machine else { return complete(slot, mismatch(a[0])) }
    let (guest, length) = (a[1], a[2])
    guard length != 0, (guest | length) & 0xfff == 0, length <= UInt64.max - guest else {
      return complete(slot, Status.invalidArgument)
    }
    // Whole mappings only: the range covers exactly the maps inside it.
    var covered: UInt64 = 0
    for extent in processor.extents
    where guest < extent.guest + extent.length && extent.guest < guest + length {
      guard extent.guest >= guest, extent.guest + extent.length <= guest + length else {
        return complete(slot, Status.unsupported)
      }
      covered += extent.length
    }
    guard covered == length else { return complete(slot, Status.badState) }
    guard tables.detach(ipa: guest, bytes: length), invept(tablePointer) != 0 else {
      return complete(slot, Status.badState)
    }
    processor.extents.removeAll { $0.guest >= guest && $0.guest < guest + length }
    complete(slot, 0)
  }

  mutating func createCpu(_ slot: Int) {
    let words = Mailbox.slot(slot)
    let a = words + Mailbox.arguments
    guard a[0] == Self.machineHandle, machine else { return complete(slot, mismatch(a[0])) }
    guard a[1] < UInt64(Self.capacity) else { return complete(slot, Status.limit) }
    let index = Int(a[1])
    guard cpus[index] == nil else { return complete(slot, Status.badState) }
    guard let state = page(), let bitmap = page(), let vmcs = page(), let extended = page(4)
    else { return complete(slot, Status.outOfMemory) }
    // A fresh vCPU's XSAVE image is not indiscriminate zero: standard-form
    // XRSTOR still consumes MXCSR from the legacy region, whose reset value
    // masks every floating-point exception.
    X64VectorState.reset(
      into: UnsafeMutableRawBufferPointer(start: extended, count: X64VectorState.byteCount))
    let registers = state.assumingMemoryBound(to: UInt64.self)
    let system = registers + VMXGuestCpu.registerWords
    X64SystemRegisters.reset(into: UnsafeMutableBufferPointer(start: system, count: 24))
    var allowed: UInt64 = 0x7ff
    let leaf1 = cpuid(1), leaf7 = cpuid(7)
    if leaf1.ecx >> 26 & 1 != 0 { allowed |= 1 << 18 }
    if leaf7.ebx & 1 != 0 { allowed |= 1 << 16 }
    if leaf7.ebx >> 7 & 1 != 0 { allowed |= 1 << 20 }
    if leaf7.ebx >> 20 & 1 != 0 { allowed |= 1 << 21 }
    if leaf7.ecx >> 2 & 1 != 0 { allowed |= 1 << 11 }
    let configuration = VMXGuestConfiguration(
      index: index, cpuCount: Self.capacity,
      physicalBits: UInt8(min(cpuid(0x8000_0008).eax & 0xff, 48)), cr4Allowed: allowed,
      eptPointer: tablePointer, msrBitmap: UInt64(UInt(bitPattern: bitmap)), tscHz: tscHz,
      tscOffset: 0 &- clockOrigin, clockOrigin: clockOrigin, wallClock: wallClock,
      features: features)
    guard
      var cpu = VMXGuestCpu(
        controls: controls, configuration: configuration, apicIdentifier: UInt32(index),
        registers: registers, system: system, bitmap: bitmap)
    else { return complete(slot, Status.unsupported) }
    let physical = UInt64(UInt(bitPattern: vmcs))
    vmcs.storeBytes(of: controls.revision, as: UInt32.self)
    load(-1)
    guard vmxCommand(1, physical) != 0, vmxCommand(2, physical) != 0 else {
      return complete(slot, Status.badState)
    }
    hostState()
    cpu.install(&processor)
    cpus[index] = CpuSlot(
      cpu: cpu, state: VirtualCpuState(creator: words[Mailbox.thread]), registers: registers,
      system: system, vmcs: physical, extended: extended)
    // The processor still holds the state of the vCPU that ran last: its
    // VMCS is current again.
    if loaded >= 0, let current = cpus[loaded] { _ = vmxCommand(2, current.vmcs) }
    complete(slot, 0, Self.cpuHandleBase + UInt64(index))
  }

  /// The host-state fields of the current VMCS that the entry routine does
  /// not own.
  mutating func hostState() {
    let selectors: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (16, 8, 16, 16, 0, 0, 24)
    processor.write(0xc00, selectors.0)
    processor.write(0xc02, selectors.1)
    processor.write(0xc04, selectors.2)
    processor.write(0xc06, selectors.3)
    processor.write(0xc08, selectors.4)
    processor.write(0xc0a, selectors.5)
    processor.write(0xc0c, selectors.6)
    processor.write(0x6c00, cr(0))
    processor.write(0x6c02, cr(3))
    processor.write(0x6c04, cr(4))
    processor.write(0x6c06, 0)
    processor.write(0x6c08, 0)
    processor.write(0x6c0a, UInt64(cpuTable(1)))
    processor.write(0x6c0c, UInt64(cpuTable(0)))
    processor.write(0x6c0e, UInt64(cpuTable(2)))
    processor.write(0x6c10, 0)
    processor.write(0x6c12, 0)
    processor.write(0x4c00, 0)
    processor.write(0x2c02, rdmsr(0xc000_0080))
    processor.write(0x2c00, rdmsr(0x277))
  }

  /// Integer-bank position (ModRM order) to the vCPU's storage.
  static func bank(_ index: Int) -> Int {
    switch index {
    case 0: 0
    case 1: 2
    case 2: 3
    case 3: 1
    case 4: 15
    case 5: 6
    case 6: 4
    case 7: 5
    default: index - 1
    }
  }

  mutating func registers(_ slot: Int, write: Bool) {
    let words = Mailbox.slot(slot)
    let a = words + Mailbox.arguments
    let payload = words + Mailbox.payload
    guard let index = cpuIndex(a[0]) else { return complete(slot, mismatch(a[0])) }
    guard cpus[index]!.state.creator == words[Mailbox.thread] else {
      return complete(slot, Status.badState)
    }
    guard cpus[index]!.call < 0 else { return complete(slot, Status.busy) }
    let expected: UInt64
    switch a[1] {
    case 0: expected = 16
    case 1: expected = 2
    case 2: expected = 1
    case 3: expected = UInt64(X64SystemRegisters.wordCount)
    case 4: expected = UInt64(X64ExtendedRegisters.wordCount)
    case 5: expected = UInt64(X64ApicState.wordCount)
    default: return complete(slot, Status.unsupported)
    }
    guard a[3] == expected else { return complete(slot, Status.invalidArgument) }
    // Sets 4 and 5 are defined only when the stopped instruction has been
    // completed; before then the architectural context is not the state
    // after that instruction. The mailbox has no concurrent user pin to
    // validate, so this backing performs the same busy refusal here.
    if a[1] >= 4, cpus[index]!.cpu.completion.owed {
      return complete(slot, Status.busy)
    }
    switch (a[1], write) {
    case (0, false):
      for word in 0..<16 { payload[word] = cpus[index]!.registers[Self.bank(word)] }
    case (0, true):
      for word in 0..<16 { cpus[index]!.registers[Self.bank(word)] = payload[word] }
    case (1, false):
      payload[0] = cpus[index]!.cpu.pc
      payload[1] = cpus[index]!.cpu.flags
    case (1, true):
      let flags = payload[1]
      guard flags & 2 != 0, flags & 0xffff_ffff_ffc0_802a == 2, flags & (1 << 17) == 0 else {
        return complete(slot, Status.invalidArgument)
      }
      cpus[index]!.cpu.pc = payload[0]
      cpus[index]!.cpu.flags = flags
      // Writing the program state abandons a pending completion.
      cpus[index]!.cpu.completion.redirected()
    case (2, false):
      payload[0] = 0
    case (2, true):
      guard cpus[index]!.cpu.completion.supply(payload[0]) else {
        return complete(slot, Status.badState)
      }
    case (3, false):
      if cpus[index]!.cpu.systemStale {
        load(index)
        cpus[index]!.cpu.captureSystem(&processor)
      }
      for word in 0..<24 { payload[word] = cpus[index]!.system[word] }
    case (3, true):
      guard payload[3] & (1 << 12) == 0, payload[2] & (1 << 13 | 1 << 14) == 0,
        payload[5] <= 0xffff, payload[7] <= 0xffff
      else { return complete(slot, Status.invalidArgument) }
      for segment in 0..<8 where payload[8 + 2 * segment] >> 28 & 0xf != 0 {
        return complete(slot, Status.invalidArgument)
      }
      for word in 0..<24 { cpus[index]!.system[word] = payload[word] }
      cpus[index]!.cpu.systemDirty = true
    case (4, false):
      var captured = false
      withUnsafeTemporaryAllocation(of: UInt64.self, capacity: X64ExtendedRegisters.wordCount) {
        image in
        load(index)
        guard cpus[index]!.cpu.captureExtended(&processor, bus: bus, into: image) else { return }
        // DR0...DR3 and DR6 travel with this vCPU's thread context rather
        // than its VMCS. When it is the loaded vCPU their live processor
        // values are its state; otherwise the slot tuple is the state that
        // `load` saved when it was switched away.
        if loaded == index {
          cpus[index]!.debug = (dr(0), dr(1), dr(2), dr(3), dr(6))
        }
        let debug = cpus[index]!.debug
        image[X64ExtendedRegisters.dr0] = debug.0
        image[X64ExtendedRegisters.dr0 + 1] = debug.1
        image[X64ExtendedRegisters.dr0 + 2] = debug.2
        image[X64ExtendedRegisters.dr0 + 3] = debug.3
        image[X64ExtendedRegisters.dr6] = debug.4
        for word in 0..<X64ExtendedRegisters.wordCount { payload[word] = image[word] }
        captured = true
      }
      guard captured else { return complete(slot, Status.busy) }
    case (4, true):
      var accepted = false
      withUnsafeTemporaryAllocation(of: UInt64.self, capacity: X64ExtendedRegisters.wordCount) {
        image in
        for word in 0..<X64ExtendedRegisters.wordCount { image[word] = payload[word] }
        let words = UnsafeBufferPointer(image)
        guard cpus[index]!.cpu.validExtended(words, processor) else { return }
        load(index)
        cpus[index]!.cpu.loadExtended(&processor, bus: &bus, from: words)
        cpus[index]!.debug = (
          image[X64ExtendedRegisters.dr0], image[X64ExtendedRegisters.dr0 + 1],
          image[X64ExtendedRegisters.dr0 + 2], image[X64ExtendedRegisters.dr0 + 3],
          image[X64ExtendedRegisters.dr6])
        if loaded == index {
          setDr(0, cpus[index]!.debug.0)
          setDr(1, cpus[index]!.debug.1)
          setDr(2, cpus[index]!.debug.2)
          setDr(3, cpus[index]!.debug.3)
          setDr(6, cpus[index]!.debug.4)
        }
        accepted = true
      }
      guard accepted else { return complete(slot, Status.invalidArgument) }
    case (5, false):
      let state = bus.access(cpu: index) { $0.capture() }
      state.copy(into: UnsafeMutableBufferPointer(start: payload, count: X64ApicState.wordCount))
    case (5, true):
      guard
        let state = X64ApicState(UnsafeBufferPointer(start: payload, count: X64ApicState.wordCount)),
        bus.access(cpu: index, { $0.restore(state) })
      else { return complete(slot, Status.invalidArgument) }
    default:
      return complete(slot, Status.unsupported)
    }
    complete(slot, 0)
  }

  // MARK: Running

  /// Decide what the vCPU's pending `run` does now: nothing (it waits for
  /// startup or for an interrupt), return canceled, or enter the guest.
  mutating func arm(_ index: Int) {
    guard cpus[index]!.call >= 0, !cpus[index]!.active else { return }
    let waitsForStartup = bus.waitingForStartup[index]
    guard !waitsForStartup || cpus[index]!.state.exitRequested else { return }
    let pending =
      !waitsForStartup && cpus[index]!.cpu.interruptPending(now: rdtsc(), bus: &bus)
    switch cpus[index]!.state.begin(cpus[index]!.state.creator, interruptPending: pending) {
    case .enter: cpus[index]!.active = true
    case .cancel: finishRun(index, canceledExit())
    case .block: break
    case .deny, .busy: finishRun(index, nil)
    }
  }

  mutating func finishRun(_ index: Int, _ record: ExitRecord?) {
    let slot = cpus[index]!.call
    cpus[index]!.call = -1
    cpus[index]!.active = false
    guard slot >= 0 else { return }
    if let record { completeRun(slot, record) } else { complete(slot, Status.badState) }
  }

  mutating func runSlice(_ index: Int) {
    load(index)
    var effects = Effects()
    // This processor runs every vCPU, so a vCPU that makes work for another
    // gives up its turn: the reschedule interrupt ends it at the next entry,
    // the way a kick from another processor would.
    let outcome = cpus[index]!.cpu.run(&processor, bus: &bus, slice: slice) {
      effects.add($0)
      switch $0 {
      case .ipi(.interrupt(let cpu)), .ipi(.nmi(let cpu)), .kick(let cpu), .yield(let cpu):
        if cpu != index, !effects.raised {
          effects.raised = true
          effects.target = cpu
          reschedule()
        }
      default: break
      }
    }
    if effects.raised {
      // The exit may have come before the interrupt did; it is taken here.
      takeInterrupts()
      if effects.target >= 0, effects.target < Self.capacity { preferred = effects.target }
    }
    switch outcome {
    case .preempted: break
    case .exit(let record):
      // A request that raced with a real exit stays latched for the next
      // run: the exit's facts are not lost to it.
      let latched = cpus[index]!.state.exitRequested
      _ = cpus[index]!.state.finish(record.reason)
      if latched { _ = cpus[index]!.state.requestExit() }
      finishRun(index, record)
    case .incomplete:
      _ = cpus[index]!.state.finish(.canceled)
      finishRun(index, nil)
    case .failed:
      log("monitor: vCPU failed, exit reason ", vmread(0x4402))
      log("  qualification ", vmread(0x6400))
      log("  guest rip ", vmread(0x681e))
      _ = cpus[index]!.state.finish(.canceled)
      finishRun(index, nil)
    }
    for item in 0..<effects.count {
      switch effects.item(item) {
      case .ipi(.initialized(let cpu))? where cpus[cpu] != nil:
        cpus[cpu]!.cpu.initialize()
      case .ipi(.started(let cpu, let vector))? where cpus[cpu] != nil:
        cpus[cpu]!.cpu.start(vector: vector)
      case .kick(let cpu)? where cpu >= 0 && cpu < Self.capacity && cpus[cpu] != nil:
        cpus[cpu]!.cpu.kick()
      default: break
      }
    }
  }

  mutating func serve() -> UInt32 {
    let header = Mailbox.words
    header[Mailbox.tscHzWord] = tscHz
    header[Mailbox.poolEndWord] = poolEnd
    publish(header, Mailbox.ready)
    while observe(header + Mailbox.stopWord) == 0 {
      var worked = false
      for slot in 0..<Mailbox.slotCount where observe(Mailbox.slot(slot)) == Mailbox.posted {
        dispatch(slot)
        worked = true
      }
      var next = -1
      for step in 1...Self.capacity {
        let index = (turn + step) % Self.capacity
        guard cpus[index] != nil else { continue }
        arm(index)
        if next < 0, cpus[index]!.active, !bus.waitingForStartup[index] { next = index }
      }
      if preferred >= 0, cpus[preferred] != nil, cpus[preferred]!.active,
        !bus.waitingForStartup[preferred]
      {
        next = preferred
      }
      preferred = -1
      if next >= 0 {
        turn = next
        runSlice(next)
        worked = true
      }
      if !worked { pause() }
    }
    return 0x10
  }
}

/// The time-stamp counter's rate, against the interval timer's channel 2.
func calibrate() -> UInt64 {
  out8(0x61, in8(0x61) & ~2 | 1)
  out8(0x43, 0xb0)
  // 1193182 Hz: 11932 counts are 10 ms.
  out8(0x42, 11932 & 0xff)
  out8(0x42, 11932 >> 8)
  let start = rdtsc()
  while in8(0x61) & 0x20 == 0 {}
  return (rdtsc() - start) * 100
}

/// The rate stated by the hypervisor this machine runs under, when that is
/// KVM: its clock page scales the time-stamp counter to nanoseconds, so the
/// rate is exact however busy the host is.
func statedRate() -> UInt64? {
  let signature = cpuid(0x4000_0000)
  guard cpuid(1).ecx >> 31 & 1 != 0, signature.ebx == 0x4b4d_564b, signature.ecx == 0x564b_4d56,
    signature.edx == 0x4d, cpuid(0x4000_0001).eax >> 3 & 1 != 0, let clock = page()
  else { return nil }
  wrmsr(0x4b56_4d01, UInt64(UInt(bitPattern: clock)) | 1)
  let multiplier = UInt64(clock.load(fromByteOffset: 24, as: UInt32.self))
  let shift = Int(clock.load(fromByteOffset: 28, as: Int8.self))
  wrmsr(0x4b56_4d01, 0)
  guard multiplier != 0, shift > -32, shift < 32 else { return nil }
  // Nanoseconds are ((ticks << shift) * multiplier) >> 32.
  let scaled = (1_000_000_000 << 32) / multiplier
  return shift >= 0 ? scaled >> UInt64(shift) : scaled << UInt64(-shift)
}

/// The time-stamp counter's rate: stated, or else measured. Of several
/// measurements the lowest counts: time the host takes from this machine
/// only ever lengthens one.
func calibrated() -> UInt64 {
  if let stated = statedRate(), stated != 0 { return stated }
  var best = calibrate()
  for _ in 0..<4 { best = min(best, calibrate()) }
  return best
}

@_cdecl("monitor_main")
public func monitorMain() -> UInt32 {
  log("monitor: start\n")
  let leaf1 = cpuid(1)
  guard leaf1.ecx >> 5 & 1 != 0, leaf1.ecx >> 26 & 1 != 0 else {
    log("monitor: no VMX or no XSAVE\n")
    return 0x20
  }
  let feature = rdmsr(0x3a)
  if feature & 1 == 0 { wrmsr(0x3a, feature | 5) }
  let basic = rdmsr(0x480)
  guard rdmsr(0x3a) & 5 == 5, basic >> 55 & 1 != 0 else {
    log("monitor: VMX is locked off\n")
    return 0x20
  }
  let capabilities = VMXCapabilities(
    basic: basic, pin: rdmsr(0x48d), primary: rdmsr(0x48e), secondary: rdmsr(0x48b),
    entry: rdmsr(0x490), exit: rdmsr(0x48f), misc: rdmsr(0x485), cr0Fixed0: rdmsr(0x486),
    cr4Fixed0: rdmsr(0x488))
  let stageTwo = rdmsr(0x48c)
  guard let controls = VMXGuestControls(capabilities),
    stageTwo >> 6 & 1 != 0, stageTwo >> 14 & 1 != 0, stageTwo >> 20 & 1 != 0,
    stageTwo >> 25 & 1 != 0
  else {
    log("monitor: this processor lacks a control the run path requires\n")
    return 0x20
  }
  setCr(0, cr(0) | rdmsr(0x486))
  setCr(4, cr(4) | rdmsr(0x488) | 1 << 13 | 1 << 18)
  let hostExtended = (UInt64(cpuid(0xd).eax) | UInt64(cpuid(0xd).edx) << 32) & 0xe7
  xsetbv(hostExtended)
  guard let region = page() else { return 0x21 }
  region.storeBytes(of: controls.revision, as: UInt32.self)
  guard vmxCommand(0, UInt64(UInt(bitPattern: region))) != 0 else {
    log("monitor: VMXON failed\n")
    return 0x21
  }
  let arena = UnsafeMutableBufferPointer(
    start: UnsafeMutablePointer<UInt64>(bitPattern: cpuTable(4)), count: tableBytes / 8)
  let apicStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64ApicBus.storageBytes(cpus: Monitor.capacity),
    alignment: X64ApicBus.storageAlignment)
  guard
    let tables = unsafe GuestRadixTables(
      format: .ept, arena: arena, physicalBase: UInt64(cpuTable(4))),
    let bus = unsafe X64ApicBus(
      storage: apicStorage, cpus: Monitor.capacity, identifier: { UInt32($0) },
      running: { $0 == 0 })
  else { return 0x21 }
  let tscHz = calibrated()
  log("monitor: time-stamp counter Hz ", tscHz)
  var cpus: [CpuSlot?] = []
  for _ in 0..<Monitor.capacity { cpus.append(nil) }
  // The machine's memory size is the VMM's to say: it wrote it before
  // this image started.
  var monitor = Monitor(
    controls: controls, hostExtended: hostExtended, tscHz: tscHz,
    poolEnd: Mailbox.words[Mailbox.poolEndWord], slice: tscHz / 4000, tables: tables,
    processor: Processor(loadedXcr0: hostExtended), bus: bus, cpus: cpus)
  log("monitor: serving\n")
  return monitor.serve()
}
