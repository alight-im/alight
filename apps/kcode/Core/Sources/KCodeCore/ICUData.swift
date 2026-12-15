import Foundation

/// Swift Foundation ICU spells its data as a C++ array of millions of
/// integer literals. Clang can represent a binary embed as a single input
/// instead. Keep the upstream declaration, alignment and symbol intact.
enum ICUData {
  static func sourceDirectory(in scratch: URL) -> URL {
    scratch.appending(path: "checkouts/swift-foundation-icu/icuSources/common")
  }

  static func compilerFlags(scratch: URL) throws -> [String] {
    let source = sourceDirectory(in: scratch)
    let original = source.appending(path: "icu_packaged_data.cpp")
    let manager = FileManager.default
    guard ProcessInfo.processInfo.environment["KIOS_FOUNDATION_ICU_PATH"] == nil,
          manager.fileExists(atPath: original.path) else { return [] }
    let directory = scratch.appending(path: "ICUData", directoryHint: .isDirectory)
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let binary = directory.appending(path: "main.dat")
    let replacement = directory.appending(path: original.lastPathComponent)
    let overlay = directory.appending(path: "data.yaml")
    let chunks = (0..<4).map { source.appending(path: "icu_packaged_main_data.\($0).inc.h") }
    let inputs = chunks + [original]
    let newest = try inputs.map { try $0.resourceValues(forKeys: [.contentModificationDateKey])
      .contentModificationDate ?? .distantFuture }.max() ?? .distantFuture
    let flags = ["-Xcxx", "-ivfsoverlay", "-Xcxx", overlay.path]
    if [binary, replacement, overlay].allSatisfy({ manager.fileExists(atPath: $0.path) }),
       let date = try overlay.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
       date >= newest { return flags }

    var template = try String(contentsOf: original, encoding: .utf8)
    let declarations = chunks.indices.map { "__ICU_PACKAGED_MAIN_DATA_CHUNK_\($0)," }
    for (index, chunk) in chunks.enumerated() {
      let include = "#include \"\(chunk.lastPathComponent)\""
      guard template.contains(include) else { throw KCodeError.invalidArgument("Unknown ICU include layout") }
      template = template.replacingOccurrences(of: include, with: "")
      guard let range = template.range(of: declarations[index]) else {
        throw KCodeError.invalidArgument("Missing ICU data chunk \(index)")
      }
      template.replaceSubrange(range, with: index == 0 ? "#embed \"main.dat\"" : "")
    }
    // Clang resolves quoted embeds relative to the virtual source path.
    let virtualData = source.appending(path: binary.lastPathComponent)
    func quote(_ file: URL) -> String {
      "'" + file.path.replacingOccurrences(of: "'", with: "''") + "'"
    }
    let mappings = """
      version: 0
      use-external-names: false
      roots:
        - type: file
          name: \(quote(original))
          external-contents: \(quote(replacement))
        - type: file
          name: \(quote(virtualData))
          external-contents: \(quote(binary))

      """
    var data = Data()
    for (index, chunk) in chunks.enumerated() {
      try append(chunk: Data(contentsOf: chunk, options: .mappedIfSafe), index: index, to: &data)
    }
    try data.write(to: binary, options: .atomic)
    try template.write(to: replacement, atomically: true, encoding: .utf8)
    try mappings.write(to: overlay, atomically: true, encoding: .utf8)
    return flags
  }

  /// Parse only the upstream byte-list grammar. Unknown input must fail
  /// instead of silently shifting every offset in the ICU archive.
  static func append(chunk: Data, index: Int, to output: inout Data) throws {
    let marker = Data("#define __ICU_PACKAGED_MAIN_DATA_CHUNK_\(index) ".utf8)
    guard let start = chunk.range(of: marker)?.upperBound else {
      throw KCodeError.invalidArgument("Missing ICU data definition \(index)")
    }
    let invalid = KCodeError.invalidArgument("Invalid ICU data in chunk \(index)")
    var digits = [UInt8](repeating: 255, count: 256)
    for (value, digit) in "0123456789ABCDEF".utf8.enumerated() { digits[Int(digit)] = UInt8(value) }
    let offset = chunk.distance(from: chunk.startIndex, to: start)
    var bytes = Data(count: (chunk.count - offset) / 5 + 1)
    let count = try bytes.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
      try chunk.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
        var position = offset
        var count = 0
        while position < input.count {
          switch input[position] {
          case 32, 9, 10, 13, 92:
            position += 1
          case 48:
            guard position + 3 < input.count, input[position + 1] == 120 else { throw invalid }
            let high = digits[Int(input[position + 2])]
            let low = digits[Int(input[position + 3])]
            guard high < 16, low < 16 else { throw invalid }
            destination[count] = high << 4 | low
            count += 1
            position += 4
            if position < input.count, input[position] == 44 { position += 1 }
            else if position < input.count, input[position] != 10, input[position] != 13 { throw invalid }
          default:
            throw invalid
          }
        }
        guard count > 0 else { throw invalid }
        return count
      }
    }
    output.append(bytes.prefix(count))
  }
}
