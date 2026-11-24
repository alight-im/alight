import Foundation
import KCore
import Tarboot
import TarwinArchHostedMachine
import TarwinBoot
import TarwinUpdate
import TarwinUpdateAuthority
import TarwinUpdateHosted
import Testing

/// Applications that acknowledge the termination event one wait at a time,
/// each wait taking `waitTicks` of the machine counter.
struct HostedApplications: SoftRebootLifecycle {
  let machine: HostedMachine
  var pending = 2
  var waitTicks: UInt64 = 1_000_000
  var deadline: UInt64?
  var stopped = false

  mutating func deliverTermination(deadline: UInt64) { self.deadline = deadline }
  func applicationsPending() -> Bool { pending > 0 }
  mutating func waitForApplications(until deadline: UInt64) {
    _ = machine.advanceCounter(by: waitTicks)
    pending -= 1
  }
  mutating func stopProcesses() { stopped = true }
  mutating func resumeProcesses() -> Bool {
    stopped = false
    return true
  }
}

struct HostedDevices: SoftRebootDevices {
  var refuses = false
  var quiesced = false
  mutating func quiesceDevices() -> Bool {
    quiesced = !refuses
    return quiesced
  }
  mutating func resumeDevices() -> Bool {
    quiesced = false
    return true
  }
}

enum HostedSystemError: Error { case notRun }

final class Counter: @unchecked Sendable {
  private let value = KernelAtomicUInt64(0)
  func set() { value.storeSeqCst(1) }
  var isSet: Bool { value.loadSeqCst() != 0 }
  func add() { _ = value.wrappingAddAcquire(1) }
  var total: UInt64 { value.loadSeqCst() }
}

/// A four-CPU hosted machine running the old train with the fixture's train
/// installed and armed in slot B: 31 MiB of memory above 1 MiB, with the
/// map `tarboot` handed over, the event log and the range kept for soft
/// reboot.
final class HostedSystem {
  static let memoryBase: UInt64 = 0x10_0000
  static let reserved = PhysicalExtent(base: 0x100_0000, length: 0x100_0000)
  static let ownImage = PhysicalExtent(base: 0x10_0000, length: 0x8_0000)
  static let logAddress: UInt64 = 0x1f_0000
  static let logCapacity: UInt64 = 0x8000
  static let bootTime: UInt64 = 5_000_000_000

  let device: Device
  /// The processors as `tarboot` found them: the x64 baseline.
  let features: UnsafeMutableRawBufferPointer
  var kernelRefusal: SoftRebootKernelRefusal?
  let world: InstallWorld
  let domain: HostedResetDomain
  let memory: HostedPhysicalMemory
  let machine: HostedMachine
  var carried: BootInfo
  var tpm = ModelTpm()
  var lifecycle: HostedApplications?
  var devices: HostedDevices?
  var placedKernel: PlacedSoftRebootKernel?
  var refusal: HostedKernelEntryRefusal?
  /// Whether the rebooting CPU had interrupts masked when the sequence
  /// returned.
  var maskedAfterReboot: Bool?
  private let done = Counter()
  let work = Counter()
  private var threads: [HostedCPUThread] = []

