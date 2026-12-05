// Runs TarwinPowerPorts' aarch64 idle port against firmware that really
// loses the CPU (the architecture package's firmware-idle harness).
//
// `probe_boot` runs at physical addresses with the MMU off. It builds the
// kernel root and the transition root with the architecture package's table
// writers, notes the physical address of the suspend resume entry and turns
// translation on. `probe_high` then runs in the upper half and enters idle
// states through `ArmIdlePort`: WFI ends on the timer, PSCI `CPU_SUSPEND`
// admission follows the firmware-reported power-state layout, and after a
// power-down state, in which the stand-in overwrites every register and
// restarts the CPU at the resume entry, the suspend block has put back what
// the kernel depends on.
//
// A nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchAarch64
import TarwinPower
import TarwinPowerPorts

@_extern(c, "probe_text_start_address") func textStart() -> UInt64
@_extern(c, "probe_rodata_start_address") func rodataStart() -> UInt64
@_extern(c, "probe_data_start_address") func dataStart() -> UInt64
@_extern(c, "probe_image_end_address") func imageEnd() -> UInt64
@_extern(c, "probe_boot_stack_top_address") func bootStackTop() -> UInt64
@_extern(c, "probe_high_entry_address") func highEntry() -> UInt64
@_extern(c, "probe_trampoline_address") func trampolineAddress() -> UInt64
@_extern(c, "probe_keys_address") func keysAddress() -> UInt64
@_extern(c, "probe_memory_features") func memoryFeatures() -> UInt64
@_extern(c, "probe_suspend_calls") func suspendCalls() -> UInt64
@_extern(c, "probe_seed") func seedRegisters()
@_extern(c, "probe_capture") func capture(_ words: UnsafeMutablePointer<UInt64>)
@_extern(c, "probe_arm_timer") func armTimer(_ ticks: UInt64)
@_extern(c, "probe_stop_timer") func stopTimer()
@_extern(c, "probe_set_vector_access") func setVectorAccess(_ on: UInt64)
@_extern(c, "probe_set_debug_mask") func setDebugMask(_ on: UInt64)
@_extern(c, "probe_suspend_checked") func suspendChecked(_ powerState: UInt64, _ block: UInt64)
  -> UInt64
@_extern(c, "probe_try_read") func tryRead(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>)
  -> UInt64

let imageOffset: UInt64 = 0xffff_8000_0000_0000
let directMapOffset: UInt64 = 0xffff_9000_0000_0000

// QEMU's virt machine has RAM from 1 GiB; run.sh gives it 128 MiB. The image
// and the page tables are in the first 32 MiB block, which the direct map
// must not cover; the other three blocks are direct-mapped.
let kernelTables: UInt64 = 0x4100_0000
let kernelTablePages = 16
let transitionTables: UInt64 = 0x4110_0000
let emptyRoot: UInt64 = 0x4120_0000
let directMapStart: UInt64 = 0x4200_0000
let directMapBytes: UInt64 = 3 * 32 * 1024 * 1024
/// What `probe_boot` leaves for `probe_high`: the finished transition root,
/// then the kernel root's and the resume entry's physical addresses.
let keptTransitionRoot: UInt64 = 0x4700_0000
let keptWords: UInt64 = 0x4700_4000
let suspendBlock: UInt64 = 0x4701_0000
let captureBefore: UInt64 = 0x4702_0000
let captureAfter: UInt64 = 0x4702_4000
let captureWords = 36
let timerInterrupt: UInt64 = 26
/// About a millisecond of QEMU's 62.5 MHz counter.
let timerTicks: UInt64 = 62_500

func configuration() -> ArmEL2TranslationConfiguration? {
  let bits: UInt8
  switch memoryFeatures() & 0xf {
  case 0: bits = 32
  case 1: bits = 36
  case 2: bits = 40
  case 3: bits = 42
  case 4: bits = 44
  case 5: bits = 48
  case 6: bits = 52
  default: return nil
  }
  return ArmEL2TranslationConfiguration(
    physicalAddressBits: bits, asidBits: (memoryFeatures() >> 4) & 0xf == 2 ? 16 : 8,
    layout: .direct, machineWideFeatures: ArmOptionalProcessorFeatures(rawValue: 0))
}

