import Foundation
import ProbeBuild
import TarwinProbe
import Testing

private func monotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func wireCostPerByte(imageBytes: Int) -> Double? {
  let build = ProbeSignedBuild(
    artifact: [], image: [UInt8](repeating: 0x5a, count: imageBytes),
    signature: [UInt8](repeating: 0xa5, count: Int(ProbeDeviceSignatureLayout.bytes)),
    text: [], entryOffset: 0, worstCaseCost: 1, stackBytes: 0)
  var best = Double.infinity
  for _ in 0..<7 {
    var written = 0
    let start = monotonicNanoseconds()
    guard writeProbeSignedBuildAttachWire(build, write: { _, _ in
      written += 1
      return true
    }), written == imageBytes + Int(ProbeDeviceSignatureLayout.bytes)
    else { return nil }
    best = min(best, Double(monotonicNanoseconds() - start) / Double(written))
  }
  return best
}

/// Attach-wire streaming copies each byte once regardless of image size; no
/// signature-size or image-size term may become quadratic as probes scale.
@Test func attachWireStreamingCostPerByteStaysFlat() throws {
  let small = try #require(wireCostPerByte(imageBytes: 2_048))
  let large = try #require(wireCostPerByte(imageBytes: 524_288))
  print("probe attach wire: \(Int(small)) ns/byte at 2 KiB, \(Int(large)) ns/byte at 512 KiB")
  #expect(large < small * 4)
}
