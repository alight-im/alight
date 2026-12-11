// The running kernel of the soft-reboot probe. It is entered by QEMU as
// section 6.6 describes, turns translation on, runs a second processor, and
// then performs the package's soft reboot (section 29.3) with a platform
// that does each step on the machine: the boot set is copied into the
// reserved memory, verified and measured there, the second processor is
// parked through the firmware interface, the new kernel's memory map and
// boot information block are composed, and the reserved trampoline enters
// the new kernel.

import KCore
import TarwinBoot
import Tarboot
import TarwinSecurity
import TarwinUpdate
import TarwinUpdateAuthority

@_extern(c, "probe_train") func probe_train() -> UInt64
@_extern(c, "tarwin_soft_reboot_install") func tarwin_soft_reboot_install(
  _ linear: UInt64, _ physical: UInt64)
#if arch(x86_64)
  @_extern(c, "probe_enter_trampoline") func probe_enter_trampoline(
    _ entry: UInt64, _ block: UInt64, _ root: UInt64, _ trampoline: UInt64)
#elseif arch(arm64)
  @_extern(c, "probe_enter_trampoline") func probe_enter_trampoline(
    _ entry: UInt64, _ block: UInt64, _ cleanStart: UInt64, _ cleanEnd: UInt64,
    _ trampoline: UInt64)
#else
  @_extern(c, "probe_enter_trampoline") func probe_enter_trampoline(
    _ entry: UInt64, _ block: UInt64, _ hart: UInt64, _ interruptLastIdentity: UInt64,
    _ trampoline: UInt64, _ state: UInt64)
#endif

/// What the machine holds of the train to reboot into, as
/// `tarwin-probe-train` signed it: slot B's boot set on boot storage, the
/// train's manifest, and the installation's trust state.
enum TrainObject: Int {
  case archive, archiveSignature, manifest, manifestSignature, root, stranger, revoked, instant
}
func train(_ object: TrainObject) -> UnsafeRawBufferPointer {
  let table = memory(probe_train(), 16 * 8)
  let start = table.load(fromByteOffset: object.rawValue * 16, as: UInt64.self)
  let end = table.load(fromByteOffset: object.rawValue * 16 + 8, as: UInt64.self)
  return UnsafeRawBufferPointer(memory(start, Int(end - start)))
}

/// The roots this installation enrolled: one, as Tessera release.
struct ProbeRoots: EnrolledSigningRoots {
  let enrolled: UnsafeRawBufferPointer
  func signerClass(ofRoot root: UnsafeRawBufferPointer) -> BootSignerClass? {
    guard root.count == enrolled.count else { return nil }
    for i in 0..<root.count where root[i] != enrolled[i] { return nil }
    return .tesseraRelease
  }
}

/// Memory the old kernel verifies signatures in.
var authorityWork: UnsafeMutableRawBufferPointer { memory(ramBase + 0x0280_0000, 0x10_0000) }

struct OldKernel: SoftRebootPlatform {
  let layout: SoftRebootLayout
  let carried: BootInfo
  var measurements: UpdateMeasurements<MachineTpm>
  var corruptCopy = false
  var appsPending = 1
  var steps: UInt64 = 0

  var reserved: UnsafeMutableRawBufferPointer {
    memory(reservedRange.base, Int(reservedRange.length))
  }

  func now() -> UInt64 { nanoseconds() }

  mutating func deliverTermination(deadline: UInt64) { steps |= 1 }
  func applicationsPending() -> Bool { appsPending > 0 }
  mutating func waitForApplications(until deadline: UInt64) {
    busyWait(nanoseconds: 1_000_000)
    appsPending -= 1
  }

  mutating func loadBootSet(slot: BootSlot) -> BootSetObjects? {
    guard slot == .b else { return nil }
    let stored = train(.archive)
    let loaded = memory(layout.bootSet.base, stored.count)
    for i in 0..<stored.count { loaded[i] = stored[i] }
    if corruptCopy { loaded[stored.count / 2] ^= 0x10 }
    steps |= 2
    return BootSetObjects(
      archive: UnsafeRawBufferPointer(loaded),
      signature: train(.archiveSignature))
  }

  /// The processors as `tarboot` reported them to this kernel. Nothing
  /// booted the probe's old kernel through `tarboot`, so, like the block it
  /// carries, the report is the harness's: the architecture's baseline,
  /// which the machine `run.sh` starts has.
  var features: UnsafeRawBufferPointer
  var baseline = true
  var admitted: AdmittedSoftRebootKernel? = nil
  var kernelRefusal: SoftRebootKernelRefusal? = nil
  var placed: PlacedSoftRebootKernel? = nil

