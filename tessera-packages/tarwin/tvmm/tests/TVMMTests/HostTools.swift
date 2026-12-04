import Foundation
import Testing

@testable import TVMMHost

@Test
func runContractParsesTheAgentArgv() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("i1")
  let command = try parseCommandLine([
    "run", "--instance", "i1", "--vcpus", "2", "--memory-mib", "1024",
    "--dir", dir.path, "--kernel", "/boot/vmlinuz", "--ip", "10.0.0.7",
    "--volume", "/volumes/vol-boot.img", "--volume", "/volumes/vol-data.img",
  ])
  guard case .run(let spec) = command else { Issue.record("expected run"); return }
  #expect(spec.instance == "i1")
  #expect(spec.vcpus == 2)
  #expect(spec.memoryMiB == 1024)
  #expect(spec.directory == dir)
  #expect(spec.kernel?.path == "/boot/vmlinuz")
  #expect(spec.ip == "10.0.0.7")
  // Boot volume first — the order TvmmGuestRuntime emits them.
  #expect(spec.volumes.map(\.lastPathComponent) == ["vol-boot.img", "vol-data.img"])
  #expect(spec.network == .nat)
}

@Test
func runDefaultsAndExtras() throws {
  let command = try parseCommandLine([
    "run", "--instance", "i2", "--vcpus", "1", "--memory-mib", "512",
    "--dir", "/tmp/i2", "--net", "none", "--rootfs", "/img/root.img",
    "--volume", "/img/data.img", "--initrd", "/boot/initrd",
    "--cmdline", "console=hvc0",
  ])
  guard case .run(let spec) = command else { Issue.record("expected run"); return }
  #expect(spec.network == .none)
  // --rootfs rides ahead of every --volume.
  #expect(spec.volumes.map(\.path) == ["/img/root.img", "/img/data.img"])
  #expect(spec.initialRamdisk?.path == "/boot/initrd")
  #expect(spec.commandLine == "console=hvc0")
}

@Test
func runTakesTapOnlyWithItsInterface() throws {
  let base = ["run", "--instance", "i", "--vcpus", "1", "--memory-mib", "512", "--dir", "/d",
    "--kernel", "/k"]
  guard case .run(let tap) = try parseCommandLine(
    base + ["--net", "tap", "--tap", "tap-i"])
  else { Issue.record("expected run"); return }
  #expect(tap.network == .tap && tap.tapInterface == "tap-i")
  #expect(throws: UsageError.self) { try parseCommandLine(base + ["--net", "tap"]) }
  #expect(throws: UsageError.self) { try parseCommandLine(base + ["--tap", "tap-i"]) }
  #expect(throws: UsageError.self) {
    try parseCommandLine(base + ["--net", "tap", "--tap", String(repeating: "t", count: 16)])
  }
}

@Test
func runTakesATesseraGuestByItsBootSet() throws {
  let command = try parseCommandLine([
    "run", "--instance", "t1", "--vcpus", "1", "--memory-mib", "128", "--dir", "/tmp/t1",
    "--kernel", "/img/tarwin-kernel.img", "--boot-set", "/img/boot.set",
  ])
  guard case .run(let spec) = command else { Issue.record("expected run"); return }
  #expect(spec.kernel?.path == "/img/tarwin-kernel.img")
  #expect(spec.bootSet?.path == "/img/boot.set")
}

