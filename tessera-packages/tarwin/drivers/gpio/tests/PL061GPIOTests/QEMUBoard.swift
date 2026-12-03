import Foundation
import TarwinDeviceKit
import XCTest

/// QEMU's `virt` machine for 64-bit ARM, stopped, with its PL061 driven
/// from both sides through the qtest protocol: the registers as the driver
/// reaches them, the pins as what is wired to them does, the controller's
/// interrupt as the interrupt controller sees it. Tests skip where the
/// emulator is not installed.
final class QEMUBoard: MmioRegisterBackend, @unchecked Sendable {
  private let process = Process()
  private let input: FileHandle
  private let output: FileHandle
  private var buffered = [UInt8]()
  private let device: String
  private let base: UInt64 = 0x0903_0000
  /// The interrupt controller's pending bits for the controller's interrupt.
  private let pendingRegister: UInt64 = 0x0800_0204
  private let pendingBit: UInt64 = 1 << 7
  /// Levels the controller drove its lines to, as the machine reported them.
  private(set) var driven: [Int: [Bool]] = [:]
  let byteCount: UInt64 = 0x1000

  static func locate() throws -> String {
    let environment = ProcessInfo.processInfo.environment
    if let named = environment["TARWIN_QEMU_AARCH64"], !named.isEmpty { return named }
    for directory in (environment["PATH"] ?? "").split(separator: ":") {
      let candidate = "\(directory)/qemu-system-aarch64"
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    throw XCTSkip("qemu-system-aarch64 is not installed")
  }

  private static let machine = [
    "-S", "-machine", "virt", "-cpu", "cortex-a57", "-display", "none", "-nodefaults",
    "-monitor", "none", "-serial", "none",
  ]

  /// The controller's place in the machine's object tree, which differs
  /// between versions of the emulator: asked of the machine itself.
  private static func controllerPath(binary: String) throws -> String {
    let process = Process()
    let stdin = Pipe()
    let stdout = Pipe()
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = machine + ["-qmp", "stdio"]
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { throw XCTSkip("the emulator does not start: \(error)") }
    defer {
      kill(process.processIdentifier, SIGKILL)
      process.waitUntilExit()
    }
    let commands =
      #"{"execute":"qmp_capabilities"}"# + "\n"
      + #"{"execute":"qom-list","arguments":{"path":"/machine/unattached"}}"# + "\n"
    stdin.fileHandleForWriting.write(Data(commands.utf8))
    var bytes = [UInt8]()
    // The greeting, the answer to the first command, then the list.
    while bytes.count(where: { $0 == 0x0a }) < 3 {
      let chunk = stdout.fileHandleForReading.availableData
      guard !chunk.isEmpty else { break }
      bytes.append(contentsOf: chunk)
    }
    let text = String(decoding: bytes, as: UTF8.self)
    for entry in text.split(separator: "}") where entry.contains(#""child<pl061>""#) {
      for field in entry.split(separator: "\"") where field.hasPrefix("device[") {
        return "/machine/unattached/\(field)"
      }
    }
    throw XCTSkip("the emulator's machine has no PL061")
  }

  init() throws {
    let binary = try Self.locate()
    device = try Self.controllerPath(binary: binary)
    let stdin = Pipe()
    let stdout = Pipe()
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = Self.machine + ["-qtest", "stdio", "-qtest-log", "none"]
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    input = stdin.fileHandleForWriting
    output = stdout.fileHandleForReading
    do { try process.run() } catch { throw XCTSkip("the emulator does not start: \(error)") }
    // The lines the controller drives are reported as they change.
    guard (try? command("irq_intercept_out \(device)")) != nil else {
      stop()
      throw XCTSkip("the emulator does not speak the test protocol")
    }
  }

  deinit { stop() }

  func stop() {
    guard process.isRunning else { return }
    kill(process.processIdentifier, SIGKILL)
    process.waitUntilExit()
  }

  struct Failure: Error { let text: String }

  private func line() throws -> String {
    while true {
      if let end = buffered.firstIndex(of: 0x0a) {
        let text = String(decoding: buffered[..<end], as: UTF8.self)
        buffered.removeSubrange(...end)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      let chunk = output.availableData
      guard !chunk.isEmpty else { throw Failure(text: "the emulator went away") }
      buffered.append(contentsOf: chunk)
    }
  }

  @discardableResult private func command(_ text: String) throws -> String {
    input.write(Data((text + "\n").utf8))
    while true {
      let answer = try line()
      let words = answer.split(separator: " ")
      if words.first == "IRQ", words.count == 3, let pin = Int(words[2]) {
        driven[pin, default: []].append(words[1] == "raise")
      } else if words.first == "OK" {
        return words.count > 1 ? String(words[1]) : ""
      } else {
        throw Failure(text: "\(text): \(answer)")
      }
    }
  }

  private func number(_ text: String) throws -> UInt64 {
    let answer = try command(text)
    guard answer.hasPrefix("0x"), let value = UInt64(answer.dropFirst(2), radix: 16) else {
      throw Failure(text: "\(text): \(answer)")
    }
    return value
  }

  // MARK: The pins and the interrupt

  func drive(line: Int, high: Bool) throws {
    try command("set_irq_in \(device) unnamed-gpio-in \(line) \(high ? 1 : 0)")
  }

  var interruptAsserted: Bool {
    get throws { try number("readl \(pendingRegister)") & pendingBit != 0 }
  }

  // MARK: The registers

  func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    guard width == .u32, offset < byteCount else { return .failure(.invalidRequest("width")) }
    guard let value = try? number("readl \(base + offset)") else {
      return .failure(.deviceNotResponding)
    }
    return .success(value)
  }

  func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    guard width == .u32, offset < byteCount else { return .failure(.invalidRequest("width")) }
    guard (try? command("writel \(base + offset) \(value)")) != nil else {
      return .failure(.deviceNotResponding)
    }
    return .success(())
  }
}