  /// Step 2: the kernel image is admitted as `tarboot` admits one.
  mutating func admitKernelImage(
    bootSet: BootSetObjects, train: TarwinBoot.TarwinTrainVersion,
    signed: (_ kernel: UnsafeRawBufferPointer) -> Bool
  ) -> Bool {
    steps |= 2048
    admitted = nil
    let processor = SoftRebootProcessor(
      machine: elfMachine,
      trustedFeatures: baseline ? features : UnsafeRawBufferPointer(rebasing: features[0..<0]),
      baselineSupported: baseline, processVScale: bootVectorScale(machine: elfMachine))
    switch admitSoftRebootKernel(
      bootSet: bootSet.archive, train: train, processor: processor, signed: signed)
    {
    case .admitted(let kernel):
      admitted = kernel
      kernelRefusal = nil
      return true
    case .refused(let why):
      kernelRefusal = why
      return false
    }
  }

  mutating func unloadBootSet() {
    admitted = nil
    let loaded = memory(layout.bootSet.base, Int(layout.bootSet.length))
    for i in 0..<loaded.count { loaded[i] = 0 }
  }

  mutating func extendPCR12(bootSet: UnsafeRawBufferPointer, digest: Digest256) -> Bool {
    steps |= 4
    return measurements.extendPCR12(bootSet: bootSet, digest: digest)
  }

  mutating func quiesceDevices() -> Bool {
    // The probe's only device is the console, which holds no state.
    steps |= 8
    return true
  }
  mutating func stopProcesses() { steps |= 16 }
  /// The interrupt state the mask found, until it is put back.
  var interruptState: UInt64? = nil
  mutating func maskInterrupts() {
    let found = maskInterruptsSavingState()
    if interruptState == nil { interruptState = found }
    steps |= 32
  }
  mutating func parkSecondaryCPUs() -> Bool {
    steps |= 64
    return parkSecondary()
  }
  var refusePlacement = false

  // Step 3 undone: the second processor is started again through the
  // firmware interface and interrupts are put back as they were found. The
  // probe has no processes and its console holds no state.
  mutating func releaseSecondaryCPUs() {
    if secondaryHeld() { _ = startSecondary() }
    steps |= 128
  }
  mutating func unmaskInterrupts() {
    if let found = interruptState { restoreInterrupts(found) }
    interruptState = nil
    steps |= 256
  }
  mutating func resumeProcesses() -> Bool {
    steps |= 512
    return true
  }
  mutating func resumeDevices() -> Bool {
    steps |= 1024
    return true
  }

  mutating func prepareHandoff(bootSet: UnsafeRawBufferPointer, options: UInt64) -> SoftRebootHandoff? {
    guard !refusePlacement, let admitted else { return nil }
    // A new seed: the old one stirred with the clock. The third draw places
    // the kernel and is not handed on.
    var entropy = InlineArray<8, UInt64>(repeating: 0)
    var seed = InlineArray<3, UInt64>(repeating: 0)
    seed[0] = carried.entropy0
    seed[1] = probe_ticks()
    var placing = Digest256(w0: 0, w1: 0, w2: 0, w3: 0)
    for half in 0..<3 {
      seed[2] = UInt64(half)
      let span = seed.span
      let digest = span.withUnsafeBytes { SHA256.hash($0) }
      if half == 2 {
        placing = digest
        break
      }
      entropy[half * 4] = digest.w0
      entropy[half * 4 + 1] = digest.w1
      entropy[half * 4 + 2] = digest.w2
      entropy[half * 4 + 3] = digest.w3
    }
    // Step 3: the image is installed as `tarboot` installs one, relocated
    // for a virtual base drawn from the architecture's kernel positions.
    guard
      let placed = placeSoftRebootKernel(
        admitted, bootSet: bootSet, layout: layout, memory: MachineMemory(),
        physicalWord: placing.w0, virtualWord: placing.w1)
    else { return nil }
    self.placed = placed
    let kernel = placed.physical
    #if arch(x86_64)
      guard
        writeX64IdentityRoot(
          tables: memory(layout.translation.base, Int(layout.translation.length)),
          physical: layout.translation.base, limit: 1 << 32, gigabytePages: gigabytePages())
          != nil
      else { return nil }
    #endif
    guard
      let jump = SoftRebootJump(
        isa: isa, layout: layout, kernel: kernel, entryOffset: placed.entryOffset,
        processor: state(.bootProcessor),
        // QEMU virt wires VIRT_IRQCHIP_NUM_MSIS = 255, the machine fact the
        // rv64 trampoline needs for its implemented IMSIC array banks.
        rv64InterruptLastIdentity: 255)
    else { return nil }
    self.jump = jump
    return composeSoftRebootHandoff(
      reserved: reserved, layout: layout,
      oldMap: UnsafeRawBufferPointer(memory(stateAddress + UInt64(oldMapOffset), 8 * 32)),
      oldCount: carried.mapCount, kernel: kernel,
      released: PhysicalExtent(
        base: probe_image_start() & ~(pageSize - 1),
        length: ((probe_image_end() + pageSize - 1) & ~(pageSize - 1))
          - (probe_image_start() & ~(pageSize - 1))),
      kernelVirtual: placed.virtualBase, pageSize: pageSize,
      options: options, logAddress: logAddress, logSize: measurements.logUsed,
      entropy: entropy)
  }
  var jump: SoftRebootJump? = nil

