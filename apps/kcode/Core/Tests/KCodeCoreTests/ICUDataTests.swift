import Foundation
import Testing
@testable import KCodeCore

@Suite("Embedded ICU data")
struct ICUDataTests {
  @Test func preservesBytesAcrossContinuedLinesAndChunks() throws {
    var output = Data()
    try ICUData.append(
      chunk: Data("// 0x00\n#define __ICU_PACKAGED_MAIN_DATA_CHUNK_0 0x90, \\\n  0x00, 0xDA, 0x27".utf8),
      index: 0, to: &output)
    try ICUData.append(
      chunk: Data("#define __ICU_PACKAGED_MAIN_DATA_CHUNK_1 0xFF, 0xAB\n".utf8),
      index: 1, to: &output)
    #expect(output == Data([0x90, 0, 0xDA, 0x27, 0xFF, 0xAB]))
  }

  @Test(arguments: ["", "0xGG", "0x1", "0x100", "0x10, broken"])
  func malformedInputsCannotPartiallyAppend(_ value: String) {
    var output = Data([13])
    #expect(throws: KCodeError.self) {
      try ICUData.append(
        chunk: Data("#define __ICU_PACKAGED_MAIN_DATA_CHUNK_0 \(value)".utf8),
        index: 0, to: &output)
    }
    #expect(output == Data([13]))
  }

  @Test func sourceFoundationCommandsUseTheResolvedCheckout() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let scratch = root.appending(path: "build products")
    let checkout = ICUData.sourceDirectory(in: scratch)
    try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("Could not remove temporary checkout \(error)") }
    }
    var lines: [String] = []
    for index in 0..<4 {
      let name = "icu_packaged_main_data.\(index).inc.h"
      let macro = "__ICU_PACKAGED_MAIN_DATA_CHUNK_\(index)"
      try "#define \(macro) 0x0\(index)".write(
        to: checkout.appending(path: name), atomically: true, encoding: .utf8)
      lines += ["#include \"\(name)\"", "\(macro),"]
    }
    try lines.joined(separator: "\n").write(
      to: checkout.appending(path: "icu_packaged_data.cpp"), atomically: true, encoding: .utf8)
    let driver = SwiftPMDriver(console: .quiet)
    var request = BuildRequest(package: root)
    request.derivedData = scratch
    request.kiosAliasing = true
    let modules = KiosModuleSet(directories: [], modules: ["Foundation"])
    let prepared = try await driver.preparingFoundation(request, modules: modules)
    let overlay = scratch.appending(path: "ICUData/data.yaml")
    let commands = try [
      driver.buildCommand(for: prepared, kiosModules: modules),
      driver.testCommand(for: prepared, filter: "Conversion", kiosModules: modules),
      driver.runCommand(for: prepared, kiosModules: modules),
    ]
    for command in commands {
      #expect(command.arguments.contains(overlay.path))
    }
    let bytes = try Data(contentsOf: scratch.appending(path: "ICUData/main.dat"))
    #expect(bytes == Data([0, 1, 2, 3]))
    let sdk = KiosModuleSet(directories: [root], modules: ["Foundation"])
    let consumer = try await driver.preparingFoundation(request, modules: sdk)
    #expect(!consumer.extraSwiftFlags.contains(overlay.path))
  }

  @Test func decodeLargeTable() throws {
    let line = String(repeating: "0x00, 0xAB, 0xFF, ", count: 100)
    let chunk = Data(("#define __ICU_PACKAGED_MAIN_DATA_CHUNK_0 " +
                      String(repeating: line + "\\\n", count: 4_000) + "0x44").utf8)
    var output = Data()
    let duration = try ContinuousClock().measure {
      try ICUData.append(chunk: chunk, index: 0, to: &output)
    }
    #expect(output.count == 1_200_001)
    #expect(output.last == 0x44)
    #expect(output.prefix(3) == Data([0, 0xAB, 0xFF]))
    print("Decoded \(output.count) ICU bytes in \(duration)")
  }
}
