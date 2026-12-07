import ProbeAnalysis
import TarwinProbe
import Testing

@Test func hybridProbeSigningUsesOneOperationAndPublishesOnlyAfterSuccess() {
  let image: [UInt8] = [1, 3, 5, 7]
  var invocations = 0
  var messageBytes = 0
  var output: [UInt8] = []
  let result = signProbeDeviceImageHybrid(
    imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
    hybridSign: { message, signature in
      invocations += 1
      messageBytes = message.count
      #expect(signature.count == Int(ProbeDeviceSignatureLayout.bytes))
      for index in signature.indices { signature[index] = UInt8(truncatingIfNeeded: index &* 3 &+ 1) }
      return true
    },
    write: { index, byte in
      guard index == UInt64(output.count) else { return false }
      output.append(byte)
      return true
    })

  #expect(result == .signed(bytes: ProbeDeviceSignatureLayout.bytes))
  #expect(invocations == 1)
  #expect(messageBytes > image.count)
  #expect(output.count == Int(ProbeDeviceSignatureLayout.bytes))
  #expect(output[0] == 1)
  #expect(output[1] == 4)
}

@Test func failedHybridProbeSigningPublishesNoPartialSignature() {
  let image: [UInt8] = [9]
  var writes = 0
  let result = signProbeDeviceImageHybrid(
    imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
    hybridSign: { _, signature in
      // A failing secure element may have written a partial answer before its
      // error return. That partial output is private operation scratch, not a
      // signature object the compile service may expose.
      signature[0] = 0xaa
      return false
    },
    write: { _, _ in
      writes += 1
      return true
    })
  #expect(result == .signingFailed)
  #expect(writes == 0)
}

@Test func splitProbeSigningIsAnAdapterOverTheHybridBoundary() {
  let image: [UInt8] = [4, 2]
  var edMessages: [[UInt8]] = []
  var mlMessages: [[UInt8]] = []
  var output: [UInt8] = []
  let result = signProbeDeviceImage(
    imageLength: UInt64(image.count), imageByte: { image[Int($0)] },
    ed25519Sign: { message in
      edMessages.append(Array(message))
      return [UInt8](repeating: 0x45, count: 64)
    },
    mldsa65Sign: { message in
      mlMessages.append(Array(message))
      return [UInt8](repeating: 0x4d, count: 3309)
    },
    write: { index, byte in
      guard index == UInt64(output.count) else { return false }
      output.append(byte)
      return true
    })
  #expect(result == .signed(bytes: ProbeDeviceSignatureLayout.bytes))
  #expect(edMessages.count == 1)
  #expect(mlMessages.count == 1)
  #expect(edMessages[0] == mlMessages[0])
  #expect(output.count == 64 + 3309)
  #expect(output[0] == 0x45)
  #expect(output[64] == 0x4d)
}
