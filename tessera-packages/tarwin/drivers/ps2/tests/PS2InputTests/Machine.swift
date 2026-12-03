import Foundation
import HIDInput
import PS2Input
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import XCTest

/// A QEMU PC under the qtest accelerator with its 8042 controller, PS/2
/// keyboard and PS/2 mouse. No guest code runs: the test performs the port
/// accesses the driver's slot would, steps virtual time for it, and types
/// and moves the mouse through QMP (QEMU's management wire protocol, which
/// is JSON by QEMU's definition).
final class Machine: PS2PortBackend, PS2Delay, @unchecked Sendable {
  struct Failure: Error { let reason: String }
  private let process = Process(), input = Pipe(), output = Pipe()
  private var monitorIn: FileHandle?, monitorOut: FileHandle?
  private let folder: URL
  private let stopped = Mutex(false)
  /// Port accesses and waits the driver has made.
  private(set) var exchanges = 0

  static func locate() throws -> String {
    let environment = ProcessInfo.processInfo.environment
    if let chosen = environment["TARWIN_QEMU_X64"] { return chosen }
    for folder in (environment["PATH"] ?? "").split(separator: ":") {
      let candidate = String(folder) + "/qemu-system-x86_64"
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    throw XCTSkip("qemu-system-x86_64 is not installed; set TARWIN_QEMU_X64")
  }

  init() throws {
    let binary = try Self.locate()
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ps2-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let pipe = folder.appendingPathComponent("qmp").path
    guard mkfifo(pipe + ".in", 0o600) == 0, mkfifo(pipe + ".out", 0o600) == 0 else {
      throw Failure(reason: "cannot create the monitor pipes")
    }
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = [
      "-machine", "pc,accel=qtest", "-m", "64", "-display", "none", "-nodefaults", "-serial",
      "none", "-qtest", "stdio", "-qtest-log", "none", "-chardev", "pipe,id=qmp,path=" + pipe,
      "-mon", "chardev=qmp,mode=control",
    ]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    guard (try? command("clock_step 0")) != nil else {
      stop()
      throw XCTSkip("\(binary) has no qtest accelerator")
    }
    monitorIn = FileHandle(forWritingAtPath: pipe + ".in")
    monitorOut = FileHandle(forReadingAtPath: pipe + ".out")
    _ = try monitorLine()  // greeting
    try monitor(#"{"execute":"qmp_capabilities"}"#)
  }
  deinit { stop() }
  /// Ends the emulator and reaps it directly. `Process.waitUntilExit` learns
  /// of the exit through the run loop of the thread that launched the
  /// process, which an asynchronous test may never be on again.
  func stop() {
    guard stopped.withLock({ done in
      defer { done = true }
      return !done
    }) else { return }
    let child = process.processIdentifier
    if child > 0 {
      kill(child, SIGKILL)
      var status: Int32 = 0
      while waitpid(child, &status, 0) < 0 && errno == EINTR {}
    }
    try? FileManager.default.removeItem(at: folder)
  }

  @discardableResult func command(_ line: String) throws -> String {
    exchanges += 1
    try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    var bytes = [UInt8]()
    while true {
      let chunk = output.fileHandleForReading.availableData
      guard !chunk.isEmpty else { throw Failure(reason: "qtest closed during: " + line) }
      bytes.append(contentsOf: chunk)
      if bytes.last == 10 { break }
    }
    let reply = String(decoding: bytes.dropLast(), as: UTF8.self)
    if reply == "OK" { return "" }
    guard reply.hasPrefix("OK ") else { throw Failure(reason: line + ": " + reply) }
    return String(reply.dropFirst(3))
  }
  private func monitorLine() throws -> String {
    var bytes = [UInt8]()
    while true {
      guard let byte = try monitorOut?.read(upToCount: 1)?.first else {
        throw Failure(reason: "monitor closed")
      }
      if byte == 10 { return String(decoding: bytes, as: UTF8.self) }
      bytes.append(byte)
    }
  }
  func monitor(_ json: String) throws {
    try monitorIn?.write(contentsOf: Data((json + "\n").utf8))
    while true {
      let line = try monitorLine()
      if line.contains("\"return\"") { return }
      if line.contains("\"error\"") { throw Failure(reason: line) }
    }
  }
  private func event(_ body: String) throws {
    try monitor(#"{"execute":"input-send-event","arguments":{"events":[\#(body)]}}"#)
  }
  func key(_ code: String, down: Bool) throws {
    try event(
      #"{"type":"key","data":{"down":\#(down),"key":{"type":"qcode","data":"\#(code)"}}}"#)
  }
  func pointer(dx: Int, dy: Int) throws {
    try event(
      #"{"type":"rel","data":{"axis":"x","value":\#(dx)}},{"type":"rel","data":{"axis":"y","value":\#(dy)}}"#
    )
  }
  func button(_ name: String, down: Bool) throws {
    try event(#"{"type":"btn","data":{"down":\#(down),"button":"\#(name)"}}"#)
  }

  // MARK: The driver's slot

  func load8(port: UInt16) -> Result<UInt8, DriverError> {
    guard let reply = try? command("inb \(port)"), reply.hasPrefix("0x"),
      let value = UInt8(reply.dropFirst(2), radix: 16)
    else { return .failure(.deviceRemoved) }
    return .success(value)
  }
  func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
    guard (try? command("outb \(port) \(value)")) != nil else { return .failure(.deviceRemoved) }
    return .success(())
  }
  func wait(microseconds: UInt64) { _ = try? command("clock_step \(microseconds * 1000)") }
}

/// An Input ring and both of its ends.
final class RingMemory: @unchecked Sendable {
  let raw: UnsafeMutableRawPointer
  let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
  let count: UInt32 = 64
  var view: UnsafeBufferPointer<Atomic<UInt32>> { UnsafeBufferPointer(cells) }

  init() {
    let bytes = Int(RingFormat.records) + 2 * Int(count) * 64
    raw = .allocate(byteCount: bytes, alignment: 4096)
    cells = .init(
      start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
    for index in cells.indices { cells.initializeElement(at: index, to: Atomic(0)) }
    cells[0].store(RingFormat.magic, ordering: .relaxed)
    cells[1].store(UInt32(RingFormat.version), ordering: .relaxed)
    cells[2].store(count, ordering: .relaxed)
    cells[3].store(64, ordering: .relaxed)
  }
  deinit {
    cells.deinitialize()
    raw.deallocate()
  }
  func writer(device: UInt16) -> InputReportWriter {
    InputReportWriter(
      ring: RingEndpoint(fresh: view, completion: false, producer: true)!, count: count,
      stride: 64, device: device)
  }
  func consumer() -> RingEndpoint { RingEndpoint(fresh: view, completion: false, producer: false)! }
}

/// What the input service sees of one device: its ring, read to the end.
struct Listener: ~Copyable {
  let memory = RingMemory()
  var consumer: RingEndpoint
  var reader = InputReportReader(stride: 64)
  init() { consumer = memory.consumer() }
  mutating func events() -> [InputEvent] {
    var seen: [InputEvent] = []
    var record = RingRecord()
    while case .transferred = consumer.pop(into: &record) {
      if let event = reader.accept(record) { seen.append(event) }
    }
    return seen
  }
}

/// The keys a keyboard report says are down, as Keyboard/Keypad usages.
func keysDown(_ report: [UInt8], _ descriptor: HIDReportDescriptor) throws -> Set<UInt32> {
  let report = try HIDReport(report, kind: .input, descriptor: descriptor)
  var usages: Set<UInt32> = []
  report.forEachControl(in: descriptor) { usage, value, _ in
    if value != 0, usage.page == 7 { usages.insert(UInt32(usage.id)) }
  }
  return usages
}
