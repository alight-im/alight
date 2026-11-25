import Foundation

/// A parse failure — `tvmm` reports `message` on stderr and exits 2.
public struct UsageError: Error, Sendable {
  public let message: String
  public init(_ message: String) { self.message = message }
}

/// The `tvmm run` invocation, parsed — the argv contract `TvmmGuestRuntime`
/// emits in `tessera-cloud-services/Sources/TCSAgent/Agent.swift`:
///
///   tvmm run --instance <id> --vcpus <n> --memory-mib <mib> --dir <path>
///            [--kernel <path>] [--initrd <path>] [--cmdline <s>]
///            [--boot-set <path>]
///            [--ip <addr>] [--volume <img>]... [--rootfs <img>]
///            [--net nat|none|tap] [--cpu-features <group>,...|none]
///            [--snapshots <dir>] [--restore <id>] [--sockets <dir>]
///            [--share <tag>=<dir>]... [--share-ro <tag>=<dir>]...
public struct RunSpec: Equatable, Sendable {
  /// Host attachment for the guest's virtio-net device. `nat` gives the
  /// guest outbound connectivity through the host's address; `none` leaves
  /// it isolated; `tap` is accepted for the native backend's contract but
  /// no hosted backend can honour it yet. On the KVM backend `nat` is
  /// tvmm's own NAT: the guest takes its address, router and name server
  /// by DHCP.
  public enum Network: String, Sendable { case nat, none, tap }

  public var instance: String
  public var vcpus: Int
  public var memoryMiB: UInt64
  /// The guest's working directory: cloud-init inputs, credentials,
  /// `security-groups.json`, `network.json`, the `spot-drain` marker.
  public var directory: URL
  /// Direct-boot kernel image. Absent → EFI boot off the first volume.
  public var kernel: URL?
  public var initialRamdisk: URL?
  public var commandLine: String?
  /// A Tessera guest's boot set archive. With it, `kernel` is a Tarwin
  /// kernel image entered through the Tarwin boot protocol.
  public var bootSet: URL?
  /// The IPAM-assigned address. Recorded into meta-data; the NAT backend
  /// cannot pin it (that is `--net tap` territory).
  public var ip: String?
  /// Guest disks in attach order — boot first, as the runtime emits them.
  public var volumes: [URL]
  public var network: Network
  /// The processor feature groups the guest has, by name; nil: all the
  /// host has, empty: the base instruction set alone.
  public var cpuFeatures: [String]?
  /// The machine's snapshot directory (§24.4). With it, the running
  /// machine takes a snapshot there each time the process is sent SIGUSR2.
  public var snapshots: URL?
  /// Start from this snapshot in `snapshots` instead of booting.
  public var restore: UInt64?
  /// The directory of the guest's sockets with its host (§24.3
  /// virtio-vsock): with it the machine has a socket device.
  public var sockets: URL?
  /// A host folder the guest was granted (§24.3 virtio-fs): the guest
  /// mounts it by its tag.
  public struct Share: Equatable, Sendable {
    public var tag: String
    public var directory: URL
    public var writable: Bool
    public init(tag: String, directory: URL, writable: Bool) {
      self.tag = tag
      self.directory = directory
      self.writable = writable
    }
  }
  public var shares: [Share] = []

  public init(instance: String, vcpus: Int, memoryMiB: UInt64, directory: URL) {
    self.instance = instance
    self.vcpus = vcpus
    self.memoryMiB = memoryMiB
    self.directory = directory
    self.volumes = []
    self.network = .nat
  }
}

/// The whole command line. `run` is the only subcommand today; `--help` and
/// `--version` exit before touching the hypervisor.
public enum CommandLine: Equatable, Sendable {
  case run(RunSpec)
  case help
  case version
}

public let usage = """
  tvmm — Tessera virtual machine monitor (hosted backend)

    tvmm run --instance <id> --vcpus <n> --memory-mib <mib> --dir <path>
             [--kernel <path>] [--initrd <path>] [--cmdline <s>]
             [--boot-set <path>]
             [--ip <addr>] [--volume <img>]... [--rootfs <img>]
             [--net nat|none|tap] [--cpu-features <group>,...|none]
             [--snapshots <dir>] [--restore <id>] [--sockets <dir>]
             [--share <tag>=<dir>]... [--share-ro <tag>=<dir>]...
    tvmm --version

  --kernel is a Linux kernel image. With --boot-set it is a Tarwin kernel
  image and the guest is a Tessera guest: the kernel is entered through
  the Tarwin boot protocol with that boot set (KVM backend).

  --snapshots names the machine's snapshot directory (KVM backend). Each
  SIGUSR2 sent to the running tvmm takes a snapshot of the complete
  machine there, numbered one past the directory's highest, and reports
  it on stderr; after the first it stores only what changed since the
  one before, where the file system can clone a file. --restore <id>
  starts the machine from that snapshot instead of booting; the other
  arguments must be those of the machine it was taken from. A snapshot
  holds the machine's writable volumes too, and --restore puts each
  back as it was then, discarding what it holds now.

  --share gives the guest the host folder <dir> as a virtio-fs device it
  mounts by <tag> (mount -t virtiofs <tag> <where>): the guest reads and
  changes what is beneath the folder and nothing else of the host, and
  sees every file as root's. --share-ro gives a folder the guest can
  only read. A tag is 1 to 36 bytes and names one folder. A machine
  with a folder takes no snapshots.

  --sockets gives the guest a socket device (virtio-vsock, guest address
  3) whose host end is that directory (KVM backend). A guest connecting
  to host port P reaches the Unix socket <dir>/P, and is refused where
  none listens. A host program reaches guest port P by connecting to
  <dir>/guest and writing "CONNECT P" and a newline: it reads "OK" with
  the host port and a newline once the guest accepted, and the socket
  is the connection from then on; a refused one is closed.
  Sockets of messages (seqpacket) are joined the same way to Unix
  seqpacket sockets: the guest's reach <dir>/P where one listens, and
  a host program reaches the guest's through <dir>/guest-messages,
  where "CONNECT P" and the answer are one message each.

  --dir holds the guest's inputs: user-data and authorized_keys seed
  cloud-init (a cidata-labelled FAT image is generated as seed.img),
  security-groups.json and network.json describe resolved policy, and a
  spot-drain marker is honoured as guest drain once a guest agent lands.
  """

