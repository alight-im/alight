#if os(Linux) && arch(x86_64)
import Glibc
import Synchronization
import TVMM
import TarwinBoot

// One x64 machine on a Linux host: tvmm's machine (the runtime, the PCI
// bridge, the virtio devices, the vCPU backend and the machine owner) over
// a host call gate (KVM, or Tarwin's own hypervisor code in the VMX machine
// monitor). What is booted in it is the caller's: `HostMachine.run` builds
// the machine, has the caller install its boot image in guest memory, and
// runs it.
//
// The machine: RAM from zero, a virtio console in slot 1, virtio disks
// from slot 2, the ECAM segment and the PCI memory window below 4 GiB, the
// in-kernel local APIC, and ACPI power control. Nothing else exists: no
// legacy platform devices, no interrupt lines.

/// What every guest of the machine configures.
public struct HostMachineConfiguration {
  public var memoryBytes: UInt64
  public var cpus = 1
  /// Disk image paths, in attach order.
  public var disks: [String] = []
  /// Where the guest's console writes, and where it reads (nil: no input).
  public var consoleOutput: Int32 = 1
  public var consoleInput: Int32?
  /// The embedder's hold on the running machine, if it wants one.
  public var control: HostMachineControl?

  public init(memoryBytes: UInt64) { self.memoryBytes = memoryBytes }
}

/// An embedder's hold on a machine from outside its vCPU threads: it can
/// read guest memory and stop the machine while `HostMachine.run` runs it.
/// Before the machine runs and after it ended, reads return nil and `stop`
/// does nothing.
public final class HostMachineControl: Sendable {
  private struct Attached: @unchecked Sendable {
    var machine: TvmmNativeMachine?
    var ram: GuestRam?
  }
  private let attached = Mutex(Attached())

  public init() {}

  func attach(machine: TvmmNativeMachine, ram: GuestRam) {
    attached.withLock { $0 = Attached(machine: machine, ram: ram) }
  }
  func detach() { attached.withLock { $0 = Attached() } }

  /// `count` bytes of guest memory at `guestAddress`; nil when the machine
  /// is not running or the range is not all RAM.
  public func read(guestAddress: UInt64, count: Int) -> [UInt8]? {
    attached.withLock { state in
      guard let ram = state.ram, count > 0, ram.pointer(guestAddress, UInt64(count)) != nil
      else { return nil }
      return ram.read(guestAddress, count: count)
    }
  }

  /// End the machine: `HostMachine.run` returns `.stopped` unless something
  /// ended it first. False when no machine is running.
  @discardableResult public func stop() -> Bool {
    attached.withLock { state in
      guard let machine = state.machine else { return false }
      machine.stop()
      return true
    }
  }
}

/// What the machine's builder gives the boot-image installer.
struct HostMachineParts {
  let ram: GuestRam
  let topology: MachineCpuTopology
  let power: TvmmX64PowerControl
}

/// How the first vCPU enters the guest.
struct HostMachineEntry {
  var entry: UInt64
  var state: TarwinBootEntryState
  var system: TvmmX64SystemState?
  /// Integer registers the entry convention sets besides `state`.
  var registers: [(index: Int, value: UInt64)] = []
}

enum HostMachine {
  static var ecam: GuestAperture { .init(base: 0xe000_0000, length: 1 << 20) }
  static var pciMemory: GuestAperture { .init(base: 0xe010_0000, length: 0x0ff0_0000) }
  static let queueSize: UInt16 = 256

  /// Build the machine, have `install` put the boot image in its memory,
  /// and run it on the calling thread until the machine ends.
  static func run<Gate: TvmmHostGate>(
    _ configuration: HostMachineConfiguration, gate: Gate,
    install: (HostMachineParts) -> Result<HostMachineEntry, LinuxGuestError>
  ) -> Result<TvmmMachineEnd, LinuxGuestError> {
    // One aperture of RAM below the ECAM segment. Every vCPU has an xAPIC
    // identifier, which bounds their number.
    guard configuration.memoryBytes % 4096 == 0, configuration.memoryBytes >= 64 << 20,
      configuration.memoryBytes <= ecam.base
    else { return .failure(.configuration("memory must be 64 MiB to 3584 MiB")) }
    guard configuration.cpus >= 1, configuration.cpus <= 254 else {
      return .failure(.configuration("1 to 254 vCPUs"))
    }
    guard configuration.disks.count <= 29 else {
      return .failure(.configuration("at most 29 disks"))
    }
    // The guest's CPUs are threads of this process: their number is not
    // bound by the host's, so the host is described as the guest sees it.
    let count = configuration.cpus
    guard
      let geometry = MachineCpuGeometry(sockets: 1, coresPerSocket: count, threadsPerCore: 1),
      let topology = MachineCpuTopology(
        architecture: .x64, hostCount: count, hostGeometry: geometry, hostCommonFeatures: 0,
        geometry: geometry, bootCount: count, selectedFeatures: 0),
      let power = TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x604),
      let bridge = VirtioPCIBridge(aperture: pciMemory)
    else { return .failure(.host) }

    let hypervisor = TvmmNativeHypervisor(gate: gate)
    let machineHandle: UInt64
    switch hypervisor.createMachine(
      TvmmMachineConfiguration(
        architecture: .x64, addressBits: 48, cpuFeatures: 0, nested: false, confidential: false))
    {
    case .failure(let error): return .failure(.hypervisor(error))
    case .success(let handle): machineHandle = handle
    }
    var handles = [machineHandle]
    defer { for handle in handles.reversed() { gate.close(handle: handle) } }