  /// `maskedCPU` never unmasks interrupts, so it cannot be parked.
  init(maskedCPU: Int? = nil, device: Device = Device(kernelFor: .x64)) throws {
    self.device = device
    features = .allocate(
      byteCount: baselineCPUFeatureSetByteCount(ElfMachine.x64), alignment: 8)
    try #require(writeBaselineCPUFeatureSet(ElfMachine.x64, into: features) == features.count)
    world = InstallWorld(device.fixture)
    let fixture = device.fixture
    var snapshots = world.volumes
    let world = self.world
    let installed = device.withAuthority { authority in
      fixture.manifest.withUnsafeBytes { manifest in
        fixture.signature.withUnsafeBytes { signature in
          fixture.bootSet.withUnsafeBytes { archive in
            fixture.bootSetSignature.withUnsafeBytes { bootSetSignature in
              fixture.delta.withUnsafeBytes { delta in
                installTrain(
                  manifest: manifest, signature: signature,
                  bootSet: BootSetObjects(archive: archive, signature: bootSetSignature),
                  delta: delta, running: fixture.running, authority: authority,
                  drivers: world.drivers, snapshots: &snapshots, bootSets: &world.bootSets,
                  slots: &world.slots)
              }
            }
          }
        }
      }
    }
    try #require(installed == .installed(slot: .b, path: .softReboot))

    domain = try #require(HostedResetDomain(reservedBytes: 0x1f0_0000))
    memory = try #require(HostedPhysicalMemory(domain: domain, base: Self.memoryBase))
    let map = encodeMap([
      (0, 0x10_0000, 1),  // firmware
      (0x10_0000, 0x10_0000, 1),  // the running kernel and the event log
      (0x20_0000, 0x2000, 8),  // the running kernel's block and map
      (0x20_2000, 0xe000, 0),
      (0x21_0000, 0x1_0000, 7),  // the running kernel's boot set
      (0x22_0000, 0x1de_0000, 0),
    ])
    try #require(memory.bytes(PhysicalExtent(base: 0x20_1000, length: UInt64(map.count))))
      .copyBytes(from: map)
    let spec =
      Array("Spec ID Event03".utf8) + [0] + [0, 0, 0, 0, 0, 2, 0, 2, 1, 0, 0, 0, 11, 0, 32, 0, 0]
    var header = [UInt8](repeating: 0, count: 32)
    header[4] = 3
    header[28] = UInt8(spec.count)
    header += spec
    try #require(
      memory.bytes(PhysicalExtent(base: Self.logAddress, length: UInt64(header.count)))
    ).copyBytes(from: header)
    carried = carriedBootInfo(fixture.running.train)
    carried.mapAddress = 0x20_1000
    carried.mapCount = 6
    carried.bootSet = 0x21_0000
    carried.logAddress = Self.logAddress
    carried.logSize = UInt64(header.count)
    carried.kernelPhysical = Self.ownImage.base