  mutating func enterKernel(blockAddress: UInt64, quiesceStarted: UInt64) {
    guard let jump, jump.blockAddress == blockAddress else { return }
    setState(.quiesceStarted, quiesceStarted)
    cleanForOtherProcessors(stateAddress, 0x1_0000)
    tarwin_soft_reboot_install(jump.trampoline, jump.trampoline)
    #if arch(x86_64)
      // LASS, where the machine has it, makes the first low-half fetch of the
      // trampoline fault. The probe's entry wrapper poisons the integer
      // registers, then the upper-half kernel helper clears that one control
      // immediately before branching; the copied trampoline clears the rest.
      probe_enter_trampoline(jump.entry, jump.blockAddress, jump.third, jump.trampoline)
    #elseif arch(arm64)
      probe_enter_trampoline(
        jump.entry, jump.blockAddress, jump.third, jump.fourth, jump.trampoline)
    #else
      probe_enter_trampoline(
        jump.entry, jump.blockAddress, jump.third, jump.fourth, jump.trampoline, stateAddress)
    #endif
  }
}

/// The memory map the old kernel was booted with.
func writeOldMap() -> UInt64 {
  let map = memory(stateAddress + UInt64(oldMapOffset), 8 * 32)
  var count = 0
  func entry(_ base: UInt64, _ length: UInt64, _ kind: UInt32) {
    map.storeBytes(of: ramBase + base, toByteOffset: count * 32, as: UInt64.self)
    map.storeBytes(of: length, toByteOffset: count * 32 + 8, as: UInt64.self)
    map.storeBytes(of: kind, toByteOffset: count * 32 + 16, as: UInt32.self)
    map.storeBytes(of: UInt32(0), toByteOffset: count * 32 + 20, as: UInt32.self)
    count += 1
  }
  entry(0, 0x100_0000, 1)  // firmware and the running kernel
  entry(0x100_0000, 0x4000, 8)  // the running kernel's block and map
  entry(0x100_4000, 0xc000, 0)
  entry(0x101_0000, 0x1_0000, 7)  // the running kernel's boot set
  entry(0x102_0000, 0x1fe_0000, 0)
  entry(0x300_0000, 0x10_0000, 1)  // machine state and the event log
  entry(0x310_0000, 0xbf0_0000, 0)  // includes the memory reserved for soft reboot
  entry(0xf00_0000, 0x100_0000, 1)  // firmware tables
  return UInt64(count)
}

/// An event log as firmware hands it over: the header naming one SHA-256 bank.
func writeLogHeader() -> UInt64 {
  let log = memory(logAddress, logCapacity)
  for i in 0..<logCapacity { log[i] = 0 }
  let name: StaticString = "Spec ID Event03"
  let tail: InlineArray<17, UInt8> = [0, 0, 0, 0, 0, 2, 0, 2, 1, 0, 0, 0, 11, 0, 32, 0, 0]
  log[4] = 3
  log[28] = UInt8(name.utf8CodeUnitCount + 1 + 17)
  for i in 0..<name.utf8CodeUnitCount { log[32 + i] = name.utf8Start[i] }
  for i in 0..<17 { log[32 + name.utf8CodeUnitCount + 1 + i] = tail[i] }
  return UInt64(32 + name.utf8CodeUnitCount + 1 + 17)
}

