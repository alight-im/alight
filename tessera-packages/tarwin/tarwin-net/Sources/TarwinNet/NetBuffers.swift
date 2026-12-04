/// A kernel snapshot of already pinned writable spans, not user descriptors.
struct NetScatter {
  let capacity: Int
  private let buffers: [UnsafeMutableRawBufferPointer]
  private var index = 0, offset = 0
  init?(_ buffers: [UnsafeMutableRawBufferPointer], limit: Int) {
    guard !buffers.isEmpty, buffers.count <= limit else { return nil }
    var capacity = 0
    for b in buffers {
      guard b.count <= Int.max - capacity, b.isEmpty || b.baseAddress != nil else { return nil }
      capacity += b.count
    }
    self.buffers = buffers
    self.capacity = capacity
  }
  mutating func copy(_ bytes: ArraySlice<UInt8>) {
    bytes.withUnsafeBytes { copy(PacketBytes($0)) }
  }
  /// Copy `bytes` to the destinations in order; they have room for it.
  mutating func copy(_ bytes: PacketBytes) {
    let source = bytes.base
    var i = 0
    while i < source.count {
      while index < buffers.count && offset == buffers[index].count {
        index += 1
        offset = 0
      }
      precondition(index < buffers.count)
      let b = buffers[index]
      let n = min(source.count - i, b.count - offset)
      b.baseAddress!.advanced(by: offset).copyMemory(
        from: source.baseAddress!.advanced(by: i), byteCount: n)
      i += n
      offset += n
    }
  }
}

/// The IPv4 bytes of an IPv4-mapped IPv6 address (::ffff/96), nil for any
/// other spelling. RFC 4291's mapped form is endpoint-surface evidence only:
/// the wire transport remains IPv4.
func ipv4MappedBytes(_ address: [UInt8]) -> [UInt8]? {
  guard address.count == 16, address[10] == 0xff, address[11] == 0xff,
    address[..<10].allSatisfy({ $0 == 0 })
  else { return nil }
  return Array(address[12..<16])
}

/// IPv4-mapped IPv6 surface spelling of one IPv4 wire address.
func ipv4MappedAddress(_ ipv4: [UInt8]) -> [UInt8] {
  precondition(ipv4.count == 4)
  return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff] + ipv4
}

/// LibTessera §15.2: store scalar fields little-endian and address octets in network order.
func storePeer(
  _ address: [UInt8], port: UInt16, interface: UInt32, to b: UnsafeMutableRawBufferPointer
) {
  precondition(b.count == 32 && (address.count == 4 || address.count == 16))
  for i in 0..<32 { b[i] = 0 }
  b[0] = address.count == 4 ? 0 : 1
  b[4] = UInt8(truncatingIfNeeded: port)
  b[5] = UInt8(port >> 8)
  for i in address.indices { b[8 + i] = address[i] }
  if address.count == 16, address[0] == 0xfe, address[1] & 0xc0 == 0x80 {
    b[6] = 1
    for i in 0..<4 { b[24 + i] = UInt8(truncatingIfNeeded: interface >> (8 * i)) }
  }
}
