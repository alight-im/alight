import Foundation
import Synchronization
import HIDInput
import TarwinDeviceKit
import TarwinIPC
import UsbHost
import XCTest

/// A QEMU PC under the qtest accelerator with QEMU's own xHCI controller and
/// USB device models. No guest code runs: the test performs the register and
/// memory accesses the driver's slot would, steps virtual time for it, and
/// plugs devices and injects input through QMP (QEMU's management wire
/// protocol, which is JSON by QEMU's definition).
final class Machine: UsbDmaMemory, UsbDelay, @unchecked Sendable {
  struct Failure: Error { let reason: String }
  /// A clock nobody waits on.
  final class Still: UsbDelay { func wait(microseconds: UInt64) {} }
  private let process = Process(), input = Pipe(), output = Pipe()
  private var monitorIn: FileHandle?, monitorOut: FileHandle?
  private let folder: URL
  static let registerBase: UInt64 = 0xfe00_0000
  private var next: UInt64 = 0x10_0000
  private let limit: UInt64 = 60 << 20
  private var free: [Int: [UInt64]] = [:]
  private(set) var live: [UInt64: Int] = [:]
  /// Microseconds of virtual time the driver has waited.
  private(set) var waited: UInt64 = 0
  /// Accesses the driver has made to the machine: registers, memory, time.
  private(set) var exchanges: UInt64 = 0

  static func locate() throws -> String {
    let environment = ProcessInfo.processInfo.environment
    if let chosen = environment["TARWIN_QEMU_X64"] { return chosen }
    for folder in (environment["PATH"] ?? "").split(separator: ":") {
      let candidate = String(folder) + "/qemu-system-x86_64"
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    throw XCTSkip("qemu-system-x86_64 is not installed; set TARWIN_QEMU_X64")
  }

  /// `devices` are `-device` values on the controller's bus `xhci.0`.
  init(devices: [String] = [], extra: [String] = []) throws {
    let binary = try Self.locate()
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(
      "usbhost-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let pipe = folder.appendingPathComponent("qmp").path
    guard mkfifo(pipe + ".in", 0o600) == 0, mkfifo(pipe + ".out", 0o600) == 0 else {
      throw Failure(reason: "cannot create the monitor pipes")
    }
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments =
      [
        "-machine", "pc,accel=qtest", "-m", "64", "-display", "none", "-nodefaults", "-serial",
        "none", "-qtest", "stdio", "-qtest-log", "none", "-chardev", "pipe,id=qmp,path=" + pipe,
        "-mon", "chardev=qmp,mode=control", "-device", "qemu-xhci,id=xhci,addr=4",
      ] + extra + devices.flatMap { ["-device", $0] }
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
    // What firmware would have done: place the controller's register block
    // and let it decode memory and master the bus.
    try configure(0x10, UInt32(Self.registerBase))
    try configure(0x14, 0)
    try configure(0x04, 0x6)
  }
  deinit { stop() }
  private let stopped = Mutex(false)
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
      // Asked first, so the emulator finishes the files it is writing.
      kill(child, SIGTERM)
      var status: Int32 = 0
      var polls = 0
      while true {
        let reaped = waitpid(child, &status, WNOHANG)
        if reaped == child || (reaped < 0 && errno != EINTR) { break }
        polls += 1
        if polls == 2000 { kill(child, SIGKILL) }
        usleep(1000)
      }
    }
    try? FileManager.default.removeItem(at: folder)
  }

  private func configure(_ register: UInt32, _ value: UInt32) throws {
    try command("outl 0xcf8 \(0x8000_0000 | 4 << 11 | register)")
    try command("outl 0xcfc \(value)")
  }

