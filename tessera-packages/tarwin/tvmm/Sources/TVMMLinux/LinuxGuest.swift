#if os(Linux) && arch(x86_64)
import Glibc
import TVMM
import TarwinBoot

// One Linux guest on a Linux host: tvmm's machine (the runtime, the PCI
// bridge, the virtio devices, the vCPU backend and the machine owner) over
// a host call gate (KVM, or Tarwin's own hypervisor code in the VMX machine
// monitor), booted directly from a kernel image.
//
// The machine: RAM from zero, a virtio console in slot 1, virtio disks
// from slot 2, the ECAM segment and the PCI memory window below 4 GiB, the
// in-kernel local APIC, and ACPI power control. Nothing else exists: no
// legacy platform devices, no interrupt lines.

public struct LinuxGuestConfiguration {
  public var kernel: [UInt8]
  public var initrd: [UInt8] = []
  public var commandLine = ""
  public var memoryBytes: UInt64
  public var cpus = 1
  /// Disk image paths, in attach order.
  public var disks: [String] = []
  /// Where the guest's console writes, and where it reads (nil: no input).
  public var consoleOutput: Int32 = 1
  public var consoleInput: Int32?

  public init(kernel: [UInt8], memoryBytes: UInt64) {
    self.kernel = kernel
    self.memoryBytes = memoryBytes
  }
}

public enum LinuxGuestError: Error, Equatable, Sendable {
  case noHypervisor
  case hypervisor(TvmmHypervisorError)
  /// The image is not a 64-bit Linux kernel this loader can enter.
  case kernelImage
  /// Memory size, CPU count or disk count outside what the machine has.
  case configuration(String)
  case disk(String)
  /// The kernel, initrd and command line do not fit the guest's memory.
  case layout
  case host
}

public enum LinuxGuest {
  static var ecam: GuestAperture { .init(base: 0xe000_0000, length: 1 << 20) }
  static var pciMemory: GuestAperture { .init(base: 0xe010_0000, length: 0x0ff0_0000) }
  static let queueSize: UInt16 = 256

  /// Boot the guest and run it on the calling thread until the machine
  /// ends; the result says how it ended.
  public static func run(_ configuration: LinuxGuestConfiguration)
    -> Result<TvmmMachineEnd, LinuxGuestError>
  {
    guard let gate = KvmCallGate() else { return .failure(.noHypervisor) }
    return run(configuration, gate: gate)
  }

  /// The same guest over any gate that answers the §23.3 calls and hands
  /// out guest memory.
  public static func run<Gate: TvmmHostGate>(_ configuration: LinuxGuestConfiguration, gate: Gate)
    -> Result<TvmmMachineEnd, LinuxGuestError>
  {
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
    guard let image = TvmmLinuxImage(image: configuration.kernel) else {
      return .failure(.kernelImage)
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

    // Firmware description and the boot image.
    guard
      let acpi = TvmmX64Acpi.compose(
        base: TvmmLinuxBoot.firmwareTables.base, capacity: TvmmLinuxBoot.firmwareTables.length,
        topology: topology, ecam: ecam, pciMemory: pciMemory, power: power),
      let boot = TvmmLinuxBoot.compose(
        image: image, initrd: configuration.initrd,
        commandLine: Array(configuration.commandLine.utf8), ram: ramAperture, acpi: acpi.bytes,
        reserved: [ecam])
    else { return .failure(.layout) }
    for write in boot.writes {
      guard ram.write(write.address, write.bytes[...]) else { return .failure(.layout) }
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
      // The Linux 64-bit entry takes the boot parameters in RSI.
      runtime.prepareInitialBoot(entry: boot.entry, state: .x64(rdi: 0), system: boot.system)
        && cpu.writeIntegerRegister(6, value: boot.bootParameters)
    }
    guard prepared, machine.attach(runtime) else { return .failure(.host) }
    lane.serialized {
      others.phase = .running
      lane.wakeAll()
    }

    if let input = configuration.consoleInput, !console.read(from: input) {
      return .failure(.host)
    }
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
