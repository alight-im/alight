// TPM2_PCR_Read evidence for the live-register half of measured-boot
// verification (Tarwin.md sections 6.4 and 25.6). The parser owns the wire
// checks that decide whether bytes returned by the TPM are a complete PCR
// 8-through-12 snapshot at all; only then may they be compared with the
// independently replayed measurement log.

private func pcrReadBE16(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt16 {
  UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1])
}

private func pcrReadBE32(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
  UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16
    | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
}

private func writePCRCommand16(
  _ value: UInt16, into output: UnsafeMutableRawBufferPointer, at: Int
) {
  output[at] = UInt8(truncatingIfNeeded: value >> 8)
  output[at + 1] = UInt8(truncatingIfNeeded: value)
}

private func writePCRCommand32(
  _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at: Int
) {
  output[at] = UInt8(truncatingIfNeeded: value >> 24)
  output[at + 1] = UInt8(truncatingIfNeeded: value >> 16)
  output[at + 2] = UInt8(truncatingIfNeeded: value >> 8)
  output[at + 3] = UInt8(truncatingIfNeeded: value)
}

/// One complete live PCR 8-through-12 snapshot read from a TPM.
///
/// `updateCounter` is evidence about the read transaction, not part of the
/// measurement comparison. Keeping it lets a backend detect a PCR reset or a
/// changed TPM epoch across two reads without trusting host software to
/// invent the value.
public struct TarwinPCRReadSnapshot: Equatable, Sendable {
  public let updateCounter: UInt32
  public let pcrs: AttestationPCRState

  init(updateCounter: UInt32, pcrs: AttestationPCRState) {
    self.updateCounter = updateCounter
    self.pcrs = pcrs
  }
}

/// Encode the one TPM2_PCR_Read command Tarwin measured boot uses: SHA-256,
/// PCRs 8 through 12 and no other register. The command has no authorization
/// session because reading these public registers requires none.
///
/// Returns the exact command length, or nil without writing a partial command
/// when the caller's storage is too small. The command length is fixed (20
/// bytes), so a fixed kernel buffer is enough and no allocation is needed.
public func encodeTarwinPCRReadCommand(
  into output: UnsafeMutableRawBufferPointer
) -> Int? {
  guard output.count >= 20 else { return nil }
  // TPM_ST_COMMAND, command size, TPM_CC_PCR_Read.
  writePCRCommand16(0x8001, into: output, at: 0)
  writePCRCommand32(20, into: output, at: 2)
  writePCRCommand32(0x0000_017e, into: output, at: 6)
  // TPML_PCR_SELECTION: one SHA-256 selection. Three selection bytes are the
  // PC Client TPM's representation unit; the meaningful bits are byte 1,
  // bits 0 through 4 (PCRs 8 through 12), and every other bit is clear.
  writePCRCommand32(1, into: output, at: 10)
  writePCRCommand16(0x000b, into: output, at: 14)
  output[16] = 3
  output[17] = 0
  output[18] = 0x1f
  output[19] = 0
  return 20
}