  @discardableResult func command(_ line: String) throws -> String {
    exchanges += 1
    try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    var bytes = [UInt8]()
    while true {
      // `availableData` returns what has arrived; `read(upToCount:)` would
      // wait for the whole count.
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
  /// Runs one QMP command and waits for its answer, so its effect is in
  /// place before the next register access.
  func monitor(_ json: String) throws {
    try monitorIn?.write(contentsOf: Data((json + "\n").utf8))
    while true {
      let line = try monitorLine()
      if line.contains("\"return\"") { return }
      if line.contains("\"error\"") { throw Failure(reason: line) }
    }
  }
  func plug(_ driver: String, id: String, port: String) throws {
    try monitor(
      #"{"execute":"device_add","arguments":{"driver":"\#(driver)","id":"\#(id)","bus":"xhci.0","port":"\#(port)"}}"#
    )
  }
  func unplug(id: String) throws {
    try monitor(#"{"execute":"device_del","arguments":{"id":"\#(id)"}}"#)
  }
  func key(_ code: String, down: Bool) throws {
    try monitor(
      #"{"execute":"input-send-event","arguments":{"events":[{"type":"key","data":{"down":\#(down),"key":{"type":"qcode","data":"\#(code)"}}}]}}"#
    )
  }
  func pointer(dx: Int, dy: Int) throws {
    try monitor(
      #"{"execute":"input-send-event","arguments":{"events":[{"type":"rel","data":{"axis":"x","value":\#(dx)}},{"type":"rel","data":{"axis":"y","value":\#(dy)}}]}}"#
    )
  }

  // MARK: The driver's slot

  var registers: Registers { Registers(machine: self) }
  struct Registers: MmioRegisterBackend {
    let machine: Machine
    var byteCount: UInt64 { 0x4000 }
    func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering) -> Result<
      UInt64, DriverError
    > {
      guard width == .u32,
        let reply = try? machine.command("readl \(Machine.registerBase + offset)"),
        let value = UInt64(reply.dropFirst(2), radix: 16)
      else { return .failure(.deviceRemoved) }
      return .success(value)
    }
    func store(offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering)
      -> Result<Void, DriverError>
    {
      guard width == .u32,
        (try? machine.command("writel \(Machine.registerBase + offset) \(value)")) != nil
      else { return .failure(.deviceRemoved) }
      return .success(())
    }
  }

  func wait(microseconds: UInt64) {
    waited += microseconds
    _ = try? command("clock_step \(microseconds * 1000)")
  }

  func allocate(bytes: Int) -> Result<UInt64, DriverError> {
    precondition(bytes > 0 && bytes % 4096 == 0)
    let address: UInt64
    if let reused = free[bytes]?.popLast() {
      address = reused
    } else {
      guard next + UInt64(bytes) <= limit else { return .failure(.outOfMemory) }
      address = next
      next += UInt64(bytes)
    }
    guard (try? command("memset \(address) \(bytes) 0")) != nil else {
      return .failure(.deviceRemoved)
    }
    live[address] = bytes
    return .success(address)
  }
  func release(_ address: UInt64, bytes: Int) {
    precondition(live.removeValue(forKey: address) == bytes, "released what was not allocated")
    free[bytes, default: []].append(address)
  }
  func read(_ address: UInt64, count: Int) -> Result<[UInt8], DriverError> {
    guard count > 0 else { return .success([]) }
    guard let reply = try? command("read \(address) \(count)"), reply.count == 2 + 2 * count else {
      return .failure(.deviceRemoved)
    }
    var bytes = [UInt8]()
    bytes.reserveCapacity(count)
    var high: UInt8?
    for digit in reply.utf8.dropFirst(2) {
      let value = digit <= 57 ? digit - 48 : (digit | 0x20) - 87
      if let first = high {
        bytes.append(first << 4 | value)
        high = nil
      } else {
        high = value
      }
    }
    return .success(bytes)
  }
  func write(_ address: UInt64, _ bytes: [UInt8]) -> Result<Void, DriverError> {
    guard !bytes.isEmpty else { return .success(()) }
    let digits = Array("0123456789abcdef".utf8)
    var text = [UInt8]()
    text.reserveCapacity(bytes.count * 2)
    for byte in bytes {
      text.append(digits[Int(byte >> 4)])
      text.append(digits[Int(byte & 15)])
    }
    guard
      (try? command("write \(address) \(bytes.count) 0x" + String(decoding: text, as: UTF8.self)))
        != nil
    else { return .failure(.deviceRemoved) }
    return .success(())
  }
}

/// Ring memory as the driver and the input service would share it.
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
