/// A byte string of at most eleven bytes stored inline for allocation-free
/// DER object-identifier comparisons. The tuple is data, not a collection;
/// dynamic indexing goes through the explicit switch so Embedded Swift never
/// materializes a backing array.
struct DERFixedBytes {
  let count: Int
  let bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

  init(count: Int, bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)) {
    self.count = count
    self.bytes = bytes
  }

  func byte(_ index: Int) -> UInt8 {
    switch index {
    case 0: return bytes.0
    case 1: return bytes.1
    case 2: return bytes.2
    case 3: return bytes.3
    case 4: return bytes.4
    case 5: return bytes.5
    case 6: return bytes.6
    case 7: return bytes.7
    case 8: return bytes.8
    case 9: return bytes.9
    default: return bytes.10
    }
  }
}

func derFixedBytesEqual(
  _ bytes: UnsafeRawBufferPointer, _ range: Range<Int>, _ expected: DERFixedBytes
) -> Bool {
  guard expected.count >= 0, expected.count <= 11,
    range.lowerBound >= 0, range.upperBound <= bytes.count,
    range.count == expected.count
  else { return false }
  for i in 0..<expected.count where bytes[range.lowerBound + i] != expected.byte(i) {
    return false
  }
  return true
}
