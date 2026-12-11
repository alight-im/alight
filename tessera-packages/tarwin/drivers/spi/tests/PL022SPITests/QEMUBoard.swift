import Foundation
import TarwinDeviceKit
import XCTest

/// QEMU's `mps2-an385` machine, stopped, with its first APB PL022 driven
/// through the qtest protocol exactly as the driver reaches it. The machine
/// has no SPI peripheral behind that controller; parity tests use the
/// PrimeCell's own loopback bit when nonzero input frames are needed. Tests
/// skip where the emulator is not installed.
final class PL022QEMUBoard: MmioRegisterBackend, @unchecked Sendable {
  private let process = Process()
  private let input: FileHandle
  private let output: FileHandle
  private var buffered = [UInt8]()
  /// QEMU's AN385 memory map puts the APB SPI controller at this base.
  private let base: UInt64 = 0x4002_0000
  let byteCount: UInt64 = 0x1000

  static func locate() throws -> String {
    let environment = ProcessInfo.processInfo.environment
    if let named = environment["TARWIN_QEMU_ARM"], !named.isEmpty { return named }
    for directory in (environment["PATH"] ?? "").split(separator: ":") {
      let candidate = "\(directory)/qemu-system-arm"
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    throw XCTSkip("qemu-system-arm is not installed")
  }

  private static let machine = [
    "-S", "-machine", "mps2-an385", "-cpu", "cortex-m3", "-display", "none",
    "-nodefaults", "-monitor", "none", "-serial", "none",
  ]

  init() throws {
    let binary = try Self.locate()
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

    // A machine without the APB controller (or a qtest protocol mismatch)
    // is missing harness evidence, never a substitute device. The eight
    // PrimeCell identity words are fixed input evidence.
    let identity: [UInt64] = [0x22, 0x10, 0x04, 0x00, 0x0d, 0xf0, 0x05, 0xb1]
    do {
      for (index, expected) in identity.enumerated() {
        let value = try number("readl \(base + 0xfe0 + UInt64(index * 4))")
        guard value == expected else {
          throw Failure(text: "PL022 identity word \(index) is \(value), not \(expected)")
        }
      }
    } catch {
      stop()
      throw XCTSkip("the emulator's machine has no APB PL022: \(error)")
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
      guard !answer.isEmpty else { continue }
      let words = answer.split(separator: " ")
      if words.first == "OK" {
        return words.count > 1 ? String(words[1]) : ""
      }
      throw Failure(text: "\(text): \(answer)")
    }
  }

  private func number(_ text: String) throws -> UInt64 {
    let answer = try command(text)
    guard answer.hasPrefix("0x"), let value = UInt64(answer.dropFirst(2), radix: 16) else {
      throw Failure(text: "\(text): \(answer)")
    }
    return value
  }

  func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    guard width == .u32, offset % 4 == 0, offset < byteCount else {
      return .failure(.invalidRequest("width or alignment"))
    }
    guard let value = try? number("readl \(base + offset)") else {
      return .failure(.deviceNotResponding)
    }
    return .success(value)
  }

  func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    guard width == .u32, offset % 4 == 0, offset < byteCount else {
      return .failure(.invalidRequest("width or alignment"))
    }
    guard (try? command("writel \(base + offset) \(value)")) != nil else {
      return .failure(.deviceNotResponding)
    }
    return .success(())
  }
}
