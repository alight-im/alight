/// One key stroke reported by firmware before boot services exit.
public struct FirmwareKeyEvent: Equatable, Sendable {
  public var scanCode: UInt16
  public var character: UInt16

  public init(scanCode: UInt16, character: UInt16) {
    self.scanCode = scanCode
    self.character = character
  }
}

/// Tarwin's boot-time recovery key combination is Ctrl-R. UEFI reports the
/// combination as Unicode control character 0x12; the scan code does not name
/// a letter key and is deliberately not part of the match.
public func isTarbootRecoveryKey(scanCode: UInt16, character: UInt16) -> Bool {
  character == 0x12
}

/// Scan an already acquired, bounded key-stroke sample. Other queued input
/// does not hide a recovery request, and absence of input is not a request.
public func tarbootRecoverySelected(_ events: UnsafeBufferPointer<FirmwareKeyEvent>) -> Bool {
  for event in events where isTarbootRecoveryKey(scanCode: event.scanCode, character: event.character) {
    return true
  }
  return false
}

#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  private typealias ReadKeyStroke =
    @convention(c) (UnsafeRawPointer, UnsafeMutableRawPointer) -> UInt

  /// Poll the console input already queued at tarboot entry. This never waits:
  /// normal boot latency is part of the boot contract, while a platform that
  /// cannot report keyboard input simply has no key-selected recovery request.
  /// At most eight strokes are consumed so malformed or continuously re-filled
  /// input cannot keep the loader in firmware.
  @unsafe public func pollFirmwareRecoveryKey(system: UnsafeRawPointer) -> Bool {
    guard let input = system.load(fromByteOffset: 48, as: UnsafeRawPointer?.self),
      let read = input.load(fromByteOffset: 8, as: ReadKeyStroke?.self)
    else { return false }

    var storage: UInt64 = 0
    var selected = false
    for _ in 0..<8 {
      storage = 0
      let status = withUnsafeMutableBytes(of: &storage) { raw in
        read(input, raw.baseAddress!)
      }
      if status == 0x8000_0000_0000_0006 { break }  // EFI_NOT_READY
      guard status == 0 else { break }

      // Every Tarwin target is little-endian. The protocol writes ScanCode in
      // the first two bytes and UnicodeChar in the next two.
      let scan = UInt16(storage & 0xffff)
      let character = UInt16((storage >> 16) & 0xffff)
      if isTarbootRecoveryKey(scanCode: scan, character: character) { selected = true }
    }
    return selected
  }
#endif
