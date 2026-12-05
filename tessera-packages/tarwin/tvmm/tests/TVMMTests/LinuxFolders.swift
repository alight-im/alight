#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Testing

@testable import TVMM
@testable import TVMMLinux

// Host folders behind virtio-fs (§24.3, VM-058): the folder service over a
// directory of this host, and a Linux guest mounting two of them.

private let kvmAvailable: Bool = KvmCallGate() != nil

/// A scratch directory holding `folder` (what is granted) beside `secret`
/// (what is not).
private final class Scratch {
  let base: URL
  var folder: URL { base.appendingPathComponent("folder") }
  var secret: URL { base.appendingPathComponent("secret") }

  init() throws {
    base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tvmm-f-\(UInt32.random(in: 0...UInt32.max))")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: secret, withIntermediateDirectories: true)
    try Data("outside".utf8).write(to: secret.appendingPathComponent("secret"))
    // Links out of the folder: by a path from the root, and by one from
    // the folder.
    try FileManager.default.createSymbolicLink(
      atPath: folder.appendingPathComponent("absolute").path,
      withDestinationPath: secret.appendingPathComponent("secret").path)
    try FileManager.default.createSymbolicLink(
      atPath: folder.appendingPathComponent("relative").path, withDestinationPath: "../secret")
  }
  deinit { try? FileManager.default.removeItem(at: base) }

  func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
  func text(_ name: String) -> String? {
    FileManager.default.contents(atPath: path(name)).map { String(decoding: $0, as: UTF8.self) }
  }
  func client(writable: Bool = true) throws -> FolderClient {
    let volume = try #require(HostFolderVolume(path: folder.path))
    var grant = TvmmFolderGrant()
    grant.writable = writable
    return FolderClient(service: TvmmFolderService(volume: volume, grant: grant))
  }
}

/// What the guest makes, writes, renames, links and removes through the
/// service is what the host's folder then holds, and what the host put
/// there is what the guest reads.
@Test func hostFolderHoldsWhatTheGuestDidToIt() throws {
  let scratch = try Scratch()
  try Data("from the host".utf8).write(to: URL(fileURLWithPath: scratch.path("hosted")))
  let client = try scratch.client()

  let hosted = try #require(client.lookup("hosted"))
  #expect(hosted.mode & 0o170000 == 0o100000 && hosted.size == 13)
  let reading = try #require(client.open(hosted.node))
  #expect(client.read(hosted.node, reading, at: 5, 100) == .reply(Array("the host".utf8)))
  #expect(client.read(hosted.node, reading, at: 100, 100) == .reply([]))
  // Opened to read, it is not written through that handle.
  #expect(client.write(hosted.node, reading, at: 0, [1]) == .error(9))

  let directory = try #require(client.makeDirectory("made"))
  let file = try #require(client.create("file", in: directory))
  let body = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7) }
  var written = 0
  while written < body.count {
    let part = Array(body[written..<min(written + 100_000, body.count)])
    guard case .reply(let reply) = client.write(file.node, file.handle, at: UInt64(written), part)
    else {
      Issue.record("write refused")
      return
    }
    written += Int(client.order.load32(reply, 0))
  }
  #expect(FileManager.default.contents(atPath: scratch.path("made/file")) == Data(body))
  #expect(client.read(file.node, file.handle, at: 299_990, 100) == .reply(Array(body[299_990...])))
  // Creating it again, alone, is refused; creating over it opens it.
  #expect(client.call(35, node: directory, FolderClient.words([0o200 | 2, 0o644, 0, 0]) + FolderClient.name("file")) == .error(17))
  let reopened = try #require(client.create("file", in: directory))
  #expect(reopened.node == file.node)

  // Truncate through the node, then rename, link, and remove.
  var truncate = FolderClient.words([8, 0]) + [UInt8](repeating: 0, count: 80)
  truncate.replaceSubrange(16..<24, with: FolderClient.longs([10]))
  guard case .reply = client.call(4, node: file.node, truncate) else {
    Issue.record("truncate refused")
    return
  }
  #expect(FileManager.default.contents(atPath: scratch.path("made/file")) == Data(body[..<10]))
  #expect(
    client.call(12, node: directory, FolderClient.longs([1]) + FolderClient.name("file") + FolderClient.name("moved"))
      == .reply([]))
  #expect(scratch.text("made/file") == nil && scratch.text("moved")?.utf8.count == 10)
  // Renaming onto a name that exists, when asked not to replace it.
  #expect(
    client.call(45, FolderClient.longs([1, 1]) + FolderClient.name("moved") + FolderClient.name("hosted"))
      == .error(17))
  #expect(client.entry(client.call(13, FolderClient.longs([file.node]) + FolderClient.name("second")))?.node == file.node)
  #expect(scratch.text("second")?.utf8.count == 10)
  #expect(client.call(11, FolderClient.name("moved")) == .error(20))
  #expect(client.call(10, FolderClient.name("moved")) == .reply([]))
  #expect(client.call(11, FolderClient.name("made")) == .reply([]))
  #expect(scratch.text("moved") == nil)
  #expect(!FileManager.default.fileExists(atPath: scratch.path("made")))
  // The file is still the guest's through the handle it holds.
  #expect(client.read(file.node, file.handle, at: 0, 100) == .reply(Array(body[..<10])))
  #expect(client.names(1) == ["absolute", "hosted", "relative", "second"])
}

