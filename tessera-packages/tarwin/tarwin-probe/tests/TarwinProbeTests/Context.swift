import Testing

@testable import TarwinProbe

@Test func hookContextLayoutsExposeOnlyExactScalarLanes() {
  let expected: [(ProbeHook, UInt64)] = [
    (.tracepoint, 40), (.entry, 56), (.exit, 64), (.scheduler, 40),
    (.sysEnter, 56), (.sysExit, 88), (.block, 56), (.fileEvent, 48),
    (.packet, 40), (.endpoint, 32), (.audit, 40),
  ]
  for (hook, bytes) in expected {
    #expect(ProbeContextLayout.byteCount(for: hook) == bytes)
    #expect(ProbeContextLayout.contains(hook, offset: 0, width: 8))
    #expect(ProbeContextLayout.contains(hook, offset: bytes - 8, width: 8))
    #expect(!ProbeContextLayout.contains(hook, offset: bytes, width: 8))
    #expect(!ProbeContextLayout.contains(hook, offset: 8, width: 4))
    #expect(!ProbeContextLayout.contains(hook, offset: 4, width: 8))
  }
}

@Test func packetAccessorChecksTheWholeRangeBeforeReadingBytes() {
  let packet: [UInt8] = [0x12, 0x34, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff]
  func byte(_ index: UInt64) -> UInt8 { packet[Int(index)] }
  #expect(probePacketRead(at: 0, width: 1, packetBytes: 8, read: byte) == 0x12)
  #expect(probePacketRead(at: 0, width: 2, packetBytes: 8, read: byte) == 0x1234)
  #expect(probePacketRead(at: 2, width: 4, packetBytes: 8, read: byte) == 0xaabbccdd)
  #expect(probePacketRead(at: 0, width: 8, packetBytes: 8, read: byte) == 0x1234aabbccddeeff)
  #expect(probePacketRead(at: 1, width: 8, packetBytes: 8, read: byte) == nil)
  #expect(probePacketRead(at: 9, width: 1, packetBytes: 8, read: byte) == nil)
  #expect(probePacketRead(at: 0, width: 3, packetBytes: 8, read: byte) == nil)

  var reads = 0
  let rejected = probePacketRead(at: 6, width: 4, packetBytes: 8) { index in
    reads += 1
    return byte(index)
  }
  #expect(rejected == nil && reads == 0)
}