private func value(_ arguments: [String], _ flag: String) -> String? {
  guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
  return arguments[i + 1]
}

private func required(_ arguments: [String], _ flag: String) throws -> String {
  guard let v = value(arguments, flag) else { throw UsageError("\(flag) is required") }
  return v
}

public func parseCommandLine(_ arguments: [String]) throws -> CommandLine {
  guard let first = arguments.first else { return .help }
  if first == "--help" || first == "-h" || first == "help" { return .help }
  if first == "--version" || first == "version" { return .version }
  guard first == "run" else { throw UsageError("unknown command '\(first)' — try `tvmm --help`") }
  let args = Array(arguments.dropFirst())
  var spec = RunSpec(
    instance: try required(args, "--instance"),
    vcpus: 0, memoryMiB: 0,
    directory: URL(fileURLWithPath: try required(args, "--dir")))
  guard let vcpus = Int(try required(args, "--vcpus")), vcpus > 0 else {
    throw UsageError("--vcpus must be a positive integer")
  }
  spec.vcpus = vcpus
  guard let mib = UInt64(try required(args, "--memory-mib")), mib > 0 else {
    throw UsageError("--memory-mib must be a positive integer")
  }
  spec.memoryMiB = mib
  spec.kernel = value(args, "--kernel").map { URL(fileURLWithPath: $0) }
  spec.initialRamdisk = value(args, "--initrd").map { URL(fileURLWithPath: $0) }
  spec.commandLine = value(args, "--cmdline")
  spec.bootSet = value(args, "--boot-set").map { URL(fileURLWithPath: $0) }
  if spec.bootSet != nil {
    guard spec.kernel != nil else { throw UsageError("--boot-set needs --kernel") }
    guard spec.initialRamdisk == nil, spec.commandLine == nil else {
      throw UsageError("--initrd and --cmdline are for a Linux kernel, not with --boot-set")
    }
  }
  spec.ip = value(args, "--ip")
  for i in args.indices where args[i] == "--volume" {
    guard i + 1 < args.count else { throw UsageError("--volume needs a path") }
    spec.volumes.append(URL(fileURLWithPath: args[i + 1]))
  }
  // --rootfs is a vault-pulled root disk; it rides as the first volume.
  if let rootfs = value(args, "--rootfs") {
    spec.volumes.insert(URL(fileURLWithPath: rootfs), at: 0)
  }
  if let net = value(args, "--net") {
    guard let mode = RunSpec.Network(rawValue: net) else {
      throw UsageError("--net must be nat, none or tap (got '\(net)')")
    }
    spec.network = mode
  }
  if let features = value(args, "--cpu-features") {
    spec.cpuFeatures = features == "none" ? [] : features.split(separator: ",").map(String.init)
  }
  spec.snapshots = value(args, "--snapshots").map { URL(fileURLWithPath: $0) }
  spec.sockets = value(args, "--sockets").map { URL(fileURLWithPath: $0) }
  for i in args.indices where args[i] == "--share" || args[i] == "--share-ro" {
    guard i + 1 < args.count, let equals = args[i + 1].firstIndex(of: "=") else {
      throw UsageError("\(args[i]) needs <tag>=<dir>")
    }
    let tag = String(args[i + 1][..<equals])
    let directory = String(args[i + 1][args[i + 1].index(after: equals)...])
    guard !tag.isEmpty, tag.utf8.count <= 36, !directory.isEmpty else {
      throw UsageError("\(args[i]): a tag is 1 to 36 bytes, and the folder has a path")
    }
    guard !spec.shares.contains(where: { $0.tag == tag }) else {
      throw UsageError("\(args[i]): the tag '\(tag)' names two folders")
    }
    spec.shares.append(
      RunSpec.Share(
        tag: tag, directory: URL(fileURLWithPath: directory), writable: args[i] == "--share"))
  }
  guard spec.shares.isEmpty || spec.snapshots == nil else {
    throw UsageError("a machine with --share takes no snapshots: drop --snapshots")
  }
  if let restore = value(args, "--restore") {
    guard let identifier = UInt64(restore), identifier != 0 else {
      throw UsageError("--restore must be a snapshot number")
    }
    guard spec.snapshots != nil else { throw UsageError("--restore needs --snapshots") }
    spec.restore = identifier
  }
  return .run(spec)
}