@Test
func runTakesFoldersByTagAndRefusesWhatIsNotOne() throws {
  let base = ["run", "--instance", "i", "--vcpus", "2", "--memory-mib", "512", "--dir", "/d",
    "--kernel", "/k"]
  guard case .run(let plain) = try parseCommandLine(base),
    case .run(let shared) = try parseCommandLine(
      base + ["--share", "work=/shared/w", "--share-ro", "media=/srv/a=b"])
  else { Issue.record("expected run"); return }
  #expect(plain.shares.isEmpty)
  // The folders' window size is the backend's unless given; it is given
  // in whole 2 MiB.
  #expect(plain.shareWindowMiB == nil)
  guard case .run(let sized) = try parseCommandLine(base + ["--share-window-mib", "64"]),
    case .run(let none) = try parseCommandLine(base + ["--share-window-mib", "0"])
  else { Issue.record("expected run"); return }
  #expect(sized.shareWindowMiB == 64 && none.shareWindowMiB == 0)
  for bad in ["3", "x", "-2"] {
    #expect(throws: UsageError.self) { try parseCommandLine(base + ["--share-window-mib", bad]) }
  }
  #expect(
    shared.shares == [
      RunSpec.Share(tag: "work", directory: URL(fileURLWithPath: "/shared/w"), writable: true),
      RunSpec.Share(tag: "media", directory: URL(fileURLWithPath: "/srv/a=b"), writable: false),
    ])
  // No tag, no folder, a tag longer than the device holds, and one tag
  // for two folders. A machine with a folder may take snapshots: the
  // capture itself is refused while the guest holds a session on it.
  for extra in [
    ["--share"], ["--share", "/shared/w"], ["--share", "=/shared/w"], ["--share", "work="],
    ["--share", String(repeating: "t", count: 37) + "=/w"],
    ["--share", "work=/a", "--share-ro", "work=/b"],
  ] {
    #expect(throws: UsageError.self) { try parseCommandLine(base + extra) }
  }
  guard
    case .run(let snapshotted) = try parseCommandLine(
      base + ["--share", "work=/a", "--snapshots", "/s"])
  else { Issue.record("expected run"); return }
  #expect(snapshotted.shares.count == 1 && snapshotted.snapshots?.path == "/s")
}

@Test
func runTakesTheProcessorsAMachineCanHaveNoFewerThanItStartsWith() throws {
  let base = ["run", "--instance", "i", "--vcpus", "2", "--memory-mib", "512", "--dir", "/d",
    "--kernel", "/k"]
  guard case .run(let plain) = try parseCommandLine(base),
    case .run(let more) = try parseCommandLine(base + ["--max-vcpus", "6"]),
    case .run(let same) = try parseCommandLine(base + ["--max-vcpus", "2"])
  else { Issue.record("expected run"); return }
  #expect(plain.maximumVcpus == nil)
  #expect(more.vcpus == 2 && more.maximumVcpus == 6)
  #expect(same.maximumVcpus == 2)
  for refused in ["1", "0", "many"] {
    #expect(throws: UsageError.self) { try parseCommandLine(base + ["--max-vcpus", refused]) }
  }
}

@Test
func runTakesASnapshotDirectoryAndASnapshotToStartFrom() throws {
  let base = ["run", "--instance", "i", "--vcpus", "2", "--memory-mib", "512", "--dir", "/d",
    "--kernel", "/k"]
  guard case .run(let plain) = try parseCommandLine(base),
    case .run(let kept) = try parseCommandLine(base + ["--snapshots", "/s"]),
    case .run(let restored) = try parseCommandLine(base + ["--snapshots", "/s", "--restore", "7"])
  else { Issue.record("expected run"); return }
  #expect(plain.snapshots == nil && plain.restore == nil)
  guard case .run(let socketed) = try parseCommandLine(base + ["--sockets", "/v"]) else {
    Issue.record("not a run")
    return
  }
  #expect(plain.sockets == nil && socketed.sockets?.path == "/v")
  guard case .run(let typed) = try parseCommandLine(base + ["--input", "/i"]),
    case .run(let some) = try parseCommandLine(
      base + ["--input", "/i", "--input-devices", "tablet,keyboard"])
  else {
    Issue.record("not a run")
    return
  }
  #expect(plain.input == nil && typed.input?.path == "/i" && typed.inputDevices == nil)
  #expect(some.inputDevices == ["tablet", "keyboard"])
  // The devices need their socket, and each is one the machine can have, once.
  for extra in [["--input-devices", "keyboard"], ["--input", "/i", "--input-devices", "wheel"],
    ["--input", "/i", "--input-devices", "touch,touch"], ["--input", "/i", "--input-devices", ""]]
  {
    #expect(throws: UsageError.self) { try parseCommandLine(base + extra) }
  }
  #expect(kept.snapshots?.path == "/s" && kept.restore == nil)
  #expect(restored.snapshots?.path == "/s" && restored.restore == 7)

  guard case .run(let persistent) = try parseCommandLine(base + ["--pmem", "/pmem=a=b/one=32"])
  else {
    Issue.record("not a run")
    return
  }
  #expect(plain.persistentMemory == nil)
  #expect(
    persistent.persistentMemory == RunSpec.PersistentMemory(
      file: URL(fileURLWithPath: "/pmem=a=b/one"), sizeMiB: 32))
  for extra in [
    ["--pmem"], ["--pmem", "/p"], ["--pmem", "=32"], ["--pmem", "/p=0"],
    ["--pmem", "/p=x"], ["--pmem", "/p=1048577"],
  ] {
    #expect(throws: UsageError.self) { try parseCommandLine(base + extra) }
  }
  guard case .run(let persistentSnapshots) = try parseCommandLine(
    base + ["--pmem", "/p=32", "--snapshots", "/s"])
  else {
    Issue.record("not a run")
    return
  }
  #expect(persistentSnapshots.snapshots?.path == "/s" && persistentSnapshots.persistentMemory != nil)
  // A snapshot to start from needs the directory it is in, and a number.
  for extra in [["--restore", "7"], ["--snapshots", "/s", "--restore", "0"],
    ["--snapshots", "/s", "--restore", "x"]]
  {
    #expect(throws: UsageError.self) { try parseCommandLine(base + extra) }
  }
}

