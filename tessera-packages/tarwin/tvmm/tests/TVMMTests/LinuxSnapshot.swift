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
}
/// A snapshot directory on a file system without clones: a clone is a
/// copy. Only for the test below, where the cost of the copy is no matter.
private final class CopyingVolume: TvmmSnapshotVolume, @unchecked Sendable {
  let under: LinuxSnapshotDirectory
  init(_ under: LinuxSnapshotDirectory) { self.under = under }
  func create(_ name: String) -> Bool { under.create(name) }
  func clone(_ source: String, as name: String) -> Bool {
    if under.clone(source, as: name) { return true }
    guard let size = under.size(source), under.create(name), under.resize(name, bytes: size)
    else { return false }
    var offset: UInt64 = 0
    while offset < size {
      let count = Int(min(1 << 20, size - offset))
      guard let bytes = under.read(source, offset: offset, count: count),
        under.write(name, offset: offset, bytes)
      else { return false }
      offset += UInt64(count)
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
/// models'); one started from the first has never heard it.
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
  #expect(later.text.contains("tvmm-guest-second:alpha:beta:"))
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
  #expect(earlier.text.contains("tvmm-guest-second:gamma:delta:"))
  #expect(!earlier.text.contains("alpha"))
}
#endif