/// A link in the folder is a link to the guest, never a way out: the
/// service names the link itself, does not open it, and finds nothing
/// through it; and what the guest links leads the host nowhere either.
@Test func hostFolderLinksAreNeverFollowed() throws {
  let scratch = try Scratch()
  let client = try scratch.client()
  for name in ["absolute", "relative"] {
    let link = try #require(client.lookup(name))
    #expect(link.mode & 0o170000 == 0o120000)
    // Its target is text for the guest to resolve where the guest is.
    guard case .reply(let target) = client.call(5, node: link.node) else {
      Issue.record("no target")
      return
    }
    #expect(String(decoding: target, as: UTF8.self).hasSuffix("secret"))
    for flags: UInt32 in [0, 1, 2, 0o1000] {
      guard case .error = client.call(14, node: link.node, FolderClient.words([flags, 0])) else {
        Issue.record("a link was opened")
        return
      }
    }
    #expect(client.open(link.node, directory: true) == nil)
    #expect(client.lookup("secret", in: link.node) == nil)
    // Creating over the link does not make or open what it names.
    guard case .error = client.call(35, FolderClient.words([2, 0o644, 0, 0]) + FolderClient.name(name))
    else {
      Issue.record("a link was created through")
      return
    }
    var truncate = FolderClient.words([8, 0]) + [UInt8](repeating: 0, count: 80)
    truncate.replaceSubrange(16..<24, with: FolderClient.longs([0]))
    guard case .error = client.call(4, node: link.node, truncate) else {
      Issue.record("a link was truncated through")
      return
    }
  }
  // Changing a link's permissions or times changes nothing it names.
  let secret = scratch.secret.appendingPathComponent("secret").path
  var before = stat()
  #expect(stat(secret, &before) == 0)
  for name in ["absolute", "relative"] {
    let link = try #require(client.lookup(name))
    var change = FolderClient.words([1 | 0x10 | 0x20, 0]) + [UInt8](repeating: 0, count: 80)
    change.replaceSubrange(32..<48, with: FolderClient.longs([1000, 2000]))
    change.replaceSubrange(68..<72, with: FolderClient.words([0o777]))
    _ = client.call(4, node: link.node, change)
    change.replaceSubrange(0..<4, with: FolderClient.words([0x10 | 0x20]))
    _ = client.call(4, node: link.node, change)
  }
  var after = stat()
  #expect(stat(secret, &after) == 0)
  #expect(after.st_mode == before.st_mode && after.st_mtim.tv_sec == before.st_mtim.tv_sec)
  var directory = stat()
  #expect(stat(scratch.secret.path, &directory) == 0)
  #expect(directory.st_mode & 0o777 != 0o777 && directory.st_mtim.tv_sec != 2000)
  // A link the guest makes to a path of the host's is text.
  let made = try #require(
    client.entry(
      client.call(
        6, FolderClient.name("mine") + FolderClient.name(scratch.secret.path + "/secret"))))
  #expect(made.mode & 0o170000 == 0o120000)
  #expect(client.open(made.node) == nil)
  #expect(
    try String(contentsOf: scratch.secret.appendingPathComponent("secret"), encoding: .utf8)
      == "outside")
  #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.secret.path) == ["secret"])
}

