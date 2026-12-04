#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Synchronization
import Testing

@testable import TVMM
@testable import TVMMLinux

private let kvmAvailable: Bool = KvmCallGate() != nil
private typealias Code = TvmmInputCode

private func event(_ type: UInt16, _ code: UInt16, _ value: Int32) -> VirtioInputEvent {
  VirtioInputEvent(type: type, code: code, value: UInt32(bitPattern: value))
}

/// What the guest's input-watch prints for an update.
private func printed(_ kind: TvmmInputKind, _ update: [VirtioInputEvent]) -> String {
  let events = update.dropLast().map { "\($0.type).\($0.code).\(Int32(bitPattern: $0.value))" }
  let name = kind.name.prefix(1).uppercased() + kind.name.dropFirst()
  return "tvmm-guest-input:\(name):\(events.joined(separator: ",")):"
}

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
    text.split(whereSeparator: \.isNewline).map(String.init).filter { $0.hasPrefix("tvmm-guest-input") }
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

/// The machine's input router, as a test plays it.
private final class Router: @unchecked Sendable {
  private(set) var descriptor: Int32 = -1

  /// Connect to the machine's input socket once it is there.
  init?(path: String) {
    var name = sockaddr_un()
    name.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &name.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
    for _ in 0..<600 {
      let made = socket(AF_UNIX, Int32(SOCK_SEQPACKET.rawValue), 0)
      guard made >= 0 else { return nil }
      let connected = withUnsafePointer(to: &name) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          connect(made, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
        }
      }
      if connected {
        descriptor = made
        return
      }
      close(made)
      usleep(100_000)
    }
    return nil
  }

  func send(_ bytes: [UInt8]) -> Bool {
    Glibc.send(descriptor, bytes, bytes.count, Int32(MSG_NOSIGNAL)) == bytes.count
  }

  func send(_ kind: TvmmInputKind, _ update: [VirtioInputEvent]) -> Bool {
    send(TvmmInputMessage.encode(kind, update))
  }

  enum Heard: Equatable {
    case message(TvmmInputKind, [VirtioInputEvent])
    case closed
    case nothing
  }

  /// The machine's next message, the end of the connection, or neither
  /// within `milliseconds`.
  func hear(milliseconds: Int32 = 60_000) -> Heard {
    var wait = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
    guard poll(&wait, 1, milliseconds) > 0 else { return .nothing }
    var buffer = [UInt8](repeating: 0, count: 4096)
    let count = recv(descriptor, &buffer, buffer.count, 0)
    guard count > 0 else { return .closed }
    guard let message = TvmmInputMessage.decode(Array(buffer[..<count])) else { return .nothing }
    return .message(message.kind, message.events)
  }

  func end() {
    if descriptor >= 0 { close(descriptor) }
    descriptor = -1
  }
}