@_cdecl("probe_main")
public func probeMain() -> Never {
  let page = memory(stateAddress, 4096)
  for i in 0..<4096 { page[i] = 0 }
  enterOldKernelState()
  put("SOFT-REBOOT-PROBE old kernel\n")

  // The machine: slot B armed with all of its tries, slot A confirmed.
  var slots = EncodedProtectedSlotStore(backend: MachineSlotVariable())
  let armed = ProtectedSlotConfiguration(
    active: 1, a: SlotState(tries: 0, confirmed: true), b: SlotState(tries: 3, confirmed: false))
  expect(slots.write(armed), 1)
  setState(.triesBefore, 3)
  setState(.oldKernelBase, probe_image_start())

  var carried = emptyBootInfo()
  carried.year = oldTrain.year
  carried.month = oldTrain.month
  carried.week = oldTrain.week
  carried.mapAddress = stateAddress + UInt64(oldMapOffset)
  carried.mapCount = writeOldMap()
  let tables = firmwareTable()
  carried.rsdp = tables.rsdp
  carried.deviceTree = tables.deviceTree
  carried.bootSet = ramBase + 0x101_0000
  carried.bootSetSize = 0x8000
  carried.entropy0 = 0x243f_6a88_85a3_08d3
  carried.entropy5 = 0x1319_8a2e_0370_7344
  carried.logAddress = logAddress
  carried.logSize = writeLogHeader()
  carried.kernelVirtual = 0xffff_ffff_8000_0000
  carried.kernelPhysical = probe_image_start() & ~UInt64(0xffff)
  carried.panicRecord = ramBase + 0xf00_0000
  carried.slot = 0
  carried.security = 1
  setState(.oldEntropy, carried.entropy0)

  expect(startSecondary() && secondaryRunning(), 2)

  // The train to reboot into: its manifest is authentic to the root this
  // installation enrolled, at the trusted instant, and to no other.
  let stored = train(.archive)
  let instant = Int64(littleEndian: train(.instant).loadUnaligned(as: Int64.self))
  let driver: StaticString = "drivers/virtio-blk"
  // The boot-storage driver policy outlives every authority made from it.
  let policy = UnsafeMutableRawPointer(bitPattern: UInt(ramBase + 0x027f_0000))!
    .bindMemory(to: UnsafeRawBufferPointer.self, capacity: 1)
  policy.initialize(
    to: UnsafeRawBufferPointer(start: driver.utf8Start, count: driver.utf8CodeUnitCount))
  guard let revocations = RevocationWireList(train(.revoked)) else { fail(3) }
  func makeAuthority(root: TrainObject, floor: UInt64) -> PlatformTrainAuthority<ProbeRoots> {
    guard
      let made = PlatformTrainAuthority(
        roots: ProbeRoots(enrolled: train(root)), trust: .certified, revocations: revocations,
        now: instant, securityFloor: floor,
        bootDrivers: UnsafeBufferPointer(start: policy, count: 1), work: authorityWork)
    else { fail(4) }
    return made
  }
  let authority = makeAuthority(root: .root, floor: 3)
  expect(authority.manifestAuthentic(train(.manifest), signature: train(.manifestSignature)), 12)
  expect(
    !makeAuthority(root: .stranger, floor: 3).manifestAuthentic(
      train(.manifest), signature: train(.manifestSignature)), 13)
  guard let manifest = TrainManifest(decoding: train(.manifest)) else { fail(14) }
  expect(manifest.train == newTrain && manifest.slot == .b, 15)
  let runningKernel = SHA256.hash(UnsafeRawBufferPointer(memory(probe_image_start(), 4096)))
  let running = RunningSystem(
    train: oldTrain, slot: .a, kernelDigest: runningKernel,
    systemCallTable: runningSystemCallTable, softRebootAvailable: true)
  let path = updatePath(manifest: manifest, running: running)
  expect(path == .softReboot, 5)

  guard
    let layout = SoftRebootLayout(
      reserved: reservedRange, bootSetSize: UInt64(stored.count), mapEntries: 16,
      pageSize: pageSize, translationPages: translationPages())
  else { fail(6) }
  let features = memory(ramBase + 0x027e_0000, baselineCPUFeatureSetByteCount(elfMachine))
  expect(writeBaselineCPUFeatureSet(elfMachine, into: features) == features.count, 33)
  var kernel = OldKernel(
    layout: layout, carried: carried,
    measurements: UpdateMeasurements(
      port: MachineTpm(), log: memory(logAddress, logCapacity), used: carried.logSize,
      initialSystemPCR: .init(repeating: 0), initialSoftRebootPCR: .init(repeating: 0)),
    features: UnsafeRawBufferPointer(features))
  // A boot set damaged on its way into reserved memory is refused before
  // anything is measured, consumed or stopped.
  kernel.corruptCopy = true
  let refused = softReboot(
    manifest: manifest, path: path, target: .b, running: running, carried: carried,
    terminationBudget: 100_000_000, authority: authority, slots: &slots, platform: &kernel)
  expect(refused == .aborted(.bootSetCorrupt), 7)
  expect(kernel.measurements.logUsed == carried.logSize && !kernel.measurements.stopped, 8)
  for i in 0..<32 { expect(page[pcrBankOffset + 12 * 32 + i] == 0, 9) }
  expect(slots.read() == armed, 10)
  expect(secondaryRunning(), 11)
  put("SOFT-REBOOT-PROBE damaged boot set refused\n")

  // So is one whose signer this installation never enrolled, and one below
  // the anti-rollback floor.
  kernel.corruptCopy = false
  kernel.appsPending = 1
  let unenrolled = softReboot(
    manifest: manifest, path: path, target: .b, running: running, carried: carried,
    terminationBudget: 100_000_000, authority: makeAuthority(root: .stranger, floor: 3),
    slots: &slots, platform: &kernel)
  expect(unenrolled == .aborted(.bootSetSignature), 16)
  kernel.appsPending = 1
  let rolledBack = softReboot(
    manifest: manifest, path: path, target: .b, running: running, carried: carried,
    terminationBudget: 100_000_000, authority: makeAuthority(root: .root, floor: 8),
    slots: &slots, platform: &kernel)
  expect(rolledBack == .aborted(.bootSetRollback), 17)
  expect(kernel.measurements.logUsed == carried.logSize && !kernel.measurements.stopped, 18)
  for i in 0..<32 { expect(page[pcrBankOffset + 12 * 32 + i] == 0, 19) }
  expect(slots.read() == armed, 28)
  expect(secondaryRunning(), 29)
  put("SOFT-REBOOT-PROBE unenrolled signer and rolled-back boot set refused\n")

  // So is a boot set whose kernel image needs what these processors do not
  // have: `tarboot` would not install it, so it is not measured or entered.
  kernel.appsPending = 1
  kernel.baseline = false
  let unfit = softReboot(
    manifest: manifest, path: path, target: .b, running: running, carried: carried,
    terminationBudget: 100_000_000, authority: authority, slots: &slots, platform: &kernel)
  expect(unfit == .aborted(.kernelImage) && kernel.kernelRefusal == .target, 34)
  kernel.baseline = true
  expect(kernel.measurements.logUsed == carried.logSize && !kernel.measurements.stopped, 35)
  for i in 0..<32 { expect(page[pcrBankOffset + 12 * 32 + i] == 0, 36) }
  expect(slots.read() == armed, 37)
  expect(secondaryRunning(), 38)
  put("SOFT-REBOOT-PROBE kernel image these processors cannot run refused\n")

  // Step 3 undone on this machine (UP-048): a processor parked for a jump
  // that is not made runs again, and interrupts are as they were found.
  kernel.maskInterrupts()
  expect(kernel.parkSecondaryCPUs() && secondaryHeld(), 31)
  kernel.releaseSecondaryCPUs()
  kernel.unmaskInterrupts()
  expect(secondaryRunning() && kernel.interruptState == nil, 32)
  put("SOFT-REBOOT-PROBE parked processor released\n")

  kernel.appsPending = 1
  let outcome = softReboot(
    manifest: manifest, path: path, target: .b, running: running, carried: carried,
    terminationBudget: 100_000_000, authority: authority, slots: &slots, platform: &kernel)
  // Reaching here means the new kernel was not entered.
  switch outcome {
  case .entered: fail(20)
  case .aborted: fail(21)
  case .fullRebootRequired(let failure):
    switch failure {
    case .measurement: fail(22)
    case .slotSelection: fail(23)
    case .quiesce: fail(24)
    case .parking: fail(25)
    case .placement: fail(26)
    case .bootBlock: fail(27)
    }
  case .resetRequired: fail(30)
  }
}
