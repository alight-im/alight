import LibTesseraNative
import LibTesseraTarwin
import Synchronization
import TarwinABI

// Measures the user-side cost of each kind of LibTessera operation: what an
// application pays before and after the trap itself. The gate answers at
// once, so the numbers are LibTessera's own work. Run:
//   swift run -c release libtessera-bench

/// Answers every call with success and counts the words it was handed.
struct CountingGate: NativeGate {
  let isa = CallISA.aarch64
  var sum: UInt64 = 0
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    sum &+= number &+ registers[0]
    return CallResult(first: 1)
  }
}

func measure(_ name: String, iterations: Int, _ body: (Int) -> Void) {
  let clock = ContinuousClock()
  let elapsed = clock.measure { for i in 0..<iterations { body(i) } }
  let nanoseconds =
    Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
  let each = nanoseconds / Double(iterations)
  print(name.padding(46) + String(Int(each * 100) / 100) + "." + pad2(Int(each * 100) % 100) + " ns")
}

func pad2(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }

extension String {
  func padding(_ width: Int) -> String {
    self + String(repeating: " ", count: max(1, width - count))
  }
}

var tessera = LibTessera(gate: CountingGate())
let iterations = 2_000_000

measure("register call (Handle.duplicate)", iterations: iterations) { i in
  _ = try? tessera.handleDuplicate(Handle(raw: UInt64(i) | 1), rights: .same)
}

measure("wide call, 7 words (Timer.setPeriodic)", iterations: iterations) { i in
  try? tessera.timerSetPeriodic(
    Handle(raw: 3), first: UInt64(i), period: 5, port: Handle(raw: 9), key: 1)
}

let path = Array("Library/Application Support/Cache/thumbnails/0042.bin".utf8)
measure("path check + 6-word call (Node.lookup)", iterations: iterations) { _ in
  path.withUnsafeBytes {
    try? tessera.nodeLookup(
      base: Handle(raw: 5), path: $0, rights: [.read], port: Handle(raw: 9), key: 1)
  }
}

// A 4096-byte path is the longest the namespace takes: the check is linear
// in the path alone.
let longPath = Array(
  Array(repeating: "component", count: Path.maximumBytes / 10).joined(separator: "/").utf8)
measure("path check, longest path", iterations: 50_000) { _ in
  longPath.withUnsafeBytes { try? Path.validate($0, singleComponent: false) }
}

var storage = [UInt8](repeating: 0, count: 4096)
let payload = [UInt8](repeating: 7, count: 256)
measure("message encode (header, 3 scalars, 256 bytes)", iterations: iterations) { i in
  storage.withUnsafeMutableBytes { raw in
    var e = MessageEncoder(
      bytes: raw, header: MessageHeader(transactionId: UInt64(i), ordinal: 9, version: 1))
    e.put(UInt64(i))
    e.put(UInt32(3))
    e.put(true)
    payload.withUnsafeBytes { e.put(bytes: $0) }
    _ = try? e.finish()
  }
}

var decoded: UInt64 = 0
measure("message decode (same message)", iterations: iterations) { _ in
  storage.withUnsafeBytes { raw in
    guard var d = try? MessageDecoder(bytes: UnsafeRawBufferPointer(rebasing: raw[..<304]))
    else { return }
    decoded &+= (try? d.get(UInt64.self)) ?? 0
    decoded &+= UInt64((try? d.get(UInt32.self)) ?? 0)
    _ = try? d.getBool()
    decoded &+= UInt64((try? d.getBytes())?.count ?? 0)
  }
}

// Entitlement lookup up to the largest set one message-sized page holds: the cost grows
// with the logarithm of the count.
for count in [16, 128, 1024] {
  var names: [[UInt8]] = (0..<count).map { Array("tessera.entitlement.\($0 + 1_000_000)".utf8) }
  names.sort { $0.lexicographicallyPrecedes($1) }
  var page = [UInt8](repeating: 0, count: count * 48 + 64)
  let length = page.withUnsafeMutableBytes { raw -> Int in
    var e = MessageEncoder(bytes: raw, header: MessageHeader(ordinal: 0, version: 0))
    e.beginVector(count: count)
    for name in names {
      name.withUnsafeBytes { e.put(bytes: $0) }
      e.putPresence(false)
    }
    return (try? e.finish()) ?? 0
  }
  var offsets = [UInt32](repeating: 0, count: count)
  page.withUnsafeBytes { raw in
    offsets.withUnsafeMutableBufferPointer { offsets in
      let body = UnsafeRawBufferPointer(rebasing: raw[MessageHeader.byteCount..<length])
      guard let set = try? EntitlementSet(bytes: body, offsets: offsets) else {
        print("entitlement page of \(count) did not parse")
        return
      }
      var found = 0
      measure("entitlement lookup among \(count)", iterations: 1_000_000) { i in
        names[i % count].withUnsafeBytes { if set.contains($0) { found += 1 } }
      }
      precondition(found == 1_000_000)
    }
  }
}

let word = UnsafeMutablePointer<Atomic<UInt32>>.allocate(capacity: 1)
word.initialize(to: Atomic(0))
measure("owner lock + unlock, uncontended", iterations: iterations) { _ in
  try? OwnerLock.lock(word, thread: 7, kernel: &tessera)
  try? OwnerLock.unlock(word, thread: 7, kernel: &tessera)
}
word.deallocate()

let powerPage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
powerPage.initializeMemory(as: UInt8.self, repeating: 0)
if let reader = PowerPage(page: UnsafeRawBufferPointer(powerPage)) {
  var percent: UInt64 = 0
  measure("power read from the shared page", iterations: iterations) { _ in
    percent &+= UInt64(reader.read()?.batteryPercent ?? 0)
  }
}
powerPage.deallocate()

print("checksum \(tessera.gate.sum &+ decoded)")
