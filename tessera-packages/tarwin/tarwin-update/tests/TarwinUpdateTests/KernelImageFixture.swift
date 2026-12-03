import TarbootSet
import TarwinUpdate

/// Slot B's boot set around `kernel`, as a release packs one.
func bootSetArchive(kernel: [UInt8], securityVersion: UInt64 = 7) -> [UInt8] {
  let configuration =
    "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":\(securityVersion),\"slot\":\"B\"}"
  return try! packBootSetArchive([
    BootSetMember(path: "kernel", bytes: kernel),
    BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
    BootSetMember(path: "tessera.init", bytes: [5, 6, 7]),
    BootSetMember(path: "devicekit.manager", bytes: [8, 9]),
    BootSetMember(path: "LibTessera", bytes: [10, 11]),
    BootSetMember(path: "system.trfs.root", bytes: bytes(of: digest("system root"))),
    BootSetMember(path: "drivers/nvme", bytes: [12, 13, 14]),
  ])
}