/// A directory of the host's is read whole, and a file held by the guest
/// is the same node however it is named.
@Test func hostFolderDirectoryIsReadWhole() throws {
  let scratch = try Scratch()
  var expected = ["absolute", "relative"]
  for index in 0..<700 {
    let name = "n\(index)" + String(repeating: "y", count: index % 50)
    try Data().write(to: URL(fileURLWithPath: scratch.path(name)))
    expected.append(name)
  }
  let client = try scratch.client(writable: false)
  #expect(client.names(1, room: 512) == expected.sorted())
  #expect(client.names(1, room: 65536) == expected.sorted())
  guard case .reply(let space) = client.call(17) else {
    Issue.record("no statistics")
    return
  }
  #expect(space.count == 80 && client.order.load32(space, 40) != 0)
}

/// A Linux guest mounts a folder it may change and one it may only read
/// (§24.3 virtio-fs): what the host put in them the guest reads, what the
/// guest does beneath the first is what the host then finds there, the
/// second is unchanged, and links out of a folder lead the guest nowhere
/// on the host. Needs the kernel image and initramfs of `tests/linux-guest`.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestMountsHostFolders() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let scratch = try Scratch()
  let kept = scratch.base.appendingPathComponent("kept")
  try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
  try Data("kept as it was".utf8).write(to: kept.appendingPathComponent("from-host"))
  try Data("host says hello\n".utf8).write(to: URL(fileURLWithPath: scratch.path("from-host")))
  let big = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
  try big.write(to: URL(fileURLWithPath: scratch.path("big")))
  try Data("x".utf8).write(to: URL(fileURLWithPath: scratch.path("gone")))
  try Data("to be emptied".utf8).write(to: URL(fileURLWithPath: scratch.path("emptied")))
  for directory in ["empty", "many"] {
    try FileManager.default.createDirectory(
      atPath: scratch.path(directory), withIntermediateDirectories: true)
  }
  for index in 0..<1500 {
    try Data().write(to: URL(fileURLWithPath: scratch.path("many/file-\(index)")))
  }

  var pipes: [Int32] = [0, 0]
  #expect(pipe(&pipes) == 0)
  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 256 << 20)
  configuration.cpus = 2
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.folders"
  configuration.folders = [
    HostMachineFolder(tag: "shared", path: scratch.folder.path),
    HostMachineFolder(tag: "kept", path: kept.path, writable: false),
  ]
  configuration.consoleOutput = pipes[1]
  let output = pipes[0]
  final class Text: @unchecked Sendable { var value = "" }
  let text = Text()
  let reader = try #require(
    HostThread {
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(output, &buffer, buffer.count)
        guard count > 0 else { return }
        text.value += String(decoding: buffer[..<count], as: UTF8.self)
      }
    })
  let end = LinuxGuest.run(configuration)
  close(pipes[1])
  reader.join()
  close(pipes[0])
  #expect(end == .success(.shutdown))
  let console = text.value

  // What the guest read.
  let sum = try #require(
    { () -> String? in
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      process.arguments = ["md5sum", scratch.path("big")]
      let out = Pipe()
      process.standardOutput = out
      try? process.run()
      process.waitUntilExit()
      return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .split(separator: " ").first.map(String.init)
    }())
  for line in [
    "tvmm-guest-mounted:", "tvmm-guest-read:host says hello:", "tvmm-guest-sum:\(sum):",
    "tvmm-guest-owner:0:0:", "tvmm-guest-through:guest-wrote:", "tvmm-guest-list:1500:",
    "tvmm-guest-outside::", "tvmm-guest-target:\(scratch.secret.path)/secret:",
    "tvmm-guest-kept:kept as it was:", "tvmm-guest-refused-new:", "tvmm-guest-refused-write:",
    "tvmm-guest-refused-remove:", "tvmm-guest-space:", "tvmm-guest-unmounted:",
  ] {
    #expect(console.contains(line), "\(line) not in \(console)")
  }

  // What the guest left.
  #expect(scratch.text("made/renamed") == "guest-wrote\n" && scratch.text("made/file") == nil)
  #expect(scratch.text("made/hard") == "guest-wrote\n")
  #expect(FileManager.default.contents(atPath: scratch.path("made/copy")) == big)
  #expect(try FileManager.default.destinationOfSymbolicLink(atPath: scratch.path("made/link")) == "renamed")
  #expect(!FileManager.default.fileExists(atPath: scratch.path("gone")))
  #expect(!FileManager.default.fileExists(atPath: scratch.path("empty")))
  #expect(scratch.text("emptied") == "")
  #expect(scratch.text("from-host") == "host says hello\nmore\n")
  var status = stat()
  #expect(stat(scratch.path("made/renamed"), &status) == 0)
  #expect(status.st_mode & 0o777 == 0o600 && status.st_nlink == 2)
  #expect(try FileManager.default.contentsOfDirectory(atPath: kept.path) == ["from-host"])
  #expect(try String(contentsOf: kept.appendingPathComponent("from-host"), encoding: .utf8) == "kept as it was")
  #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.secret.path) == ["secret"])
}