@_cdecl("probe_boot")
public func probeBoot() -> UInt64 {
  let text = textStart()
  let rodata = rodataStart()
  let data = dataStart()
  let end = imageEnd()
  guard text < 0xffff_0000_0000_0000, text & 16383 == 0, rodata & 16383 == 0,
    data & 16383 == 0, end & 16383 == 0, end <= kernelTables
  else { return 2 }

  // Invariant: With the MMU off these integers are physical addresses of RAM
  // that run.sh's 128 MiB machine has and that nothing else uses: they lie
  // above the image (checked against `end`), are 16 KiB aligned, and each
  // extent is the page count given.
  guard
    let kernelBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(kernelTables)),
    let transitionBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(transitionTables)),
    let emptyBase = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(emptyRoot)),
    let keptRoot = unsafe UnsafeMutablePointer<ArmFinishedTransitionRoot>(
      bitPattern: UInt(keptTransitionRoot)),
    let kept = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(keptWords))
  else { return 3 }
  guard
    var kernel = unsafe ArmKernelTranslation(
      backing: UnsafeMutableRawBufferPointer(start: kernelBase, count: kernelTablePages * 16384),
      physical: kernelTables),
    var transition = unsafe ArmTransitionTranslation(
      backing: UnsafeMutableRawBufferPointer(start: transitionBase, count: 4 * 16384),
      physical: transitionTables)
  else { return 3 }
  unsafe emptyBase.initialize(repeating: 0, count: 2048)

  var page = text
  while page < end {
    guard
      kernel.insert(
        virtual: page + imageOffset, physical: page, write: page >= data, execute: page < rodata)
    else { return 4 }
    page += 16384
  }
  guard
    kernel.insertDirectMap(
      virtual: directMapOffset + directMapStart, physical: directMapStart,
      byteCount: directMapBytes)
  else { return 5 }
  guard armMapEnableTrampoline(into: &transition) else { return 6 }
  guard let finishedKernel = kernel.finish(), let finishedTransition = transition.finish(),
    let configuration = configuration()
  else { return 7 }
  // Invariant: both frames are RAM nothing else uses, addressed physically
  // while the MMU is off; they are initialized here and never moved.
  unsafe kept.initialize(to: finishedKernel.physical)
  unsafe (kept + 1).initialize(to: armSuspendResumeEntryAddress())
  unsafe (kept + 2).initialize(to: keysAddress())
  unsafe keptRoot.initialize(to: finishedTransition)

  // M, C and I on; WXN.
  let control = armReadEL2SystemControl() | 1 | (1 << 2) | (1 << 12) | (1 << 19)
  _ = armEnableTranslation(
    transition: unsafe keptRoot.pointee, kernel: finishedKernel,
    configuration: configuration, systemControl: control,
    continuation: highEntry() + imageOffset, stackTop: bootStackTop() + imageOffset,
    argument: 0)
  return 8
}

/// Read `address`, or nil when the access faults.
func read(_ address: UInt64) -> UInt64? {
  var value: UInt64 = 0
  // Invariant: `value` is a live local for the whole call, which stores at
  // most one word through the pointer.
  let completed = withUnsafeMutablePointer(to: &value) { unsafe tryRead(address, $0) }
  return completed == 1 ? value : nil
}

/// Whether the registers read now are the ones `before` holds.
// Invariant: both buffers are `captureWords` words of direct-mapped RAM that
// only this probe uses.
func registersMatch(
  _ before: UnsafeMutablePointer<UInt64>, _ after: UnsafeMutablePointer<UInt64>
) -> Bool {
  unsafe capture(after)
  var index = 0
  while index < captureWords {
    guard unsafe before[index] == after[index] else { return false }
    index += 1
  }
  return true
}

