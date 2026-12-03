#if os(Linux) && arch(x86_64)
import Foundation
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
  if spec.network != .none {
    note("the KVM backend has no network device yet: the guest runs without one")
  }
  let result: Result<TvmmMachineEnd, LinuxGuestError>
  if let bootSet = spec.bootSet {
    var configuration = TarwinGuestConfiguration(
      kernel: [UInt8](try Data(contentsOf: kernel)),
      bootSet: [UInt8](try Data(contentsOf: bootSet)), memoryBytes: spec.memoryMiB << 20)
    configuration.cpus = spec.vcpus
    configuration.disks = spec.volumes.map(\.path)
    configuration.consoleInput = 0
    result = TarwinGuest.run(configuration)
  } else {
    result = try runLinux(spec, kernel: kernel)
  }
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

private func runLinux(_ spec: RunSpec, kernel: URL) throws -> Result<
  TvmmMachineEnd, LinuxGuestError
> {
  var configuration = LinuxGuestConfiguration(
    kernel: [UInt8](try Data(contentsOf: kernel)), memoryBytes: spec.memoryMiB << 20)
  if let initrd = spec.initialRamdisk {
    configuration.initrd = [UInt8](try Data(contentsOf: initrd))
  }
  configuration.commandLine = spec.commandLine ?? "console=hvc0"
  configuration.cpus = spec.vcpus
  configuration.disks = spec.volumes.map(\.path)
  configuration.consoleInput = 0
  return LinuxGuest.run(configuration)
}
#endif
