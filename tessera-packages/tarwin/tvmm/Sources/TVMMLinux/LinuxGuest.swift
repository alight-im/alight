#if os(Linux) && arch(x86_64)
import Glibc
import TVMM
import TarwinBoot

// A Linux guest in the host machine (`HostMachine`), booted directly from a
// kernel image through the 64-bit boot protocol.

public struct LinuxGuestConfiguration {
  public var kernel: [UInt8]
  public var initrd: [UInt8] = []
  public var commandLine = ""
  public var memoryBytes: UInt64
  public var cpus = 1
  /// The processors the machine can have (§24.4 CPU hot-plug); nil: `cpus`.
  public var maximumCpus: Int?
  /// The processor feature groups the guest has (nil: all the host has).
  public var cpuFeatures: TvmmX64Features?
  /// Disk image paths, in attach order.
  public var disks: [String] = []
  /// The machine's persistent-memory backing (nil: no virtio-pmem device).
  public var persistentMemory: HostMachinePersistentMemory?
  /// The host folders the guest was granted, each mounted by its tag.
  public var folders: [HostMachineFolder] = []
  /// The guest's input devices and their router's socket (nil: none).
  public var input: HostMachineInput?
  /// The guest's network attachment (nil: no network device).
  public var network: HostMachineNetwork?
  /// The guest's sockets with its host (nil: no socket device).
  public var sockets: HostMachineSockets?
  /// Persistent attestation keys provisioned into the guest's virtual TPM.
  public var tpmAttestationKeys: [any VirtualTPMAttestationKey & Sendable] = []
  /// The initial platform-hierarchy credential provisioned into the virtual TPM.
  public var tpmPlatformAuthorization: [UInt8] = []
  /// The vendor firmware-version evidence TPM2_Quote places in TPMS_ATTEST.
  public var tpmFirmwareVersion: UInt64 = 0
  /// Where the guest's console writes, and where it reads (nil: no input).
  /// The dimensions are the virtio console's initial size; a running
  /// machine changes them through its control object, and that host input
  /// survives device reset.
  public var consoleOutput: Int32 = 1
  public var consoleInput: Int32?
  public var consoleColumns: UInt16 = 80
  public var consoleRows: UInt16 = 25
  /// The embedder's hold on the running machine, if it wants one.
  public var control: HostMachineControl?
  /// Start from this snapshot of a machine of the same configuration
  /// instead of booting the kernel (§24.4).
  public var restore: HostMachineRestore?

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
  /// The folder is not a directory tvmm can reach.
  case folder(String)
  /// The network attachment could not be made.
  case network
  /// The socket directory is not one tvmm can listen in.
  case sockets
  /// The input socket's path is not one tvmm can listen at.
  case input
  /// The persistent-memory backing is not a file of the configured size
  /// that the host can map for the guest.
  case persistentMemory
  /// The kernel, initrd and command line do not fit the guest's memory.
  case layout
  case host
  /// The snapshot the machine was to start from could not be restored.
  case snapshot(TvmmSnapshotError)
  /// The live-migration destination machine image was incomplete or its
  /// retained state could not be installed before the first vCPU ran.
  case migration
}

public enum LinuxGuest {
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
    guard let image = TvmmLinuxImage(image: configuration.kernel) else {
      return .failure(.kernelImage)
    }
    var machine = HostMachineConfiguration(memoryBytes: configuration.memoryBytes)
    machine.cpus = configuration.cpus
    machine.maximumCpus = configuration.maximumCpus
    machine.cpuFeatures = configuration.cpuFeatures
    machine.disks = configuration.disks
    machine.persistentMemory = configuration.persistentMemory
    machine.folders = configuration.folders
    machine.input = configuration.input
    machine.network = configuration.network
    machine.sockets = configuration.sockets
    machine.tpmAttestationKeys = configuration.tpmAttestationKeys
    machine.tpmPlatformAuthorization = configuration.tpmPlatformAuthorization
    machine.tpmFirmwareVersion = configuration.tpmFirmwareVersion
    machine.consoleOutput = configuration.consoleOutput
    machine.consoleInput = configuration.consoleInput
    machine.consoleColumns = configuration.consoleColumns
    machine.consoleRows = configuration.consoleRows
    machine.control = configuration.control
    machine.restore = configuration.restore
    return HostMachine.run(machine, gate: gate) { parts in
      // Firmware description and the boot image. What a boot loader measures
      // of a Linux boot, on the PCRs section 6.4 gives what is loaded and
      // how it is configured: the kernel image, then the initial RAM disk
      // when there is one, into PCR 8; the command line into PCR 9.
      var planned: [(measurement: TvmmBootMeasurement, label: [UInt8])] = [
        (
          TvmmBootMeasurement(pcr: 8, measuring: configuration.kernel),
          Array("Linux kernel".utf8)
        )
      ]
      if !configuration.initrd.isEmpty {
        planned.append(
          (
            TvmmBootMeasurement(pcr: 8, measuring: configuration.initrd),
            Array("Linux initrd".utf8)
          ))
      }
      planned.append(
        (
          TvmmBootMeasurement(pcr: 9, measuring: Array(configuration.commandLine.utf8)),
          Array("Linux command line".utf8)
        ))
      let measurements = planned.map(\.measurement)

      // The events with which those PCR extensions are described in the
      // machine's TCG log. Their labels name the object, never its bytes.
      var entries: [TvmmTcgMeasurement] = []
      for plan in planned {
        guard let entry = TvmmTcgMeasurement(
          pcr: plan.measurement.pcr, digest: plan.measurement.digest, event: plan.label)
        else { return .failure(.layout) }
        entries.append(entry)
      }
      guard let logBytes = TvmmTcgEventLog.compose(entries),
        UInt64(logBytes.count) <= TvmmLinuxBoot.eventLog.length
      else { return .failure(.layout) }
      let eventLog = GuestAperture(
        base: TvmmLinuxBoot.eventLog.base, length: UInt64(logBytes.count))

      let ecam = HostMachine.ecam
      guard
        let acpi = TvmmX64Acpi.compose(
          base: TvmmLinuxBoot.firmwareTables.base, capacity: TvmmLinuxBoot.firmwareTables.length / 2,
          topology: parts.topology, ecam: ecam, pciMemory: HostMachine.pciMemory,
          pciWindow: parts.pciWindow, power: parts.power, tpm: TvmmTpmWindow.aperture,
          tpmEventLog: eventLog, events: true),
        let boot = TvmmLinuxBoot.compose(
          image: image, initrd: configuration.initrd,
          commandLine: Array(configuration.commandLine.utf8), ram: parts.ram.aperture,
          acpi: acpi.bytes,
          reserved: [ecam], eventLogBytes: logBytes)
      else { return .failure(.layout) }
      for write in boot.writes {
        guard parts.ram.write(write.address, write.bytes[...]) else { return .failure(.layout) }
      }
      // The Linux 64-bit entry takes the boot parameters in RSI.
      return .success(
        .boot(
          HostMachineEntry(
            entry: boot.entry, state: .x64(rdi: 0), system: boot.system,
            registers: [(6, boot.bootParameters)], measurements: measurements)))
    }
  }
}
#endif
