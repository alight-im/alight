#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Testing

@testable import TVMM
@testable import TVMMLinux

private let kvmAvailable: Bool = KvmCallGate() != nil

/// A console whose reader thread hands each chunk of guest output to
/// `seen`, with the text so far.
private final class GuestConsole: @unchecked Sendable {
  var toGuest: [Int32] = [0, 0]
  var fromGuest: [Int32] = [0, 0]
  var text = ""
  private var reader: HostThread?

  init(_ seen: @escaping @Sendable (GuestConsole) -> Void) throws {
    #expect(pipe(&toGuest) == 0 && pipe(&fromGuest) == 0)
    let output = fromGuest[0]
    let console = self
    let thread = HostThread {
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(output, &buffer, buffer.count)
        guard count > 0 else { return }
        console.text += String(decoding: buffer[..<count], as: UTF8.self)
        seen(console)
      }
    }
    reader = thread
    if thread == nil { throw LinuxGuestError.host }
  }

  func type(_ line: String) {
    let bytes = Array((line + "\n").utf8)
    _ = write(toGuest[1], bytes, bytes.count)
  }

  /// After the machine ended: collect the rest of its output.
  func finish() {
    close(fromGuest[1])
    reader?.join()
    for descriptor in [fromGuest[0], toGuest[0], toGuest[1]] { close(descriptor) }
  }
}

/// §24.4 end to end on a Linux guest: a running machine is snapshotted
/// while its user space waits for console input, and stopped; a second
/// machine started from the snapshot is that same guest, which hears the
/// line typed to it, answers, and powers off. Nothing of the first
/// machine's boot is repeated: the second never loads a kernel.
@Test(
  .enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil), arguments: [1, 4])
func linuxGuestSnapshotRestoresIntoANewMachineThatCarriesOn(cpus: Int) throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-snapshot-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let token = (0..<4096).map { _ in UInt8.random(in: 0...255) }
  let disk = scratch.appendingPathComponent("disk.img")
  try Data(token + [UInt8](repeating: 0, count: 3 * 4096)).write(to: disk)
  let volume = try #require(LinuxSnapshotDirectory(path: scratch.path))

  final class Outcome: @unchecked Sendable {
    var snapshot: Result<TvmmSnapshotManifest, TvmmSnapshotError>?
    var done = false
    let volume: LinuxSnapshotDirectory
    init(_ volume: LinuxSnapshotDirectory) { self.volume = volume }
  }
  let outcome = Outcome(volume)
  let control = HostMachineControl()
  let first = try GuestConsole { console in
    guard !outcome.done, console.text.contains("tvmm-guest-ready") else { return }
    outcome.done = true
    // The guest is in user space, waiting to be typed to.
    outcome.snapshot = control.snapshot(identifier: 1, stopping: true, to: outcome.volume)
  }

  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 128 << 20)
  configuration.cpus = cpus
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1"
  configuration.disks = [disk.path]
  configuration.consoleOutput = first.fromGuest[1]
  configuration.consoleInput = first.toGuest[0]
  configuration.control = control
  let firstEnd = LinuxGuest.run(configuration)
  first.finish()
  #expect(firstEnd == .success(.stopped))
  let taken = try #require(outcome.snapshot)
  let manifest = try taken.get()
  #expect(manifest.identifier == 1)
  #expect(first.text.contains("tvmm-guest-cpus:\(cpus):"))
  #expect(!first.text.contains("tvmm-guest-heard"))

  // The second machine: same configuration, started from the snapshot.
  let word = "typed-\(UInt32.random(in: 0...UInt32.max))"
  let second = try GuestConsole { _ in }
  configuration.consoleOutput = second.fromGuest[1]
  configuration.consoleInput = second.toGuest[0]
  configuration.control = nil
  configuration.restore = HostMachineRestore(volume: volume, identifier: 1)
  second.type(word)
  let secondEnd = LinuxGuest.run(configuration)
  second.finish()
  #expect(secondEnd == .success(.shutdown))
  #expect(second.text.contains("tvmm-guest-heard:\(word):"))
  // It did not boot: the lines the guest's init printed before the
  // snapshot are not printed again.
  #expect(!second.text.contains("tvmm-guest-ready"))

  // A machine of another shape is not started from it.
  var other = configuration
  other.cpus = cpus + 1
  let refused = try GuestConsole { _ in }
  other.consoleOutput = refused.fromGuest[1]
  other.consoleInput = refused.toGuest[0]
  let refusedEnd = LinuxGuest.run(other)
  refused.finish()
  #expect(refusedEnd == .failure(.snapshot(.mismatch)))

  // Nor one whose processors lack a feature the guest booted with.
  if let host = KvmCallGate().map({ TvmmX64Features(rawValue: $0.hostCpuFeatures) }),
    host.contains(.sse4)
  {
    var lesser = configuration
    lesser.cpuFeatures = []
    let lesserConsole = try GuestConsole { _ in }
    lesser.consoleOutput = lesserConsole.fromGuest[1]
    lesser.consoleInput = lesserConsole.toGuest[0]
    let lesserEnd = LinuxGuest.run(lesser)
    lesserConsole.finish()
    #expect(lesserEnd == .failure(.snapshot(.mismatch)))
  }
}

