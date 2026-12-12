// A one-CPU kernel that proves live x64 IOAPIC interrupt delivery through
// VT-d interrupt remapping on QEMU. The probe uses COM1's architectural IRQ4
// wire as the source: the UART transmit-empty interrupt is a convenient
// machine-controlled input, while reporting through the serial port happens
// only after interrupt generation is finished.
//
// The measured behaviour is the package's live VT-d register programming,
// interrupt-remapping table entry, remappable IOAPIC route and production
// Entry.S interrupt path. The probe boots QEMU's q35 intel-iommu device and:
//
// 1. publishes one cold 256-entry interrupt-remapping table in x2APIC mode;
// 2. performs any required global interrupt-entry invalidation through the
//    real queued-invalidation ring after the table-pointer transition;
// 3. enables remapping through the real IRTA/GCMD/GSTS register sequence;
// 4. programs pin 4 masked as a remappable high-active edge route to IRTE 7;
// 5. proves a UART request raised while masked does not enter the IDT;
// 6. after unmasking, takes the request through IRTE 7's vector and x2APIC
//    destination with the production frame evidence;
// 7. masks in dispatch, proves a masked request remains undelivered;
// 8. retargets IRTE 7 to a replacement vector, completes a selective
//    interrupt-entry invalidation through the same ring and takes a later
//    edge only at the replacement vector.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import KCore
import TarwinArchX64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_unexpected") func reportUnexpected(_ vector: UInt64, _ rip: UInt64)
@_extern(c, "probe_vector_stubs_address") func vectorStubsAddress() -> UInt64
@_extern(c, "probe_cpu_block_address") func cpuBlockAddress() -> UInt64
@_extern(c, "probe_thread_stack_top") func threadStackTop() -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop() -> UInt64
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_interrupt_table_address") func interruptTableAddress() -> UInt64
@_extern(c, "probe_invalidation_queue_address") func invalidationQueueAddress() -> UInt64
@_extern(c, "probe_stack_pointer") func stackPointer() -> UInt64

let wiredVector: UInt8 = 0x40
let retargetedVector: UInt8 = 0x41
let spuriousVector: UInt8 = 0xff
let stackBytes: UInt64 = 32768
let patience: UInt64 = 50_000_000
let ioapicKernelAddress: UInt64 = 0xffff_8000_fec0_0000
let vtdKernelAddress: UInt64 = 0xffff_8000_fed9_0000
let probeUpperHalfOffset: UInt64 = 0xffff_8000_0000_0000
let uartIRQPin: UInt8 = 4
let remappingIndex: UInt16 = 7
let remappingEntries: UInt32 = 256
let invalidationEntries: UInt32 = 256

let uartRXTX: UInt16 = 0x3f8
let uartIER: UInt16 = 0x3f9
let uartIIRFCR: UInt16 = 0x3fa
let uartMCR: UInt16 = 0x3fc
let uartLSR: UInt16 = 0x3fd

// Offsets inside the CPU block reserved by Boot.S. The architecture's
// cache-line control publication is 128 bytes; this probe's owner word rounds
// the replicated section to 192, so descriptor tables start after that.
let perCPUBlockStride = 192
let gdtOffset = UInt64(perCPUBlockStride)
let tssOffset: UInt64 = 256
let pointerOffset: UInt64 = 384

enum Word: UInt64 {
  case deliveries, evidence, maximumPins, retargetedDeliveries, expectedVector
  case queueStatus = 15
}

// Invariant: Boot.S reserves sixteen zeroed 8-byte-aligned words at
// `probe_words`, never used as anything but `KernelAtomicUInt64`, whose
// layout is one such word; `Word` has fewer than sixteen cases.
func word(_ which: Word) -> UnsafeMutablePointer<KernelAtomicUInt64> {
  unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
    bitPattern: UInt(wordsAddress() + which.rawValue * 8))!
}
func read(_ which: Word) -> UInt64 { unsafe word(which).pointee.loadAcquire() }
func write(_ which: Word, _ value: UInt64) { unsafe word(which).pointee.storeRelease(value) }