/// A Linux guest mounts its folders with DAX (§24.3 "with DAX windows",
/// VM-060), which its kernel does only for a device with a window: what it
/// then reads is what the host's files hold, what it writes in place,
/// appends and writes through a mapping of its own is what the host finds
/// in them, and a folder it may only read is unchanged. The window is
/// smaller than the files read, so the guest takes ranges back and maps
/// them again. Needs the kernel image and initramfs of `tests/linux-guest`.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestReadsAndWritesFolderFilesThroughDaxWindows() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let scratch = try Scratch()
  let kept = scratch.base.appendingPathComponent("kept")
  try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
  func pattern(_ count: Int, _ seed: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: ($0 &+ seed) &* 31 &+ $0 >> 9) })
  }
  func sum(_ data: Data) throws -> String {
    let file = scratch.base.appendingPathComponent("sum")
    try data.write(to: file)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["md5sum", file.path]
    let out = Pipe()
    process.standardOutput = out
    try process.run()
    process.waitUntilExit()
    return try #require(
      String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .split(separator: " ").first.map(String.init))
  }
  var big = pattern(3_000_000, 0)
  try big.write(to: URL(fileURLWithPath: scratch.path("big")))
  try big.write(to: kept.appendingPathComponent("big"))
  var more: [String: Data] = [:]
  for index in 0..<6 {
    more["more-\(index)"] = pattern(2_500_000 + index * 4096, index + 1)
    try more["more-\(index)"]!.write(to: URL(fileURLWithPath: scratch.path("more-\(index)")))
  }
  var mapped = pattern(10_000, 9)
  try mapped.write(to: URL(fileURLWithPath: scratch.path("mapped")))
  try pattern(9_000, 3).write(to: URL(fileURLWithPath: scratch.path("cut")))

  var pipes: [Int32] = [0, 0]
  #expect(pipe(&pipes) == 0)
  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 256 << 20)
  configuration.cpus = 2
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.window"
  // Four ranges of a Linux guest's, for seven files of two each.
  configuration.folders = [
    HostMachineFolder(tag: "shared", path: scratch.folder.path, windowBytes: 8 << 20),
    HostMachineFolder(tag: "kept", path: kept.path, writable: false),
  ]
  configuration.consoleOutput = pipes[1]
  let output = pipes[0]
  final class Text: @unchecked Sendable { var value = "" }
  let text = Text()
  let reader = try #require(
    HostThread {
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(output, &buffer, buffer.count)
        guard count > 0 else { return }
        text.value += String(decoding: buffer[..<count], as: UTF8.self)
      }
    })
  let end = LinuxGuest.run(configuration)
  close(pipes[1])
  reader.join()
  close(pipes[0])
  #expect(end == .success(.shutdown))
  let console = text.value

  var expected = [
    "tvmm-guest-mounted:", "tvmm-guest-mounted-kept:", "tvmm-guest-options:2:",
    "tvmm-guest-sum:\(try sum(big)):", "tvmm-guest-kept:\(try sum(big)):",
    "tvmm-guest-refused-write:", "tvmm-guest-cut:100:", "tvmm-guest-unmounted:",
  ]
  #expect(try Data(contentsOf: kept.appendingPathComponent("big")) == big)
  big.replaceSubrange(2_097_145..<2_097_161, with: Data("written-in-place".utf8))
  expected.append("tvmm-guest-patched:\(try sum(big)):")
  big.append(Data("grown\n".utf8))
  expected.append("tvmm-guest-grown:\(try sum(big)):")
  expected.append("tvmm-guest-again:\(try sum(big)):")
  for (name, data) in more { expected.append("tvmm-guest-more:\(name):\(try sum(data)):") }
  mapped.replaceSubrange(5000..<5019, with: Data("through-the-mapping".utf8))
  if console.contains("tvmm-guest-mapped:") {
    expected.append("tvmm-guest-mapped:\(mapped.reduce(UInt64(0)) { $0 + UInt64($1) }):")
    #expect(try Data(contentsOf: URL(fileURLWithPath: scratch.path("mapped"))) == mapped)
  }
  for line in expected { #expect(console.contains(line), "\(line) not in \(console)") }

  // What the guest left.
  #expect(try Data(contentsOf: URL(fileURLWithPath: scratch.path("big"))) == big)
  #expect(try Data(contentsOf: URL(fileURLWithPath: scratch.path("cut"))) == pattern(9_000, 3).prefix(100))
}

