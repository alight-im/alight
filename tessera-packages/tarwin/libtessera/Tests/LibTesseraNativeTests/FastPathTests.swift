import LibTesseraNative
import LibTesseraPortRings
import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinIPC
import TarwinRandomCore
import TarwinTime
import Testing

// The paths section 10.4 says need no system call, each against the
// kernel's own writer for the shared memory it reads.

final class Ticks: CounterSource {
  var now: UInt64
  init(_ now: UInt64) { self.now = now }
  func ticks() -> UInt64 { now }
}

@Test func theTimePageAnswersClocksWithoutEnteringTheKernel() throws {
  try onEveryISA { tessera, seen in
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { page.deallocate() }
    // The kernel's writer publishes a one-gigahertz counter domain that
    // started at tick 1000, with wall time known.
    guard let writer = TimePageWriter(freshPage: page) else {
      Issue.record("the kernel's writer refused a fresh page")
      return
    }
    let clocks = try #require(SystemClocks(frequency: 1_000_000_000, counter: 1_000, utc: 5_000_000))
    let published = writer.publish(clocks)
    #expect(published)
    let ticks = Ticks(1_000)
    let time = try #require(TimePage(page: UnsafeRawBufferPointer(page), counter: ticks))

    let start = try tessera.timeRead(.monotonic, page: time)
    ticks.now += 750
    let later = try tessera.timeRead(.monotonic, page: time)
    #expect(later - start == 750)
    let boot = try tessera.timeRead(.boottime, page: time)
    let wall = try tessera.timeRead(.realtime, page: time)
    #expect(boot >= later)
    #expect(wall >= 5_000_000)
    #expect(tessera.gate.entries == 0)

    // A CPU clock is not on the page: that one read is a system call.
    seen.clocks = [Clock.threadCpu.rawValue: 31]
    let cpu = try tessera.timeRead(.threadCpu, page: time)
    #expect(cpu == 31)
    #expect(tessera.gate.entries == 1)
  }
}

@Test func memoryThatIsNotATimePageIsNotRead() {
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
  defer { page.deallocate() }
  page.initializeMemory(as: UInt8.self, repeating: 0)
  // Misaligned or short memory is never taken for the page.
  let inside = UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(page)[8...])
  #expect(TimePage(page: inside, counter: Ticks(0)) == nil)
  let short = UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(page)[..<64])
  #expect(TimePage(page: short, counter: Ticks(0)) == nil)
}

/// One ring-backed port, with the kernel's producer end on the same memory.
final class Rings: NativePortRingDirectory {
  let raw: UnsafeMutableRawPointer
  let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
  var reader: NativePortRing
  var producer: RingEndpoint
  let port: UInt64
  var peerSignals = 0

  init(port: UInt64) {
    self.port = port
    let entries = 64, stride = 64
    let count = 1024 + entries / 2 * stride
    raw = .allocate(byteCount: count * 4, alignment: 4096)
    cells = .init(start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: count), count: count)
    for i in cells.indices { cells.initializeElement(at: i, to: Atomic(0)) }
    for (i, word) in [RingFormat.magic, 1, UInt32(entries), UInt32(stride)].enumerated() {
      cells[i].store(word, ordering: .relaxed)
    }
    reader = NativePortRing(koid: 100, fresh: UnsafeBufferPointer(cells))!
    producer = RingEndpoint(fresh: UnsafeBufferPointer(cells), completion: true, producer: true)!
  }
  deinit {
    cells.deinitialize()
    raw.deallocate()
  }

  func withReader(named: UInt64, _ body: (UInt64, inout NativePortRing, () -> Void) -> CallResult?)
    -> CallResult?
  {
    guard named == port else { return CallResult(status: 2 | 1 << 32) }
    return body(100, &reader, { self.peerSignals += 1 })
  }

  /// The kernel queues one completion record.
  func complete(key: UInt64, result0: UInt64) {
    var completion = Completion(key: key, result0: result0)
    var record = RingRecord()
    withUnsafeBytes(of: &completion) { raw in
      for i in 0..<16 {
        record.words[i] = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
      }
    }
    _ = producer.push(record)
  }
}

