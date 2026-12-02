import TarwinIPCChannels

/// Allocate a stable service wire message for the duration of the test process.
/// The kernel API takes raw buffers rather than owning Swift values, so the
/// backing store intentionally outlives each individual test call.
func wireServiceMessage(
  transaction: UInt64, response: Bool, byteCount: Int = 24, fill: UInt8 = 0
) -> ServiceMessage {
  let count = max(byteCount, 24)
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 8)
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  for index in 0..<8 {
    storage[index] = UInt8(truncatingIfNeeded: transaction >> UInt64(index * 8))
  }
  if response { storage[16] = 1 }
  for index in 24..<count { storage[index] = fill }
  return ServiceMessage(
    bytes: UnsafeRawBufferPointer(storage),
    names: UnsafeBufferPointer<UInt64>(start: nil, count: 0))
}

func wireRequestMessage(
  _ transaction: UInt64, byteCount: Int = 24, fill: UInt8 = 0
) -> ServiceMessage {
  wireServiceMessage(transaction: transaction, response: false, byteCount: byteCount, fill: fill)
}

func wireReplyMessage(
  _ transaction: UInt64, byteCount: Int = 24, fill: UInt8 = 0
) -> ServiceMessage {
  wireServiceMessage(transaction: transaction, response: true, byteCount: byteCount, fill: fill)
}
