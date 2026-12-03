import Foundation
import RealTimeClockDriver
import Synchronization
import TarwinDeviceKit
import XCTest

/// A QEMU machine under the qtest accelerator: no guest code runs, virtual
/// time moves only when the test steps it, and the test performs the MMIO and
/// port accesses a driver's slot would. The device models are QEMU's own.
final class QEMUMachine: @unchecked Sendable {
  struct Failure: Error { let reason: String }
  private let process = Process(), input = Pipe(), output = Pipe()
  private let stopped = Mutex(false)

  /// The emulator named by `variable`, or found by that name on `PATH`.
  static func locate(_ name: String, variable: String) throws -> String {
    let environment = ProcessInfo.processInfo.environment
    if let chosen = environment[variable] { return chosen }
    for folder in (environment["PATH"] ?? "").split(separator: ":") {
      let candidate = folder + "/" + name
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    throw XCTSkip("\(name) is not installed; set \(variable)")
  }

  init(binary: String, arguments: [String]) throws {
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments =
      arguments + [
        "-display", "none", "-nodefaults", "-monitor", "none", "-serial", "none", "-qtest", "stdio",
        "-qtest-log", "none",
      ]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    // Distribution builds often leave the qtest accelerator out; without it
    // virtual time cannot be stepped and nothing here can be observed.
    guard (try? command("clock_step 0")) != nil else {
      stop()
      throw XCTSkip("\(binary) has no qtest accelerator")
    }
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
    guard child > 0 else { return }
    kill(child, SIGKILL)
    var status: Int32 = 0
    while waitpid(child, &status, 0) < 0 && errno == EINTR {}
  }

  @discardableResult func command(_ line: String) throws -> String {
    try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    var bytes = [UInt8]()
    while bytes.count < 4096 {
      guard let byte = try output.fileHandleForReading.read(upToCount: 1)?.first else {
        throw Failure(reason: "qtest closed during: " + line)
      }
      if byte == 10 {
        let reply = String(decoding: bytes, as: UTF8.self)
        if reply == "OK" { return "" }
        guard reply.hasPrefix("OK ") else { throw Failure(reason: line + ": " + reply) }
        return String(reply.dropFirst(3))
      }
      bytes.append(byte)
    }
    throw Failure(reason: "unterminated qtest reply")
  }
  func number(_ line: String) throws -> UInt64 {
    let reply = try command(line)
    guard reply.hasPrefix("0x"), let value = UInt64(reply.dropFirst(2), radix: 16) else {
      throw Failure(reason: "not a number: " + reply)
    }
    return value
  }
  func advance(seconds: Int) throws { try command("clock_step \(seconds * 1_000_000_000)") }
  func advance(nanoseconds: Int) throws { try command("clock_step \(nanoseconds)") }
}

/// One firmware-described register block of the machine.
struct QEMURegisters: MmioRegisterBackend {
  let machine: QEMUMachine
  let base: UInt64
  let byteCount: UInt64

  func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering) -> Result<
    UInt64, DriverError
  > {
    let verb = [1: "readb", 2: "readw", 4: "readl", 8: "readq"][width.rawValue]!
    guard let value = try? machine.number("\(verb) \(base + offset)") else {
      return .failure(.deviceRemoved)
    }
    return .success(value)
  }
  func store(offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering)
    -> Result<Void, DriverError>
  {
    let verb = [1: "writeb", 2: "writew", 4: "writel", 8: "writeq"][width.rawValue]!
    guard (try? machine.command("\(verb) \(base + offset) \(value)")) != nil else {
      return .failure(.deviceRemoved)
    }
    return .success(())
  }
}

struct QEMUPorts: PortIoBackend {
  let machine: QEMUMachine
  func load8(port: UInt16) -> Result<UInt8, DriverError> {
    guard let value = try? machine.number("inb \(port)") else { return .failure(.deviceRemoved) }
    return .success(UInt8(value))
  }
  func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
    guard (try? machine.command("outb \(port) \(value)")) != nil else {
      return .failure(.deviceRemoved)
    }
    return .success(())
  }
}