@Test func completionsInTheRingAreTakenWithoutASystemCall() throws {
  try onEveryISA(raw: [TarwinCall.portEnter: 2]) { tessera, seen in
    let rings = Rings(port: 0x9)
    var directory = rings
    for i: UInt64 in 1...5 { rings.complete(key: 100 + i, result0: i * 10) }
    var out = [Completion](repeating: Completion(), count: 3)
    let first = try out.withUnsafeMutableBufferPointer {
      try tessera.portWait(Handle(raw: 0x9), out: $0, deadline: Deadline.never, rings: &directory)
    }
    #expect(first == 3)
    #expect(out.map(\.key) == [101, 102, 103])
    #expect(out.map(\.result0) == [10, 20, 30])
    let second = try out.withUnsafeMutableBufferPointer {
      try tessera.portWait(Handle(raw: 0x9), out: $0, deadline: Deadline.never, rings: &directory)
    }
    #expect(second == 2)
    #expect(out.prefix(2).map(\.key) == [104, 105])
    #expect(tessera.gate.entries == 0)

    // A poll of the empty ring is zero completions and still no entry.
    let none = try out.withUnsafeMutableBufferPointer {
      try tessera.portWait(Handle(raw: 0x9), out: $0, deadline: Deadline.poll, rings: &directory)
    }
    #expect(none == 0)
    #expect(tessera.gate.entries == 0)

    // Waiting on the empty ring sleeps in the kernel; the completion that
    // arrives during the sleep is what the wait returns.
    seen.rawAnswer = { _, _ in
      rings.complete(key: 200, result0: 7)
      return CallResult()
    }
    let woken = try out.withUnsafeMutableBufferPointer {
      try tessera.portWait(Handle(raw: 0x9), out: $0, deadline: 5_000, rings: &directory)
    }
    #expect(woken == 1 && out[0].key == 200 && out[0].result0 == 7)
    #expect(seen.raw.count == 1)
    #expect(seen.raw[0].number == TarwinCall.portEnter)
    #expect(seen.raw[0].words == [0x9, 5_000])

    // A port this process has no ring for is an error, not an empty wait.
    refused {
      _ = try out.withUnsafeMutableBufferPointer {
        try tessera.portWait(Handle(raw: 0x77), out: $0, deadline: Deadline.poll, rings: &directory)
      }
    }
  }
}

final class Epoch: RandomEpochSource {
  var value: RandomEpoch?
  init(_ value: RandomEpoch?) { self.value = value }
  func current() -> RandomEpoch? { value }
}

@Test func threadGeneratorsReseedWhenTheMachineGenerationChanges() throws {
  try onEveryISA(raw: [TarwinCall.randomFill: 1]) { tessera, seen in
    let epoch = Epoch(.virtualMachine(low: 1, high: 9))
    var seedByte: UInt8 = 0
    // The kernel hands out a fresh seed and the generation it belongs to.
    seen.rawAnswer = { _, words in
      seedByte &+= 1
      let seed = [UInt8](repeating: seedByte, count: 32)
      _ = seed.withUnsafeBytes { poke(words[0], from: $0) }
      let (low, high) = epoch.value?.wireWords ?? (0, 0)
      return CallResult(first: low, second: high)
    }
    var generator = ThreadRandom()
    func draw(_ generator: inout ThreadRandom, _ tessera: inout LibTessera<KernelGate>) throws
      -> [UInt8]
    {
      var out = [UInt8](repeating: 0, count: 64)
      try out.withUnsafeMutableBytes {
        try generator.randomFill($0, kernel: &tessera, epoch: epoch)
      }
      return out
    }
    let a = try draw(&generator, &tessera)
    let b = try draw(&generator, &tessera)
    #expect(a != b)
    #expect(a.contains { $0 != 0 })
    // Both came from one seed: the kernel was asked once.
    #expect(seen.raw.count == 1)

    // A snapshot restore changes the generation: the old state must not
    // produce another byte, so the next draw fetches a new seed.
    epoch.value = .virtualMachine(low: 2, high: 9)
    let c = try draw(&generator, &tessera)
    #expect(seen.raw.count == 2)
    #expect(c != a && c != b)

    // With no trustworthy generation there is no output at all.
    epoch.value = nil
    var out = [UInt8](repeating: 0xAB, count: 32)
    refused {
      try out.withUnsafeMutableBytes {
        try generator.randomFill($0, kernel: &tessera, epoch: epoch)
      }
    }
    #expect(out.allSatisfy { $0 == 0 })
    #expect(seen.raw.count == 2)
  }
}

