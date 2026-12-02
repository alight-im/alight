import TarwinProbe
import Testing

@testable import ProbeAnalysis

@Test func probeDeviceSigningUsesCanonicalInputAndEmitsHybridSignatureBytes() {
  let image: [UInt8] = [9, 8, 7, 6]
  var messages: [[UInt8]] = []
  var output: [UInt8] = []
  let result = signProbeDeviceImage(
    imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
    ed25519Sign: { message in
      messages.append(Array(message))
      return [UInt8](repeating: 0x45, count: 64)
    },
    mldsa65Sign: { message in
      messages.append(Array(message))
      return [UInt8](repeating: 0x4d, count: 3309)
    },
    write: { index, byte in
      #expect(index == UInt64(output.count))
      output.append(byte)
      return true
    })

  #expect(result == .signed(bytes: ProbeDeviceSignatureLayout.bytes))
  #expect(output.count == 3373)
  #expect(output.prefix(64).allSatisfy { $0 == 0x45 })
  #expect(output.dropFirst(64).allSatisfy { $0 == 0x4d })
  #expect(messages.count == 2 && messages[0] == messages[1])
  #expect(messages[0].count == 30 + image.count)
  #expect(Array(messages[0][0..<21]) == Array("Tarwin probe image v1".utf8))
  #expect(Array(messages[0].suffix(image.count)) == image)
}

@Test func probeDeviceSigningFailureEmitsNoArtifactBytes() {
  let image: [UInt8] = [1]
  for failure in 0..<4 {
    var outputBytes = 0
    var edCalls = 0
    var mlCalls = 0
    let result = signProbeDeviceImage(
      imageLength: failure == 3 ? UInt64.max : UInt64(image.count),
      imageByte: { image[Int($0)] },
      ed25519Sign: { _ in
        edCalls += 1
        if failure == 0 { return nil }
        if failure == 1 { return [UInt8](repeating: 0, count: 63) }
        return [UInt8](repeating: 0, count: 64)
      },
      mldsa65Sign: { _ in
        mlCalls += 1
        if failure == 2 { return nil }
        return [UInt8](repeating: 0, count: 3309)
      },
      write: { _, _ in
        outputBytes += 1
        return true
      })
    #expect(result == (failure == 3 ? .invalidInput : .signingFailed))
    #expect(outputBytes == 0)
    if failure == 3 {
      #expect(edCalls == 0 && mlCalls == 0)
    } else {
      #expect(edCalls == 1 && mlCalls == 1)
    }
  }
}

@Test func probeDeviceSigningReportsWriterFailureAfterAuthenticationCompletes() {
  let image: [UInt8] = [1]
  var outputBytes = 0
  let result = signProbeDeviceImage(
    imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
    ed25519Sign: { _ in [UInt8](repeating: 0, count: 64) },
    mldsa65Sign: { _ in [UInt8](repeating: 0, count: 3309) },
    write: { _, _ in
      outputBytes += 1
      return outputBytes < 100
    })
  #expect(result == .writeFailed)
  #expect(outputBytes == 100)
}
