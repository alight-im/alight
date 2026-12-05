import Foundation
import TVMMHost

#if canImport(Virtualization)
import Virtualization

/// Runs one guest under Virtualization.framework — the hosted `tvmm`
/// backend for macOS hosts (Tessera's native backend builds the same CLI
/// contract over the TVMM device models + tarwin-hv).
///
/// Lifecycle: configure → validate → start → wait. SIGTERM/SIGINT force-stops
/// the VM (VZ exposes no ACPI power-button — a guest agent is what real drain
/// needs); a guest-initiated shutdown exits 0 so the agent observes
/// `stopped`, and `didStopWithError` exits nonzero → `failed`.
///
/// NOTE: `vm.start` needs `com.apple.security.virtualization` — sign the
/// built binary (codesign --entitlements) before pointing TCS_TVMM at it.
final class Runner: NSObject, VZVirtualMachineDelegate {
  let spec: RunSpec
  private(set) var machine: VZVirtualMachine?

  init(spec: RunSpec) { self.spec = spec }

  func log(_ message: String) {
    FileHandle.standardError.write(Data("[tvmm] \(message)\n".utf8))
  }

  func configuration() throws -> VZVirtualMachineConfiguration {
    // Refuse the machine controls this backend cannot honour rather than
    // booting a machine silently different from the invocation. VZ owns CPU
    // lifetime beyond its initial vCPUs and owns feature exposure, has no
    // virtio-pmem model or stopped-state snapshot interface, cannot enter a
    // Tarwin boot set, and exposes neither a sized virtio-fs DAX window nor
    // tvmm's host socket-directory service. A maximum equal to the boot CPU
    // count and a zero DAX window need no support beyond what VZ already has.
    var unsupported: [String] = []
    if let maximum = spec.maximumVcpus, maximum > spec.vcpus { unsupported.append("--max-vcpus") }
    if spec.cpuFeatures != nil { unsupported.append("--cpu-features") }
    if spec.bootSet != nil { unsupported.append("--boot-set") }
    if spec.snapshots != nil { unsupported.append("--snapshots") }
    if spec.restore != nil { unsupported.append("--restore") }
    if spec.sockets != nil { unsupported.append("--sockets") }
    if let window = spec.shareWindowMiB, window != 0 { unsupported.append("--share-window-mib") }
    if spec.persistentMemory != nil { unsupported.append("--pmem") }
    guard unsupported.isEmpty else {
      throw UsageError(unsupported.joined(separator: ", ") + " need the KVM backend")
    }

    let config = VZVirtualMachineConfiguration()
    config.cpuCount = spec.vcpus
    config.memorySize = spec.memoryMiB << 20
    config.platform = VZGenericPlatformConfiguration()

    if let kernel = spec.kernel {
      guard FileManager.default.fileExists(atPath: kernel.path) else {
        throw UsageError("kernel image not found at \(kernel.path)")
      }
      let loader = VZLinuxBootLoader(kernelURL: kernel)
      // hvc0 is the virtio-console port — the serial contract console.log
      // already captures. Root is the first --volume, vda in attach order.
      loader.commandLine = spec.commandLine
        ?? "console=hvc0 root=/dev/vda rw"
      if let initrd = spec.initialRamdisk { loader.initialRamdiskURL = initrd }
      config.bootLoader = loader
    } else {
      // EFI boot off the first volume; NVRAM persists in the guest dir so
      // boot arguments survive restarts.
      let nvram = spec.directory.appendingPathComponent("nvram.bin")
      let store: VZEFIVariableStore
      if FileManager.default.fileExists(atPath: nvram.path) {
        store = VZEFIVariableStore(url: nvram)
      } else {
        store = try VZEFIVariableStore(creatingVariableStoreAt: nvram)
      }
      let loader = VZEFIBootLoader()
      loader.variableStore = store
      config.bootLoader = loader
    }

    // The machine's input router feeds tvmm's own input devices; this
    // backend's machine is not tvmm's.
    guard spec.input == nil else { throw UsageError("--input needs the KVM backend") }
    var storage: [VZStorageDeviceConfiguration] = []
    for volume in spec.volumes {
      guard FileManager.default.fileExists(atPath: volume.path) else {
        throw UsageError("volume image not found at \(volume.path)")
      }
      let attachment = try VZDiskImageStorageDeviceAttachment(url: volume, readOnly: false)
      storage.append(VZVirtioBlockDeviceConfiguration(attachment: attachment))
    }

    let seedFiles = try noCloudFiles(spec: spec)
    let seed = try makeNoCloudImage(files: seedFiles)
    let seedURL = spec.directory.appendingPathComponent("seed.img")
    try seed.write(to: seedURL)
    let seedAttachment = try VZDiskImageStorageDeviceAttachment(url: seedURL, readOnly: true)
    storage.append(VZVirtioBlockDeviceConfiguration(attachment: seedAttachment))
    config.storageDevices = storage

    switch spec.network {
    case .nat:
      let device = VZVirtioNetworkDeviceConfiguration()
      device.attachment = VZNATNetworkDeviceAttachment()
      device.macAddress = VZMACAddress(string: macForInstance(spec.instance))
        ?? .randomLocallyAdministered()
      config.networkDevices = [device]
      if let ip = spec.ip {
        log("guest claims \(ip); NAT addresses come from the host's shared " +
            "range — pinning it needs --net tap on the native backend")
      }
    case .none:
      break
    case .tap:
      throw UsageError("--net tap needs the native backend (tarwin-hv); " +
                       "VZ cannot attach a TAP device")
    }

    // Serial → stdout: the agent already pipes our stdout into console.log.
    let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
    serial.attachment = VZFileHandleSerialPortAttachment(
      fileHandleForReading: FileHandle.standardInput,
      fileHandleForWriting: FileHandle.standardOutput)
    config.serialPorts = [serial]

    config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
    config.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]
    // virtio-vsock — the channel a guest agent (Run Command, drain, IMDS
    // hand-off) eventually speaks.
    config.socketDevices = [VZVirtioSocketDeviceConfiguration()]
    // The folders the guest was granted: one virtio-fs device each.
    config.directorySharingDevices = spec.shares.map { share in
      let device = VZVirtioFileSystemDeviceConfiguration(tag: share.tag)
      device.share = VZSingleDirectoryShare(
        directory: VZSharedDirectory(url: share.directory, readOnly: !share.writable))
      return device
    }

