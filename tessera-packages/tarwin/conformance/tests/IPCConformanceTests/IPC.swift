import TarwinIPC
import TarwinIPCChannels
import Testing

// Central section 34 IPC conformance pins for implemented channel/ring
// primitives. Passing these host tests is component evidence only; the
// ipc.channel and ipc.ring acceptance keys still require on-target execution.

@Test func ringWireFormatOffsetsAreSpecExact() {
  #expect(RingFormat.magic == 0x474e_5254)
  #expect(RingFormat.version == 1)
  #expect(RingFormat.requestProducer == 64)
  #expect(RingFormat.requestConsumer == 128)
  #expect(RingFormat.requestProducerIdle == 192)
  #expect(RingFormat.requestConsumerIdle == 256)
  #expect(RingFormat.completionProducer == 320)
  #expect(RingFormat.completionConsumer == 384)
  #expect(RingFormat.completionProducerIdle == 448)
  #expect(RingFormat.completionConsumerIdle == 512)
  #expect(RingFormat.records == 4096)
  #expect(ringHeaderAllowed(RingFormat.magic, RingFormat.version, 0))
  #expect(!ringHeaderAllowed(RingFormat.magic, RingFormat.version, 1))
  #expect(!ringHeaderAllowed(RingFormat.magic, 2, 0))
  #expect(!ringHeaderAllowed(0, RingFormat.version, 0))
}

@Test func ringCursorValidationUsesMonotonicLogicalPositions() {
  #expect(ringProducerValid(10, 12, 2, 64))
  #expect(!ringProducerValid(10, 9, 2, 64))
  #expect(!ringProducerValid(10, 12, 13, 64))
  #expect(ringProducerValid(10, 66, 2, 64))
  #expect(!ringProducerValid(10, 67, 2, 64))
  #expect(ringConsumerValid(4, 4, 9))
  #expect(ringConsumerValid(4, 9, 9))
  #expect(!ringConsumerValid(4, 3, 9))
  #expect(!ringConsumerValid(4, 10, 9))
}

@Test func channelMessageAndCopyOnWriteBoundariesAreSpecExact() {
  #expect(channelMessageFits(65_536, 64))
  #expect(!channelMessageFits(65_537, 64))
  #expect(!channelMessageFits(65_536, 65))
  #expect(channelCopyOnWriteEligible(address: 0x4000, byteCount: 16 * 1024, pageSize: 4096))
  #expect(channelCopyOnWriteEligible(address: 0x4000, byteCount: 65_536, pageSize: 4096))
  #expect(!channelCopyOnWriteEligible(address: 0x4000, byteCount: 16 * 1024 - 1, pageSize: 4096))
  #expect(!channelCopyOnWriteEligible(address: 0x4000, byteCount: 65_537, pageSize: 4096))
  #expect(!channelCopyOnWriteEligible(address: 0x4001, byteCount: 16 * 1024, pageSize: 4096))
  #expect(!channelCopyOnWriteEligible(address: 0x4000, byteCount: 16 * 1024, pageSize: 4100))
  #expect(ChannelQueue.defaultMessages == 1024)
  #expect(ChannelQueue.maxMessages == 65_536)
  #expect(ChannelQueue.maxBytes == 4 * 1024 * 1024)
}
