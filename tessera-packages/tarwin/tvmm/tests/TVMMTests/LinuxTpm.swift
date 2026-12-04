#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Synchronization
import Testing

@testable import TVMM
@testable import TVMMLinux

private let kvmAvailable: Bool = KvmCallGate() != nil

private func hex(_ bytes: [UInt8]) -> String {
  bytes.map { String(format: "%02X", $0) }.joined()
}

/// What a PCR holds after `digests` were extended into it from reset.
private func extended(_ digests: [[UInt8]]) -> [UInt8] {
  digests.reduce([UInt8](repeating: 0, count: 32)) { TPM2SHA256.hash($0 + $1) }
}

/// The console of a guest, collected as it is printed.
private final class Console: @unchecked Sendable {
  let toGuest: [Int32]
  let fromGuest: [Int32]
  private let seen = Mutex("")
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
        let text = String(decoding: buffer[..<count], as: UTF8.self)
        seen.withLock { $0 += text }
      }
    }
    guard let thread else { throw LinuxGuestError.host }
    reader = thread
  }

  var text: String { seen.withLock { $0 } }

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

  /// The fields of the line that starts with `marker`.
  func fields(after marker: String) -> [String]? {
    text.split(whereSeparator: \.isNewline).first { $0.hasPrefix(marker) && $0.hasSuffix(":") }
      .map { $0.dropFirst(marker.count).split(separator: ":").map(String.init) }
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

/// §24.2 "Firmware ... a virtual TPM" on the KVM-hosted machine (VM-061),
/// with §6.4 rule 1 for a direct boot. A Linux guest finds a TPM 2.0 whose
/// PCRs 8 and 9 hold what the machine loaded and how it was configured,
/// and nothing where nothing was measured; it extends a PCR itself and
/// takes random bytes from the TPM; and the machine restored from a
/// snapshot, which measures nothing, has the PCRs the snapshotted one had.
/// Needs the kernel image and initramfs of `tests/linux-guest`.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestFindsItsBootMeasuredInTheMachinesTpm() throws {
  let kernel = [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel))))
  let initrd = [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd))))
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-tpm-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let volume = CopyingVolume(try #require(LinuxSnapshotDirectory(path: scratch.path)))

  var generator = SystemRandomNumberGenerator()
  let own = (0..<32).map { _ in UInt8.random(in: 0...255, using: &generator) }
  let commandLine =
    "console=hvc0 quiet panic=-1 tvmm.tpm=\(hex(own).lowercased())"
  let unmeasured = hex([UInt8](repeating: 0, count: 32))
  let loaded = hex(extended([TPM2SHA256.hash(kernel), TPM2SHA256.hash(initrd)]))
  let configured = hex(extended([TPM2SHA256.hash(Array(commandLine.utf8))]))
  let guests = hex(extended([own]))

  let control = HostMachineControl()
  let failures = Mutex<[String]>([])
  let first = try Console()
  try first.play {
    guard first.wait({ first.text.contains("tvmm-guest-tpm-random:") }) else {
      return failures.withLock { $0.append("the guest did not use its TPM") }
    }
    if case .failure(let error) = control.snapshot(identifier: 1, to: volume) {
      failures.withLock { $0.append("snapshot: \(error)") }
    }
    first.type("on")
  }
  var configuration = LinuxGuestConfiguration(kernel: kernel, memoryBytes: 256 << 20)
  configuration.cpus = 2
  configuration.initrd = initrd
  configuration.commandLine = commandLine
  configuration.consoleOutput = first.fromGuest[1]
  configuration.consoleInput = first.toGuest[0]
  configuration.control = control
  let firstEnd = LinuxGuest.run(configuration)
  first.finish()
  #expect(firstEnd == .success(.shutdown))
  #expect(failures.withLock { $0 }.isEmpty)

  let found = try #require(first.fields(after: "tvmm-guest-tpm:"), "\(first.text)")
  #expect(found == ["2", unmeasured, loaded, configured, unmeasured])
  let after = try #require(first.fields(after: "tvmm-guest-tpm-extended:"))
  // The TPM answered the guest's own command with success, and only the
  // PCR it named changed.
  #expect(after.first?.hasPrefix("8002") == true && after.first?.dropFirst(12).hasPrefix("00000000") == true)
  #expect(Array(after.dropFirst()) == [unmeasured, loaded, configured, guests])
  let random = try #require(first.fields(after: "tvmm-guest-tpm-random:"))
  #expect(random.count == 3 && random.first == "tpm-rng-0", "\(first.text)")
  #expect(random.dropFirst().allSatisfy { $0.count == 64 } && random.last != random.dropLast().last)
  #expect(first.fields(after: "tvmm-guest-tpm-kept:") == [unmeasured, loaded, configured, guests])

  // The restored machine: nothing is measured again, and the TPM is the
  // one the guest left.
  let second = try Console()
  let again = HostMachineControl()
  try second.play {
    guard second.wait({ again.memory != nil }) else {
      return failures.withLock { $0.append("the restored machine did not start") }
    }
    second.type("on")
  }
  configuration.consoleOutput = second.fromGuest[1]
  configuration.consoleInput = second.toGuest[0]
  configuration.control = again
  configuration.restore = HostMachineRestore(volume: volume, identifier: 1)
  let secondEnd = LinuxGuest.run(configuration)
  second.finish()
  #expect(secondEnd == .success(.shutdown))
  #expect(failures.withLock { $0 }.isEmpty)
  #expect(second.fields(after: "tvmm-guest-tpm-kept:") == [unmeasured, loaded, configured, guests])
  #expect(second.fields(after: "tvmm-guest-tpm:") == nil)
}
#endif