/// The wake interrupt is pending at the CPU interface: take it and end it.
func takeWakeInterrupt() -> Bool {
  let interrupt = ArmGICCPUInterface.acknowledgeGroup1()
  stopTimer()
  guard interrupt == timerInterrupt else { return false }
  ArmGICCPUInterface.endGroup1(interrupt)
  ArmGICCPUInterface.deactivate(interrupt)
  return true
}

@_cdecl("probe_high")
public func probeHigh(_ argument: UInt64) -> UInt64 {
  // Invariant: the direct map built by `probe_boot` maps these frames
  // read-write at these addresses, and `probe_boot` initialized the first
  // two; nothing else uses any of them.
  guard
    let kept = unsafe UnsafeMutablePointer<UInt64>(
      bitPattern: UInt(directMapOffset + keptWords)),
    let keptRoot = unsafe UnsafeMutablePointer<ArmFinishedTransitionRoot>(
      bitPattern: UInt(directMapOffset + keptTransitionRoot)),
    let storage = unsafe UnsafeMutableRawPointer(bitPattern: UInt(directMapOffset + suspendBlock)),
    let before = unsafe UnsafeMutablePointer<UInt64>(
      bitPattern: UInt(directMapOffset + captureBefore)),
    let after = unsafe UnsafeMutablePointer<UInt64>(
      bitPattern: UInt(directMapOffset + captureAfter))
  else { return 16 }
  let kernelRoot = unsafe kept[0]
  let resumeEntry = unsafe kept[1]
  let keys = unsafe kept[2]
  guard armRetireTransitionRoot(lowerRoot: emptyRoot, kernelRoot: kernelRoot) else { return 17 }
  let trampoline = (trampolineAddress() - imageOffset) & ~16383
  guard read(trampoline) == nil else { return 18 }

  guard let client = ArmPSCIClient() else { return 19 }
  guard let features = client.suspendFeatures(), !features.extendedFormat, !features.osInitiatedMode
  else { return 35 }
  let banks = ArmSuspendRegisterBanks(ArmOptionalProcessorFeatures.sve2)

  // A block whose addresses cannot be right is not accepted.
  guard
    unsafe ArmSuspendContext(
      storage: storage, physical: suspendBlock + 8, resumeEntry: resumeEntry,
      transitionRoot: keptRoot.pointee, keys: keys, banks: banks) == nil,
    unsafe ArmSuspendContext(
      storage: storage + 8, physical: suspendBlock, resumeEntry: resumeEntry,
      transitionRoot: keptRoot.pointee, keys: keys, banks: banks) == nil,
    unsafe ArmSuspendContext(
      storage: storage, physical: suspendBlock, resumeEntry: resumeEntry + 2,
      transitionRoot: keptRoot.pointee, keys: keys, banks: banks) == nil
  else { return 20 }
  guard
    let context = unsafe ArmSuspendContext(
      storage: storage, physical: suspendBlock, resumeEntry: resumeEntry,
      transitionRoot: keptRoot.pointee, keys: keys, banks: banks),
    let standby = ArmPSCIPowerState(stateID: 1, powerLevel: 0, powerDown: false),
    let overtaken = ArmPSCIPowerState(stateID: 2, powerLevel: 0, powerDown: true),
    let powerDown = ArmPSCIPowerState(stateID: 3, powerLevel: 0, powerDown: true),
    let unknown = ArmPSCIPowerState(stateID: 9, powerLevel: 0, powerDown: false)
  else { return 21 }
  let port = ArmIdlePort(firmware: client, context: context)
  let architecturalOnly = ArmIdlePort()
  seedRegisters()

  // Admission is the port's, not the architecture primitive's: firmware
  // states only with a suspend block, never an x64 entry kind, and never a
  // power-state word outside the layout firmware reported.
  guard port.entersFirmwareStates, !architecturalOnly.entersFirmwareStates,
    port.admits(.architectural), architecturalOnly.admits(.architectural),
    port.admits(.firmwareCall(standby.rawValue)),
    !architecturalOnly.admits(.firmwareCall(standby.rawValue)),
    !port.admits(.monitorWait(0)), port.enter(.monitorWait(0)) == .rejected,
    !port.admits(.portRead(0x80)), port.enter(.portRead(0x80)) == .rejected,
    ArmPSCIPowerState(rawValue: 0x0002_0000, extendedFormat: false) == nil,
    !port.admits(.firmwareCall(0x0002_0000)),
    port.enter(.firmwareCall(0x0002_0000)) == .rejected,
    suspendCalls() == 0
  else { return 36 }

  // The architectural wait of a CPU without a suspend block ends when the
  // timer is pending, whether or not the exception is unmasked here.
  armTimer(timerTicks)
  unsafe capture(before)
  guard architecturalOnly.enter(.architectural) == .stayed(contextLost: false),
    suspendCalls() == 0, unsafe registersMatch(before, after), takeWakeInterrupt()
  else { return 37 }

  // Refusals call no firmware and change nothing: an exception unmasked,
  // scalable vector state reachable, an interrupt still active.
  unsafe capture(before)
  setDebugMask(0)
  let unmasked = port.enter(.firmwareCall(standby.rawValue))
  setDebugMask(1)
  guard unmasked == .refused else { return 22 }
  setVectorAccess(1)
  let vectorLive = port.enter(.firmwareCall(powerDown.rawValue))
  setVectorAccess(0)
  guard vectorLive == .refused, unsafe registersMatch(before, after) else { return 23 }
  armTimer(0)
  var interrupt = ArmGICCPUInterface.acknowledgeGroup1()
  var spins = 0
  while interrupt != timerInterrupt, spins < 1_000_000 {
    interrupt = ArmGICCPUInterface.acknowledgeGroup1()
    spins += 1
  }
  stopTimer()
  guard interrupt == timerInterrupt else { return 24 }
  unsafe capture(before)
  let active = port.enter(.firmwareCall(powerDown.rawValue))
  ArmGICCPUInterface.endGroup1(interrupt)
  ArmGICCPUInterface.deactivate(interrupt)
  guard active == .refused, suspendCalls() == 0, unsafe registersMatch(before, after) else {
    return 25
  }

  // Standby: firmware waits for the timer and returns from the call.
  armTimer(timerTicks)
  unsafe capture(before)
  guard port.enter(.firmwareCall(standby.rawValue)) == .stayed(contextLost: false),
    suspendCalls() == 1, unsafe registersMatch(before, after), takeWakeInterrupt()
  else { return 26 }

  // Firmware's own refusal is the port's rejection.
  unsafe capture(before)
  guard port.enter(.firmwareCall(unknown.rawValue)) == .rejected,
    suspendCalls() == 2, unsafe registersMatch(before, after)
  else { return 27 }

  // A power-down request that a wake overtakes returns like standby.
  unsafe capture(before)
  guard port.enter(.firmwareCall(overtaken.rawValue)) == .stayed(contextLost: false),
    suspendCalls() == 3, unsafe registersMatch(before, after)
  else { return 28 }

  // Power-down: every register is overwritten and the CPU restarts at the
  // resume entry. The callee-saved registers, the stack pointer and the
  // system registers come back, the identity mapping used on the way does
  // not stay, and the wake interrupt is still there to take.
  armTimer(timerTicks)
  unsafe capture(before)
  guard suspendChecked(UInt64(powerDown.rawValue), directMapOffset + suspendBlock) == 2 else {
    return 29
  }
  guard suspendCalls() == 4, unsafe registersMatch(before, after) else { return 30 }
  guard read(trampoline) == nil, textStart() >= imageOffset else { return 31 }
  guard takeWakeInterrupt() else { return 32 }

  // The block is reusable, and the port reports the lost context.
  armTimer(timerTicks)
  unsafe capture(before)
  guard port.enter(.firmwareCall(powerDown.rawValue)) == .stayed(contextLost: true),
    suspendCalls() == 5, unsafe registersMatch(before, after), takeWakeInterrupt()
  else { return 33 }
  return 0
}