    let ramAperture = GuestAperture(base: 0, length: configuration.memoryBytes)
    guard let memoryHandle = gate.createMemory(length: ramAperture.length),
      let bytes = gate.bytes(ofMemory: memoryHandle)
    else { return .failure(.host) }
    handles.append(memoryHandle)
    if case .failure(let error) = hypervisor.map(
      machine: machineHandle, memory: memoryHandle, offset: 0, length: ramAperture.length,
      guestAddress: 0, permissions: [.read, .write, .execute])
    {
      return .failure(.hypervisor(error))
    }
    let ram = GuestRam(aperture: ramAperture, base: bytes.baseAddress!)

    let lane = Lane()
    func deliver(slot: Int) -> (UInt64, UInt32) -> Bool {
      { message, data in
        let interrupt = TvmmInterrupt.message(
          first: message, second: UInt64(data), third: UInt64(slot) << 3)
        if case .success = hypervisor.inject(machine: machineHandle, interrupt) { return true }
        return false
      }
    }

    // Devices.
    let console = ConsolePort(
      memory: ram, lane: lane, output: configuration.consoleOutput, deliver: deliver(slot: 1))
    guard let consoleDevice = VirtioConsole(queueSize: queueSize, vectors: 3, host: console),
      bridge.install(consoleDevice.function, slot: 1)
    else { return .failure(.host) }
    console.device = consoleDevice
    defer { console.stop() }
    var disks: [DiskImage] = []
    defer { for disk in disks { disk.device = nil } }
    for (index, path) in configuration.disks.enumerated() {
      let slot = 2 + index
      guard
        let disk = DiskImage(path: path, memory: ram, lane: lane, deliver: deliver(slot: slot))
      else { return .failure(.disk(path)) }
      guard
        let device = VirtioBlock(
          queueSize: queueSize, queues: 1, vectors: 2, backing: disk.features, host: disk),
        bridge.install(device.function, slot: slot)
      else { return .failure(.host) }
      disk.device = device
      disks.append(disk)
    }

    // The boot image.
    let boot: HostMachineEntry
    switch install(HostMachineParts(ram: ram, topology: topology, power: power)) {
    case .failure(let error): return .failure(error)
    case .success(let entry): boot = entry
    }

    // The machine. Its first vCPU belongs to this thread; each other one
    // to a thread of its own, which makes it, waits for the runtime, and
    // runs it. The guest starts those CPUs itself.
    let machine = TvmmNativeMachine(
      hypervisor: hypervisor, handle: machineHandle, topology: topology, lane: lane)
    let cpu: TvmmNativeCpu
    switch machine.makeCpu(index: 0) {
    case .failure(let error): return .failure(.hypervisor(error))
    case .success(let made): cpu = made
    }
    handles.append(cpu.handle)

    let others = Others()
    var threads: [HostThread] = []
    // Registered after the handles' release, so it runs before it: no
    // vCPU is closed under a thread that still runs it.
    defer {
      lane.serialized {
        if others.phase == .making { others.phase = .abandoned }
        lane.wakeAll()
      }
      for thread in threads { thread.join() }
    }
    // The machine serializes itself on the lane, so its threads share it.
    let shared = Shared(machine)
    for index in 1..<count {
      let thread = HostThread {
        let machine = shared.machine
        let made = machine.makeCpu(index: index)
        let run: Bool = lane.serialized {
          if case .success(let cpu) = made { others.handles.append(cpu.handle) }
          others.answered += 1
          lane.wakeAll()
          while others.phase == .making { lane.sleep() }
          if case .success = made { return others.phase == .running }
          return false
        }
        if run { _ = machine.runCpu(index: index) }
      }
      guard let thread else { return .failure(.host) }
      threads.append(thread)
    }
    lane.serialized { while others.answered < threads.count { lane.sleep() } }
    handles.append(contentsOf: lane.serialized { others.handles })
    guard let bootCpus = machine.bootCpus(),
      let runtime = TvmmMachineRuntime(
        topology: topology, ram: ramAperture, ecam: ecam, pciMemory: pciMemory, executable: [],
        bridge: bridge, bootCpus: bootCpus, power: power)
    else { return .failure(.host) }
    let prepared = lane.serialized {
      runtime.prepareInitialBoot(entry: boot.entry, state: boot.state, system: boot.system)
        && boot.registers.allSatisfy { cpu.writeIntegerRegister($0.index, value: $0.value) }
    }
    guard prepared, machine.attach(runtime) else { return .failure(.host) }
    lane.serialized {
      others.phase = .running
      lane.wakeAll()
    }

    if let input = configuration.consoleInput, !console.read(from: input) {
      return .failure(.host)
    }
    if let control = configuration.control {
      control.attach(machine: machine, ram: ram)
    }
    // Before the vCPU threads are joined and the memory is released.
    defer { configuration.control?.detach() }
    switch machine.runCpu(index: 0) {
    case .machine(let end): return .success(end)
    case .notRunnable: return .failure(.host)
    }
  }
}

private final class Shared: @unchecked Sendable {
  let machine: TvmmNativeMachine
  init(_ machine: TvmmNativeMachine) { self.machine = machine }
}

/// What the first vCPU's thread and the others agree on, on the lane.
private final class Others: @unchecked Sendable {
  enum Phase { case making, running, abandoned }
  var phase = Phase.making
  var answered = 0
  var handles: [UInt64] = []
}
#endif