/// A folder that is not there, and two folders of one tag, are not a
/// machine.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil))
func machineRefusesFoldersItCannotServe() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let scratch = try Scratch()
  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 128 << 20)
  let missing = scratch.path("missing")
  configuration.folders = [HostMachineFolder(tag: "a", path: missing)]
  #expect(LinuxGuest.run(configuration) == .failure(.folder(missing)))
  configuration.folders = [
    HostMachineFolder(tag: "a", path: scratch.folder.path),
    HostMachineFolder(tag: "a", path: scratch.secret.path),
  ]
  guard case .failure(.configuration) = LinuxGuest.run(configuration) else {
    Issue.record("two folders of one tag were a machine")
    return
  }
  configuration.folders = [
    HostMachineFolder(tag: String(repeating: "t", count: 37), path: scratch.folder.path)
  ]
  guard case .failure(.configuration) = LinuxGuest.run(configuration) else {
    Issue.record("a tag too long was a machine")
    return
  }
  // A window a guest could not take as memory, and windows that together
  // exceed what the machine can place.
  configuration.folders = [
    HostMachineFolder(tag: "a", path: scratch.folder.path, windowBytes: (2 << 20) + 4096)
  ]
  guard case .failure(.configuration) = LinuxGuest.run(configuration) else {
    Issue.record("a window of no whole mapping ranges was a machine")
    return
  }
  configuration.folders = (0..<3).map {
    HostMachineFolder(
      tag: "t\($0)", path: scratch.folder.path, windowBytes: HostMachine.pciWindow.length / 2)
  }
  guard case .failure(.configuration) = LinuxGuest.run(configuration) else {
    Issue.record("more window than the machine can place was a machine")
    return
  }
}

/// A console for the snapshot test: the guest's output collected as it
/// prints, input typed into the machine, and a host thread playing the
/// capture's part beside the machine's run.
private final class SnapConsole: @unchecked Sendable {
  let toGuest: [Int32]
  let fromGuest: [Int32]
  private var collected = ""
  private let lock = NSLock()
  private var reader: HostThread?
  private var host: HostThread?

  init() throws {
    var to: [Int32] = [0, 0]
    var from: [Int32] = [0, 0]
    guard pipe(&to) == 0, pipe(&from) == 0 else { throw LinuxGuestError.host }
    toGuest = to
    fromGuest = from
    let output = from[0]
    let thread = HostThread { [self] in
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(output, &buffer, buffer.count)
        guard count > 0 else { return }
        lock.lock()
        collected += String(decoding: buffer[..<count], as: UTF8.self)
        lock.unlock()
      }
    }
    guard let thread else { throw LinuxGuestError.host }
    reader = thread
  }

  var text: String {
    lock.lock()
    defer { lock.unlock() }
    return collected
  }

  func type(_ line: String) {
    let bytes = Array((line + "\n").utf8)
    _ = write(toGuest[1], bytes, bytes.count)
  }

  func wait(_ condition: () -> Bool) -> Bool {
    for _ in 0..<900 {
      if condition() { return true }
      usleep(100_000)
    }
    return condition()
  }

  func play(_ part: @escaping @Sendable () -> Void) throws {
    guard let thread = HostThread(part) else { throw LinuxGuestError.host }
    host = thread
  }

  func finish() {
    host?.join()
    close(fromGuest[1])
    reader?.join()
    for descriptor in [fromGuest[0], toGuest[0], toGuest[1]] { close(descriptor) }
  }
}

