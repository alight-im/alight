#if os(Linux) && arch(x86_64)
import Glibc
import TVMM
import TVMMTarwin
import TarwinBoot

// A Tessera guest in the host machine (`HostMachine`): the Tarwin kernel
// entered directly in the §6.6 x64 state, as tarboot would enter it, with
// the machine described by tvmm's ACPI tables.

public struct TarwinGuestConfiguration: Sendable {
  /// The kernel image (Tarwin §7.5) and the boot set archive, as files'
  /// bytes. Neither is authenticated here.
  public var kernel: [UInt8]
  public var bootSet: [UInt8]
  public var memoryBytes: UInt64
  public var cpus = 1
  /// The processors the machine can have (§24.4 CPU hot-plug); nil: `cpus`.
  public var maximumCpus: Int?
  /// The processor feature groups the guest has (nil: all the host has).
  public var cpuFeatures: TvmmX64Features?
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
  /// Their private-key operations cross into the machine owner's key custody;
  /// they therefore must be safe to use from the machine's concurrency domain.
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
  public var control: HostMachineControl?
  /// Start from this snapshot of a machine of the same configuration
  /// instead of entering the kernel (§24.4).
  public var restore: HostMachineRestore?
  /// Called once the image is in guest memory, before the guest runs, with
  /// the kernel's physical and virtual bases.
  public var placed: (@Sendable (_ physical: UInt64, _ virtual: UInt64) -> Void)?

  public init(kernel: [UInt8], bootSet: [UInt8], memoryBytes: UInt64) {
    self.kernel = kernel
    self.bootSet = bootSet
    self.memoryBytes = memoryBytes
  }
}

/// Guest memory before the machine starts.
private final class BootWriter: TvmmBootMemoryWriter {
  let ram: GuestRam
  init(_ ram: GuestRam) { self.ram = ram }
  func writeZeroes(guestAddress: UInt64, length: UInt64) -> Bool {
    guard let target = ram.pointer(guestAddress, length) else { return false }
    memset(target, 0, Int(length))
    return true
  }
  func writeBytes(guestAddress: UInt64, bytes: [UInt8]) -> Bool {
    ram.write(guestAddress, bytes[...])
  }
}

public enum TarwinGuest {
  public static func run(_ configuration: TarwinGuestConfiguration)
    -> Result<TvmmMachineEnd, LinuxGuestError>
  {
    guard let gate = KvmCallGate() else { return .failure(.noHypervisor) }
    return run(configuration, gate: gate)
  }

  public static func run<Gate: TvmmHostGate>(_ configuration: TarwinGuestConfiguration, gate: Gate)
    -> Result<TvmmMachineEnd, LinuxGuestError>
  {
    // The seed and the placement draws come from the host's generator.
    var generator = SystemRandomNumberGenerator()
    let words = (0..<10).map { _ in generator.next() }
    guard
      let entropy = TvmmTarwinBootEntropy(
        seed: Array(words[0..<8]), virtualDraw: words[8], physicalDraw: words[9])
    else { return .failure(.host) }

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
      let tables = TvmmTarwinX64Boot.firmwareTables
      guard
        let logBytes = TvmmTarwinBootMeasurements.tcgEventLogByteCount(
          bootSet: configuration.bootSet),
        UInt64(logBytes) <= TvmmTarwinX64Boot.eventLog.length,
        let acpi = TvmmX64Acpi.compose(
          base: tables.base, capacity: tables.length / 2, topology: parts.topology,
          ecam: HostMachine.ecam, pciMemory: HostMachine.pciMemory,
          pciWindow: parts.pciWindow, power: parts.power, tpm: TvmmTpmWindow.aperture,
          tpmEventLog: GuestAperture(
            base: TvmmTarwinX64Boot.eventLog.base, length: UInt64(logBytes)),
          events: true)
      else { return .failure(.layout) }
      guard
        let boot = TvmmTarwinX64Boot.compose(
          kernel: configuration.kernel, bootSet: configuration.bootSet, acpi: acpi.bytes,
          ram: parts.ram.aperture, reserved: [HostMachine.ecam], entropy: entropy)
      else {
        let readable = TvmmTarwinKernelLoader.extent(file: configuration.kernel, architecture: .x64)
        return .failure(readable == nil ? .kernelImage : .layout)
      }
      switch TvmmDirectBootInstaller.install(boot.image, writer: BootWriter(parts.ram)) {
      case .refused: return .failure(.layout)
      case .installed(let installed):
        configuration.placed?(boot.kernel.physicalBase, boot.kernel.virtualBase)
        return .success(
          .boot(
            HostMachineEntry(
              entry: installed.kernelEntry, state: installed.entryState, system: installed.system,
              measurements: boot.measurements)))
      }
    }
  }
}
#endif