// Invariant: `address` is an 8-byte-aligned block Boot.S reserves, or a trap
// frame the entry assembly made, and `offset` a word offset inside it.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}
func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

// Invariant: Boot.S reserves `count` writable bytes at `address`.
func bytes(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer {
  unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt(address)), count: count)
}

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    x64SpinPause()
  }
  return true
}

func thisCPU() -> UInt64 { UInt64(x64LocalAPICID()) }

/// The probe's per-CPU section, with one ownership word proving that the
/// exception path reads the control block this CPU installed.
struct ProbePerCPU {
  var section: X64PerCPUSection
  let owner: PerCPUVariableOffset<UInt64>
}
func probePerCPU() -> ProbePerCPU {
  guard var section = X64PerCPUSection(), let owner = section.declare(UInt64.self),
    let stride = section.blockStride, stride == perCPUBlockStride
  else { fail(0x04) }
  return ProbePerCPU(section: section, owner: owner)
}

/// Install this CPU's control block, descriptor tables, IDT and x2APIC.
/// Returns zero, or the step that failed.
func bringUpThisCPU() -> UInt64 {
  let block = cpuBlockAddress()
  let tss = block + tssOffset
  let gdt = block + gdtOffset
  let pointer = block + pointerOffset
  let exceptionTop = exceptionStackTop()
  // Invariant: Boot.S reserves and zeroes `perCPUBlockStride` bytes at the
  // start of the CPU's block; this CPU initialises and installs only it,
  // before its IDT exists, and with interrupts off reads its own instance.
  let perCPU = probePerCPU()
  guard
    unsafe perCPU.section.initializeBlock(
      base: block,
      control: X64PerCPUControl(
        exceptionStackTop: exceptionTop, syscallStackTop: threadStackTop(),
        speculation: .none, processor: 0)),
    x64InstallPerCPUBase(block, section: perCPU.section),
    let owner = unsafe x64PerCPUVariable(perCPU.owner, in: perCPU.section)
  else { return 1 }
  unsafe owner.pointee = 1
  guard
    x64WriteTSS(
      into: bytes(tss, 104), rsp0: threadStackTop(),
      ist: (
        exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop,
        exceptionTop
      )),
    x64WriteGDT(into: bytes(gdt, X64GDTLayout.byteCount), tssBase: tss)
  else { return 2 }
  unsafe bytes(pointer, 10).storeBytes(
    of: UInt16(X64GDTLayout.byteCount - 1), toByteOffset: 0, as: UInt16.self)
  unsafe bytes(pointer, 10).storeBytes(of: gdt, toByteOffset: 2, as: UInt64.self)
  guard
    unsafe x64InstallSegmentation(
      gdtPointer: UnsafeRawBufferPointer(bytes(pointer, 10)),
      tssSelector: X64GDTLayout.tssSelector),
    x64InstallPerCPUBase(block, section: perCPU.section)
  else { return 3 }

  let idt = idtAddress()
  for vector in 0..<256 {
    guard let gate = X64InterruptDescriptor(offset: vectorStubsAddress() + UInt64(vector) * 16)
    else { return 4 }
    store(idt, vector * 16, gate.low)
    store(idt, vector * 16 + 8, gate.high)
  }
  guard x64WriteIDTPointer(into: bytes(pointer, 10), base: idt, entries: 256),
    unsafe x64InstallIDT(pointer: UnsafeRawBufferPointer(bytes(pointer, 10))),
    unsafe x64PublishThreadStack(
      top: threadStackTop(), supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tss))!)
  else { return 5 }
  guard x64EnableX2APIC(), thisCPU() == 0 else { return 6 }
  guard x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false) else { return 7 }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)
  return 0
}