/// §24.4 with virtio-pmem end to end (VM-069): the directly addressed
/// memory is captured with the stopped machine, the backing can move on
/// afterwards, and a machine restored from the snapshot starts with the
/// memory exactly as it was captured.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestSnapshotRestoresPersistentMemoryIntoANewMachine() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-pmem-snapshot-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let volume = try #require(LinuxSnapshotDirectory(path: scratch.path))
  let backing = scratch.appendingPathComponent("pmem.img")
  try Data().write(to: backing)
  let memoryBytes = UInt64(1 << 20)
  let original = Array("pmem-before-snapshot".utf8)
  let moved = Array("pmem-after-snapshot!".utf8)

  final class Outcome: @unchecked Sendable {
    var snapshot: Result<TvmmSnapshotManifest, TvmmSnapshotError>?
    var done = false
    let volume: LinuxSnapshotDirectory
    init(_ volume: LinuxSnapshotDirectory) { self.volume = volume }
  }
  let outcome = Outcome(volume)
  let control = HostMachineControl()
  let first = try GuestConsole { console in
    guard !outcome.done, console.text.contains("tvmm-guest-ready") else { return }
    outcome.done = true
    // The backing is the memory. This write is present to the machine's
    // shared pages even though it did not come from the guest.
    let descriptor = open(backing.path, O_WRONLY | O_CLOEXEC)
    if descriptor >= 0 {
      original.withUnsafeBytes { bytes in
        _ = pwrite(descriptor, bytes.baseAddress, bytes.count, 37)
      }
      close(descriptor)
    }
    outcome.snapshot = control.snapshot(identifier: 1, stopping: true, to: outcome.volume)
  }

  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 128 << 20)
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1"
  configuration.consoleOutput = first.fromGuest[1]
  configuration.consoleInput = first.toGuest[0]
  configuration.control = control
  configuration.persistentMemory = HostMachinePersistentMemory(
    path: backing.path, bytes: memoryBytes)
  let firstEnd = LinuxGuest.run(configuration)
  first.finish()
  #expect(firstEnd == .success(.stopped))
  let taken = try #require(outcome.snapshot)
  let manifest = try taken.get()
  #expect(manifest.identifier == 1)

  // The backing moves on after the snapshot. Restore discards this, just
  // as it does a writable disk's later contents.
  let descriptor = open(backing.path, O_WRONLY | O_CLOEXEC)
  try #require(descriptor >= 0)
  moved.withUnsafeBytes { bytes in
    #expect(pwrite(descriptor, bytes.baseAddress, bytes.count, 37) == bytes.count)
  }
  #expect(close(descriptor) == 0)

  let word = "typed-\(UInt32.random(in: 0...UInt32.max))"
  let second = try GuestConsole { _ in }
  configuration.consoleOutput = second.fromGuest[1]
  configuration.consoleInput = second.toGuest[0]
  configuration.control = nil
  configuration.restore = HostMachineRestore(volume: volume, identifier: 1)
  second.type(word)
  let secondEnd = LinuxGuest.run(configuration)
  second.finish()
  #expect(secondEnd == .success(.shutdown))
  #expect(second.text.contains("tvmm-guest-heard:\(word):"))

  var bytes = [UInt8](repeating: 0, count: original.count)
  let verify = open(backing.path, O_RDONLY | O_CLOEXEC)
  try #require(verify >= 0)
  #expect(bytes.withUnsafeMutableBytes { pread(verify, $0.baseAddress, $0.count, 37) } == bytes.count)
  #expect(close(verify) == 0)
  #expect(bytes == original)
}
/// A snapshot directory on a file system without clones: a clone is a
/// copy of the file's data, holes left holes. Only for tests, where the
/// cost of the copy is no matter.
final class CopyingVolume: TvmmSnapshotVolume, @unchecked Sendable {
  let under: LinuxSnapshotDirectory
  init(_ under: LinuxSnapshotDirectory) { self.under = under }
  func create(_ name: String) -> Bool { under.create(name) }
  func clone(_ source: String, as name: String) -> Bool {
    if under.clone(source, as: name) { return true }
    guard let size = under.size(source), under.create(name), under.resize(name, bytes: size)
    else { return false }
    var position: UInt64 = 0
    while let run = under.data(in: source, from: position) {
      var offset = run.start
      while offset < run.end {
        let count = Int(min(1 << 20, run.end - offset))
        guard let bytes = under.read(source, offset: offset, count: count),
          under.write(name, offset: offset, bytes)
        else { return false }
        offset += UInt64(count)
      }
      position = run.end
    }
    return true
  }
  func resize(_ name: String, bytes: UInt64) -> Bool { under.resize(name, bytes: bytes) }
  func write(_ name: String, offset: UInt64, _ bytes: [UInt8]) -> Bool {
    under.write(name, offset: offset, bytes)
  }
  func read(_ name: String, offset: UInt64, count: Int) -> [UInt8]? {
    under.read(name, offset: offset, count: count)
  }
  func size(_ name: String) -> UInt64? { under.size(name) }
  func synchronize(_ name: String) -> Bool { under.synchronize(name) }
  func rename(_ from: String, to: String) -> Bool { under.rename(from, to: to) }
  func remove(_ name: String) -> Bool { under.remove(name) }
}

