#if os(Linux) && arch(x86_64)
import Glibc
import TVMM
import TarwinBoot

// One Linux guest on a Linux host: tvmm's machine (the runtime, the PCI
// bridge, the virtio devices, the vCPU backend and the machine owner) over
// the KVM call gate, booted directly from a kernel image.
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
    // One aperture of RAM below the ECAM segment; one vCPU until the
    // runtime has an x64 secondary-CPU path.
    guard configuration.memoryBytes % 4096 == 0, configuration.memoryBytes >= 64 << 20,
      configuration.memoryBytes <= ecam.base
    else { return .failure(.configuration("memory must be 64 MiB to 3584 MiB")) }
    guard configuration.cpus == 1 else {
      return .failure(.configuration("this backend runs one vCPU"))
    }
    guard configuration.disks.count <= 29 else {
      return .failure(.configuration("at most 29 disks"))
    }
    guard let image = TvmmLinuxImage(image: configuration.kernel) else {
      return .failure(.kernelImage)
    }
    guard let gate = KvmCallGate() else { return .failure(.noHypervisor) }
    guard let one = MachineCpuGeometry(sockets: 1, coresPerSocket: 1, threadsPerCore: 1),
      let topology = MachineCpuTopology(
        architecture: .x64, hostCount: 1, hostGeometry: one, hostCommonFeatures: 0,
        geometry: one, bootCount: 1, selectedFeatures: 0),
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

    // The machine and its one vCPU, which belongs to this thread.
    let machine = TvmmNativeMachine(
      hypervisor: hypervisor, handle: machineHandle, topology: topology, lane: lane)
    let cpu: TvmmNativeCpu
    switch machine.makeCpu(index: 0) {
    case .failure(let error): return .failure(.hypervisor(error))
    case .success(let made): cpu = made
    }
    handles.append(cpu.handle)
    guard
      let runtime = TvmmMachineRuntime(
        topology: topology, ram: ramAperture, ecam: ecam, pciMemory: pciMemory, executable: [],
        bridge: bridge, bootCpus: [cpu], power: power)
    else { return .failure(.host) }
    let prepared = lane.serialized {
      // The Linux 64-bit entry takes the boot parameters in RSI.
      runtime.prepareInitialBoot(entry: boot.entry, state: .x64(rdi: 0), system: boot.system)
        && cpu.writeIntegerRegister(6, value: boot.bootParameters)
    }
    guard prepared, machine.attach(runtime) else { return .failure(.host) }

    if let input = configuration.consoleInput, !console.read(from: input) {
      return .failure(.host)
    }
    switch machine.runCpu(index: 0) {
    case .machine(let end): return .success(end)
    case .notRunnable: return .failure(.host)
    }
  }
}
#endif
