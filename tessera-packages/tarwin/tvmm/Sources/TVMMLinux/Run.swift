#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import TVMM
import TVMMHost

/// `tvmm run` on a Linux host. Returns the process exit status: 0 when the
/// guest powered off or reset, 1 when the machine could not be built or
/// ended in a fault.
public func runLinuxGuest(_ spec: RunSpec) throws -> Int32 {
  func note(_ text: String) { FileHandle.standardError.write(Data("[tvmm] \(text)\n".utf8)) }
  guard let kernel = spec.kernel else {
    // Firmware boot off the first volume needs the UEFI firmware build.
    note("the KVM backend boots a kernel image directly: --kernel is required")
    return 2
  }
  var network: HostMachineNetwork?
  switch spec.network {
  case .none: break
  case .nat:
    var attachment = HostMachineNetwork(mac: HostMachineNetwork.mac(instance: spec.instance))
    attachment.nat.resolver = hostResolver()
    if attachment.nat.resolver == nil {
      note("the host has no IPv4 name server: the guest's name lookups go unanswered")
    }
    network = attachment
  case .tap:
    guard let interface = spec.tapInterface else {
      note("--net tap needs --tap <ifname>")
      return 2
    }
    network = HostMachineNetwork(
      mac: HostMachineNetwork.mac(instance: spec.instance), tap: interface)
  }
  var features: TvmmX64Features?
  if let names = spec.cpuFeatures {
    guard let named = TvmmX64Features(names: names) else {
      note("--cpu-features: groups are \(TvmmX64Features.names.map(\.0).joined(separator: ", ")), or none")
      return 2
    }
    features = named
  }
  let sockets = spec.sockets.map { HostMachineSockets(directory: $0.path) }
  let folders = spec.shares.map {
    HostMachineFolder(
      tag: $0.tag, path: $0.directory.path, writable: $0.writable,
      windowBytes: spec.shareWindowMiB.map { $0 << 20 } ?? HostMachineFolder.defaultWindowBytes)
  }
  let persistentMemory = spec.persistentMemory.map {
    HostMachinePersistentMemory(path: $0.file.path, bytes: $0.sizeMiB << 20)
  }
  var input: HostMachineInput?
  if let socket = spec.input {
    var devices = HostMachineInput(path: socket.path)
    if let names = spec.inputDevices {
      devices.devices = names.compactMap { TvmmInputKind(name: $0) }
    }
    input = devices
  }
  let control = HostMachineControl()
  var processors: ProcessorService?
  if let limit = spec.maximumVcpus, limit > spec.vcpus {
    guard let service = ProcessorService(control: control, note: note) else {
      note("--max-vcpus: tvmm cannot wait for the signal that adds a processor")
      return 2
    }
    processors = service
  }
  var snapshots: SnapshotService?
  if let directory = spec.snapshots {
    guard let service = SnapshotService(control: control, directory: directory, note: note) else {
      note("--snapshots: \(directory.path) is not a directory tvmm can use")
      return 2
    }
    snapshots = service
  }
  let restore = spec.restore.flatMap { identifier in
    snapshots.map { HostMachineRestore(volume: $0.volume, identifier: identifier) }
  }
  let result: Result<TvmmMachineEnd, LinuxGuestError>
  if let bootSet = spec.bootSet {
    var configuration = TarwinGuestConfiguration(
      kernel: [UInt8](try Data(contentsOf: kernel)),
      bootSet: [UInt8](try Data(contentsOf: bootSet)), memoryBytes: spec.memoryMiB << 20)
    configuration.cpus = spec.vcpus
    configuration.maximumCpus = spec.maximumVcpus
    configuration.cpuFeatures = features
    configuration.disks = spec.volumes.map(\.path)
    configuration.persistentMemory = persistentMemory
    configuration.folders = folders
    configuration.input = input
    configuration.network = network
    configuration.sockets = sockets
    configuration.consoleInput = 0
    configuration.control = control
    configuration.restore = restore
    result = TarwinGuest.run(configuration)
  } else {
    result = try runLinux(
      spec, kernel: kernel, features: features, network: network, sockets: sockets,
      folders: folders, input: input,
      control: control, restore: restore)
  }
  _ = processors
  switch result {
  case .success(.shutdown), .success(.reset), .success(.stopped):
    return 0
  case .success(let end):
    note("instance \(spec.instance) ended: \(end)")
    return 1
  case .failure(let error):
    note("instance \(spec.instance) did not start: \(error)")
    return 1
  }
}

/// Processors on request (§24.4 CPU hot-plug, VM-063): a thread that waits
/// for SIGUSR1 and adds a processor to the running machine each time. The
/// signal is blocked like the snapshot service's.
private final class ProcessorService: @unchecked Sendable {
  private var waiter: HostThread?

