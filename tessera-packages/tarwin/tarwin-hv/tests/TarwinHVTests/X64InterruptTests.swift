import Testing

@testable import TarwinHV

@Test func x64InterruptMessageAcceptsOnlyCoherentEdgeDeviceMessages() {
  let fixed = X64InterruptMessage(address: 0xfee0_0000 | 0x35 << 12, data: 42)
  #expect(fixed != nil)
  #expect(fixed?.destination == 0x35 && fixed?.vector == 42)
  #expect(fixed?.logicalDestination == false && fixed?.redirectionHint == false)
  #expect(fixed?.lowestPriority == false)

  let lowest = X64InterruptMessage(
    address: 0xfee0_0000 | 0x7a << 12 | 0xc, data: 160 | 1 << 8)
  #expect(lowest != nil)
  #expect(lowest?.destination == 0x7a && lowest?.vector == 160)
  #expect(lowest?.logicalDestination == true && lowest?.redirectionHint == true)
  #expect(lowest?.lowestPriority == true)

  let good: UInt64 = 0xfee0_0000 | 1 << 12
  for address: UInt64 in [
    good | 0x1, good | 0x10, good | 0x800, good | 0x1_0000_0000, 0xfed0_0000,
  ] {
    #expect(X64InterruptMessage(address: address, data: 42) == nil)
  }
  for data: UInt64 in [
    15, 42 | 2 << 8, 42 | 3 << 8, 42 | 1 << 11, 42 | 1 << 12,
    42 | 1 << 14, 42 | 1 << 15, 42 | 1 << 16,
  ] {
    #expect(X64InterruptMessage(address: good, data: data) == nil)
  }
}

@Test func postedInterruptDescriptorUsesVectorMapAndOutstandingBit() {
  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
  storage.initialize(repeating: .max)
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  #expect(X64PostedInterruptDescriptor(storage: storage, notificationVector: 15) == nil)
  #expect(X64PostedInterruptDescriptor(storage: storage, notificationVector: 256) == nil)
  guard let descriptor = X64PostedInterruptDescriptor(storage: storage, notificationVector: 99)
  else {
    Issue.record("valid descriptor rejected")
    return
  }
  #expect(storage.allSatisfy { $0 == 0 })
  #expect(descriptor.notificationVector == 99)
  func atomicOr(_ word: Int, _ mask: UInt64) {
    storage[word] |= mask
  }
  #expect(!descriptor.post(15, atomicOr: atomicOr))
  #expect(!descriptor.post(256, atomicOr: atomicOr))
  #expect(storage.allSatisfy { $0 == 0 })
  #expect(descriptor.post(16, atomicOr: atomicOr))
  #expect(storage[0] == 1 << 16 && storage[4] == 1)
  #expect(descriptor.pending(16) && !descriptor.pending(17))
  #expect(descriptor.outstandingNotification)
  storage[4] = 0
  #expect(descriptor.post(255, atomicOr: atomicOr))
  #expect(storage[3] == 1 << 63 && storage[4] == 1)
  #expect(descriptor.pending(255) && descriptor.outstandingNotification)
}