/// Snapshots of a machine at work: every processor of the guest computes
/// and its disk is being written when each is taken. The first is a full
/// snapshot after which the machine runs on; the second stores only what
/// was written since, and the machine ends there. A machine started from
/// the second knows what the guest heard between the two (so the pages
/// written since the first were all found, the guest's and the device
/// models'); one started from the first has never heard it, and finds
/// its disk as it was then, not as the later machines left it.
@Test(
  .enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil), arguments: [1, 4])
func linuxGuestAtWorkIsSnapshottedIncrementallyAndEachSnapshotRestores(cpus: Int) throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-snapshot-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let disk = scratch.appendingPathComponent("disk.img")
  try Data([UInt8](repeating: 0, count: 4 * 4096)).write(to: disk)
  let volume = CopyingVolume(try #require(LinuxSnapshotDirectory(path: scratch.path)))

  final class Outcome: @unchecked Sendable {
    var results: [Result<TvmmSnapshotManifest, TvmmSnapshotError>] = []
    var refusedParent: Result<TvmmSnapshotManifest, TvmmSnapshotError>?
  }
  let outcome = Outcome()
  let control = HostMachineControl()
  let first = try GuestConsole { console in
    if outcome.results.isEmpty, console.text.contains("tvmm-guest-busy") {
      outcome.results.append(control.snapshot(identifier: 1, to: volume))
      // Not relative to a snapshot this machine took.
      outcome.refusedParent = control.snapshot(identifier: 9, parent: 7, to: volume)
      console.type("alpha")
    } else if outcome.results.count == 1, console.text.contains("tvmm-guest-first:alpha:") {
      outcome.results.append(
        control.snapshot(identifier: 2, parent: 1, stopping: true, to: volume))
    }
  }
  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 128 << 20)
  configuration.cpus = cpus
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.snapshot"
  configuration.disks = [disk.path]
  configuration.consoleOutput = first.fromGuest[1]
  configuration.consoleInput = first.toGuest[0]
  configuration.control = control
  let firstEnd = LinuxGuest.run(configuration)
  first.finish()
  #expect(firstEnd == .success(.stopped))
  try #require(outcome.results.count == 2)
  let full = try outcome.results[0].get()
  let incremental = try outcome.results[1].get()
  #expect(full.parent == 0)
  #expect(incremental.parent == 1)
  #expect(outcome.refusedParent == .failure(.mismatch))
  #expect(!first.text.contains("tvmm-guest-second"))
  configuration.control = nil

  // From the second snapshot: the guest has heard "alpha".
  let later = try GuestConsole { _ in }
  configuration.consoleOutput = later.fromGuest[1]
  configuration.consoleInput = later.toGuest[0]
  configuration.restore = HostMachineRestore(volume: volume, identifier: 2)
  later.type("beta")
  let laterEnd = LinuxGuest.run(configuration)
  later.finish()
  #expect(laterEnd == .success(.shutdown))
  #expect(later.text.contains("tvmm-guest-second:alpha:beta:alpha:"))
  #expect(!later.text.contains("tvmm-guest-busy"))

  // From the first: it has not.
  let earlier = try GuestConsole { console in
    if console.text.contains("tvmm-guest-first:gamma:"), !console.text.contains("delta") {
      console.type("delta")
    }
  }
  configuration.consoleOutput = earlier.fromGuest[1]
  configuration.consoleInput = earlier.toGuest[0]
  configuration.restore = HostMachineRestore(volume: volume, identifier: 1)
  earlier.type("gamma")
  let earlierEnd = LinuxGuest.run(configuration)
  earlier.finish()
  #expect(earlierEnd == .success(.shutdown))
  // Nor has its disk: what the later machines wrote there is gone, and
  // what this one writes is what it reads back.
  #expect(earlier.text.contains("tvmm-guest-first:gamma::"))
  #expect(earlier.text.contains("tvmm-guest-second:gamma:delta:gamma:"))
  #expect(!earlier.text.contains("alpha"))
}