  init?(control: HostMachineControl, note: @escaping (String) -> Void) {
    var signals = sigset_t()
    sigemptyset(&signals)
    sigaddset(&signals, SIGUSR1)
    guard pthread_sigmask(SIG_BLOCK, &signals, nil) == 0 else { return nil }
    final class Box: @unchecked Sendable {
      let note: (String) -> Void
      init(_ note: @escaping (String) -> Void) { self.note = note }
    }
    let box = Box(note)
    waiter = HostThread {
      var signals = sigset_t()
      sigemptyset(&signals)
      sigaddset(&signals, SIGUSR1)
      while true {
        var received: Int32 = 0
        guard sigwait(&signals, &received) == 0 else { continue }
        box.note(control.addCpu() ? "processor added" : "no processor added")
      }
    }
    guard waiter != nil else { return nil }
  }
}

/// Snapshots on request (§24.4): a thread that waits for SIGUSR2 and has
/// the running machine take one each time. The signal is blocked in the
/// calling thread, and so in every thread made after, before the machine
/// exists; only this thread ever receives it.
private final class SnapshotService: @unchecked Sendable {
  let control: HostMachineControl
  let volume: LinuxSnapshotDirectory
  private var waiter: HostThread?

  init?(control: HostMachineControl, directory: URL, note: @escaping (String) -> Void) {
    guard let volume = LinuxSnapshotDirectory(path: directory.path) else { return nil }
    self.control = control
    self.volume = volume
    var signals = sigset_t()
    sigemptyset(&signals)
    sigaddset(&signals, SIGUSR2)
    guard pthread_sigmask(SIG_BLOCK, &signals, nil) == 0 else { return nil }
    // One past the highest snapshot the directory holds, read once.
    var next: UInt64 = 1
    for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
      let parts = name.split(separator: ".")
      if parts.count == 2, let identifier = UInt64(parts[0], radix: 16), identifier < .max {
        next = max(next, identifier + 1)
      }
    }
    let first = next
    final class Box: @unchecked Sendable {
      let volume: LinuxSnapshotDirectory
      let note: (String) -> Void
      init(_ volume: LinuxSnapshotDirectory, _ note: @escaping (String) -> Void) {
        self.volume = volume
        self.note = note
      }
    }
    let box = Box(volume, note)
    waiter = HostThread {
      var signals = sigset_t()
      sigemptyset(&signals)
      sigaddset(&signals, SIGUSR2)
      var next = first
      var last: UInt64 = 0
      var cloning = true
      while true {
        var received: Int32 = 0
        guard sigwait(&signals, &received) == 0 else { continue }
        var taken = control.snapshot(
          identifier: next, parent: cloning ? last : 0, to: box.volume)
        if case .failure(.volume) = taken, cloning, last != 0 {
          // A file system without clones: every snapshot is a full one.
          cloning = false
          taken = control.snapshot(identifier: next, to: box.volume)
        }
        switch taken {
        case .success(let manifest):
          box.note("snapshot \(manifest.identifier) taken")
          last = manifest.identifier
          next += 1
        case .failure(let error):
          box.note("snapshot \(next) not taken: \(error)")
          last = 0
        }
      }
    }
    guard waiter != nil else { return nil }
  }
}

private func runLinux(
  _ spec: RunSpec, kernel: URL, features: TvmmX64Features?, network: HostMachineNetwork?,
  sockets: HostMachineSockets?, folders: [HostMachineFolder], input: HostMachineInput?,
  control: HostMachineControl?, restore: HostMachineRestore?
) throws -> Result<TvmmMachineEnd, LinuxGuestError> {
  var configuration = LinuxGuestConfiguration(
    kernel: [UInt8](try Data(contentsOf: kernel)), memoryBytes: spec.memoryMiB << 20)
  if let initrd = spec.initialRamdisk {
    configuration.initrd = [UInt8](try Data(contentsOf: initrd))
  }
  configuration.commandLine = spec.commandLine ?? "console=hvc0"
  configuration.cpus = spec.vcpus
  configuration.maximumCpus = spec.maximumVcpus
  configuration.cpuFeatures = features
  configuration.disks = spec.volumes.map(\.path)
  configuration.persistentMemory = spec.persistentMemory.map {
    HostMachinePersistentMemory(path: $0.file.path, bytes: $0.sizeMiB << 20)
  }
  configuration.folders = folders
  configuration.input = input
  configuration.network = network
  configuration.sockets = sockets
  configuration.consoleInput = 0
  configuration.control = control
  configuration.restore = restore
  return LinuxGuest.run(configuration)
}
#endif