@Test func twoGeneratorsWithDifferentSeedsDisagree() throws {
  try onEveryISA(raw: [TarwinCall.randomFill: 1]) { tessera, seen in
    let epoch = Epoch(.physical)
    var seedByte: UInt8 = 0
    seen.rawAnswer = { _, words in
      seedByte &+= 1
      let seed = [UInt8](repeating: seedByte, count: 32)
      _ = seed.withUnsafeBytes { poke(words[0], from: $0) }
      return CallResult()
    }
    var one = ThreadRandom(), two = ThreadRandom()
    var a = [UInt8](repeating: 0, count: 32), b = [UInt8](repeating: 0, count: 32)
    try a.withUnsafeMutableBytes { try one.randomFill($0, kernel: &tessera, epoch: epoch) }
    try b.withUnsafeMutableBytes { try two.randomFill($0, kernel: &tessera, epoch: epoch) }
    #expect(a != b)
  }
}

@Test func launchInfoYieldsItsArgumentsInOrder() throws {
  var storage = [UInt8](repeating: 0, count: 512)
  let length = try storage.withUnsafeMutableBytes { raw in
    var e = MessageEncoder(bytes: raw, header: MessageHeader(ordinal: 0, version: 0))
    e.put(LaunchInfo.Reason.url.rawValue)
    e.beginVector(count: 3)
    for argument in ["tool", "--verbose", "input.txt"] {
      bytes(argument).withUnsafeBytes { e.put(bytes: $0) }
    }
    e.putPresence(true)
    bytes("app://open/item").withUnsafeBytes { e.put(bytes: $0) }
    e.putPresence(false)
    bytes("fr-CH").withUnsafeBytes { e.put(bytes: $0) }
    e.putPresence(false)
    return try e.finish()
  }
  try storage.withUnsafeBytes { raw in
    let body = UnsafeRawBufferPointer(rebasing: raw[MessageHeader.byteCount..<length])
    let info = try LaunchInfo(bytes: body)
    var arguments: [String] = []
    info.forEachArgument { arguments.append(string($0)) }
    #expect(arguments == ["tool", "--verbose", "input.txt"])
    #expect(info.reason == LaunchInfo.Reason.url.rawValue)
    #expect(info.url.map(string) == "app://open/item")
    #expect(info.intent == nil && info.workingDirectoryHint == nil)
    #expect(string(info.locale) == "fr-CH")
    // Cut anywhere, the record is refused rather than half-read.
    for cut in stride(from: 0, to: body.count, by: 8) {
      refused { _ = try LaunchInfo(bytes: UnsafeRawBufferPointer(rebasing: body[..<cut])) }
    }
  }
}

/// Encodes a section-11.4 body with the message encoder, then removes the
/// message header. The encoder deliberately writes the raw bytes it is given;
/// malformed UTF-8 is input the strict `LaunchInfo` view must refuse.
private func launchInfoBody(
  arguments: [[UInt8]], url: [UInt8]? = nil, intent: [UInt8]? = nil,
  locale: [UInt8] = [], workingDirectoryHint: [UInt8]? = nil
) throws -> [UInt8] {
  var storage = [UInt8](repeating: 0, count: 8192)
  let length = try storage.withUnsafeMutableBytes { raw in
    var e = MessageEncoder(bytes: raw, header: MessageHeader(ordinal: 0, version: 0))
    e.put(LaunchInfo.Reason.url.rawValue)
    e.beginVector(count: arguments.count)
    for argument in arguments {
      argument.withUnsafeBytes { e.put(bytes: $0) }
    }
    if let url {
      e.putPresence(true)
      url.withUnsafeBytes { e.put(bytes: $0) }
    } else {
      e.putPresence(false)
    }
    if let intent {
      e.putPresence(true)
      intent.withUnsafeBytes { e.put(bytes: $0) }
    } else {
      e.putPresence(false)
    }
    locale.withUnsafeBytes { e.put(bytes: $0) }
    if let workingDirectoryHint {
      e.putPresence(true)
      workingDirectoryHint.withUnsafeBytes { e.put(bytes: $0) }
    } else {
      e.putPresence(false)
    }
    return try e.finish()
  }
  return Array(storage[MessageHeader.byteCount..<length])
}

