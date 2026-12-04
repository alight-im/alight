import KCore
import TarwinMM

struct ReclaimTestBytes: ByteBuffer {
  var data: [UInt8]

  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
}

func reclaimTestBuffer(_ size: Int, fill: UInt8 = 0) -> ReclaimTestBytes {
  return ReclaimTestBytes(data: [UInt8](repeating: fill, count: size))
}

struct ReclaimTestTable: MatchTable {
  var entries = [UInt16](repeating: 0, count: 4096)

  mutating func clear() {
    for i in entries.indices { entries[i] = 0 }
  }

  func previous(_ bucket: UInt16) -> UInt16 { entries[Int(bucket)] }

  mutating func record(_ bucket: UInt16, positionPlusOne: UInt16) {
    entries[Int(bucket)] = positionPlusOne
  }
}
