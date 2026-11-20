// Independent hosted TRFS v1 vector. Run: swift make-system-image.swift OUTDIR
import Foundation

// Self-contained FIPS 180-4 SHA-256 for this independently generated fixture.
// Keeping it here avoids a host-crypto dependency in the cross-platform guest check.
func sha256(_ input: Data) -> Data {
  var bytes = [UInt8](input)
  let bitCount = UInt64(bytes.count) &* 8
  bytes.append(0x80)
  while bytes.count % 64 != 56 { bytes.append(0) }
  for shift in stride(from: 56, through: 0, by: -8) {
    bytes.append(UInt8(truncatingIfNeeded: bitCount >> shift))
  }
  var h: [UInt32] = [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ]
  let k: [UInt32] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ]
  func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
  for chunk in stride(from: 0, to: bytes.count, by: 64) {
    var w = [UInt32](repeating: 0, count: 64)
    for i in 0..<16 {
      let at = chunk + i * 4
      w[i] = UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16
        | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
    }
    for i in 16..<64 {
      let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
      let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
      w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
    }
    var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
    for i in 0..<64 {
      let t1 = hh &+ (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) &+ ((e & f) ^ (~e & g)) &+ k[i] &+ w[i]
      let t2 = (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) &+ ((a & b) ^ (a & c) ^ (b & c))
      hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
    }
    h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d
    h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
  }
  var out = Data()
  for word in h {
    out.append(UInt8(truncatingIfNeeded: word >> 24))
    out.append(UInt8(truncatingIfNeeded: word >> 16))
    out.append(UInt8(truncatingIfNeeded: word >> 8))
    out.append(UInt8(truncatingIfNeeded: word))
  }
  return out
}

precondition(CommandLine.arguments.count == 2)
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let zero = Data(repeating: 0, count: 4096)
let count = 256
var sectors = Array(repeating: zero, count: count)

func le(_ n: Int) -> Data {
  withUnsafeBytes(of: UInt64(n).littleEndian) { Data($0) }
}

func ref(_ index: Int) -> Data {
  index == 0 ? Data(repeating: 0, count: 40) : le(index) + sha256(sectors[index])
}

func record(_ index: Int, tag: UInt8, subtype: UInt8 = 0, object: Int, value: Int = 0,
            previous: Int = 0, blob: Int = 0, name: String = "") {
  let bytes = Data(name.utf8)
  var p = zero
  p[0..<8] = Data([84, 82, 70, 78, 0, 0, 1, 0])
  p[8..<16] = le(object)
  p[24..<32] = le(value)
  p[32..<72] = ref(previous)
  p[72..<112] = ref(blob)
  p[112] = tag
  p[113] = subtype
  p[114] = UInt8(bytes.count)
  p[128..<(128 + bytes.count)] = bytes
  sectors[index] = p
}

func anchor(generation: Int, head: Int) {
  var p = zero
  p[0..<8] = Data([84, 82, 70, 83, 0, 0, 1, 0])
  p[8..<32] = le(generation) + le(head + 1) + le(count)
  p[32..<72] = ref(head)
  p[4064..<4096] = sha256(p[..<4064])
  sectors[generation % 2] = p
}

record(2, tag: 2, subtype: 1, object: 2)
record(3, tag: 1, object: 1, value: 2, previous: 2, name: "system-version")
anchor(generation: 2, head: 3)
sectors[4] = Data((0..<4096).map { UInt8(truncatingIfNeeded: ($0 >> 4) ^ $0) })
record(5, tag: 3, object: 2, previous: 3, blob: 4)
record(6, tag: 2, subtype: 1, object: 2, value: 4096, previous: 5)
anchor(generation: 3, head: 6)

let image = sectors.reduce(into: Data()) { $0.append($1) }
let root = sha256(sectors[6])
precondition(root.map { String(format: "%02x", $0) }.joined()
  == "acf8e329e980f5ea2530ad42c29d5343b05a7339f31883c6d60981d36e2321e3")
try image.write(to: output.appendingPathComponent("system.trfs"), options: .withoutOverwriting)
try root.write(to: output.appendingPathComponent("system.trfs.root"), options: .withoutOverwriting)
