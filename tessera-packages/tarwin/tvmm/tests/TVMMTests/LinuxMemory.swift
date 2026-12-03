#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Synchronization
import Testing

@testable import TVMM
@testable import TVMMLinux

private let kvmAvailable: Bool = KvmCallGate() != nil

/// A guest's console, and a thread that plays the host's part beside the
/// machine: it waits for what the guest prints and acts on the machine's
/// control meanwhile.
private final class Session: @unchecked Sendable {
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

  /// Wait until `condition` holds, a minute and a half at most.
  func wait(_ condition: () -> Bool) -> Bool {
    for _ in 0..<900 {
      if condition() { return true }
      usleep(100_000)
    }
    return condition()
  }

  /// The number after `marker` in the guest's output, once it is there.
  func number(after marker: String) -> UInt64? {
    var found: UInt64?
    _ = wait {
      guard
        let line = text.split(whereSeparator: \.isNewline).first(where: {
          $0.hasPrefix(marker)
        })
      else { return false }
      let fields = line.dropFirst(marker.count).split(separator: ":")
      guard line.hasSuffix(":"), let first = fields.first, let value = UInt64(first) else {
        return false
      }
      found = value
      return true
    }
    return found
  }

  func play(_ part: @escaping @Sendable () -> Void) throws {
    guard let thread = HostThread(part) else { throw LinuxGuestError.host }
    host = thread
  }

  /// After the machine ended: the host's part ends and the rest of the
  /// guest's output is collected.
  func finish() {
    host?.join()
    close(fromGuest[1])
    reader?.join()
    for descriptor in [fromGuest[0], toGuest[0], toGuest[1]] { close(descriptor) }
  }
}

private final class Notes: Sendable {
  private let held = Mutex<[String: UInt64]>([:])
  private let problems = Mutex<[String]>([])
  subscript(name: String) -> UInt64? {
    get { held.withLock { $0[name] } }
    set { held.withLock { $0[name] = newValue } }
  }
  func fail(_ what: String) { problems.withLock { $0.append(what) } }
  var failures: [String] { problems.withLock { $0 } }
}

private let mebibyte: UInt64 = 1 << 20

/// §24.2 "ballooning and free-page reporting" and §24.3 virtio-balloon on
/// a Linux guest (VM-053). Memory the guest filled and freed leaves the
/// host without anything being asked of the guest; memory asked for
/// through the balloon leaves the guest's use and the host's storage, and
/// is the guest's again when the balloon is let down; a snapshot taken
/// with the balloon up restores into a machine whose balloon is up, and
/// which lets it down when asked; and memory that went to the host either
/// way holds what the guest writes to it afterwards. Needs the kernel
/// image and initramfs of `tests/linux-guest`.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestGivesMemoryBackAndTakesItAgain() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-memory-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let volume = try #require(LinuxSnapshotDirectory(path: scratch.path))
  final class Held: @unchecked Sendable {
    let volume: LinuxSnapshotDirectory
    init(_ volume: LinuxSnapshotDirectory) { self.volume = volume }
  }
  let held = Held(volume)

  let filled = 128 * mebibyte
  let asked = 96 * mebibyte
  let control = HostMachineControl()
  let notes = Notes()
  let first = try Session()

  /// Let the balloon down and see the guest use the memory again; the
  /// end of both machines.
  @Sendable func letDown(_ session: Session, _ control: HostMachineControl) {
    guard let ballooned = notes["ballooned"] else { return }
    guard control.setBalloon(bytes: 0),
      session.wait({ control.memory?.balloonBytes == 0 })
    else { return notes.fail("the balloon did not come down") }
    session.type("down")
    guard let deflated = session.number(after: "tvmm-guest-deflated:") else {
      return notes.fail("the guest did not say what it had free with the balloon down")
    }
    if deflated * 1024 < ballooned * 1024 + asked / 2 {
      notes.fail("the guest has \(deflated) kB free with the balloon down, \(ballooned) kB up")
    }
  }

  try first.play {
    // The guest has filled memory: the host holds storage for it.
    guard first.number(after: "tvmm-guest-filled:") != nil, let peak = control.memory else {
      return notes.fail("the guest did not fill memory")
    }
    notes["peak"] = peak.residentBytes
    first.type("free")
    guard let free = first.number(after: "tvmm-guest-freed:") else {
      return notes.fail("the guest did not free memory")
    }
    // Nothing is asked of the guest: it reports what it has free.
    let reported = first.wait {
      guard let now = control.memory else { return false }
      return now.residentBytes + filled / 2 <= peak.residentBytes
    }
    notes["reported"] = reported ? 1 : 0
    notes["released"] = control.memory?.releasedBytes

    // The host asks for memory.
    if control.setBalloon(bytes: 4095) || control.setBalloon(bytes: 1 << 40) {
      notes.fail("an amount the machine does not have was accepted")
    }
    guard control.setBalloon(bytes: asked),
      first.wait({ control.memory?.balloonBytes == asked })
    else { return notes.fail("the balloon did not reach what was asked") }
    notes["target"] = control.memory?.balloonTargetBytes
    first.type("up")
    guard let ballooned = first.number(after: "tvmm-guest-ballooned:") else {
      return notes.fail("the guest did not answer with the balloon up")
    }
    notes["ballooned"] = ballooned
    if ballooned * 1024 + asked / 2 > free * 1024 {
      notes.fail("the guest has \(ballooned) kB free with the balloon up, \(free) kB before")
    }
    // The machine as it stands, balloon up, for a second machine.
    if case .failure(let error) = control.snapshot(identifier: 1, to: held.volume) {
      notes.fail("snapshot: \(error)")
    }
    letDown(first, control)
  }

  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 384 << 20)
  configuration.cpus = 2
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.balloon"
  configuration.consoleOutput = first.fromGuest[1]
  configuration.consoleInput = first.toGuest[0]
  configuration.control = control
  let firstEnd = LinuxGuest.run(configuration)
  first.finish()
  #expect(firstEnd == .success(.shutdown))
  #expect(notes.failures.isEmpty, "\(notes.failures)")
  #expect(try #require(notes["peak"]) >= filled)
  #expect(notes["reported"] == 1)
  #expect(try #require(notes["released"]) >= filled / 2)
  #expect(notes["target"] == asked)
  // What went to the host came back whole.
  #expect(first.text.contains("tvmm-guest-reused:\(filled):0:"))

  // The machine started from the snapshot has its balloon up.
  let second = try Session()
  let again = HostMachineControl()
  try second.play {
    guard second.wait({ again.memory != nil }), let start = again.memory else {
      return notes.fail("the restored machine did not start")
    }
    notes["restored"] = start.balloonBytes
    notes["restoredTarget"] = start.balloonTargetBytes
    notes["restoredResident"] = start.residentBytes
    letDown(second, again)
  }
  configuration.consoleOutput = second.fromGuest[1]
  configuration.consoleInput = second.toGuest[0]
  configuration.control = again
  configuration.restore = HostMachineRestore(volume: volume, identifier: 1)
  let secondEnd = LinuxGuest.run(configuration)
  second.finish()
  #expect(secondEnd == .success(.shutdown))
  #expect(notes.failures.isEmpty, "\(notes.failures)")
  #expect(notes["restored"] == asked)
  #expect(notes["restoredTarget"] == asked)
  // The pages in the balloon take no storage in the restored machine.
  #expect(try #require(notes["restoredResident"]) <= (384 << 20) - asked)
  #expect(second.text.contains("tvmm-guest-reused:\(filled):0:"))
  // It did not boot.
  #expect(!second.text.contains("tvmm-guest-filled"))
}
#endif