func uartInterruptRequestOff() {
  x64PortWrite8(uartIER, 0)
  // Drain receive/error state and acknowledge the identification register;
  // reading IIR clears the transmit-empty interrupt source.
  _ = x64PortRead8(uartRXTX)
  _ = x64PortRead8(uartLSR)
  _ = x64PortRead8(uartIIRFCR)
}

func uartTransmitEmptyInterruptOn() {
  x64PortWrite8(uartIER, 2)
}

func ioapic() -> X64IOAPICMMIO? {
  X64IOAPICMMIO(base: ioapicKernelAddress, la57: false)
}

func vtd() -> X64VtdMMIO? {
  X64VtdMMIO(base: vtdKernelAddress, la57: false)
}

/// Publish the probe's one-page table, enable the unit cold and prove every
/// asynchronous status transition. Returns zero or the step that failed.
func startInterruptRemapping() -> UInt64 {
  guard let unit = vtd(), let capability = unit.capability(),
    let capabilities = unit.extendedCapabilities(),
    x64VtdInterruptRemappingSupported(extendedCapabilities: capabilities, x2APIC: true),
    let initialStatus = unit.globalStatus(),
    x64VtdColdInterruptRemappingStatus(initialStatus)
  else { return 1 }

  let queue = invalidationQueueAddress()
  guard queue & 4095 == 0, queue > probeUpperHalfOffset,
    queue - probeUpperHalfOffset < (UInt64(1) << 32),
    x64VtdQueuedInvalidationSupported(extendedCapabilities: capabilities)
  else { return 2 }
  for wordIndex in 0..<512 { store(queue, wordIndex * 8, 0) }
  let queuePhysical = queue - probeUpperHalfOffset
  guard let queuePointer = x64VtdInvalidationQueuePointer(
    physical: queuePhysical, sizeField: 0, hostAddressBits: 48, wideDescriptors: false),
    unit.writeInvalidationQueueAddress(queuePointer),
    let zeroTail = x64VtdInvalidationQueueTail(
      index: 0, capacity: invalidationEntries, wideDescriptors: false),
    unit.writeInvalidationQueueTail(zeroTail),
    unit.request(.enableQueuedInvalidation),
    spinUntil(1_000_000, { unit.queuedInvalidationEnabled() ?? false }),
    unit.invalidationQueueAddress() == queuePointer
  else { return 3 }

  let table = interruptTableAddress()
  guard table & 4095 == 0, table > probeUpperHalfOffset,
    table - probeUpperHalfOffset < (UInt64(1) << 32)
  else { return 4 }
  for wordIndex in 0..<512 { store(table, wordIndex * 8, 0) }

  guard let irte = X64InterruptRemappingEntry(
    vector: wiredVector, destination: UInt32(truncatingIfNeeded: thisCPU()), trigger: .edge),
    x64WriteInterruptRemappingEntry(
      into: bytes(table, 4096), entry: irte, index: UInt32(remappingIndex),
      capacity: remappingEntries)
  else { return 5 }

  let physical = table - probeUpperHalfOffset
  guard let pointer = x64VtdInterruptRemappingTablePointer(
    physical: physical, indexBits: 8, hostAddressBits: 48, x2APIC: true),
    unit.writeInterruptRemappingTablePointer(pointer),
    unit.request(.setTablePointer),
    spinUntil(1_000_000, { unit.interruptRemappingTableActive() ?? false })
  else { return 6 }
  if x64VtdInterruptEntryInvalidationRequiredAfterTablePointer(capability: capability) {
    guard invalidateRemappingEntries(.allInterruptEntries) else { return 7 }
  }
  guard unit.request(.enable),
    spinUntil(1_000_000, { unit.interruptRemappingEnabled() ?? false })
  else { return 8 }
  return 0
}

