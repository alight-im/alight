#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Synchronization
import Testing

@testable import TVMM
@testable import TVMMLinux

private let kvmAvailable: Bool = KvmCallGate() != nil

/// The console of a guest, collected as it is printed.
private final class Console: @unchecked Sendable {
  let fromGuest: [Int32]
  private let seen = Mutex("")
  private var reader: HostThread?
  private var host: HostThread?

  init() throws {
    var from: [Int32] = [0, 0]
    guard pipe(&from) == 0 else { throw LinuxGuestError.host }
    fromGuest = from
    let output = from[0]
    let thread = HostThread { [self] in
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(output, &buffer, buffer.count)
        guard count > 0 else { return }
        let text = String(decoding: buffer[..<count], as: UTF8.self)
        seen.withLock { $0 += text }
      }
    }
    guard let thread else { throw LinuxGuestError.host }
    reader = thread
  }

  var text: String { seen.withLock { $0 } }
  var lines: [String] {
    text.split(whereSeparator: \.isNewline).map(String.init).filter {
      $0.hasPrefix("tvmm-guest-hotplug")
    }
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
    close(fromGuest[0])
  }
}

/// §24.4 "device and CPU hot-plug", processors on the KVM-hosted machine
/// (VM-063). A Linux guest that started with two of four processors is
/// given the others one at a time while it runs: it finds each, brings it
/// online and runs a program on it. The machine has no more than it can
/// have. A snapshot taken with three processors is restored into a machine
/// that starts with three, where the guest goes on waiting for the fourth
/// and gets it.
/// Needs the kernel image and initramfs of `tests/linux-guest`.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestBringsOnlineTheProcessorsAddedToItsRunningMachine() throws {
  let kernel = [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel))))
  let initrd = [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd))))
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-hotplug-\(UUID().uuidString.prefix(8))")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let volume = CopyingVolume(try #require(LinuxSnapshotDirectory(path: scratch.path)))

  let control = HostMachineControl()
  let failures = Mutex<[String]>([])
  let fail: @Sendable (String) -> Void = { what in failures.withLock { $0.append(what) } }
  let first = try Console()
  try first.play {
    guard first.wait({ first.text.contains("tvmm-guest-hotplug-waiting:2:") }) else {
      return fail("the guest did not start")
    }
    if !control.addCpu() { fail("the third processor was not added") }
    guard first.wait({ first.text.contains("tvmm-guest-hotplug-waiting:3:") }) else {
      return fail("the guest did not take the third processor")
    }
    if case .failure(let error) = control.snapshot(identifier: 1, to: volume) {
      fail("snapshot: \(error)")
    }
    if !control.addCpu() { fail("the fourth processor was not added") }
    if control.addCpu() { fail("a fifth processor was added") }
    _ = first.wait({ first.text.contains("tvmm-guest-hotplug-done:") })
  }
  var configuration = LinuxGuestConfiguration(kernel: kernel, memoryBytes: 256 << 20)
  configuration.cpus = 2
  configuration.maximumCpus = 4
  configuration.initrd = initrd
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.hotplug"
  configuration.consoleOutput = first.fromGuest[1]
  configuration.control = control
  let firstEnd = LinuxGuest.run(configuration)
  first.finish()
  #expect(firstEnd == .success(.shutdown))
  #expect(failures.withLock { $0 }.isEmpty)
  #expect(
    first.lines == [
      "tvmm-guest-hotplug-possible:0-3:",
      "tvmm-guest-hotplug-waiting:2:0-1:",
      "tvmm-guest-hotplug-ran:2:0-2:",
      "tvmm-guest-hotplug-waiting:3:0-2:",
      "tvmm-guest-hotplug-ran:3:0-3:",
      "tvmm-guest-hotplug-done:4:",
    ], "\(first.text)")

  // The snapshot is of a machine with three processors: one that starts
  // with two does not take it.
  configuration.restore = HostMachineRestore(volume: volume, identifier: 1)
  configuration.control = nil
  configuration.consoleOutput = 2
  #expect(LinuxGuest.run(configuration) != .success(.shutdown))

  let second = try Console()
  let again = HostMachineControl()
  try second.play {
    // The control holds the machine once it runs.
    var added = false
    for _ in 0..<600 where !added {
      added = again.addCpu()
      if !added { usleep(50_000) }
    }
    if !added { fail("the restored machine's fourth processor was not added") }
    if again.addCpu() { fail("the restored machine took a fifth processor") }
    _ = second.wait({ second.text.contains("tvmm-guest-hotplug-done:") })
  }
  configuration.cpus = 3
  configuration.consoleOutput = second.fromGuest[1]
  configuration.control = again
  let secondEnd = LinuxGuest.run(configuration)
  second.finish()
  #expect(secondEnd == .success(.shutdown))
  #expect(failures.withLock { $0 }.isEmpty)
  #expect(
    second.lines == ["tvmm-guest-hotplug-ran:3:0-3:", "tvmm-guest-hotplug-done:4:"],
    "\(second.text)")
}
#endif