/// A disk image of `bytes` bytes that is all hole but for `data` written
/// at each of `offsets`, behind the host's disk backend.
private func sparseDisk(
  at url: URL, bytes: Int, data: [UInt8], offsets: [Int]
) throws -> (disk: DiskImage, memory: UnsafeMutableRawPointer) {
  #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
  let handle = try FileHandle(forWritingTo: url)
  try handle.truncate(atOffset: UInt64(bytes))
  for offset in offsets {
    try handle.seek(toOffset: UInt64(offset))
    try handle.write(contentsOf: data)
  }
  try handle.close()
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  let ram = GuestRam(aperture: GuestAperture(base: 0, length: 4096), base: memory)
  let disk = try #require(
    DiskImage(path: url.path, memory: ram, lane: Lane(), deliver: { _, _ in false }))
  return (disk, memory)
}

private func allocatedBytes(_ url: URL) -> Int {
  var status = stat()
  guard stat(url.path, &status) == 0 else { return -1 }
  return Int(status.st_blocks) * 512
}

/// A disk's part of a snapshot (VM-047) through the host's disk backend:
/// the capture holds every byte of the image while its holes stay holes,
/// and reverting puts the image back as it was captured whatever was done
/// to it since. A capture of another image is refused, the image untouched.
@Test func diskImageIsCapturedWithItsHolesAndRevertedToWhatWasCaptured() throws {
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-disk-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let volume = try #require(LinuxSnapshotDirectory(path: scratch.path))
  let image = scratch.appendingPathComponent("disk.img")
  let size = 64 << 20
  let data = (0..<10_000).map { UInt8(truncatingIfNeeded: $0 &* 7 | 1) }
  let (disk, memory) = try sparseDisk(
    at: image, bytes: size, data: data, offsets: [0, 5 << 20, 33 << 20 | 512, size - data.count])
  defer { memory.deallocate() }
  let original = try Data(contentsOf: image)

  #expect(disk.capture(into: volume, as: "kept"))
  let kept = scratch.appendingPathComponent("kept")
  #expect(try Data(contentsOf: kept) == original)
  #expect(allocatedBytes(kept) < size / 2)
  // The name is new: a capture never replaces a file.
  #expect(!disk.capture(into: volume, as: "kept"))

  // The image moves on: data where there was a hole, and none where
  // there was data.
  #expect(disk.writeBlocks(offset: 20 << 20, bytes: data) == .completed)
  #expect(disk.writeBlocks(offset: 0, bytes: [UInt8](repeating: 0xff, count: 8192)) == .completed)
  #expect(
    disk.writeBlocks(offset: 5 << 20, bytes: [UInt8](repeating: 0, count: 12_288)) == .completed)
  #expect(try Data(contentsOf: image) != original)

  // Not a capture of this image.
  #expect(volume.create("other") && volume.resize("other", bytes: UInt64(size / 2)))
  let moved = try Data(contentsOf: image)
  #expect(!disk.revert(from: volume, name: "other"))
  #expect(!disk.revert(from: volume, name: "absent"))
  #expect(try Data(contentsOf: image) == moved)

  #expect(disk.revert(from: volume, name: "kept"))
  #expect(try Data(contentsOf: image) == original)
  #expect(allocatedBytes(image) < size / 2)
  #expect(try Data(contentsOf: kept) == original)
}

/// What capturing a disk costs follows the data it holds, not its size.
@Test func diskImageCaptureBenchmark() throws {
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-disk-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let volume = try #require(LinuxSnapshotDirectory(path: scratch.path))
  let data = [UInt8](repeating: 0x5a, count: 1 << 20)
  var report = "disk capture and revert, 4 MiB of data (microseconds):"
  for megabytes in [16, 1024, 65536] {
    let image = scratch.appendingPathComponent("disk-\(megabytes).img")
    let size = megabytes << 20
    let (disk, memory) = try sparseDisk(
      at: image, bytes: size, data: data,
      offsets: [0, size / 4, size / 2, size - data.count])
    defer { memory.deallocate() }
    let name = "kept-\(megabytes)"
    let start = ContinuousClock.now
    guard disk.capture(into: volume, as: name) else {
      Issue.record("a disk was not captured")
      return
    }
    let captured = ContinuousClock.now
    guard disk.revert(from: volume, name: name) else {
      Issue.record("a disk was not reverted")
      return
    }
    let reverted = ContinuousClock.now
    func microseconds(_ duration: Duration) -> Int64 {
      duration.components.seconds * 1_000_000 + duration.components.attoseconds / 1_000_000_000_000
    }
    report +=
      " \(megabytes) MiB image: \(microseconds(captured - start)) + \(microseconds(reverted - captured));"
  }
  print(report)
}
#endif
