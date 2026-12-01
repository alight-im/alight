import Tarboot
import Testing

private struct MemorySlotBytes: ProtectedSlotByteStore {
  var bytes: [UInt8]?
  var failRead = false
  var failWrite = false
  var writes = 0

  mutating func read(into output: inout InlineArray<16, UInt8>) -> Bool {
    guard !failRead, let bytes, bytes.count == protectedSlotFormatBytes else { return false }
    for i in 0..<protectedSlotFormatBytes { output[i] = bytes[i] }
    return true
  }

  mutating func write(_ input: InlineArray<16, UInt8>) -> Bool {
    guard !failWrite else { return false }
    writes += 1
    bytes = []
    for i in 0..<protectedSlotFormatBytes { bytes!.append(input[i]) }
    return true
  }
}

private func canonical(_ configuration: ProtectedSlotConfiguration) -> [UInt8] {
  var output = [UInt8](repeating: 0, count: protectedSlotFormatBytes)
  #expect(output.withUnsafeMutableBytes { encodeProtectedSlotConfiguration(configuration, into: $0) })
  return output
}

@Test func encodedProtectedSlotStoreRoundTripsCanonicalBytes() {
  let state = ProtectedSlotConfiguration(
    active: 1, a: SlotState(tries: 0, confirmed: true), b: SlotState(tries: 2, confirmed: false))
  var store = EncodedProtectedSlotStore(backend: MemorySlotBytes(bytes: canonical(state)))
  #expect(store.read() == state)

  let next = ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 3, confirmed: false), b: SlotState(tries: 1, confirmed: true))
  let wroteNext = store.write(next)
  #expect(wroteNext)
  #expect(store.read() == next)
}

@Test func encodedProtectedSlotStoreFailsClosedOnMalformedOrUnavailableBytes() {
  var bad = canonical(.init(
    active: 0, a: SlotState(tries: 3, confirmed: false), b: SlotState(tries: 3, confirmed: false)))
  bad[5] = 2
  var store = EncodedProtectedSlotStore(backend: MemorySlotBytes(bytes: bad))
  #expect(store.read() == nil)
  let malformedSelection = selectProtectedBootSlot(&store, recoveryRequested: false)
  #expect(malformedSelection == .recovery)

  store = EncodedProtectedSlotStore(backend: MemorySlotBytes(bytes: nil))
  #expect(store.read() == nil)
  store = EncodedProtectedSlotStore(backend: MemorySlotBytes(bytes: bad, failRead: true))
  #expect(store.read() == nil)
}

@Test func encodedProtectedSlotStoreDoesNotWriteInvalidInputAndPropagatesFailure() {
  let backend = MemorySlotBytes(bytes: nil)
  var store = EncodedProtectedSlotStore(backend: backend)
  let invalid = ProtectedSlotConfiguration(
    active: 2, a: SlotState(tries: 3, confirmed: false), b: SlotState(tries: 3, confirmed: false))
  let invalidWrite = store.write(invalid)
  #expect(!invalidWrite)

  let valid = ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 3, confirmed: false), b: SlotState(tries: 3, confirmed: false))
  store = EncodedProtectedSlotStore(backend: MemorySlotBytes(bytes: nil, failWrite: true))
  let failedWrite = store.write(valid)
  #expect(!failedWrite)
}

@Test func encodedProtectedSlotStoreCarriesSelectionAndConfirmationProtocol() {
  let initial = ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 3, confirmed: false), b: SlotState(tries: 3, confirmed: false))
  var store = EncodedProtectedSlotStore(backend: MemorySlotBytes(bytes: canonical(initial)))
  let selection = selectProtectedBootSlot(&store, recoveryRequested: false)
  #expect(selection == .slot(.a))
  let confirmation = confirmProtectedBootSuccess(&store, slot: .a)
  #expect(confirmation == .confirmed)
  #expect(store.read() == .init(
    active: 0, a: SlotState(tries: 2, confirmed: true), b: SlotState(tries: 3, confirmed: false)))
}