    machine = try #require(
      HostedMachine(cpuCount: 4, counter: .manual(start: Self.bootTime), resetDomain: domain))
    let running = Counter()
    let (machine, work, done) = (self.machine, self.work, self.done)
    for cpu in 1...3 {
      let thread = try #require(
        machine.start(cpu: cpu) {
          if cpu != maskedCPU { machine.restoreInterrupts(0) }
          running.add()
          while !done.isSet {
            work.add()
            machine.pollInterrupts()
          }
        })
      threads.append(thread)
    }
    while running.total < 3 { usleep(100) }
  }

  /// The old kernel's soft reboot into the installed train, on CPU 0.
  func reboot(
    devices: HostedDevices = HostedDevices(), parkBound: UInt64 = 5_000_000_000
  ) throws -> SoftRebootOutcome {
    try reboot(parkBound: parkBound, devices: { devices }) { self.devices = $0 }
  }

  /// The same with the device step `make` builds on the rebooting CPU;
  /// `finished` sees it as the sequence left it.
  func reboot<D: SoftRebootDevices & ~Copyable>(
    parkBound: UInt64 = 5_000_000_000, devices make: () -> D?, finished: (borrowing D) -> Void
  ) throws -> SoftRebootOutcome {
    let fixture = device.fixture
    let carried = self.carried
    return try run(parkBound: parkBound, devices: make, finished: finished) {
      authority, slots, platform in
      softReboot(
        manifest: fixture.decoded, path: .softReboot, target: .b, running: fixture.running,
        carried: carried, terminationBudget: 100_000_000, authority: authority,
        slots: &slots, platform: &platform)
    }
  }

  /// `operation` on CPU 0 with the platform of this system.
  func run<D: SoftRebootDevices & ~Copyable, R>(
    parkBound: UInt64 = 5_000_000_000, devices make: () -> D?, finished: (borrowing D) -> Void,
    _ operation: (
      borrowing PlatformTrainAuthority<Roots>, inout ModelSlots,
      inout HostedSoftRebootPlatform<HostedApplications, D, ModelBootSets, ModelTpm>
    ) -> R
  ) throws -> R {
    let fixture = device.fixture
    let outcome = machine.run(cpu: 0) { () -> R? in
      machine.restoreInterrupts(0)
      guard let devices = make(),
        var platform = HostedSoftRebootPlatform(
          machine: machine, memory: memory, reserved: Self.reserved, carried: carried,
          ownImage: Self.ownImage, pageSize: 4096, bootSetSize: fixture.decoded.bootSetSize,
          logCapacity: Self.logCapacity,
          processor: SoftRebootProcessor(
            machine: ElfMachine.x64, trustedFeatures: UnsafeRawBufferPointer(features),
            baselineSupported: true, processVScale: bootVectorScale(machine: ElfMachine.x64)),
          port: tpm, initialSystemPCR: .init(repeating: 0),
          initialSoftRebootPCR: .init(repeating: 0),
          lifecycle: HostedApplications(machine: machine), devices: devices,
          store: world.bootSets, parkBound: parkBound)
      else { return nil }
      let outcome = device.withAuthority { authority in
        operation(authority, &world.slots, &platform)
      }
      tpm = platform.measurements.port
      lifecycle = platform.lifecycle
      finished(platform.devices)
      placedKernel = platform.placedKernel
      kernelRefusal = platform.kernelRefusal
      refusal = platform.refusal
      maskedAfterReboot = machine.interruptsMasked
      return outcome
    }
    guard let ran = outcome, let result = ran else { throw HostedSystemError.notRun }
    return result
  }

  var softRebootPCR: InlineArray<32, UInt8> {
    var value = InlineArray<32, UInt8>(repeating: 0)
    for i in 0..<32 { value[i] = tpm.pcrs[12][i] }
    return value
  }

  /// What the kernel of `train` makes of how it was entered.
  func arrive(
    as train: TarwinTrainVersion? = nil, history: [TarwinTrainVersion]? = nil
  ) -> HostedSoftRebootArrivalResult {
    let window = history ?? [device.fixture.running.train, device.fixture.decoded.train]
    return window.withUnsafeBufferPointer {
      acceptHostedSoftReboot(
        memory: memory, machine: ElfMachine.x64,
        currentTrain: train ?? device.fixture.decoded.train, trainHistory: $0,
        softRebootPCR: softRebootPCR, initialPCR: .init(repeating: 0))
    }
  }

  func shutDown() {
    done.set()
    _ = machine.powerOff()
    threads.forEach { $0.join() }
  }

  deinit { features.deallocate() }
}

