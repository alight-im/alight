import Foundation

/// The Mach-O identity KCode needs when selecting a built test product:
/// which CPU it executes on and which Apple platform its `LC_BUILD_VERSION`
/// load command targets. Only the file header and load-command area are read.
struct MachOImage: Sendable, Equatable {
  /// The image's architecture spelling in a Swift target triple, when the
  /// CPU type is one KCode destinations use.
  var architecture: String?
  /// The numeric Mach-O platform (`PLATFORM_*` in `mach-o/loader.h`), or nil
  /// for an image without `LC_BUILD_VERSION`.
  var platform: UInt32?

  /// Reads the thin Mach-O image at `url`. SwiftPM's `--triple` builds are
  /// single-architecture images; a universal image is rejected rather than
  /// guessing which slice a simulator destination would execute.
  static func read(at url: URL) throws -> MachOImage {
    let handle = try FileHandle(forReadingFrom: url)
    defer { handle.closeFile() }
    let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
    let bytes = [UInt8](data)
    func uint32LittleEndian(_ offset: Int) -> UInt32? {
      guard offset >= 0, offset + 4 <= bytes.count else { return nil }
      return UInt32(bytes[offset])
        | UInt32(bytes[offset + 1]) << 8
        | UInt32(bytes[offset + 2]) << 16
        | UInt32(bytes[offset + 3]) << 24
    }
    func uint32BigEndian(_ offset: Int) -> UInt32? {
      guard offset >= 0, offset + 4 <= bytes.count else { return nil }
      return UInt32(bytes[offset]) << 24
        | UInt32(bytes[offset + 1]) << 16
        | UInt32(bytes[offset + 2]) << 8
        | UInt32(bytes[offset + 3])
    }

    guard let magic = uint32LittleEndian(0) else {
      throw KCodeError.invalidArgument("could not read the Mach-O header of \(url.path)")
    }
    // Fat headers are big-endian; read as such before treating the file as a
    // malformed thin image.
    if uint32BigEndian(0) == 0xcafebabe || uint32BigEndian(0) == 0xcafebabf {
      throw KCodeError.invalidArgument(
        "the universal Mach-O image at \(url.path) does not identify one destination architecture")
    }
    let is64Bit = magic == 0xfeedfacf
    guard is64Bit || magic == 0xfeedface else {
      throw KCodeError.invalidArgument("\(url.path) is not a Mach-O image")
    }
    guard let cpuType = uint32LittleEndian(4),
          let commandCount = uint32LittleEndian(16),
          let commandsSize = uint32LittleEndian(20)
    else {
      throw KCodeError.invalidArgument("could not read the Mach-O header of \(url.path)")
    }
    let architecture: String?
    switch cpuType {
    case 0x0100_000c: architecture = "arm64"
    case 0x0100_0007: architecture = "x86_64"
    default: architecture = nil
    }

    var offset = is64Bit ? 32 : 28
    let commandsEnd = offset + Int(commandsSize)
    var platform: UInt32?
    for _ in 0..<Int(commandCount) {
      guard offset + 8 <= bytes.count, offset + 8 <= commandsEnd,
            let command = uint32LittleEndian(offset),
            let commandSize = uint32LittleEndian(offset + 4),
            commandSize >= 8,
            offset + Int(commandSize) <= bytes.count,
            offset + Int(commandSize) <= commandsEnd
      else { break }
      if command == 0x32, commandSize >= 24 {
        platform = uint32LittleEndian(offset + 8)
        break
      }
      offset += Int(commandSize)
    }
    return MachOImage(architecture: architecture, platform: platform)
  }
}
