import Foundation
import MeshScaleCore

/// Runs the platform's network configuration tools (`ip`, `ifconfig`,
/// `route`, `systemctl`) for the tunnel and resolver integrations.
enum SystemCommand {
  /// Runs `executable` with `arguments` and waits for it; a non-zero exit
  /// throws with whatever it wrote to standard error.
  static func run(_ executable: String, _ arguments: [String]) async throws {
    let process = Process()
    process.executableURL = URL(filePath: executable)
    process.arguments = arguments
    let errors = Pipe()
    process.standardError = errors
    process.standardOutput = FileHandle.nullDevice
    let status: Int32 = try await withCheckedThrowingContinuation { continuation in
      process.terminationHandler = { finished in continuation.resume(returning: finished.terminationStatus) }
      do {
        try process.run()
      } catch {
        process.terminationHandler = nil
        continuation.resume(throwing: error)
      }
    }
    guard status == 0 else {
      let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      throw MeshScaleError.tunnelUnavailable(
        "\(executable) \(arguments.joined(separator: " ")) exited \(status): \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
  }
}