@Test
func runRejectsBadInvocations() throws {
  for argv in [
    // A boot set without a kernel, or with Linux boot inputs.
    ["run", "--instance", "i", "--vcpus", "1", "--memory-mib", "512", "--dir", "/d",
     "--boot-set", "/b"],
    ["run", "--instance", "i", "--vcpus", "1", "--memory-mib", "512", "--dir", "/d",
     "--kernel", "/k", "--boot-set", "/b", "--initrd", "/r"],
    ["run", "--instance", "i", "--vcpus", "1", "--memory-mib", "512", "--dir", "/d",
     "--kernel", "/k", "--boot-set", "/b", "--cmdline", "x"],
    ["run", "--vcpus", "1", "--memory-mib", "512", "--dir", "/d"],
    ["run", "--instance", "i", "--vcpus", "1", "--memory-mib", "512"],
    ["run", "--instance", "i", "--vcpus", "0", "--memory-mib", "512", "--dir", "/d"],
    ["run", "--instance", "i", "--vcpus", "1", "--memory-mib", "0", "--dir", "/d"],
    ["run", "--instance", "i", "--vcpus", "1", "--memory-mib", "512", "--dir", "/d",
     "--net", "bridge"],
    ["inspect"],
  ] {
    #expect(throws: UsageError.self) { try parseCommandLine(argv) }
  }
  #expect(try parseCommandLine(["--help"]) == .help)
  #expect(try parseCommandLine(["--version"]) == .version)
}

// A minimal FAT12 reader: walks the root directory (honouring LFN records)
// and follows cluster chains — enough to prove a guest sees the seed.
private func readSeed(_ image: Data) -> [(name: String, data: Data)] {
  let b = [UInt8](image)
  let spc = Int(b[13])
  let reserved = Int(b[14]) | Int(b[15]) << 8
  let fats = Int(b[16])
  let fatSectors = Int(b[22]) | Int(b[23]) << 8
  let rootSectors = (Int(b[17]) | Int(b[18]) << 8) * 32 / 512
  let root = (reserved + fats * fatSectors) * 512
  let data = root + rootSectors * 512
  func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
  func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
  func nextCluster(_ c: Int) -> Int {
    let o = reserved * 512 + c * 3 / 2
    let pair = u16(o)
    return c % 2 == 0 ? pair & 0xFFF : pair >> 4
  }
  var out: [(name: String, data: Data)] = []
  var lfn = ""
  for slot in 0..<(rootSectors * 512 / 32) {
    let o = root + slot * 32
    if b[o] == 0 { break }
    if b[o] == 0xE5 { lfn = ""; continue }
    let attr = b[o + 11]
    if attr == 0x0F {
      // Accumulate in directory order: records arrive last-part-first.
      var units: [UInt16] = []
      for i in 0..<5 { units.append(UInt16(b[o + 1 + i * 2]) | UInt16(b[o + 2 + i * 2]) << 8) }
      for i in 0..<6 { units.append(UInt16(b[o + 14 + i * 2]) | UInt16(b[o + 15 + i * 2]) << 8) }
      for i in 0..<2 { units.append(UInt16(b[o + 28 + i * 2]) | UInt16(b[o + 29 + i * 2]) << 8) }
      lfn = String(decoding: units, as: UTF16.self) + lfn
      continue
    }
    if attr == 0x08 { lfn = ""; continue }  // volume label
    let name = lfn.isEmpty
      ? String(decoding: b[o..<o + 11].filter { $0 != 0x20 }, as: UTF8.self)
      : String(lfn.trimmingCharacters(in: CharacterSet(["\0", "\u{FFFF}"])))
    lfn = ""
    var cluster = u16(o + 26)
    let size = u32(o + 28)
    var file = Data()
    while cluster >= 2 && cluster < 0xFF8 && file.count < size {
      let start = data + (cluster - 2) * spc * 512
      file.append(contentsOf: b[start..<min(start + spc * 512, b.count)])
      cluster = nextCluster(cluster)
    }
    out.append((name, file.prefix(size)))
  }
  return out
}

