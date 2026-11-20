@testable import TarwinSecurity
@testable import TarwinSecurityService

func appendBE16(_ value: Int, to bytes: inout [UInt8]) {
  bytes.append(UInt8(truncatingIfNeeded: value >> 8))
  bytes.append(UInt8(truncatingIfNeeded: value))
}

func appendBE32(_ value: UInt32, to bytes: inout [UInt8]) {
  for shift in stride(from: 24, through: 0, by: -8) {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
  }
}

func sha256Bytes(_ bytes: [UInt8]) -> [UInt8] {
  bytes.withUnsafeBytes { input in
    var output = [UInt8](repeating: 0, count: 32)
    output.withUnsafeMutableBytes { sha256(input, into: $0) }
    return output
  }
}

func measurementCanonicalBytes(_ measurement: Measurement256) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(32)
  for word in [measurement.w0, measurement.w1, measurement.w2, measurement.w3] {
    for byte in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: word >> UInt64(byte * 8))) }
  }
  return bytes
}

func tpmFixturePcrDigest(_ measurements: BootMeasurements) -> [UInt8] {
  var pcrs: [UInt8] = []
  pcrs.reserveCapacity(160)
  for measurement in [
    measurements.bootSet, measurements.bootConfiguration, measurements.earlyProcesses,
    measurements.systemSnapshot, measurements.softRebootBootSet,
  ] {
    pcrs.append(contentsOf: measurementCanonicalBytes(measurement))
  }
  return sha256Bytes(pcrs)
}

struct TpmQuoteFixture {
  let quote: [UInt8]
  let attestation: [UInt8]
  let signature: [UInt8]
}

func makeTpmQuoteFixture(
  transcript: [UInt8], measurements: BootMeasurements
) -> TpmQuoteFixture {
  var attestation: [UInt8] = []
  appendBE32(0xff54_4347, to: &attestation)
  appendBE16(0x8018, to: &attestation)
  let signer = [UInt8](repeating: 0x5a, count: 34)
  appendBE16(signer.count, to: &attestation)
  attestation.append(contentsOf: signer)
  let extra = sha256Bytes(transcript)
  appendBE16(extra.count, to: &attestation)
  attestation.append(contentsOf: extra)
  for index in 1...17 { attestation.append(UInt8(index)) }
  for index in 0..<8 { attestation.append(UInt8(0x40 + index)) }
  appendBE32(1, to: &attestation)
  appendBE16(0x000b, to: &attestation)
  attestation.append(2)
  attestation.append(0)
  attestation.append(0x1f)
  let digest = tpmFixturePcrDigest(measurements)
  appendBE16(digest.count, to: &attestation)
  attestation.append(contentsOf: digest)

  let signature: [UInt8] = [0xaa, 0xbb, 0xcc]
  var quote: [UInt8] = []
  appendBE16(attestation.count, to: &quote)
  quote.append(contentsOf: attestation)
  appendBE16(signature.count, to: &quote)
  quote.append(contentsOf: signature)
  return TpmQuoteFixture(quote: quote, attestation: attestation, signature: signature)
}

func tpmQuoteAccepted(
  _ quote: [UInt8], transcript: [UInt8], measurements: BootMeasurements,
  signatureValid: (UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Bool
) -> Bool {
  quote.withUnsafeBytes { quoteBytes in
    transcript.withUnsafeBytes { transcriptBytes in
      validTarwinTpmQuote(
        quoteBytes, transcript: transcriptBytes, measurements: measurements,
        signatureValid: signatureValid)
    }
  }
}