@Suite struct HostedSoftRebootTests {
  @Test func anInstalledTrainIsEnteredWithoutFirmwareAndItsKernelAcceptsTheEntry() throws {
    let system = try HostedSystem()
    defer { system.shutDown() }
    let fixture = system.device.fixture
    #expect(try system.reboot() == .entered)
    #expect(system.refusal == nil)
    #expect(system.machine.hasEnteredNextKernel)
    #expect(!system.machine.isReset)
    #expect(system.domain.takeResetIndication() == nil)
    #expect(system.lifecycle?.pending == 0 && system.lifecycle?.stopped == true)
    #expect(system.devices?.quiesced == true)
    // The CPUs of the old kernel execute nothing more of it.
    for cpu in 1...3 { while !system.machine.isStopped(cpu) { usleep(100) } }
    let halted = system.work.total
    usleep(5_000)
    #expect(system.work.total == halted)
    // The slot's try was consumed as `tarboot` consumes it.
    let slots = try #require(system.world.slots.configuration)
    #expect(slots.active == BootSlot.b.rawValue && slots.b.tries == 2 && !slots.b.confirmed)

    // The next kernel: a new machine on the same memory and counter.
    let jumped = system.machine.counter()
    let next = try #require(
      HostedMachine(cpuCount: 4, counter: .manual(start: jumped), resetDomain: system.domain))
    guard case .accepted(let arrival) = system.arrive() else {
      Issue.record("the entered kernel refused its entry")
      return
    }
    #expect(arrival.entry.cpu == 0 && arrival.entry.heldCPUs == 3)
    #expect(arrival.entry.quiesceStarted <= jumped)
    #expect(arrival.entry.quiesceStarted >= HostedSystem.bootTime + 2 * 1_000_000)
    let running = fixture.running.train
    #expect(
      arrival.info.year == running.year && arrival.info.month == running.month
        && arrival.info.week == running.week)
    #expect(arrival.info.slot == BootSlot.b.rawValue && arrival.info.panicRecord == 0)
    #expect(arrival.info.bootSetSize == UInt64(fixture.bootSet.count))
    // The kernel was installed where the block says, relocated for the
    // virtual base the block names, at one of the positions `tarboot` draws
    // from, and neither base can be read off the seed it was handed.
    let placed = try #require(system.placedKernel)
    #expect(arrival.kernel == placed.physical)
    #expect(arrival.info.kernelPhysical == placed.physical.base)
    #expect(arrival.info.kernelVirtual == placed.virtualBase)
    let positions = try #require(KernelPositions(machine: ElfMachine.x64))
    #expect(positions.region.contains(placed.virtualBase))
    #expect(HostedSystem.reserved.contains(arrival.kernel))
    let loaded = try #require(
      system.memory.bytes(
        PhysicalExtent(base: arrival.info.bootSet, length: arrival.info.bootSetSize)))
    #expect(Array(loaded) == fixture.bootSet)
    // The entry is read once.
    guard case .refused(.noEntry) = system.arrive() else {
      Issue.record("the entry was reported twice")
      return
    }

    // The next kernel starts the held CPUs itself and mounts the system
    // snapshot its boot set names.
    let started = Counter()
    for cpu in 1...3 { try #require(next.start(cpu: cpu) { started.add() }).join() }
    #expect(started.total == 3)
    let initOfNewTrain = withSystemMount(system.world.diskB, root: fixture.targetRoot) {
      readFile($0, ["bin", "init"])
    }
    #expect(initOfNewTrain == initOfTarget)
    // §29.3 step 4, on the counter the jump did not reset.
    _ = next.advanceCounter(by: 400_000_000)
    #expect(arrival.withinTarget(servicesRunning: next.counter()))
    _ = next.advanceCounter(by: softRebootServicesBudget)
    #expect(!arrival.withinTarget(servicesRunning: next.counter()))
  }

  @Test func aDeviceThatWillNotQuiesceEndsInARebootThroughFirmwareIntoTheArmedSlot() throws {
    let system = try HostedSystem()
    defer { system.shutDown() }
    #expect(try system.reboot(devices: HostedDevices(refuses: true)) == .fullRebootRequired(.quiesce))
    #expect(!system.machine.hasEnteredNextKernel)
    #expect(system.domain.kernelEntryCount == 0)
    // PCR 12 names the new boot set, so this kernel cannot go on as it was.
    #expect(system.tpm.pcrs[12] != [UInt8](repeating: 0, count: 32))
    let reset = system.machine.run(cpu: 0) { system.machine.reset(.warm) }
    #expect(reset == true)
    #expect(system.domain.takeResetIndication() != nil)
    guard case .refused(.noEntry) = system.arrive() else {
      Issue.record("a boot through firmware was taken for a soft reboot")
      return
    }
    #expect(selectProtectedBootSlot(&system.world.slots, recoveryRequested: false) == .slot(.b))
  }

  @Test func aProcessorThatCannotBeParkedIsNeverLeftRunningUnderTheNextKernel() throws {
    let system = try HostedSystem(maskedCPU: 2)
    defer { system.shutDown() }
    #expect(try system.reboot(parkBound: 20_000_000) == .fullRebootRequired(.parking))
    #expect(!system.machine.hasEnteredNextKernel)
    #expect(system.domain.kernelEntryCount == 0)
    // What step 3 had stopped runs again for the shutdown in order (UP-048).
    #expect(system.lifecycle?.stopped == false)
    #expect(system.devices?.quiesced == false)
    #expect(system.machine.parkedCPUCount == 0)
    #expect(system.maskedAfterReboot == false)
    let before = system.work.total
    while system.work.total == before { usleep(100) }
    guard case .refused(.noEntry) = system.arrive() else {
      Issue.record("an entry was recorded without a jump")
      return
    }
  }

  /// §33.4 with §33.6: the entered kernel's window is the one its train's
  /// change log gives it, so it accepts a producer the log records among the
  /// 52 trains ending at its own and no other (UP-039).
  @Test func theEnteredKernelTakesItsWindowFromItsTrainsChangeLog() throws {
    let producer = try HostedSystem().device.fixture.running.kernelTrain
    // The releases since the producer's train: the log of the kernel entered
    // 51 trains later still reaches it, the next train's no longer does.
    var released = [producer]
    for candidate in trainSequence(400) where released.count < 53 && producer.precedes(candidate) {
      released.append(candidate)
    }
    try #require(released.count == 53)
    for (kernel, reaches) in [(51, true), (52, false)] {
      let system = try HostedSystem()
      #expect(try system.reboot() == .entered)
      let log = changeLog(recording: Array(released[...kernel]))
      let window = try #require(
        log.withUnsafeBytes { changeLogTrainWindow($0, endingAt: released[kernel]) })
      let arrival = acceptHostedSoftReboot(
        memory: system.memory, machine: ElfMachine.x64, window: window, softRebootPCR: system.softRebootPCR,
        initialPCR: .init(repeating: 0))
      switch arrival {
      case .accepted(let arrived): #expect(reaches && arrived.info.security & 0x10 != 0)
      case .refused(let refusal): #expect(!reaches && refusal == .handoff)
      }
      system.shutDown()
    }
  }

  @Test func theEnteredKernelRefusesWhatWasNotMeasuredOrIsOutsideItsWindow() throws {
    // A device that was not quiesced wrote into the installed kernel's code.
    var system = try HostedSystem()
    #expect(try system.reboot() == .entered)
    let kernel = try #require(system.placedKernel)
    try #require(system.memory.bytes(kernel.physical))[Int(kernel.entryOffset)] ^= 1
    guard case .refused(.kernelImage) = system.arrive() else {
      Issue.record("a changed kernel image was accepted")
      return
    }
    system.shutDown()

    // The boot set in memory is not the one PCR 12 was extended with.
    system = try HostedSystem()
    #expect(try system.reboot() == .entered)
    let layout = try #require(
      SoftRebootLayout(
        reserved: HostedSystem.reserved, bootSetSize: system.device.fixture.decoded.bootSetSize,
        mapEntries: system.carried.mapCount + 8, pageSize: 4096))
    try #require(system.memory.bytes(layout.bootSet))[7] ^= 0x40
    guard case .refused(.measurement) = system.arrive() else {
      Issue.record("an unmeasured boot set was accepted")
      return
    }
    system.shutDown()

    // The TPM does not hold what the log replays to.
    system = try HostedSystem()
    #expect(try system.reboot() == .entered)
    system.tpm.pcrs[12][0] ^= 1
    guard case .refused(.measurement) = system.arrive() else {
      Issue.record("a log the TPM does not confirm was accepted")
      return
    }
    system.shutDown()

    // A kernel whose 52-train window does not reach back to the producer
    // (§33.4).
    system = try HostedSystem()
    #expect(try system.reboot() == .entered)
    let later = trainSequence(60)
    guard case .refused(.handoff) = system.arrive(as: later[59], history: Array(later[8...])) else {
      Issue.record("a block from outside the window was accepted")
      return
    }
    system.shutDown()
  }

  /// §29.3 step 2: a boot set whose kernel image `tarboot` would not
  /// install is not entered, and the running system goes on as it was:
  /// nothing was measured, nothing stopped and the slot keeps its tries.
  @Test func aBootSetWhoseKernelImageTarbootWouldRefuseIsNotEntered() throws {
    let other = makeFixture().running.train
    for (device, why) in [
      (Device(kernelFor: .x64, kernelTrain: other), SoftRebootKernelRefusal.train),
      (Device(kernelFor: .aarch64), .image),
      (Device(kernelFor: .x64, userSignedKernel: true), .signature),
    ] {
      let system = try HostedSystem(device: device)
      defer { system.shutDown() }
      let before = try #require(system.world.slots.configuration)
      #expect(try system.reboot() == .aborted(.kernelImage))
      #expect(system.kernelRefusal == why)
      #expect(system.tpm.pcrs[12] == [UInt8](repeating: 0, count: 32))
      #expect(system.devices?.quiesced == false && system.lifecycle?.stopped == false)
      #expect(system.domain.kernelEntryCount == 0 && system.placedKernel == nil)
      let slots = try #require(system.world.slots.configuration)
      #expect(slots.b.tries == before.b.tries && slots.active == before.active)
      // The reserved copy is gone.
      let layout = try #require(
        SoftRebootLayout(
          reserved: HostedSystem.reserved, bootSetSize: device.fixture.decoded.bootSetSize,
          mapEntries: system.carried.mapCount + 8, pageSize: 4096))
      #expect(try #require(system.memory.bytes(layout.bootSet)).allSatisfy { $0 == 0 })
    }
  }

  /// A kernel that is entered as its boot set's member, and checks its
  /// entry after it has stored into its data, holds only what it has not
  /// written to the boot set's kernel (UP-045).
  @Test func aKernelThatWroteItsDataIsHeldToTheImageItHasNotWritten() throws {
    let system = try HostedSystem()
    defer { system.shutDown() }
    #expect(try system.reboot() == .entered)
    guard case .accepted(let arrived) = system.arrive() else {
      Issue.record("the entry was refused")
      return
    }
    // Such a kernel: the member's bytes themselves at the kernel's address.
    let member = try #require(
      system.device.fixture.bootSet.withUnsafeBytes { kernelImage(ofBootSet: $0) })
    let kernel = PhysicalExtent(base: arrived.kernel.base, length: UInt64(member.size))
    try #require(kernel.length >= 4)
    let image = try #require(system.memory.bytes(kernel))
    image.copyBytes(
      from: system.device.fixture.bootSet[member.offset..<(member.offset + member.size)])
    let unwritten = kernel.length / 2
    func accept(unwritten: UInt64?) -> SoftRebootArrivalRefusal? {
      let window = [system.device.fixture.running.train, system.device.fixture.decoded.train]
      let result = window.withUnsafeBufferPointer {
        acceptSoftReboot(
          blockAddress: arrived.entry.blockAddress, memory: system.memory,
          currentTrain: system.device.fixture.decoded.train, trainHistory: $0,
          softRebootPCR: system.softRebootPCR, initialPCR: .init(repeating: 0),
          unwrittenImageBytes: unwritten)
      }
      if case .refused(let why) = result { return why }
      return nil
    }
    // The kernel stored into its data.
    image[Int(kernel.length) - 1] ^= 0x5a
    #expect(accept(unwritten: nil) == .kernelImage)
    #expect(accept(unwritten: unwritten) == nil)
    // Something else wrote into its code.
    image[Int(unwritten) - 1] ^= 1
    #expect(accept(unwritten: unwritten) == .kernelImage)
    image[Int(unwritten) - 1] ^= 1
    // More than the boot set's kernel holds, or nothing, is no comparison.
    #expect(accept(unwritten: kernel.length + 1) == .kernelImage)
    #expect(accept(unwritten: 0) == .kernelImage)
    // A block that is not memory of the machine.
    let outside = system.memory.extent.end
    let window = [system.device.fixture.decoded.train]
    let result = window.withUnsafeBufferPointer {
      acceptSoftReboot(
        blockAddress: outside, memory: system.memory,
        currentTrain: system.device.fixture.decoded.train, trainHistory: $0,
        softRebootPCR: system.softRebootPCR, initialPCR: .init(repeating: 0))
    }
    guard case .refused(.blockOutsideMemory) = result else {
      Issue.record("a block outside the machine was read")
      return
    }
  }
}