@Test
func seedImageIsAMountableCidataFat() throws {
  let userData = Data("#!/bin/sh\necho hi > /done\n".utf8)
  let meta = Data("instance-id: i-abc\nlocal-hostname: i-abc\n".utf8)
  let image = try makeNoCloudImage(files: [
    SeedEntry(name: "meta-data", data: meta),
    SeedEntry(name: "user-data", data: userData),
  ])
  let b = [UInt8](image)
  // Boot signature, label in BPB and root dir, FAT12 filesystem string.
  #expect(b[510] == 0x55 && b[511] == 0xAA)
  #expect(String(decoding: b[43..<54], as: UTF8.self) == "CIDATA     ")
  #expect(String(decoding: b[54..<62], as: UTF8.self) == "FAT12   ")
  #expect(image.count % 512 == 0)

  let files = readSeed(image)
  // LFN names surface the real lowercase filenames — not 8.3 truncations.
  #expect(files.map(\.name) == ["meta-data", "user-data"])
  #expect(files[0].data == meta)
  #expect(files[1].data == userData)
}

@Test
func seedImageCarriesClusterChainedFiles() throws {
  let big = Data((0..<5000).map { UInt8($0 & 0xFF) })  // multi-cluster
  let image = try makeNoCloudImage(files: [
    SeedEntry(name: "user-data", data: big),
    SeedEntry(name: "meta-data", data: Data()),
  ])
  let files = readSeed(image)
  #expect(files.map(\.name) == ["user-data", "meta-data"])
  #expect(files[0].data == big)
  #expect(files[1].data.isEmpty)
}

@Test
func noCloudFilesPromoteAuthorizedKeys() throws {
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("tvmm-seed-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  try "ssh-ed25519 AAAAkey1 host1\nssh-rsa BBBBkey2 host2\n".write(
    to: dir.appendingPathComponent("authorized_keys"), atomically: true, encoding: .utf8)
  try "#!/bin/sh\ntrue\n".write(
    to: dir.appendingPathComponent("user-data"), atomically: true, encoding: .utf8)

  var spec = RunSpec(instance: "i-9", vcpus: 1, memoryMiB: 256, directory: dir)
  spec.ip = "10.0.0.4"
  let files = try noCloudFiles(spec: spec)
  let meta = String(data: try #require(files.first { $0.name == "meta-data" }).data, encoding: .utf8)!
  #expect(meta.contains("instance-id: i-9"))
  #expect(meta.contains("local-hostname: i-9"))
  #expect(meta.contains("tcs-private-ip: 10.0.0.4"))
  #expect(meta.contains("- ssh-ed25519 AAAAkey1 host1"))
  #expect(meta.contains("- ssh-rsa BBBBkey2 host2"))
  // user-data passes through untouched.
  #expect(String(data: try #require(files.first { $0.name == "user-data" }).data,
                 encoding: .utf8) == "#!/bin/sh\ntrue\n")
}