/// §24.4 with virtio-fs end to end: a machine whose guest has not mounted
/// its folder is snapshotted — the device's record is exact while no
/// session is live — and the machine restored from the snapshot is the
/// same waiting guest, which mounts the folder then and writes to it. A
/// capture attempted while the session is live is refused and changes
/// nothing: the running guest carries on, and no snapshot is published.
/// Needs the kernel image and initramfs of `tests/linux-guest`.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestFolderIsSnapshottedIdleAndRestoredBeforeMount() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let scratch = try Scratch()
  try Data("host says hello\n".utf8).write(to: URL(fileURLWithPath: scratch.path("from-host")))
  let snapshots = scratch.base.appendingPathComponent("snapshots")
  try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
  let volume = try #require(LinuxSnapshotDirectory(path: snapshots.path))

  final class Outcome: @unchecked Sendable {
    var first: Result<TvmmSnapshotManifest, TvmmSnapshotError>?
    var live: Result<TvmmSnapshotManifest, TvmmSnapshotError>?
    var booted = false
  }
  let outcome = Outcome()
  let control = HostMachineControl()
  let first = try SnapConsole()
  try first.play {
    guard first.wait({ first.text.contains("tvmm-guest-unmounted") }) else { return }
    outcome.first = control.snapshot(identifier: 1, to: volume)
    first.type("first")
    guard first.wait({ first.text.contains("tvmm-guest-wrote:first:") }) else { return }
    // The session is live now: the device's state is the host service's
    // as much as the machine's, so the capture is refused.
    outcome.live = control.snapshot(identifier: 2, to: volume)
    first.type("done")
    outcome.booted = true
  }
  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 256 << 20)
  configuration.cpus = 2
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.fsn"
  configuration.folders = [HostMachineFolder(tag: "shared", path: scratch.folder.path)]
  configuration.consoleOutput = first.fromGuest[1]
  configuration.consoleInput = first.toGuest[0]
  configuration.control = control
  let firstEnd = LinuxGuest.run(configuration)
  first.finish()
  #expect(firstEnd == .success(.shutdown))
  #expect(outcome.booted)
  // The idle capture committed; the live one was refused and published
  // nothing.
  let taken = try #require(outcome.first)
  let committed = try taken.get()
  #expect(committed.identifier == 1)
  #expect(outcome.live != nil)
  if case .success = outcome.live {
    Issue.record("a snapshot of a machine whose folder session is live committed")
  }
  if case .success = TvmmSnapshotStore(volume: volume).manifest(2) {
    Issue.record("a manifest exists for the refused capture")
  }
  // The capture changed nothing of the running guest: it carried on with
  // its folder.
  #expect(first.text.contains("tvmm-guest-mounted:first:"))
  #expect(first.text.contains("tvmm-guest-read:host says hello"))
  #expect(scratch.text("written-first") == "first\n")

  // The second machine starts from the snapshot: the same waiting guest,
  // which mounts the folder now — the device it finds is exactly the one
  // the first machine's snapshot left.
  let second = try SnapConsole()
  configuration.consoleOutput = second.fromGuest[1]
  configuration.consoleInput = second.toGuest[0]
  configuration.control = nil
  configuration.restore = HostMachineRestore(volume: volume, identifier: 1)
  second.type("restored")
  second.type("done")
  let secondEnd = LinuxGuest.run(configuration)
  second.finish()
  #expect(secondEnd == .success(.shutdown))
  #expect(second.text.contains("tvmm-guest-mounted:restored:"), "\(second.text)")
  #expect(second.text.contains("tvmm-guest-read:host says hello"))
  #expect(second.text.contains("tvmm-guest-wrote:restored:"))
  // It did not boot again: nothing before the snapshot repeats.
  #expect(!second.text.contains("tvmm-guest-unmounted\n"))
  #expect(scratch.text("written-restored") == "restored\n")
}
#endif
