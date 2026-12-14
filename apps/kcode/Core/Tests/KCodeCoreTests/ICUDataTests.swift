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