/// §24.3 virtio-input on the KVM-hosted machine (VM-062): "Keyboard,
/// pointer, absolute tablet, multi-touch, from MosaicDisplay input routed
/// to the VM's surfaces". A Linux guest finds the four devices as what
/// they are; what the machine's router sends reaches the guest's programs
/// as sent, in order, on the device it was sent for; the light the guest
/// turns on reaches the router; a second router and one that sends what a
/// device does not have are turned away without the guest seeing anything;
/// and the machine restored from a snapshot takes input as the one it was
/// taken from did, and tells its router the light is on.
/// Needs the kernel image and initramfs of `tests/linux-guest`.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestTakesItsRoutersInputOnTheMachinesInputDevices() throws {
  let kernel = [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel))))
  let initrd = [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd))))
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-input-\(UUID().uuidString.prefix(8))")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let states = scratch.appendingPathComponent("states")
  try FileManager.default.createDirectory(at: states, withIntermediateDirectories: true)
  let volume = CopyingVolume(try #require(LinuxSnapshotDirectory(path: states.path)))
  let path = scratch.appendingPathComponent("input").path

  let report = Code.report
  let span = Int32(TvmmInputKind.absoluteMaximum)
  let before: [(TvmmInputKind, [VirtioInputEvent])] = [
    (.keyboard, [event(Code.key, 30, 1), report]),
    (.keyboard, [event(Code.key, 30, 0), report]),
    (.pointer, [event(Code.relative, Code.relativeX, -7), event(Code.relative, Code.relativeY, 12), report]),
    (.pointer, [event(Code.key, Code.buttonLeft, 1), report]),
    (.pointer, [event(Code.key, Code.buttonLeft, 0), event(Code.relative, Code.relativeWheel, -1), report]),
    (.tablet, [event(Code.absolute, Code.absoluteX, span), event(Code.absolute, Code.absoluteY, 1), report]),
    (.touch, [
      event(Code.absolute, Code.touchSlot, 1), event(Code.absolute, Code.touchContact, 41),
      event(Code.absolute, Code.touchX, 1000), event(Code.absolute, Code.touchY, span),
      event(Code.key, Code.buttonTouch, 1), report,
    ]),
    (.touch, [event(Code.absolute, Code.touchX, 1001), report]),
    (.keyboard, [event(Code.key, 58, 1), report]),
    (.keyboard, [event(Code.key, 58, 0), report]),
  ]
  // Runs of updates sent at once, each more than the driver's buffers
  // hold (and less than the guest's own input layer drops for a slow
  // reader).
  let burst: [(TvmmInputKind, [VirtioInputEvent])] = (0..<180).map {
    (.tablet, [event(Code.absolute, Code.absoluteX, Int32($0 + 1)), event(Code.absolute, Code.absoluteY, Int32(2 * $0 + 2)), report])
  }
  let after: [(TvmmInputKind, [VirtioInputEvent])] = [
    (.touch, [
      event(Code.absolute, Code.touchContact, -1), event(Code.key, Code.buttonTouch, 0), report,
    ]),
    (.pointer, [event(Code.relative, Code.relativeX, 3), report]),
    (.keyboard, [event(Code.key, 1, 1), report]),
    (.keyboard, [event(Code.key, 1, 0), report]),
  ]
  let lightOn = event(Code.led, 1, 1)

  let control = HostMachineControl()
  let failures = Mutex<[String]>([])
  let fail: @Sendable (String) -> Void = { what in failures.withLock { $0.append(what) } }
  let first = try Console()
  try first.play {
    guard first.wait({ first.text.contains("tvmm-guest-input-ready:") }),
      let router = Router(path: path)
    else { return fail("the guest did not find its input devices") }
    defer { router.end() }
    // The machine has its router: another is turned away.
    if let second = Router(path: path) {
      if second.hear() != .closed { fail("a second router was heard") }
      second.end()
    } else {
      fail("no second connection")
    }
    for (kind, update) in before where !router.send(kind, update) { fail("send") }
    for run in stride(from: 0, to: burst.count, by: 30) {
      for (kind, update) in burst[run..<run + 30] where !router.send(kind, update) { fail("send") }
      let last = printed(.tablet, burst[run + 29].1)
      guard first.wait({ first.text.contains(last) }) else { return fail("input was lost") }
    }
    let light = router.hear()
    if case .message(.keyboard, let events) = light, events.first == lightOn {
    } else {
      fail("the guest's light did not reach the router: \(light)")
    }
    if case .failure(let error) = control.snapshot(identifier: 1, to: volume) {
      fail("snapshot: \(error)")
    }
    // What a device does not have ends the connection, and the guest
    // sees none of it.
    if !router.send(.pointer, [event(Code.key, 30, 1), report]) || router.hear() != .closed {
      fail("a pointer took a key")
    }
    guard let next = Router(path: path) else { return fail("no router after one was dropped") }
    defer { next.end() }
    // A router that connects is told which lights are on.
    let lights = next.hear()
    guard case .message(.keyboard, let events) = lights,
      events.contains(event(Code.led, 1, 1)), events.contains(event(Code.led, 0, 0))
    else { return fail("lights on connecting: \(lights)") }
    // The guest's program ends at the last key whatever its other
    // devices still hold, so the key follows what they were sent.
    for (kind, update) in after.dropLast(2) where !next.send(kind, update) { fail("send") }
    let seen = printed(after[1].0, after[1].1)
    guard first.wait({ first.text.contains(seen) && first.text.contains(printed(after[0].0, after[0].1)) })
    else { return fail("input after the snapshot was lost") }
    for (kind, update) in after.suffix(2) where !next.send(kind, update) { fail("send") }
    _ = first.wait({ first.text.contains("tvmm-guest-input-done:") })
  }
  var configuration = LinuxGuestConfiguration(kernel: kernel, memoryBytes: 256 << 20)
  configuration.cpus = 2
  configuration.initrd = initrd
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.input"
  configuration.consoleOutput = first.fromGuest[1]
  configuration.input = HostMachineInput(path: path)
  configuration.control = control
  let firstEnd = LinuxGuest.run(configuration)
  first.finish()
  #expect(firstEnd == .success(.shutdown))
  #expect(failures.withLock { $0 }.isEmpty)
  #expect(!FileManager.default.fileExists(atPath: path))

  let lines = first.lines
  // kind: event types: direct: A key, left button, touch button: span: slots: product
  #expect(
    Set(lines.filter { $0.hasPrefix("tvmm-guest-input-device:") }) == [
      "tvmm-guest-input-device:Keyboard:KL:0:100:0:1:1:",
      "tvmm-guest-input-device:Pointer:KR:0:010:0:1:2:",
      "tvmm-guest-input-device:Tablet:KRA:0:010:\(span):1:3:",
      "tvmm-guest-input-device:Touch:KA:1:001:\(span):\(TvmmInputKind.touchSlots):4:",
    ], "\(first.text)")
  // Each device's updates, in the order they were sent.
  for kind in TvmmInputKind.allCases {
    let name = "tvmm-guest-input:" + printed(kind, [report]).split(separator: ":")[1] + ":"
    let sent = (before + burst + after).filter { $0.0 == kind }.map { printed(kind, $0.1) }
    #expect(lines.filter { $0.hasPrefix(name) } == sent, "\(kind)")
  }

  // The restored machine: its devices are the ones the guest was using,
  // the light is on, and input reaches the programs that were reading.
  let second = try Console()
  let again = HostMachineControl()
  let resumed: [(TvmmInputKind, [VirtioInputEvent])] = [
    (.tablet, [event(Code.absolute, Code.absoluteX, 77), report]),
    (.touch, [event(Code.absolute, Code.touchY, 5), report]),
  ]
  try second.play {
    guard let router = Router(path: path) else { return fail("the restored machine has no socket") }
    defer { router.end() }
    let lights = router.hear()
    guard case .message(.keyboard, let events) = lights, events.contains(event(Code.led, 1, 1))
    else { return fail("restored lights: \(lights)") }
    for (kind, update) in resumed + after.dropLast(2) where !router.send(kind, update) {
      fail("send")
    }
    guard
      second.wait({
        (resumed + after.dropLast(2)).allSatisfy { second.text.contains(printed($0.0, $0.1)) }
      })
    else { return fail("input to the restored machine was lost") }
    for (kind, update) in after.suffix(2) where !router.send(kind, update) { fail("send") }
    _ = second.wait({ second.text.contains("tvmm-guest-input-done:") })
  }
  configuration.consoleOutput = second.fromGuest[1]
  configuration.control = again
  configuration.restore = HostMachineRestore(volume: volume, identifier: 1)
  let secondEnd = LinuxGuest.run(configuration)
  second.finish()
  #expect(secondEnd == .success(.shutdown))
  #expect(failures.withLock { $0 }.isEmpty)
  let restored = second.lines
  #expect(restored.count == resumed.count + after.count + 1, "\(second.text)")
  #expect(restored.last == "tvmm-guest-input-done:")
  for kind in TvmmInputKind.allCases {
    let name = "tvmm-guest-input:" + printed(kind, [report]).split(separator: ":")[1] + ":"
    let sent = (resumed + after).filter { $0.0 == kind }.map { printed(kind, $0.1) }
    #expect(restored.filter { $0.hasPrefix(name) } == sent, "\(kind)")
  }
}

/// A machine is refused, before anything runs, when its input devices
/// name a kind twice or its socket is not somewhere tvmm can listen.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil))
func machineRefusesInputDevicesItCannotHave() throws {
  let kernel = [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel))))
  var configuration = LinuxGuestConfiguration(kernel: kernel, memoryBytes: 64 << 20)
  var input = HostMachineInput(path: "/proc/tvmm-no-such-directory/input")
  configuration.input = input
  #expect(LinuxGuest.run(configuration) == .failure(.input))
  input.devices = [.keyboard, .keyboard]
  configuration.input = input
  guard case .failure(.configuration) = LinuxGuest.run(configuration) else {
    Issue.record("a machine with two keyboards ran")
    return
  }
}
#endif