/// Submit one interrupt-entry invalidation through the unit's real queued
/// invalidation ring and wait for hardware completion. Completion of the
/// ordered wait descriptor is the evidence that no cached copy it names
/// remains.
func invalidateRemappingEntries(
  _ descriptor: X64VtdQueuedInvalidationDescriptor
) -> Bool {
  guard let unit = vtd(), let tailValue = unit.invalidationQueueTail(),
    let tail = x64VtdInvalidationQueueIndex(
      tailValue, capacity: invalidationEntries, wideDescriptors: false),
    tail + 2 < invalidationEntries
  else { return false }
  let queue = invalidationQueueAddress()
  write(.queueStatus, 0)
  let waitIndex = tail + 1
  let nextIndex = tail + 2
  let statusPhysical = wordsAddress() + Word.queueStatus.rawValue * 8 - probeUpperHalfOffset
  guard let wait = X64VtdQueuedInvalidationDescriptor.wait(
    token: 1, statusAddress: statusPhysical, hostAddressBits: 48),
    x64WriteQueuedInvalidationDescriptor(
      into: bytes(queue, 4096), descriptor: descriptor,
      index: tail, capacity: invalidationEntries),
    x64WriteQueuedInvalidationDescriptor(
      into: bytes(queue, 4096), descriptor: wait,
      index: waitIndex, capacity: invalidationEntries),
    let tailCommand = x64VtdInvalidationQueueTail(
      index: nextIndex, capacity: invalidationEntries, wideDescriptors: false)
  else { return false }
  x64MMIOOrder()
  guard unit.writeInvalidationQueueTail(tailCommand)
  else { return false }
  guard spinUntil(1_000_000, { read(.queueStatus) == 1 }) else { return false }
  guard let headValue = unit.invalidationQueueHead(),
    x64VtdInvalidationQueueIndex(
      headValue, capacity: invalidationEntries, wideDescriptors: false) == nextIndex
  else { return false }
  return true
}

/// Runs on the CPU's exception stack with interrupts off.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  let top = exceptionStackTop()
  let sp = stackPointer()
  guard sp < top, sp >= top - stackBytes else { fail(0x20) }
  let perCPU = probePerCPU()
  guard let owner = unsafe x64PerCPUVariable(perCPU.owner, in: perCPU.section),
    unsafe owner.pointee == 1
  else { fail(0x21) }
  let expected = read(.expectedVector)
  guard vector == expected else {
    reportUnexpected(vector, load(frame, X64TrapLayout.rip))
    while true {}
  }

  write(.deliveries, read(.deliveries) + 1)
  if vector == UInt64(retargetedVector) {
    write(.retargetedDeliveries, read(.retargetedDeliveries) + 1)
  }
  var evidence: UInt64 = 0
  if load(frame, X64TrapLayout.fromUser) == 0 { evidence |= 1 << 0 }
  if load(frame, X64TrapLayout.vector) == expected { evidence |= 1 << 1 }
  if load(frame, X64TrapLayout.rflags) & x64InterruptFlag != 0 { evidence |= 1 << 2 }
  if load(frame, X64TrapLayout.cs) == X64SegmentLayout.kernelCode { evidence |= 1 << 3 }
  if load(frame, X64TrapLayout.ss) == X64SegmentLayout.kernelData { evidence |= 1 << 4 }
  if frame & 63 == 0 { evidence |= 1 << 5 }

  // Device interrupt delivery is armed one at a time: mask this source
  // before completion, then make the UART's transmit-empty request inactive.
  if let controller = ioapic() {
    let maximumPins = UInt8(truncatingIfNeeded: read(.maximumPins))
    if controller.setMasked(pin: uartIRQPin, maximumPins: maximumPins, masked: true) {
      evidence |= 1 << 6
    }
  }
  uartInterruptRequestOff()
  write(.evidence, evidence)
  x64EndOfInterrupt()
}

/// No probe step requests thread work.
@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x26) }

func expectFrameEvidence() -> Bool {
  read(.evidence) == 0x7f
}