@Test func launchInfoAcceptsThePortableBoundsAndOpaqueIntentBytes() throws {
  let arguments = [[UInt8]](repeating: [], count: LaunchInfo.maximumArguments)
  let body = try launchInfoBody(
    arguments: arguments,
    url: bytes("tessera://documents/π?x=1"),
    intent: [0xFF, 0, 0x80],
    locale: bytes("fr-CH"),
    workingDirectoryHint: bytes("projects/π"))
  try body.withUnsafeBytes { raw in
    let info = try LaunchInfo(bytes: raw)
    #expect(info.argumentCount == LaunchInfo.maximumArguments)
    #expect(info.url.map(string) == "tessera://documents/π?x=1")
    #expect(info.intent.map { Array($0) } == [0xFF, 0, 0x80])
    #expect(string(info.locale) == "fr-CH")
    #expect(info.workingDirectoryHint.map(string) == "projects/π")
  }
}

@Test func launchInfoRefusesMalformedStringsAndOutOfContractBounds() throws {
  var cases: [[UInt8]] = []
  cases.append(try launchInfoBody(arguments: [[0xFF]]))
  cases.append(
    try launchInfoBody(arguments: [
      [UInt8](repeating: 97, count: LaunchInfo.maximumArgumentBytes + 1)
    ]))
  cases.append(
    try launchInfoBody(arguments: [[UInt8]](repeating: [], count: LaunchInfo.maximumArguments + 1)))
  cases.append(try launchInfoBody(arguments: [], url: []))
  cases.append(try launchInfoBody(arguments: [], url: bytes("tessera://has space")))
  cases.append(try launchInfoBody(arguments: [], url: [0x74, 0xC0, 0x80]))
  cases.append(
    try launchInfoBody(
      arguments: [], url: [UInt8](repeating: 97, count: LaunchInfo.maximumArgumentBytes + 1)))
  cases.append(try launchInfoBody(arguments: [], locale: [0xFF]))
  cases.append(try launchInfoBody(arguments: [], workingDirectoryHint: [0xED, 0xA0, 0x80]))
  for body in cases {
    try body.withUnsafeBytes { raw in
      refused { _ = try LaunchInfo(bytes: raw) }
    }
  }

  // Even a valid prefix inside a Memory larger than the cross-backend bound
  // is outside the bounded contract and is rejected as a whole.
  var oversized = try launchInfoBody(arguments: [])
  oversized.append(
    contentsOf: [UInt8](
      repeating: 0, count: Int(LaunchInfo.maximumEncodedBytes) + 1 - oversized.count))
  try oversized.withUnsafeBytes { raw in
    refused { _ = try LaunchInfo(bytes: raw) }
  }
}

@Test func launchInfoRefusesNonzeroWirePadding() throws {
  // Reason is four bytes and the vector count is eight-aligned: bytes 4...7
  // are wire padding, not implementation-defined slack.
  var aligned = try launchInfoBody(arguments: [])
  try aligned.withUnsafeBytes { raw in
    _ = try LaunchInfo(bytes: raw)
  }
  aligned[4] = 1
  try aligned.withUnsafeBytes { raw in
    refused { _ = try LaunchInfo(bytes: raw) }
  }

  // A one-byte first argument places its payload at byte 24; bytes 25...31
  // are the payload's zero padding to the next eight-byte boundary.
  var padded = try launchInfoBody(arguments: [[97]])
  try padded.withUnsafeBytes { raw in
    _ = try LaunchInfo(bytes: raw)
  }
  padded[25] = 1
  try padded.withUnsafeBytes { raw in
    refused { _ = try LaunchInfo(bytes: raw) }
  }
}