    try config.validate()
    return config
  }

  func run() throws -> Never {
    let machine = VZVirtualMachine(configuration: try configuration())
    self.machine = machine
    machine.delegate = self

    signal(SIGPIPE, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    term.setEventHandler { [weak self] in self?.shutdown(exitCode: 0) }
    term.activate()
    let intr = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    intr.setEventHandler { [weak self] in self?.shutdown(exitCode: 0) }
    intr.activate()

    // The agent drops `spot-drain` into the guest dir; without an in-guest
    // agent we can't forward it — log so console.log shows it was seen.
    let dirFD = Darwin.open(spec.directory.path, O_EVTONLY)
    if dirFD >= 0 {
      let watch = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: dirFD, eventMask: .write, queue: .main)
      watch.setEventHandler { [weak self] in
        guard let self else { return }
        let marker = self.spec.directory.appendingPathComponent("spot-drain")
        if FileManager.default.fileExists(atPath: marker.path) {
          self.log("spot-drain marker present — no in-guest agent to notify; " +
                   "the control plane's grace sweep owns termination")
          watch.cancel()
        }
      }
      watch.setCancelHandler { Darwin.close(dirFD) }
      watch.activate()
    }

    machine.start { [weak self] result in
      switch result {
      case .success:
        self?.log("guest \(self?.spec.instance ?? "") started")
      case .failure(let error):
        self?.log("start failed: \(error.localizedDescription) — " +
                  "is the binary signed with com.apple.security.virtualization?")
        exit(1)
      }
    }
    dispatchMain()
  }

  private func shutdown(exitCode: Int32) {
    guard let machine, machine.state == .running || machine.state == .paused else {
      exit(exitCode)
    }
    log("stop requested")
    machine.stop { [weak self] error in
      if let error { self?.log("stop failed: \(error.localizedDescription)") }
      exit(error == nil ? exitCode : 1)
    }
  }

  func guestDidStop(_ virtualMachine: VZVirtualMachine) {
    log("guest shut down")
    exit(0)
  }

  func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
    log("guest stopped with error: \(error.localizedDescription)")
    exit(1)
  }

  func virtualMachine(
    _ virtualMachine: VZVirtualMachine, networkDevice: VZNetworkDevice,
    attachmentWasDisconnectedWithError error: Error
  ) {
    log("network attachment dropped: \(error.localizedDescription)")
  }
}

/// A stable locally-administered MAC for the instance id, so a guest keeps
/// its DHCP lease across restarts.
private func macForInstance(_ instance: String) -> String {
  var hash: UInt64 = 0xcbf29ce484222325
  for b in instance.utf8 {
    hash = (hash ^ UInt64(b)) &* 0x100000001b3
  }
  let bytes = (0..<5).map { UInt8((hash >> ($0 * 8)) & 0xFF) }
  return ([0x02] + bytes).map { String(format: "%02x", $0) }.joined(separator: ":")
}
#endif