@_cdecl("probe_main")
func main() -> UInt64 {
  let step = bringUpThisCPU()
  guard step == 0 else { return 0x10 + step }
  let remappingStep = startInterruptRemapping()
  guard remappingStep == 0 else { return 0x40 + remappingStep }
  guard let controller = ioapic(), let version = controller.version() else { return 0x30 }
  guard version.maximumPins > uartIRQPin else { return 0x31 }
  write(.maximumPins, UInt64(version.maximumPins))

  guard let wired = X64IOAPICWiredInterrupt(
    pin: uartIRQPin, maximumPins: version.maximumPins, polarity: .high, trigger: .edge)
  else { return 0x32 }
  // The redirection low vector field carries the vector evidence an IOAPIC
  // interrupt request presents for comparison with the IRTE; it is not a
  // device MSI multi-message subhandle on this wired path.
  let route = X64IOAPICRoute.remapped(
    wired: wired, subhandle: wiredVector, interruptRemappingIndex: remappingIndex, masked: true)
  guard controller.program(route: route, pin: wired.pin, maximumPins: version.maximumPins),
    let programmed = controller.redirection(pin: wired.pin, maximumPins: version.maximumPins),
    x64IOAPICRedirectionProgrammed(
      writtenLow: route.low, writtenHigh: route.high,
      readLow: programmed.low, readHigh: programmed.high),
    programmed.masked
  else { return 0x32 }

  // QEMU's serial model exposes the IRQ output when OUT2 is asserted, as on
  // a PC. FIFO state is irrelevant to the transmit-empty source being used.
  x64PortWrite8(uartMCR, 0x0b)
  uartInterruptRequestOff()

  write(.expectedVector, UInt64(wiredVector))
  x64UnmaskInterrupts()

  // A request while the IOAPIC input is masked must not enter the IDT.
  uartTransmitEmptyInterruptOn()
  if spinUntil(200_000, { read(.deliveries) != 0 }) { return 0x33 }
  uartInterruptRequestOff()

  // Unmasking itself must not invent a delivery; the next rising transmit
  // interrupt request is the first one expected.
  guard controller.setMasked(pin: wired.pin, maximumPins: version.maximumPins, masked: false)
  else { return 0x34 }
  uartTransmitEmptyInterruptOn()
  guard spinUntil(patience, { read(.deliveries) == 1 }) else { return 0x35 }
  guard expectFrameEvidence() else { return 0x36 }
  guard let afterFirst = controller.redirection(pin: wired.pin, maximumPins: version.maximumPins),
    afterFirst.masked
  else { return 0x37 }

  // Delivery masked the pin in the handler. Raise the UART request again:
  // nothing may arrive while that mask is present.
  uartTransmitEmptyInterruptOn()
  if spinUntil(200_000, { read(.deliveries) != 1 }) { return 0x38 }
  uartInterruptRequestOff()

  // Rewrite the IRTE to another vector while the device source is masked and
  // inactive, then invalidate the unit's cached copy through the real queued
  // ring. A stale cached entry would make the next interrupt arrive at the
  // old vector; the wait descriptor and head position prove the invalidation
  // completed before delivery is armed again.
  guard let retargeted = X64InterruptRemappingEntry(
    vector: retargetedVector, destination: UInt32(truncatingIfNeeded: thisCPU()), trigger: .edge)
  else { return 0x39 }
  write(.expectedVector, UInt64(retargetedVector))
  store(interruptTableAddress(), Int(remappingIndex) * 16, retargeted.low)
  guard invalidateRemappingEntries(.interruptEntry(remappingIndex)) else { return 0x3a }

  // Unmasking permits a later independent edge through the same wire, now at
  // the replacement vector.
  guard controller.setMasked(pin: wired.pin, maximumPins: version.maximumPins, masked: false)
  else { return 0x3b }
  uartTransmitEmptyInterruptOn()
  guard spinUntil(patience, { read(.deliveries) == 2 }) else { return 0x3c }
  guard read(.retargetedDeliveries) == 1 else { return 0x3d }
  guard expectFrameEvidence() else { return 0x3e }
  uartInterruptRequestOff()
  return 0
}
