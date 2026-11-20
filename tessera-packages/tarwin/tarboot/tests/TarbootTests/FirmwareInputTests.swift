import Tarboot
import Testing

@Test func recoveryKeyCombinationIsControlR() {
  #expect(isTarbootRecoveryKey(scanCode: 0, character: 0x12))
  #expect(isTarbootRecoveryKey(scanCode: 0xffff, character: 0x12))
  #expect(!isTarbootRecoveryKey(scanCode: 0, character: UInt16(0x52)))
  #expect(!isTarbootRecoveryKey(scanCode: 0, character: UInt16(0x72)))
  #expect(!isTarbootRecoveryKey(scanCode: 0x13, character: 0))
}

@Test func queuedInputDoesNotHideRecoverySelection() {
  let empty: [FirmwareKeyEvent] = []
  empty.withUnsafeBufferPointer { events in
    #expect(!tarbootRecoverySelected(events))
  }

  let ordinary = [
    FirmwareKeyEvent(scanCode: 0, character: UInt16(0x72)),
    FirmwareKeyEvent(scanCode: 0, character: UInt16(0x0d)),
  ]
  ordinary.withUnsafeBufferPointer { events in
    #expect(!tarbootRecoverySelected(events))
  }

  let mixed = [
    FirmwareKeyEvent(scanCode: 0, character: UInt16(0x61)),
    FirmwareKeyEvent(scanCode: 0, character: 0x12),
    FirmwareKeyEvent(scanCode: 0, character: UInt16(0x0d)),
  ]
  mixed.withUnsafeBufferPointer { events in
    #expect(tarbootRecoverySelected(events))
  }
}