/// Decode and validate a complete TPM2_PCR_Read response.
///
/// The input is the complete TPM response byte string, including its ten-byte
/// response header. Validation is fail-closed and exact:
///
/// - the tag is TPM_ST_RSP_COMMAND, the header's size is the input size and
///   the response code is success;
/// - the selection list contains one SHA-256 selection;
/// - the selected bits are PCRs 8, 9, 10, 11 and 12 and no others;
/// - the digest list contains exactly five SHA-256 values, in ascending PCR
///   order, with no truncation or trailing bytes.
///
/// TPMs may pad `sizeofSelect` beyond the two bytes needed to name PCR 12.
/// That padding is representation, not measurement policy, so any size that
/// contains the two meaningful bytes is accepted as long as every padding bit
/// is clear. A selection that omits a Tarwin PCR or names any other PCR is
/// not evidence for this boot.
public func decodeTarwinPCRReadResponse(
  _ response: UnsafeRawBufferPointer
) -> Result<TarwinPCRReadSnapshot, MeasuredBootRejection> {
  guard response.count >= 10, response.count <= Int(UInt32.max) else {
    return .failure(.invalidPCRReadResponse)
  }
  guard pcrReadBE16(response, 0) == 0x8001,
    pcrReadBE32(response, 2) == UInt32(response.count)
  else { return .failure(.invalidPCRReadResponse) }
  guard pcrReadBE32(response, 6) == 0 else { return .failure(.tpmPCRReadError) }

  guard response.count >= 14 + 4 + 2 + 1 else {
    return .failure(.invalidPCRReadResponse)
  }
  var position = 10
  let updateCounter = pcrReadBE32(response, position)
  position += 4

  guard pcrReadBE32(response, position) == 1 else {
    return .failure(.invalidPCRReadResponse)
  }
  position += 4
  guard pcrReadBE16(response, position) == 0x000b else {
    return .failure(.invalidPCRReadResponse)
  }
  position += 2
  let selectionBytes = Int(response[position])
  position += 1
  guard selectionBytes >= 2, selectionBytes <= response.count - position else {
    return .failure(.invalidPCRReadResponse)
  }
  let selectionStart = position - 3
  let selectionEnd = position + selectionBytes
  guard validTarwinPCRSelection(
    UnsafeRawBufferPointer(rebasing: response[selectionStart..<selectionEnd]))
  else { return .failure(.invalidPCRReadResponse) }
  position = selectionEnd

  guard position <= response.count - 4,
    pcrReadBE32(response, position) == 5
  else { return .failure(.invalidPCRReadResponse) }
  position += 4

  var digests: InlineArray<5, InlineArray<32, UInt8>> = InlineArray(
    repeating: InlineArray<32, UInt8>(repeating: 0))
  for digestIndex in 0..<5 {
    guard position <= response.count - 2,
      pcrReadBE16(response, position) == 32
    else { return .failure(.invalidPCRReadResponse) }
    position += 2
    guard position <= response.count - 32 else {
      return .failure(.invalidPCRReadResponse)
    }
    for byte in 0..<32 {
      digests[digestIndex][byte] = response[position + byte]
    }
    position += 32
  }
  guard position == response.count else { return .failure(.invalidPCRReadResponse) }

  return .success(
    TarwinPCRReadSnapshot(
      updateCounter: updateCounter,
      pcrs: AttestationPCRState(
        bootSet: digests[0], bootConfiguration: digests[1],
        earlyProcesses: digests[2], systemSnapshot: digests[3],
        softRebootBootSet: digests[4])))
}

/// Validate one complete TPM2_PCR_Read response against independently
/// replayed log measurements. A malformed response and a well-formed response
/// over the wrong PCRs are both refusal before comparison; a complete exact
/// snapshot must then equal all five replayed registers. Partial equality is
/// never evidence.
public func verifyTarwinPCRReadSnapshot(
  _ response: UnsafeRawBufferPointer,
  replayed: AttestationPCRState
) -> Result<TarwinPCRReadSnapshot, MeasuredBootRejection> {
  switch decodeTarwinPCRReadResponse(response) {
  case .failure(let error):
    return .failure(error)
  case .success(let snapshot):
    guard validAttestationPCRs(live: snapshot.pcrs, replayed: replayed) else {
      return .failure(.livePCRMismatch)
    }
    return .success(snapshot)
  }
}

/// Validate a TPM live-register read against a complete measured-boot log
/// verification. This is the transport-level form of
/// `verifyMeasuredBootTPMPCRs`: the TPM response is decoded as evidence here
/// rather than trusted as five caller-supplied digests.
public func verifyMeasuredBootTPMPCRRead(
  _ verification: MeasuredBootVerification,
  response: UnsafeRawBufferPointer
) -> Result<TarwinPCRReadSnapshot, MeasuredBootRejection> {
  verifyTarwinPCRReadSnapshot(response, replayed: verification.pcrs)
}
