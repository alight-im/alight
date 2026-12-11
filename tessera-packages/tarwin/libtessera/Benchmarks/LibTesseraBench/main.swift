import LibTesseraNative
import LibTesseraServiceTransport
import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinIPC
import TarwinIPCServices
import TarwinTime
import TarwinTrace

// Measures the user-side cost of each kind of LibTessera operation: what an
// application pays before and after the trap itself. The gate answers at
// once, so the numbers are LibTessera's own work. Run:
//   swift run -c release libtessera-bench

func makeBenchmarkLifecycleEvent() -> [UInt8] {
  var storage = [UInt8](repeating: 0, count: 128)
  guard let length = try? storage.withUnsafeMutableBytes({ raw in
    try SystemProtocol.encodeLifecycleEvent(
      sequence: 1, state: .foreground, deadline: nil, needsAck: false, into: raw)
  }) else { return [] }
  return Array(storage[..<length])
}

let benchmarkLifecycleEvent = makeBenchmarkLifecycleEvent()
precondition(!benchmarkLifecycleEvent.isEmpty)

/// Answers every call with success and counts the words it was handed.
struct CountingGate: NativeGate {
  let isa = CallISA.aarch64
  var sum: UInt64 = 0
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    sum &+= number &+ registers[0]
    if number == TarwinCall.channelRead,
      let out = UnsafeMutableRawPointer(bitPattern: UInt(registers[1])),
      registers[2] >= UInt64(benchmarkLifecycleEvent.count)
    {
      benchmarkLifecycleEvent.withUnsafeBytes { source in
        UnsafeMutableRawBufferPointer(start: out, count: source.count).copyMemory(from: source)
      }
      return CallResult(first: UInt64(benchmarkLifecycleEvent.count), second: 0)
    }
    if number == TarwinCall.deviceRootSnapshotNode || number == TarwinCall.deviceRootChangeEvent {
      let event = number == TarwinCall.deviceRootChangeEvent
      let count = event ? 66 : 64
      if let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(registers[3])) {
        for index in 0..<count { words[index] = 0 }
        let base = event ? 2 : 0
        if event { words[0] = 3 }
        words[base] = 1
        words[base + 3] = 2
        words[base + 11] = 16
        for aperture in 0..<16 {
          let at = base + 16 + aperture * 3
          words[at] = UInt64(aperture)
          words[at + 1] = 4096
        }
      }
    }
    if number == TarwinCall.performanceSessionCreate {
      return CallResult(
        first: 1,
        second: registers[0] & PerformanceSessionCreateFlags.sampleRing != 0 ? 2 : 0)
    }
    if number == TarwinCall.launchNext, let out = UnsafeMutableRawPointer(bitPattern: UInt(registers[1])) {
      out.initializeMemory(as: UInt8.self, repeating: 0, count: 144)
      out.storeBytes(of: UInt64(1), toByteOffset: 0, as: UInt64.self)
      out.storeBytes(of: UInt64(1) << 32, toByteOffset: 24, as: UInt64.self)
      out.storeBytes(of: UInt64(StartupTag.executable.rawValue), toByteOffset: 128, as: UInt64.self)
      out.storeBytes(of: UInt64(3), toByteOffset: 136, as: UInt64.self)
      return CallResult(first: 144)
    }
    if number == TarwinCall.objectInfo,
      let out = UnsafeMutableRawPointer(bitPattern: UInt(registers[3]))
    {
      let topic = UInt32(truncatingIfNeeded: registers[1])
      let count: Int
      switch topic {
      case ObjectType.process.rawValue: count = ProcessInfo.byteCount
      case ObjectType.thread.rawValue: count = ThreadInfo.byteCount
      case ObjectType.job.rawValue: count = JobInfo.byteCount
      case ObjectType.wakeLock.rawValue: count = WakeLockInfo.byteCount
      case ObjectType.stream.rawValue: count = StreamInfo.byteCount
      case ObjectType.memory.rawValue: count = MemoryInfo.byteCount
      case ObjectType.endpoint.rawValue: count = EndpointInfo.byteCount
      case ObjectType.node.rawValue: count = NodeInfo.byteCount
      case ObjectType.file.rawValue: count = FileInfo.byteCount
      default: count = 0
      }
      if count != 0, registers[4] >= UInt64(count) {
        out.initializeMemory(as: UInt8.self, repeating: 0, count: count)
        // A nonzero owning or parent identity in every record keeps the
        // decode of the same fixed wire shape measurable without depending
        // on any enumeration's value.
        out.storeBytes(of: UInt64(1).littleEndian, toByteOffset: 8, as: UInt64.self)
        if topic == ObjectType.memory.rawValue {
          // A committed byte cannot exceed a zero-sized object in the strict
          // version-1 record; give the benchmark object one page.
          out.storeBytes(of: UInt64(4096).littleEndian, toByteOffset: 0, as: UInt64.self)
        }
        if count == FileInfo.byteCount {
          out.storeBytes(of: OpenMode.read.rawValue.littleEndian, toByteOffset: 28, as: UInt32.self)
        }
        return CallResult(first: UInt64(count))
      }
    }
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

/// Writes section-10.3 values without a channel-message header or its 64 KiB
/// message limit; Grant.list and Device.list output is a plain vector in the
/// caller's result buffer.
struct BenchWireWriter {
  private(set) var bytes: [UInt8] = []

  mutating func align(_ alignment: Int = 8) {
    while bytes.count % alignment != 0 { bytes.append(0) }
  }

  mutating func put(_ value: UInt64) {
    align()
    for shift in stride(from: 0, through: 56, by: 8) {
      bytes.append(UInt8((value >> UInt64(shift)) & 0xff))
    }
  }

  mutating func put(_ value: UInt32) {
    align(4)
    for shift in stride(from: 0, through: 24, by: 8) {
      bytes.append(UInt8((value >> UInt32(shift)) & 0xff))
    }
  }

  mutating func field(_ value: [UInt8]) {
    put(UInt64(value.count))
    bytes.append(contentsOf: value)
    align()
  }
}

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

// A call that exchanges a fixed record keeps it in its own stack frame.
measure("record call (Handle.info)", iterations: iterations) { i in
  _ = try? tessera.handleInfo(Handle(raw: UInt64(i) | 1))
}

// Memory.map's user-side cost is its impossible-shape validation plus the
// same six-word marshal; the object type and backing decisions remain in
// the kernel and therefore cost nothing here.
measure("Memory.map marshal", iterations: iterations) { i in
  _ = try? tessera.memoryMap(
    Handle(raw: UInt64(i) | 1), offset: 0, length: 4096, protection: .read,
    hint: 1 << 43)
}

// Namespace and file submission validation is one mask test on the way to
// the same fixed-width marshal path.
do {
  let component = [UInt8](arrayLiteral: 0x78)
  component.withUnsafeBytes { name in
    measure("namespace Node.create marshal", iterations: iterations) { _ in
      try? tessera.nodeCreate(
        directory: Handle(raw: 0x20), name: name, kind: .file, rights: .same,
        port: Handle(raw: 9), key: 1)
    }
  }
  measure("file File.open marshal", iterations: iterations) { _ in
    try? tessera.fileOpen(
      Handle(raw: 0x20), mode: [.read, .noCache], port: Handle(raw: 9), key: 1)
  }
  measure("file File.allocate marshal", iterations: iterations) { _ in
    try? tessera.fileAllocate(
      Handle(raw: 0x21), offset: 0, length: 4096, options: .zeroRange,
      port: Handle(raw: 9), key: 1)
  }
}

// Typed task records are fixed object-info decodes: the 96-byte process
// record is the largest of the three and the two 48-byte records isolate
// the common path.
do {
  let object = Handle(raw: 0x2f)
  var decoded: UInt64 = 0
  measure("Object.info typed Process record", iterations: iterations) { _ in
    decoded &+= (try? tessera.processInfo(object).processId) ?? 0
  }
  measure("Object.info typed Thread record", iterations: iterations) { _ in
    decoded &+= (try? tessera.threadInfo(object).threadId) ?? 0
  }
  measure("Object.info typed Job record", iterations: iterations) { _ in
    decoded &+= (try? tessera.jobInfo(object).jobId) ?? 0
  }
  measure("Object.info typed WakeLock record", iterations: iterations) { _ in
    decoded &+= (try? tessera.wakeLockInfo(object).processId) ?? 0
  }
  measure("Object.info typed Stream record", iterations: iterations) { _ in
    decoded &+= (try? tessera.streamInfo(object).latency) ?? 0
  }
  measure("Object.info typed Memory record", iterations: iterations) { _ in
    decoded &+= (try? tessera.memoryInfo(object).committed) ?? 0
  }
  measure("Object.info typed Endpoint record", iterations: iterations) { _ in
    decoded &+= UInt64((try? tessera.endpointInfo(object).state) ?? 0)
  }
  measure("Object.info typed Node record", iterations: iterations) { _ in
    decoded &+= (try? tessera.nodeObjectInfo(object).nodeId) ?? 0
  }
  measure("Object.info typed File record", iterations: iterations) { _ in
    decoded &+= (try? tessera.fileObjectInfo(object).nodeId) ?? 0
  }
  precondition(decoded != 0)
}

// A DeviceRoot record is the largest fixed record this library decodes:
// sixteen apertures, with no input of variable size.
do {
  let root = Handle(raw: 0x31)
  var decoded = 0
  measure("DeviceRoot.change summary", iterations: iterations) { _ in
    decoded &+= (try? tessera.deviceRootChange(root).count) ?? 0
  }
  measure("DeviceRoot.snapshotNode, 16 apertures", iterations: 500_000) { i in
    decoded &+= (try? tessera.deviceRootSnapshotNode(root, revision: 1, index: i).mmio.count) ?? 0
  }
  measure("DeviceRoot.changeEvent, 16 apertures", iterations: 500_000) { i in
    if case .addition(let node)? = try? tessera.deviceRootChangeEvent(root, revision: 1, index: i)
    {
      decoded &+= node.mmio.count
    }
  }
  precondition(decoded != 0)
}

// Process.launch marshals its options and every initial handle: linear in
// the handles passed, up to the most a launch may carry.
for count in [0, 16, LaunchOptions.maximumInitialHandles] {
  let entries = (0..<count).map {
    StartupEntry(tag: .stdOut, rights: 0xC, handle: Handle(raw: UInt64($0) | 1))
  }
  measure("process launch, \(count) initial handles", iterations: 500_000) { _ in
    entries.withUnsafeBufferPointer {
      try? tessera.processLaunch(
        executable: Handle(raw: 3), initialHandles: $0, port: Handle(raw: 9), key: 1)
    }
  }
}

// Creating a launch-info Memory is linear in the argument vector, bounded by
// the contract's 512 arguments. Empty arguments isolate the record writes.
for count in [0, 64, LaunchInfo.maximumArguments] {
  let empty = UnsafeRawBufferPointer(start: nil, count: 0)
  let list = [UnsafeRawBufferPointer](repeating: empty, count: count)
  measure("launch info create, \(count) arguments", iterations: count == 0 ? 100_000 : 2_000) {
    _ in
    list.withUnsafeBufferPointer {
      _ = try? tessera.launchInfoCreate(reason: .helper, arguments: $0)
    }
  }
}
do {
  let empty = UnsafeRawBufferPointer(start: nil, count: 0)
  let list = [UnsafeRawBufferPointer](repeating: empty, count: 64)
  let url = Array("tessera://documents/example".utf8)
  url.withUnsafeBytes { address in
    measure("launch info create URL, 64 arguments", iterations: 2_000) { _ in
      list.withUnsafeBufferPointer {
        _ = try? tessera.launchInfoCreateURL(address: address, arguments: $0)
      }
    }
  }
}


// Reading the launch record back is zero-copy but strict: it bounds the
// vector and validates every String byte before lending it to the process.
for count in [0, 64, LaunchInfo.maximumArguments] {
  var writer = BenchWireWriter()
  writer.put(LaunchInfo.Reason.url.rawValue)
  writer.put(UInt64(count))
  let argument = Array("argument".utf8)
  for _ in 0..<count { writer.field(argument) }
  writer.put(UInt64(1))
  writer.field(Array("tessera://documents/example".utf8))
  writer.put(UInt64(0))
  writer.field(Array("fr-CH".utf8))
  writer.put(UInt64(0))
  let body = writer.bytes
  var decoded = 0
  measure(
    "launch info decode, \(count) arguments", iterations: count == 0 ? 500_000 : 20_000
  ) { _ in
    body.withUnsafeBytes { raw in
      if let info = try? LaunchInfo(bytes: raw) {
        decoded &+= Int(info.reason)
        info.forEachArgument { decoded &+= $0.count }
      }
    }
  }
  precondition(decoded != 0)
}

// Building a startup table is bounded one-time process work. The worst
// version-1 shape is 64 distinct entries: direct-map insertion plus proof
// that no tag shadows another. Measure that maximum rather than a convenient
// small table.
do {
  var startupBytes = [UInt8](repeating: 0, count: StartupMessage.maximumByteCount)
  startupBytes.withUnsafeMutableBytes { raw in
    Wire.put(StartupMessage.magic, raw, 0)
    Wire.put(StartupMessage.version, raw, 4)
    Wire.put(UInt32(64), raw, 8)
    Wire.put(UInt32(1), raw, 12)
    for index in 0..<64 {
      let at = StartupMessage.headerByteCount + index * 8
      Wire.put(UInt32(32 + index), raw, at)
      Wire.put(UInt32(index), raw, at + 4)
    }
  }
  let startupHandles = (0..<64).map { Handle(raw: UInt64($0 + 1)) }
  var consumed = 0
  measure("startup table construction, 64 entries", iterations: 100_000) { _ in
    startupBytes.withUnsafeBytes { raw in
      startupHandles.withUnsafeBufferPointer { handles in
        if let message = try? StartupMessage(bytes: raw, handles: handles),
          let table = try? StartupTable(message: message)
        {
          consumed &+= (table.system == nil ? 1 : 2)
        }
      }
    }
  }
  precondition(consumed != 0)
}

// The Launcher's Process.create marshals a fixed 64-byte record: constant
// work, whatever the process is made from.
do {
  var options = ProcessCreateOptions(executable: Handle(raw: 3), bootstrap: Handle(raw: 5))
  options.entitlements = 0b101
  options.flags = .mainProcess
  measure("process create (64-byte options)", iterations: iterations) { i in
    options.appId = UInt64(i)
    _ = try? tessera.processCreate(launch: Handle(raw: 7), job: Handle(raw: 9), options: options)
  }
  measure("process start", iterations: iterations) { i in
    try? tessera.processStart(Handle(raw: UInt64(i) | 1))
  }
}

// The Launcher's service half: `next` marshals three words and decodes the
// request without copying it; `complete` is the five-word answer.
do {
  let out = UnsafeMutableRawBufferPointer.allocate(
    byteCount: LaunchRequest.maximumByteCount, alignment: 8)
  var decoded = 0
  measure("launch next and decode one entry", iterations: 500_000) { _ in
    if let request = try? tessera.launchNext(Handle(raw: 7), into: out) {
      request.forEachEntry { decoded &+= Int($0.handle.raw) }
    }
  }
  measure("launch complete", iterations: iterations) { i in
    _ = try? tessera.launchComplete(
      Handle(raw: 7), id: UInt64(i) | 1, process: Handle(raw: 3), channel: Handle(raw: 5))
  }
  precondition(decoded != 0)
  out.deallocate()
}

// The time service's clock calls are register calls of three and four
// words: constant work, however often the clock is corrected.
do {
  let clock = Handle(raw: 11)
  measure("clock step (Clock.step)", iterations: iterations) { i in
    try? tessera.clockStep(clock, utc: UInt64(i), errorBound: 250, source: .trusted)
  }
  measure("clock slew (Clock.slew)", iterations: iterations) { i in
    try? tessera.clockSlew(clock, by: Int64(i) - 1_000, errorBound: 250, source: .trusted)
  }
  measure("clock leap (Clock.leap)", iterations: iterations) { i in
    try? tessera.clockLeap(clock, .insertion, startingAtBoot: UInt64(i))
  }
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

// Device.list answers a variable-length vector whose records must be walked
// in order. The measured walk validates and decodes each record once; its
// cost stays linear in the records the answer actually carries.
for count in [16, 1024] {
  let sensorName = Array("motion-sensor".utf8)
  let vendor = Array("Tessera".utf8)
  let capabilities = [UInt8](repeating: 3, count: 6)
  var writer = BenchWireWriter()
  writer.put(UInt64(count))
  for index in 0..<count {
    writer.put(UInt64(index + 1))
    writer.put(DeviceClass.sensor.rawValue)
    writer.put(SensorKind.accelerometer.rawValue)
    writer.field(sensorName)
    writer.field(vendor)
    writer.field(capabilities)
    writer.put(UInt32(1))
    writer.align()
  }
  let vector = writer.bytes
  var decodedDevices: UInt64 = 0
  measure(
    "DeviceInfo vector parse, \(count) records",
    iterations: count == 16 ? 200_000 : 2_000
  ) { _ in
    vector.withUnsafeBytes { raw in
      guard var list = try? DeviceInfoList(wire: raw) else { return }
      while let info = try? list.next() {
        decodedDevices &+= info.deviceId &+ UInt64(info.capabilities.count)
      }
    }
  }
  precondition(decodedDevices != 0)
}

// Grant.list likewise answers variable-length records. The walk validates
// each record once and stays linear in the records actually carried.
for count in [16, 1024] {
  let scope = Array("Documents/project".utf8)
  var writer = BenchWireWriter()
  writer.put(UInt64(count))
  for index in 0..<count {
    writer.put(UInt64(index + 1))
    writer.put(UInt64(0xA000 + UInt64(index)))
    writer.put(UInt64(index + 10_000))
    writer.field(scope)
    writer.put(NodeKind.file.rawValue)
    writer.put(Rights.read.rawValue | Rights.write.rawValue)
    writer.put(GrantLifetime.session.rawValue)
    writer.put(UInt64(1_000_000 + index))
    writer.put(UInt64(1))
    writer.put(UInt64(2_000_000 + index))
    writer.put(GrantState.active.rawValue)
    writer.put(UInt64(44))
    writer.put(UInt64(0xA0D1_7 + UInt64(index)))
    writer.align()
  }
  let vector = writer.bytes
  var decodedGrants: UInt64 = 0
  measure(
    "GrantRecord vector parse, \(count) records",
    iterations: count == 16 ? 200_000 : 2_000
  ) { _ in
    vector.withUnsafeBytes { raw in
      guard var list = try? GrantRecordList(wire: raw) else { return }
      while let record = try? list.next() {
        decodedGrants &+= record.requestId &+ record.auditRef
      }
    }
  }
  precondition(decodedGrants != 0)
}

// Attaching the System channel is a fixed empty request and empty reply.
var attachRequest = [UInt8](repeating: 0, count: 64)
var attachResponse = [UInt8](repeating: 0, count: 64)
let attachResponseLength = attachResponse.withUnsafeMutableBytes { raw -> Int in
  var encoder = MessageEncoder(
    bytes: raw,
    header: MessageHeader(
      transactionId: 11, ordinal: SystemProtocol.attach, flags: [.response],
      version: SystemProtocol.version))
  return (try? encoder.finish()) ?? 0
}
precondition(attachResponseLength == MessageHeader.byteCount)
var attachRoundTrips = 0
measure("System attach encode and reply", iterations: iterations) { _ in
  let written = attachRequest.withUnsafeMutableBytes {
    (try? SystemProtocol.encodeAttach(into: $0)) ?? 0
  }
  guard written == MessageHeader.byteCount else { return }
  try? attachResponse.withUnsafeBytes { raw in
    try SystemProtocol.attachReply(
      bytes: UnsafeRawBufferPointer(rebasing: raw[..<attachResponseLength]), transactionId: 11)
  }
  attachRoundTrips &+= 1
}
precondition(attachRoundTrips != 0)

// Canonical System event production is fixed-size caller storage work: no
// allocation and no cost that grows with the number of subscribers.
var systemEventStorage = [UInt8](repeating: 0, count: 128)
var encodedSystemEvents = 0
measure("System lifecycle event encode and decode", iterations: iterations) { i in
  let written = systemEventStorage.withUnsafeMutableBytes {
    (try? SystemProtocol.encodeLifecycleEvent(
      sequence: UInt64(i), state: .foreground, deadline: nil, needsAck: false, into: $0)) ?? 0
  }
  guard written != 0 else { return }
  let decoded = try? systemEventStorage.withUnsafeBytes { raw in
    try SystemEvent(
      bytes: UnsafeRawBufferPointer(rebasing: raw[..<written]),
      handles: UnsafeBufferPointer(start: nil, count: 0))
  }
  if case .lifecycle? = decoded { encodedSystemEvents &+= 1 }
}
precondition(encodedSystemEvents != 0)

// The runtime event composition pays one channel read plus strict validation
// of the exact bytes and handles received; ownership does not allocate.
var systemEventMessage = [UInt8](repeating: 0, count: 128)
var systemEventHandles = [Handle](repeating: .invalid, count: 1)
var systemReadEvents = 0
measure("System event channel read composition", iterations: iterations) { _ in
  let delivery = try? systemEventMessage.withUnsafeMutableBytes { raw in
    try systemEventHandles.withUnsafeMutableBufferPointer { handles in
      try tessera.systemReadEvent(Handle(raw: 9), bytes: raw, handles: handles)
    }
  }
  if case .lifecycle? = delivery?.event { systemReadEvents &+= 1 }
}
precondition(systemReadEvents != 0)

// A network event copies exactly its opaque summary: the producer's cost is
// linear in the body and otherwise independent of subscriber count.
for size in [64, 4096] {
  let summary = [UInt8](repeating: 0x5A, count: size)
  var networkEventStorage = [UInt8](repeating: 0, count: size + 64)
  var encodedNetworkEvents = 0
  measure(
    "System network event encode, \(size)-byte summary",
    iterations: size == 64 ? iterations : max(1, iterations / 16)
  ) { _ in
    let written = summary.withUnsafeBytes { summaryBytes in
      networkEventStorage.withUnsafeMutableBytes {
        (try? SystemProtocol.encodeNetworkChangedEvent(summary: summaryBytes, into: $0)) ?? 0
      }
    }
    if written == size + MessageHeader.byteCount { encodedNetworkEvents &+= 1 }
  }
  precondition(encodedNetworkEvents != 0)
}

// System service discovery is a wire-format vector of String fields. Its
// strict text validation stays linear in the bytes the reply actually carries.
for count in [16, 1024] {
  var reply = [UInt8](repeating: 0, count: count * 64 + 128)
  let length = reply.withUnsafeMutableBytes { raw -> Int in
    var e = MessageEncoder(
      bytes: raw,
      header: MessageHeader(
        transactionId: 7, ordinal: SystemProtocol.listServices, flags: [.response],
        version: SystemProtocol.version))
    e.beginVector(count: count)
    for index in 0..<count {
      let name = Array("tessera.service.\(index + 1_000_000)".utf8)
      name.withUnsafeBytes { e.put(bytes: $0) }
      if index % 4 == 0 {
        e.putPresence(true)
        let entitlement = Array("tessera.service.use".utf8)
        entitlement.withUnsafeBytes { e.put(bytes: $0) }
      } else {
        e.putPresence(false)
      }
    }
    return (try? e.finish()) ?? 0
  }
  precondition(length > MessageHeader.byteCount)
  var decodedServices = 0
  measure(
    "System service list decode, \(count)", iterations: count == 16 ? 100_000 : 1_000
  ) { _ in
    try? reply.withUnsafeBytes { raw in
      try SystemProtocol.listServicesReply(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<length]), transactionId: 7
      ) { name, entitlement in
        decodedServices &+= name.count + (entitlement?.count ?? 0)
      }
    }
  }
  precondition(decodedServices != 0)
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
      var parsed = 0
      measure(
        "entitlement page parse, \(count)", iterations: count == 16 ? 200_000 : 2_000
      ) { _ in
        if let again = try? EntitlementSet(bytes: body, offsets: offsets) {
          parsed &+= again.count
        }
      }
      precondition(parsed != 0)
      var found = 0
      measure("entitlement lookup among \(count)", iterations: 1_000_000) { i in
        names[i % count].withUnsafeBytes { if set.contains($0) { found += 1 } }
      }
      precondition(found == 1_000_000)
    }
  }
}

// A replacement entitlement page is object-info discovery, one Memory read
// and the same strict sorted-table parse. The kernel side is immediate here,
// so the measurement isolates LibTessera's fixed composition cost.
var replacementNames: [[UInt8]] = (0..<64).map { Array("tessera.replacement.\($0 + 100)".utf8) }
replacementNames.sort { $0.lexicographicallyPrecedes($1) }
var encodedReplacement = [UInt8](repeating: 0, count: 4096)
let replacementBodyLength = encodedReplacement.withUnsafeMutableBytes { raw -> Int in
  var encoder = MessageEncoder(bytes: raw, header: MessageHeader(ordinal: 0, version: 0))
  encoder.beginVector(count: replacementNames.count)
  for name in replacementNames {
    name.withUnsafeBytes { encoder.put(bytes: $0) }
    encoder.putPresence(false)
  }
  return ((try? encoder.finish()) ?? MessageHeader.byteCount) - MessageHeader.byteCount
}
precondition(replacementBodyLength != 0)
var replacementMemoryBytes = [UInt8](repeating: 0, count: 4096)
for index in 0..<replacementBodyLength {
  replacementMemoryBytes[index] = encodedReplacement[MessageHeader.byteCount + index]
}
var replacementOffsets = [UInt32](repeating: 0, count: replacementNames.count)
var replacementReads = 0
measure("entitlement replacement Memory read", iterations: 20_000) { _ in
  let set = try? replacementMemoryBytes.withUnsafeMutableBytes { raw in
    try replacementOffsets.withUnsafeMutableBufferPointer { offsets in
      try tessera.entitlementSet(memory: Handle(raw: 0xE171), bytes: raw, offsets: offsets)
    }
  }
  if set?.count == replacementNames.count { replacementReads &+= 1 }
}
precondition(replacementReads != 0)

let word = UnsafeMutablePointer<Atomic<UInt32>>.allocate(capacity: 1)
word.initialize(to: Atomic(0))
measure("owner lock + unlock, uncontended", iterations: iterations) { _ in
  try? OwnerLock.lock(word, thread: 7, kernel: &tessera)
  try? OwnerLock.unlock(word, thread: 7, kernel: &tessera)
}
word.deallocate()

let baseline = PowerInfoPublication(
  batteryPercent: 84, batteryState: .charging, externalPower: .mains,
  lowPowerMode: true, timeToEmpty: 7_200, timeToFull: 0,
  powerDrawMilliwatts: 5_100, gpuThrottlePercent: 0)
measure("power service baseline publication call", iterations: iterations) { _ in
  try? tessera.powerPublishInfo(Handle(raw: 0x51), baseline)
}

let powerPage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
powerPage.initializeMemory(as: UInt8.self, repeating: 0)
powerPage.storeBytes(of: UInt32(50).littleEndian, toByteOffset: 0, as: UInt32.self)
powerPage.storeBytes(of: UInt64(2).littleEndian, toByteOffset: 64, as: UInt64.self)
if let reader = PowerPage(page: UnsafeRawBufferPointer(powerPage)) {
  var percent: UInt64 = 0
  measure("power read from the shared page", iterations: iterations) { _ in
    percent &+= UInt64((try? tessera.powerRead(page: reader))?.batteryPercent ?? 0)
  }
}
powerPage.deallocate()

// System.info is fixed-record copying from a read-only page: constant work
// and no kernel entry, independent of the topic.
do {
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
  page.initializeMemory(as: UInt8.self, repeating: 0)
  if let information = SystemInfoPage(page: UnsafeRawBufferPointer(page)) {
    var sum: UInt64 = 0
    measure("System.info Machine from the shared page", iterations: iterations) { _ in
      sum &+= (try? tessera.machineInfo(page: information))?.memoryTotal ?? 0
    }
  }
  page.deallocate()
}

// The machine's counter, and a clock read through the time page with it:
// constant, with no kernel entry.
do {
  let counter = ArchitecturalCounter()
  var sum: UInt64 = 0
  measure("architectural counter read", iterations: iterations) { _ in
    sum &+= counter.ticks()
  }
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
  if let writer = TimePageWriter(freshPage: page),
    let clocks = SystemClocks(frequency: 1_000_000_000, counter: counter.ticks()),
    writer.publish(clocks), let time = TimePage(page: UnsafeRawBufferPointer(page))
  {
    measure("Time.read from the time page", iterations: iterations) { _ in
      sum &+= (try? tessera.timeRead(.monotonic, page: time)) ?? 0
    }
  }
  page.deallocate()
}

// A draw's check of the generation page, and a whole 32-byte draw from a
// seeded per-thread generator: neither depends on how many draws came before.
do {
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
  page.initializeMemory(as: UInt8.self, repeating: 0)
  let words = page.baseAddress!.bindMemory(
    to: Atomic<UInt64>.self, capacity: GenerationPageLayout.wordCount)
  words[GenerationPageLayout.header].store(GenerationPageLayout.version, ordering: .relaxed)
  // CountingGate answers a seed request with generation (1, 0).
  words[GenerationPageLayout.low].store(1, ordering: .relaxed)
  words[GenerationPageLayout.sequence].store(2, ordering: .sequentiallyConsistent)
  if let generation = GenerationPage(page: UnsafeRawBufferPointer(page)) {
    var sum: UInt64 = 0
    measure("generation page read", iterations: iterations) { _ in
      sum &+= generation.current()?.wireWords.low ?? 0
    }
    var generator = ThreadRandom()
    var out = [UInt8](repeating: 0, count: 32)
    var failures = 0
    measure("random draw, 32 bytes (per-thread generator)", iterations: iterations) { _ in
      out.withUnsafeMutableBytes {
        do {
          try generator.randomFill($0, kernel: &tessera, epoch: generation)
        } catch { failures += 1 }
      }
    }
    if failures != 0 { print("  \(failures) draws failed") }
  }
  page.deallocate()
}

// Exception-offer decoding is zero-copy validation. It checks the scalars,
// bounds the two counts and lends the vectors; it never scans or copies
// register or backtrace words, so the largest legal channel message costs no
// more than a small offer.
for vectorWords in [32, 8_181] {
  let registerWords = vectorWords / 2
  let backtraceWords = vectorWords - registerWords
  let byteCount = 88 + vectorWords * 8
  var offerBytes = [UInt8](repeating: 0, count: byteCount)
  offerBytes.withUnsafeMutableBytes { raw in
    Wire.put(UInt64(0x4455_6677), raw, 0)
    Wire.put(ExceptionReport.ordinal, raw, 8)
    Wire.put(MessageFlags.event.rawValue, raw, 16)
    Wire.put(ExceptionReport.interfaceVersion, raw, 20)
    Wire.put(UInt32(2), raw, 24)
    Wire.put(UInt32(4), raw, 28)
    Wire.put(UInt64(0x1111), raw, 40)
    Wire.put(UInt64(0x2222), raw, 48)
    Wire.put(UInt64(0x3333_4444), raw, 56)
    Wire.put(UInt64(registerWords), raw, 72)
    let backtraceCountOffset = 80 + registerWords * 8
    Wire.put(UInt64(backtraceWords), raw, backtraceCountOffset)
  }
  var decodedOffers = 0
  measure("exception offer decode, \(vectorWords) vector words", iterations: iterations) { _ in
    decodedOffers &+= offerBytes.withUnsafeBytes { raw in
      ExceptionReport(wire: raw, handles: UnsafeBufferPointer(start: nil, count: 0)) == nil ? 0 : 1
    }
  }
  precondition(decodedOffers == iterations)
}

// Interpreting an exact aarch64 register snapshot is constant-time borrowing:
// it checks the vector width and decodes only the register the consumer asks
// for. The vector bytes stay in the report.
var aarch64OfferBytes = [UInt8](repeating: 0, count: 88 + 34 * 8)
aarch64OfferBytes.withUnsafeMutableBytes { raw in
  Wire.put(ExceptionReport.ordinal, raw, 8)
  Wire.put(MessageFlags.event.rawValue, raw, 16)
  Wire.put(ExceptionReport.interfaceVersion, raw, 20)
  Wire.put(UInt64(1), raw, 24)
  Wire.put(UInt64(0x77), raw, 32)
  Wire.put(UInt64(0x1111), raw, 40)
  Wire.put(UInt64(0x2222), raw, 48)
  Wire.put(UInt64(0x3333_4444), raw, 56)
  Wire.put(UInt64(34), raw, 72)
  Wire.put(UInt64(1), raw, 80)
  Wire.put(UInt64(0), raw, 80 + 34 * 8)
}
let aarch64Offer = aarch64OfferBytes.withUnsafeBytes { raw in
  ExceptionReport(wire: raw, handles: UnsafeBufferPointer(start: nil, count: 0))
}
precondition(aarch64Offer?.registers.aarch64 != nil)
var interpretedRegisters: UInt64 = 0
measure("aarch64 exception register view", iterations: iterations) { iteration in
  if let snapshot = aarch64Offer?.registers.aarch64 {
    interpretedRegisters &+= snapshot.x(iteration % 31) ?? 0
  }
}
precondition(interpretedRegisters != 0)

// Crash-report decoding is zero-copy validation. It bounds counts and then
// lends the vectors; it never scans or copies their words, so the largest
// legal channel message costs no more than a small report.
for vectorWords in [32, 8_184] {
  let registerWords = vectorWords / 2
  let backtraceWords = vectorWords - registerWords
  let byteCount = 64 + vectorWords * 8
  var reportBytes = [UInt8](repeating: 0, count: byteCount)
  reportBytes.withUnsafeMutableBytes { raw in
    Wire.put(CrashReport.ordinal, raw, 8)
    Wire.put(MessageFlags.event.rawValue, raw, 16)
    Wire.put(CrashReport.interfaceVersion, raw, 20)
    Wire.put(UInt64(0x1111), raw, 24)
    Wire.put(UInt32(2), raw, 32)
    Wire.put(UInt64(0x3333_4444), raw, 40)
    Wire.put(UInt64(registerWords * 8), raw, 48)
    let backtraceCountOffset = 56 + registerWords * 8
    Wire.put(UInt64(backtraceWords), raw, backtraceCountOffset)
  }
  var decodedReports = 0
  measure("crash report decode, \(vectorWords) vector words", iterations: iterations) { _ in
    decodedReports &+= reportBytes.withUnsafeBytes { raw in
      CrashReport(wire: raw, handles: UnsafeBufferPointer(start: nil, count: 0)) == nil ? 0 : 1
    }
  }
  precondition(decodedReports == iterations)
}

// The synchronous-call server side: one receive and one reply per call
// served, whatever the number of clients.
var requestBuffer = [UInt8](repeating: 0, count: 4096)
var requestHandles = [Handle](repeating: .invalid, count: 8)
measure("service receive (4 KiB buffer, 8 handles)", iterations: iterations) { _ in
  requestBuffer.withUnsafeMutableBytes { request in
    requestHandles.withUnsafeMutableBufferPointer {
      _ = try? tessera.serviceReceive(Handle(raw: 5), request: request, handles: $0)
    }
  }
}
var responseBuffer = [UInt8](repeating: 0, count: 280)
responseBuffer.withUnsafeMutableBytes {
  MessageHeader(transactionId: 77, ordinal: 9, flags: .response, version: 1).encode(into: $0)
}
measure("service reply (header check + call)", iterations: iterations) { _ in
  responseBuffer.withUnsafeBytes {
    try? tessera.serviceReply(Handle(raw: 5), transaction: 77, response: $0)
  }
}
// A server loop's steady state: the reply and the next receive are one call.
var loopBuffer = [UInt8](repeating: 0, count: 4096)
loopBuffer.withUnsafeMutableBytes {
  MessageHeader(transactionId: 77, ordinal: 9, flags: .response, version: 1).encode(into: $0)
}
measure("service reply and receive (4 KiB buffer, 8 handles)", iterations: iterations) { _ in
  loopBuffer.withUnsafeMutableBytes { message in
    requestHandles.withUnsafeMutableBufferPointer {
      _ = try? tessera.serviceReplyAndReceive(
        Handle(raw: 5), transaction: 77, message: message, responseBytes: 280, handles: $0)
    }
  }
}

// The production service transport adapters add only fixed typed-handle
// conversion around those syscalls. The empty shape isolates the adapter;
// the full 64-handle shape measures the largest conversion a channel message
// can require. The gate answers at once, so no scheduler or wire work is in
// these figures. It reports a full received handle vector so the receiving
// direction pays its real copy-out shape rather than measuring only empty
// messages.
struct ServiceTransportBenchGate: NativeGate {
  let isa = CallISA.aarch64
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    // Answer with one header-only next request carrying as many handles as
    // the operation offered room for. That keeps every conversion successful
    // and makes the largest shape copy the full vector in both directions.
    if number == TarwinCall.serviceReceive {
      return CallResult(first: 1, second: 24 << 32 | registers[4])
    }
    if number == TarwinCall.serviceReply {
      let room = (registers[5] >> 32) & 0x7FFF_FFFF
      return CallResult(first: 1, second: 24 << 32 | room)
    }
    if number == TarwinCall.channelCall || number == TarwinCall.channelRead {
      // Produce the smallest possible message-shaped reply and as many
      // response handles as the caller offered room for. Client and event
      // adapters both pay their complete fixed conversion shape.
      let bytesAddress = number == TarwinCall.channelCall ? registers[5] : registers[1]
      let byteCapacity = number == TarwinCall.channelCall ? registers[6] : registers[2]
      let handleCapacity = number == TarwinCall.channelCall ? registers[8] : registers[4]
      if byteCapacity >= 24, let out = UnsafeMutableRawPointer(bitPattern: UInt(bytesAddress)) {
        out.initializeMemory(as: UInt8.self, repeating: 0, count: 24)
      }
      return CallResult(first: 24, second: handleCapacity)
    }
    return CallResult(first: 1)
  }
}
var serviceTransport = LibTesseraServiceChannel(
  tessera: LibTessera(gate: ServiceTransportBenchGate()), endpoint: Handle(raw: 5))
var transportWords = [UInt64](repeating: 0, count: 64)
for handleCount in [0, 64] {
  measure("service transport receive (\(handleCount)-handle capacity)", iterations: iterations) { _ in
    loopBuffer.withUnsafeMutableBytes { message in
      transportWords.withUnsafeMutableBufferPointer { words in
        let capacity = UnsafeMutableBufferPointer(
          start: words.baseAddress, count: handleCount)
        _ = serviceTransport.receive(into: message, handles: capacity)
      }
    }
  }
  measure("service transport reply+receive (\(handleCount) handles)", iterations: iterations) { _ in
    loopBuffer.withUnsafeMutableBytes { message in
      transportWords.withUnsafeMutableBufferPointer { words in
        let capacity = UnsafeMutableBufferPointer(
          start: words.baseAddress, count: handleCount)
        _ = serviceTransport.replyAndReceive(
          transaction: 77, message: message, responseBytes: 280,
          responseHandles: handleCount, handles: capacity)
      }
    }
  }
}
var clientTransport = LibTesseraClientChannel(
  tessera: LibTessera(gate: ServiceTransportBenchGate()), endpoint: Handle(raw: 5))
var eventReadTransport = LibTesseraEventReadChannel(
  tessera: LibTessera(gate: ServiceTransportBenchGate()), endpoint: Handle(raw: 5))
var clientResponse = [UInt8](repeating: 0, count: 4096)
var clientResponseWords = [UInt64](repeating: 0, count: 64)
for handleCount in [0, 64] {
  measure("client transport blocking call (\(handleCount)-handle capacity)", iterations: iterations) { _ in
    loopBuffer.withUnsafeMutableBytes { request in
      clientResponse.withUnsafeMutableBytes { response in
        transportWords.withUnsafeBufferPointer { requestWords in
          clientResponseWords.withUnsafeMutableBufferPointer { responseWords in
            _ = clientTransport.call(
              request: request,
              requestHandles: UnsafeBufferPointer(start: requestWords.baseAddress, count: handleCount),
              response: response,
              responseHandles: UnsafeMutableBufferPointer(
                start: responseWords.baseAddress, count: handleCount))
          }
        }
      }
    }
  }
  measure("event transport read (\(handleCount)-handle capacity)", iterations: iterations) { _ in
    loopBuffer.withUnsafeMutableBytes { message in
      clientResponseWords.withUnsafeMutableBufferPointer { words in
        _ = eventReadTransport.readEvent(
          into: message,
          handles: UnsafeMutableBufferPointer(start: words.baseAddress, count: handleCount))
      }
    }
  }
}
var eventTransport = LibTesseraEventChannel(
  tessera: LibTessera(gate: CountingGate()), endpoint: Handle(raw: 5))
for handleCount in [0, 64] {
  measure("event transport write (\(handleCount) handles)", iterations: iterations) { _ in
    loopBuffer.withUnsafeBytes { message in
      transportWords.withUnsafeBufferPointer { words in
        _ = eventTransport.writeEvent(
          message, handles: UnsafeBufferPointer(start: words.baseAddress, count: handleCount))
      }
    }
  }
}

/// Backs the Memory calls of a spawn with one real region, so the stack
/// area LibTessera initialises exists. Every thread reports terminated.
struct ArenaGate: NativeGate {
  let isa = CallISA.aarch64
  let arena: UInt64
  var controlBlock: UInt64 = 0
  var calls: UInt64 = 0
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    calls &+= 1
    switch number {
    case TarwinCall.memoryReserve: return CallResult(first: arena)
    case TarwinCall.memoryMap: return CallResult(first: registers[5])
    case TarwinCall.threadCreate:
      controlBlock = registers[4]
      return CallResult(first: 0x40)
    case TarwinCall.objectWait: return CallResult(first: UInt64(Signals.terminated.rawValue))
    default: return CallResult(first: 1)
    }
  }
}

// Thread-local storage layout and a whole spawn (reserve, map, TLS copy,
// control block, create, start) with the exit and reclaim of the thread
// before it. The cost follows the number of images and their initialised
// bytes, never the number of threads alive.
let arenaBytes = 8 << 20
let arena = UnsafeMutableRawPointer.allocate(byteCount: arenaBytes, alignment: 16384)
let tlsTemplate = [UInt8](repeating: 0xA5, count: 256)
tlsTemplate.withUnsafeBytes { template in
  for count in [1, 16, 256] {
    let images = [TLSImage](
      repeating: TLSImage(
        template: UInt64(UInt(bitPattern: template.baseAddress)), initializedBytes: 256,
        size: 512, alignment: 64), count: count)
    images.withUnsafeBufferPointer { images in
      var extent: UInt64 = 0
      measure("TLS layout of \(count) images", iterations: 200_000) { _ in
        extent &+= TLSLayout(side: .blocksBelow, images: images)?.below ?? 0
      }
      precondition(extent != 0)
      guard
        let runtime = ThreadRuntime(
          side: .blocksAbove, pageSize: 16384, defaultStackSize: 1 << 20, stackProtector: 1,
          images: images)
      else { return }
      var spawner = LibTessera(gate: ArenaGate(arena: UInt64(UInt(bitPattern: arena))))
      var options = ThreadOptions()
      options.detached = true
      var spawned = 0
      measure("thread spawn + exit + reclaim, \(count) images", iterations: 100_000) { _ in
        guard (try? spawner.threadSpawn(entry: 0x4000, argument: 0, options: options, runtime: runtime)) != nil
        else { return }
        spawned += 1
        let state = UnsafeRawPointer(bitPattern: UInt(spawner.gate.controlBlock))!
          .load(fromByteOffset: ThreadControlBlock.libraryStateOffset, as: UInt64.self)
        runtime.retire(UnsafeMutablePointer<ThreadRecord>(bitPattern: UInt(state))!)
      }
      precondition(spawned == 100_000)
    }
  }
}
arena.deallocate()


// A blocking Channel.call: stamp the transaction, twelve words, one entry.
var callRequest = [UInt8](repeating: 0, count: 64)
var callResponse = [UInt8](repeating: 0, count: 256)
let callIds = TransactionIds()
measure("blocking channel call (64-byte request)", iterations: iterations) { _ in
  callRequest.withUnsafeMutableBytes { request in
    callResponse.withUnsafeMutableBytes { response in
      _ = try? tessera.channelCall(
        Handle(raw: 5), request: request, response: response, deadline: Deadline.never,
        transactions: callIds)
    }
  }
}

// Port rings (section 10.5): an operation is one 64-byte record written to
// shared memory, no entry. The kernel's reader takes a batch whenever the
// ring fills, so the figure includes its share; it is the same for the
// smallest and the largest ring a port may have.
for entries: UInt32 in [64, 65_536] {
  let memory = UnsafeMutableRawBufferPointer.allocate(
    byteCount: 4096 + 2 * Int(entries) * 64, alignment: 4096)
  guard let mapping = RingMapping(initializing: memory, count: entries, stride: 64),
    var kernelReader = PortSubmissions(fresh: mapping.storage),
    var ring = SubmissionRing(fresh: mapping.storage)
  else {
    print("ring of \(entries) entries did not attach")
    continue
  }
  var taken: UInt64 = 0
  let buffers = [Buffer(address: 0x10000, length: 4096)]
  buffers.withUnsafeBufferPointer { buffers in
    measure("ring submission, fileReadAt (\(entries) entries)", iterations: iterations) { i in
      while true {
        do {
          try ring.fileReadAt(
            Handle(raw: 7), offset: UInt64(i) << 12, buffers: buffers, key: UInt64(i))
          return
        } catch {
          // Full: what Port.enter does with the ring.
          while kernelReader.drain(budget: 64, capture: { _ in true }).count == 64 { taken += 64 }
        }
      }
    }
    measure("ring submission, Timer.set (\(entries) entries)", iterations: iterations) { i in
      while true {
        do {
          try ring.timerSet(Handle(raw: 3), deadline: UInt64(i), key: UInt64(i))
          return
        } catch {
          while kernelReader.drain(budget: 64, capture: { _ in true }).count == 64 { taken += 64 }
        }
      }
    }
    // An endpoint operation with an address (section 21.2, NET-060): five
    // operands, the most a record holds without an argument block.
    var destination = NetAddress(ipv4: (127, 0, 0, 1), port: 9000)
    withUnsafePointer(to: &destination) { destination in
      measure("ring submission, Endpoint.sendTo (\(entries) entries)", iterations: iterations) {
        i in
        while true {
          do {
            try ring.endpointSendTo(
              Handle(raw: 9), buffers: buffers, address: destination, key: UInt64(i))
            return
          } catch {
            while kernelReader.drain(budget: 64, capture: { _ in true }).count == 64 { taken += 64 }
          }
        }
      }
    }
  }

  // The typed wide operations pay their canonical encoding cost in user
  // memory before the one-record write. Slots rotate only after the kernel
  // reader has consumed their submissions, so the benchmark does not mutate
  // bytes an unconsumed operation can still name; immutable input bytes may
  // be shared by every operation because they remain valid throughout.
  let slots = 64
  let launchSlotBytes = LaunchOptions.byteCount + LibTesseraNative.StartupEntry.byteCount
  let launchSlots = UnsafeMutableRawBufferPointer.allocate(byteCount: slots * launchSlotBytes, alignment: 8)
  let launchNameBytes = Array("worker".utf8)
  let launchName = UnsafeMutableRawBufferPointer.allocate(byteCount: launchNameBytes.count, alignment: 1)
  let startupEntries = UnsafeMutableBufferPointer<LibTesseraNative.StartupEntry>.allocate(capacity: 1)
  let tokenSlots = UnsafeMutableRawBufferPointer.allocate(byteCount: slots * InteractionToken.byteCount, alignment: 8)
  let authorizationTails = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: slots * 3)
  let capabilityBytes = Array("tessera.camera".utf8)
  let capability = UnsafeMutableRawBufferPointer.allocate(byteCount: capabilityBytes.count, alignment: 1)
  defer {
    launchSlots.deallocate()
    launchName.deallocate()
    startupEntries.deallocate()
    tokenSlots.deallocate()
    authorizationTails.deallocate()
    capability.deallocate()
  }
  launchNameBytes.withUnsafeBytes { launchName.copyMemory(from: $0) }
  startupEntries.initializeElement(
    at: 0, to: LibTesseraNative.StartupEntry(tag: .stdIn, rights: UInt32(Rights.read.rawValue), handle: Handle(raw: 61)))
  capabilityBytes.withUnsafeBytes { capability.copyMemory(from: $0) }
  var launchOptions = LaunchOptions()
  launchOptions.flags = .suspended
  let token = InteractionToken(id: GrantId(low: 11, high: 22), surfaceId: 33, issued: 44)
  measure("ring submission, Process.launch (\(entries) entries)", iterations: iterations) { i in
    let slot = i & (slots - 1)
    while true {
      do {
        let start = slot * launchSlotBytes
        let storage = UnsafeMutableRawBufferPointer(rebasing: launchSlots[start..<start + launchSlotBytes])
        try ring.processLaunch(
          executable: Handle(raw: 60), options: launchOptions,
          name: UnsafeRawBufferPointer(launchName),
          initialHandles: UnsafeBufferPointer(startupEntries), storage: storage, key: UInt64(i))
        if slot == slots - 1 {
          while kernelReader.drain(budget: 64, capture: { _ in true }).count != 0 {}
        }
        return
      } catch {
        while kernelReader.drain(budget: 64, capture: { _ in true }).count == 64 { taken += 64 }
      }
    }
  }
  measure("ring submission, Authorization.request (\(entries) entries)", iterations: iterations) {
    i in
    let slot = i & (slots - 1)
    while true {
      do {
        let tokenStart = slot * InteractionToken.byteCount
        let tokenStorage = UnsafeMutableRawBufferPointer(
          rebasing: tokenSlots[tokenStart..<tokenStart + InteractionToken.byteCount])
        let tailStart = slot * 3
        let tail = UnsafeMutableBufferPointer(rebasing: authorizationTails[tailStart..<tailStart + 3])
        try ring.authorizationRequest(
          presence: Handle(raw: 80), capability: UnsafeRawBufferPointer(capability),
          parameters: UnsafeRawBufferPointer(start: nil, count: 0), token: token,
          tokenStorage: tokenStorage, tail: tail, key: UInt64(i))
        if slot == slots - 1 {
          while kernelReader.drain(budget: 64, capture: { _ in true }).count != 0 {}
        }
        return
      } catch {
        while kernelReader.drain(budget: 64, capture: { _ in true }).count == 64 { taken += 64 }
      }
    }
  }
  precondition(taken > 0)
  memory.deallocate()
}

// A timed datagram (section 21.5, decision LT-024): the send checks the
// first buffer of each message it is about to hand over, so a batch costs
// one read per message and an untimed send costs what it did before.
do {
  var time = TransmitTime(monotonicNanoseconds: 1)
  withUnsafePointer(to: &time) { time in
    let destination = NetAddress(ipv4: (10, 0, 0, 7), port: 4433)
    let timed = [TransmitTime.buffer(time), Buffer(address: 0x10000, length: 1200)]
    timed.withUnsafeBufferPointer { list in
      measure("datagram send, untimed", iterations: iterations) { i in
        try? tessera.endpointSendTo(
          Handle(raw: 7), buffers: list, address: destination, port: Handle(raw: 9),
          key: UInt64(i))
      }
      measure("datagram send, timed", iterations: iterations) { i in
        try? tessera.endpointSendTo(
          Handle(raw: 7), buffers: list, address: destination, flags: [.transmitTime],
          port: Handle(raw: 9), key: UInt64(i))
      }
      for count in [1, 64, 1024] {
        var batch = [Datagram](
          repeating: Datagram(buffers: list, address: destination), count: count)
        batch.withUnsafeMutableBufferPointer { batch in
          measure("timed batch of \(count) datagrams", iterations: 200_000) { i in
            try? tessera.endpointSendMany(
              Handle(raw: 7), messages: batch, flags: [.transmitTime], port: Handle(raw: 9),
              key: UInt64(i))
          }
        }
      }
    }
  }
}


// Endpoint option calls are fixed-word control operations: validation of the
// selector and u32 shape plus one marshal. The gate returns immediately, so
// this measures LibTessera's own control-plane cost rather than network work.
do {
  var value = UInt32(1).littleEndian
  withUnsafeBytes(of: &value) { bytes in
    measure("endpoint set u32 option", iterations: iterations) { i in
      try? tessera.endpointSetOption(Handle(raw: UInt64(i) | 1), option: .keepAliveCount, value: bytes)
    }
  }
  withUnsafeMutableBytes(of: &value) { bytes in
    measure("endpoint get u32 option", iterations: iterations) { i in
      _ = try? tessera.endpointGetOption(Handle(raw: UInt64(i) | 1), option: .keepAliveCount, out: bytes)
    }
  }

  // The two non-u32 shapes take different validation paths: fixed
  // NetAddress-plus-interface width and UTF-8 scanning of the interface name.
  let membership = UnsafeMutableRawBufferPointer.allocate(
    byteCount: NetAddress.byteCount + 4, alignment: 8)
  defer { membership.deallocate() }
  membership.initializeMemory(as: UInt8.self, repeating: 0)
  measure("endpoint set multicast option", iterations: iterations) { i in
    try? tessera.endpointSetOption(
      Handle(raw: UInt64(i) | 1), option: .multicastJoin,
      value: UnsafeRawBufferPointer(membership))
  }
  let interfaceName = Array("loopback0".utf8)
  interfaceName.withUnsafeBytes { bytes in
    measure("endpoint set interface option", iterations: iterations) { i in
      try? tessera.endpointSetOption(
        Handle(raw: UInt64(i) | 1), option: .bindToInterface, value: bytes)
    }
  }
}

// Picker.present marshals a fixed 96-byte options record plus the 32-byte
// interaction token in one six-word entry. The input record is fixed here;
// the measurement is validation, encoding and call construction.
do {
  var options = PickerOptions(rights: [.read], lifetime: .session)
  options.flags = [.allowSubtree, .showHidden]
  let token = InteractionToken(id: GrantId(low: 1, high: 2), surfaceId: 3, issued: 4)
  measure("picker present marshal", iterations: iterations) { i in
    try? tessera.pickerPresent(
      presence: Handle(raw: 5), mode: .openDirectories, options: options, token: token,
      port: Handle(raw: 9), key: UInt64(i))
  }

  // Text validation is linear in the caller's spans and never in grant or
  // picker history. Measure the largest wire shape the Presence boundary
  // carries: 4 KiB each of suggested name input (ignored by this open mode
  // for path syntax but still validated as UTF-8), kind list and title.
  let widestText = [UInt8](repeating: UInt8(ascii: "x"), count: 4096)
  widestText.withUnsafeBytes { text in
    options.suggestedName = Buffer(text)
    options.allowedKinds = Buffer(text)
    options.title = Buffer(text)
    measure("picker present validate 3×4 KiB text", iterations: iterations) { i in
      try? tessera.pickerPresent(
        presence: Handle(raw: 5), mode: .openDirectories, options: options, token: token,
        port: Handle(raw: 9), key: UInt64(i))
    }
  }
}

// The hypervisor domain (section 23.3). The gate stands in for the kernel
// by writing what it would: an exit record, and one dirty bit per word.
// What is measured is the library's own cost per exit, and that a dirty log
// costs the same per page however long the range is.
struct HypervisorBenchGate: NativeGate {
  let isa = CallISA.aarch64
  var entries: UInt64 = 0
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries &+= 1
    if number == TarwinCall.virtualCpuRun {
      let record = UnsafeMutablePointer<UInt64>(bitPattern: UInt(registers[1]))!
      for index in 0..<VirtualCpuExit.wordCount { record[index] = 0 }
      record[0] = VirtualCpuExit.Reason.mmio.rawValue.littleEndian
      record[1] = (0x0900_0000 &+ entries & 0xFF8).littleEndian
      record[2] = UInt64(8).littleEndian
      record[5] = (entries & 15).littleEndian
    } else if number == TarwinCall.virtualMachineDirtyLog {
      let words = UnsafeMutablePointer<UInt64>(bitPattern: UInt(registers[3]))!
      for index in 0..<Int(registers[4]) { words[index] = (UInt64(1) << (entries & 63)).littleEndian }
    }
    return CallResult(first: 1)
  }
}

do {
  var hypervisor = LibTessera(gate: HypervisorBenchGate())
  var seen: UInt64 = 0
  measure("vCPU run + exit decode (MMIO load)", iterations: iterations) { _ in
    if let exit = try? hypervisor.virtualCpuRun(Handle(raw: 5)) { seen &+= exit.address }
  }
  measure("vCPU exit completion", iterations: iterations) { i in
    try? hypervisor.virtualCpuComplete(Handle(raw: 5), value: UInt64(i))
  }
  measure("interrupt injection (message)", iterations: iterations) { i in
    try? hypervisor.virtualMachineInjectInterrupt(Handle(raw: 4), .message(0xFEE0_0000, UInt64(i), 0))
  }
  // 16 MiB, 1 GiB and 64 GiB of guest memory in 4 KiB pages.
  for pages in [4096, 262_144, 16_777_216] {
    var bitmap = [UInt64](repeating: 0, count: pages / 64)
    let rounds = max(4, 40_000_000 / pages)
    let clock = ContinuousClock()
    let elapsed = clock.measure {
      bitmap.withUnsafeMutableBufferPointer { bitmap in
        for _ in 0..<rounds {
          try? hypervisor.virtualMachineDirtyLog(
            Handle(raw: 4), guestAddress: 0x8000_0000, length: UInt64(pages) * 4096,
            pageSize: 4096, into: bitmap)
        }
      }
    }
    let nanoseconds =
      Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
    let perPage = nanoseconds / Double(rounds) / Double(pages)
    print(
      "dirty log of \(pages) pages".padding(46) + "\(Int(perPage * 1000)) ps/page")
    seen &+= bitmap[pages / 64 - 1]
  }
  decoded &+= seen &+ hypervisor.gate.entries
}

// The device bank (sections 19 and 22). The gate answers as the kernel
// would, without writing handles: what is measured is the library's cost
// per entry, and that an inventory or a vector allocation costs the same
// whether it asks for one handle or an MSI-X table's worth, since the
// kernel writes the caller's handle words in place.
struct DeviceBenchGate: NativeGate {
  let isa = CallISA.aarch64
  var entries: UInt64 = 0
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries &+= 1
    return CallResult(first: registers[1] &+ entries, second: registers[3])
  }
}

do {
  var device = LibTessera(gate: DeviceBenchGate())
  var seen: UInt64 = 0
  measure("interrupt completion", iterations: iterations) { _ in
    try? device.interruptComplete(Handle(raw: 6))
  }
  measure("fence signal", iterations: iterations) { i in
    try? device.fenceSignal(Handle(raw: 8), value: UInt64(i))
  }
  measure("config read (32 bits)", iterations: iterations) { i in
    if let value = try? device.deviceSlotConfigRead(
      Handle(raw: 5), offset: UInt64(i & 0x3ff) << 2, width: .doubleWord)
    {
      seen &+= UInt64(value)
    }
  }
  measure("DMA buffer creation", iterations: iterations) { i in
    if let buffer = try? device.dmaBufferCreate(
      domain: Handle(raw: 7), memory: Handle(raw: 9), offset: UInt64(i) << 12, length: 1 << 16,
      access: .both)
    {
      seen &+= buffer.deviceAddress
    }
  }
  for count in [1, 64, DeviceWire.interrupts] {
    var handles = [Handle](repeating: .invalid, count: count)
    handles.withUnsafeMutableBufferPointer { handles in
      measure("allocation of \(count) vectors", iterations: iterations) { _ in
        if let written = try? device.deviceSlotAllocateVectors(
          Handle(raw: 5), count: count, into: handles)
        {
          seen &+= UInt64(written)
        }
      }
      measure("inventory of \(count) interrupts", iterations: iterations) { _ in
        if let found = try? device.deviceSlotInterrupts(Handle(raw: 5), into: handles) {
          seen &+= UInt64(found.total)
        }
      }
    }
  }
  decoded &+= seen &+ device.gate.entries
}

// The device end of a stream (section 31 row "Device streams", LT-033). The
// gate answers `Stream.next` with a slot as the kernel writes one. What is
// measured is the library's cost for one buffer's turn through the device
// end, and that making a stream costs the same for a ring of two slots and
// of thirty-two, since the kernel reads the caller's handle words in place.
struct StreamBenchGate: NativeGate {
  let isa = CallISA.aarch64
  var entries: UInt64 = 0
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries &+= 1
    if number == TarwinCall.streamNext {
      let record = UnsafeMutablePointer<UInt64>(bitPattern: UInt(registers[1]))!
      record[0] = (1 | (entries & 31) << 32).littleEndian
      record[1] = entries.littleEndian
      record[2] = (entries &* 1000).littleEndian
      record[3] = UInt64(480).littleEndian
      record[4] = entries.littleEndian
      return CallResult(first: 1)
    }
    return CallResult(first: registers[0] &+ entries, second: entries)
  }
}

do {
  var stream = LibTessera(gate: StreamBenchGate())
  var seen: UInt64 = 0
  let end = Handle(raw: 12)
  measure("stream event taken", iterations: iterations) { _ in
    if case .slot(let index, let packet)? = try? stream.streamNext(end) {
      seen &+= UInt64(index) &+ packet.timestamp
    }
  }
  measure("stream slot returned", iterations: iterations) { i in
    try? stream.streamComplete(
      end, index: UInt32(i & 31), packet: StreamPacket(timestamp: UInt64(i), length: 480))
  }
  measure("stream buffer's turn (next and complete)", iterations: iterations) { _ in
    if case .slot(let index, let packet)? = try? stream.streamNext(end) {
      try? stream.streamComplete(end, index: index, packet: packet)
      seen &+= UInt64(index)
    }
  }
  measure("stream loss reported", iterations: iterations) { i in
    try? stream.streamLost(end, count: UInt64(i | 1))
  }
  // A client open marshals the same 96-byte canonical record whether the
  // buffer size is explicit or zero meaning "compute it from the format";
  // typed format encode/decode is fixed work over the union's 64 bytes.
  let audioFormat = AudioStreamFormat(
    sampleRate: 48_000, channels: 2, sampleFormat: .f32, framesPerBuffer: 480,
    channelMask: 0x3)
  let audioWire = StreamFormat(audio: audioFormat)
  measure("audio stream format encoded", iterations: iterations) { i in
    var changing = audioFormat
    changing.sampleRate = 48_000 &+ UInt32(i & 1)
    let wire = StreamFormat(audio: changing)
    seen &+= wire.rawWords.0
  }
  measure("audio stream format decoded", iterations: iterations) { _ in
    if let decodedFormat = audioWire.decodeAudio() {
      seen &+= UInt64(decodedFormat.framesPerBuffer)
    }
  }
  for count in [2, 32] {
    let ring = [Handle](repeating: Handle(raw: 9), count: count)
    var openDescriptor = StreamDescriptor(
      deviceClass: .audioOutput, deviceId: 1, bufferCount: UInt32(count), bufferSize: 0)
    openDescriptor.format = audioWire
    measure("stream of \(count) slots opened, computed size", iterations: iterations) { _ in
      try? stream.streamOpen(openDescriptor, port: Handle(raw: 9), key: 1)
    }
    let descriptor = StreamDescriptor(
      deviceClass: .audioOutput, deviceId: 1, bufferCount: UInt32(count), bufferSize: 4096)
    ring.withUnsafeBufferPointer { ring in
      measure("stream of \(count) slots made", iterations: iterations) { _ in
        if let ends = try? stream.streamCreate(descriptor, buffers: ring) {
          seen &+= ends.device.raw
        }
      }
      measure("stream of \(count) slots reconfigured", iterations: iterations) { _ in
        try? stream.streamConfigure(end, descriptor: descriptor, buffers: ring)
      }
    }
  }
  measure("stream information", iterations: iterations) { _ in
    if let info = try? stream.streamInfo(end) { seen &+= info.delivered }
  }
  decoded &+= seen &+ stream.gate.entries
}

// Performance sessions and probes (sections 28.3 and 27.4; LT-034, LT-035).
// A session read is one register call. A sample record is decoded in place,
// linear in the addresses it carries, up to the 256 of the longest record.
// An attachment checks its map list before trapping, at most 64 maps. A
// probe ring is drained with no call at all, at the same cost per record
// whatever the ring's capacity.
do {
  let session = Handle(raw: 21)
  measure("performance session read", iterations: iterations) { _ in
    if let count = try? tessera.performanceSessionRead(session) { decoded &+= count }
  }
  measure("performance session start", iterations: iterations) { i in
    try? tessera.performanceSessionStart(
      session, CounterSelection(event: .instructions, period: UInt64(4096 + i & 1023)))
  }
  measure("performance sampling session created", iterations: iterations) { _ in
    if let created = try? tessera.performanceSessionCreateWithSampleRing(
      scope: .process, target: Handle(raw: 8))
    {
      decoded &+= created.session.raw &+ created.sampleRing.raw
    }
  }
  measure("system sampling session created", iterations: iterations) { _ in
    if let created = try? tessera.performanceSessionCreateSystemWithSampleRing(
      debug: Handle(raw: 7))
    {
      decoded &+= created.session.raw &+ created.sampleRing.raw
    }
  }
  for addresses in [2, 256] {
    var record = [UInt8](repeating: 0, count: 24 + addresses * 8)
    record[0] = 1
    record[1] = 1
    record[4] = UInt8(addresses / 2 & 255)
    record[6] = UInt8(addresses / 2 & 255)
    record[16] = 9
    for index in 0..<addresses { record[24 + index * 8 + 1] = UInt8(index & 255) | 1 }
    record.withUnsafeBytes { bytes in
      measure("sample record of \(addresses) addresses decoded", iterations: 500_000) { i in
        if let sample = PerformanceSample(bytes) {
          decoded &+= sample.frame(i % sample.frameCount) ?? 0
        }
      }
    }
  }
  let image = [UInt8](repeating: 1, count: 4096)
  for count in [0, ProbeLimits.maps] {
    let maps = (0..<count).map { Handle(raw: UInt64($0) + 100) }
    image.withUnsafeBytes { image in
      maps.withUnsafeBufferPointer { maps in
        measure("probe attach, \(count) maps", iterations: 500_000) { i in
          if let probe = try? tessera.probeAttach(
            probe: Handle(raw: 5), image: image, hook: .scheduler, point: UInt64(i) | 1,
            maps: maps)
          {
            decoded &+= probe.raw
          }
        }
      }
    }
  }
  // The ring as the service has it: the Memory object it passed to the
  // attach, with the counts and the records where the kernel keeps them.
  for capacity in [64, 65_536] {
    let bytes = ProbeRingLayout.memoryBytes(capacity: UInt64(capacity), recordBytes: 64)!
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    let slots = UnsafeMutableRawBufferPointer(rebasing: memory[ProbeRingLayout.slotsOffset...])
    slots.initializeMemory(as: UInt8.self, repeating: 7)
    let head = (memory.baseAddress! + ProbeRingLayout.writtenOffset).assumingMemoryBound(
      to: Atomic<UInt64>.self)
    if var reader = ProbeRingReader(memory: memory, capacity: UInt64(capacity), recordBytes: 64) {
      var out = [UInt8](repeating: 0, count: 64)
      out.withUnsafeMutableBytes { out in
        measure("probe ring record read (\(capacity) slots)", iterations: iterations) { i in
          // The producer stays one record ahead.
          head.pointee.store(UInt64(i) + 1, ordering: .releasing)
          if reader.next(into: out) == .record { decoded &+= UInt64(out[0]) }
        }
      }
    }
    memory.deallocate()
  }

  // One sampling session's owner ring. The measured record is one frame and
  // 32 bytes; both ring capacities are multiples of its length, so the same
  // tightly packed circular bytes are a canonical record at every monotonic
  // position. The benchmark therefore moves only the producer head, as the
  // kernel would, and measures LibTessera's stable copy, validation and tail
  // release without measuring sample production.
  var sampleRecord = [UInt8](repeating: 0, count: 32)
  sampleRecord[0] = 1
  sampleRecord[1] = 1
  sampleRecord[4] = 1
  sampleRecord[16] = 9
  sampleRecord[24] = 1
  for capacity in [4_096, 65_536] as [UInt64] {
    let bytes = Int(PerformanceSampleRingLayout.regionBytes(capacity: capacity)!)
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    Wire.put(PerformanceSampleRingLayout.magic, memory, 0)
    Wire.put(PerformanceSampleRingLayout.version, memory, 4)
    Wire.put(UInt16(PerformanceSample.recordBytes), memory, 6)
    Wire.put(UInt32(capacity), memory, 8)
    Wire.put(UInt32(0), memory, 12)
    let head = (memory.baseAddress! + Int(PerformanceSampleRingLayout.headOffset))
      .assumingMemoryBound(to: Atomic<UInt64>.self)
    head.initialize(to: Atomic(0))
    (memory.baseAddress! + Int(PerformanceSampleRingLayout.tailOffset))
      .assumingMemoryBound(to: Atomic<UInt64>.self)
      .initialize(to: Atomic(0))
    (memory.baseAddress! + Int(PerformanceSampleRingLayout.lostOffset))
      .assumingMemoryBound(to: Atomic<UInt64>.self)
      .initialize(to: Atomic(0))
    for index in 0..<Int(capacity) {
      memory[Int(PerformanceSampleRingLayout.recordsOffset) + index] = sampleRecord[index % 32]
    }
    if var reader = PerformanceSampleRingReader(mapping: memory) {
      var out = [UInt8](repeating: 0, count: PerformanceSample.recordBytes)
      out.withUnsafeMutableBytes { out in
        measure("sample ring record read (\(capacity) bytes)", iterations: iterations) { i in
          head.pointee.store(UInt64(i + 1) * 32, ordering: .releasing)
          if reader.next(into: out) == .record { decoded &+= UInt64(out[16]) }
        }
      }
    }
    memory.deallocate()
  }
}

// A trace event goes into the thread's ring with no call: a disabled
// category is one load from the bitmap, an enabled one an owner-token
// comparison, a clock read through the time page and one 256-byte record,
// at the same cost whatever the ring's capacity.
do {
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
  page.initializeMemory(as: UInt8.self, repeating: 0)
  let bitmap = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 8)
  bitmap.initializeMemory(as: UInt8.self, repeating: 0)
  let categoryName = Array("render".utf8)
  let eventName = Array("frame".utf8)
  if let writer = TimePageWriter(freshPage: page),
    let clocks = SystemClocks(frequency: 1_000_000_000, counter: ArchitecturalCounter().ticks()),
    writer.publish(clocks)
  {
    categoryName.withUnsafeBytes { categoryBytes in
      eventName.withUnsafeBytes { name in
        guard let category = TraceCategory(categoryBytes) else { return }
        for capacity in [64, 65_536] {
          let regionBytes = Int(UserTraceRingLayout.regionBytes(capacity: UInt64(capacity))!)
          let region = UnsafeMutableRawBufferPointer.allocate(
            byteCount: regionBytes, alignment: 4096)
          bitmap.initializeMemory(as: UInt8.self, repeating: 0)
          if let enables = TraceEnableMap(bitmap: UnsafeRawBufferPointer(bitmap)),
            let time = TimePage(page: UnsafeRawBufferPointer(page)),
            var ring = ThreadTraceRing(
              region: region, capacity: UInt64(capacity), thread: 7,
              enables: enables, clock: time)
          {
            measure("trace event, category disabled (\(capacity) slots)", iterations: iterations) {
              i in
              if ring.counter(category, name: name, value: Int64(i), currentThread: 7) == .stored {
                decoded &+= 1
              }
            }
            let bit = Int(category.bit(of: enables.bitCount))
            bitmap[bit / 8] |= 1 << UInt8(bit % 8)
            let tail = region.baseAddress! + Int(UserTraceRingLayout.tailOffset)
            measure("trace event written (\(capacity) slots)", iterations: iterations) { i in
              // The trace service stays one record behind.
              tail.assumingMemoryBound(to: Atomic<UInt64>.self).pointee.store(
                UInt64(i), ordering: .releasing)
              if ring.counter(category, name: name, value: Int64(i), currentThread: 7) == .stored {
                decoded &+= 1
              }
            }
            measure("trace ring attach (\(capacity) slots)", iterations: iterations) { _ in
              if let attached = ThreadTraceRing(
                attaching: region, thread: 7, enables: enables, clock: time)
              {
                decoded &+= attached.produced
              }
            }
          }
          region.deallocate()
        }
      }
    }
  }
  page.deallocate()
  bitmap.deallocate()
}


// Attestation evidence parsing is one exact envelope validation, while
// transcript reconstruction copies only the canonical transcript a quote
// backend signs. Measure a small evidence tail and a large identity
// certificate to keep the operation proportional to evidence consumed.
func benchPut32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8)) }
}
func benchPut64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
}
func benchMeasurement(_ seed: UInt64) -> AttestationMeasurement {
  AttestationMeasurement(w0: seed, w1: seed &+ 1, w2: seed &+ 2, w3: seed &+ 3)
}
func benchMeasurements(_ seed: UInt64) -> AttestationMeasurements {
  AttestationMeasurements(
    bootSet: benchMeasurement(seed), bootConfiguration: benchMeasurement(seed &+ 10),
    earlyProcesses: benchMeasurement(seed &+ 20), systemSnapshot: benchMeasurement(seed &+ 30),
    softRebootBootSet: benchMeasurement(seed &+ 40))
}
do {
  for certificateBytes in [64, 16_384] {
    let nonceBytes = 32
    let quoteBytes = 128
    let total = AttestationStatement.fixedByteCount + nonceBytes + certificateBytes + quoteBytes
    var envelope = [UInt8](repeating: 0, count: total)
    envelope[0] = 0x54
    envelope[1] = 0x41
    envelope[2] = 0x53
    envelope[3] = 0x31
    envelope[4] = 1
    envelope[5] = 1
    benchPut32(UInt32(nonceBytes), into: &envelope, at: 8)
    benchPut32(UInt32(certificateBytes), into: &envelope, at: 12)
    benchPut32(UInt32(quoteBytes), into: &envelope, at: 16)
    for measurement in 0..<5 {
      for word in 0..<4 {
        benchPut64(
          UInt64(measurement * 4 + word + 1), into: &envelope,
          at: 24 + measurement * 32 + word * 8)
      }
    }
    for index in (AttestationStatement.fixedByteCount)..<total { envelope[index] = UInt8(truncatingIfNeeded: index) }
    let transcriptBytes = 192 + nonceBytes + certificateBytes
    let transcript = UnsafeMutableRawBufferPointer.allocate(
      byteCount: transcriptBytes, alignment: 8)
    transcript.initializeMemory(as: UInt8.self, repeating: 0)
    envelope.withUnsafeBytes { wire in
      if let statement = AttestationStatement(wire: wire) {
        measure(
          "attestation transcript write (\(certificateBytes) cert bytes)",
          iterations: iterations / 100
        ) { _ in
          if statement.writeTranscript(into: transcript) == transcriptBytes {
            decoded &+= UInt64(transcript[0])
          }
        }
        measure(
          "attestation envelope parse (\(certificateBytes) cert bytes)",
          iterations: iterations
        ) { _ in
          if AttestationStatement(wire: wire) != nil { decoded &+= 1 }
        }

        // The application-facing security-service request is fixed wire
        // work: nonce validation and one Bytes field on encode, then strict
        // schema validation plus the same envelope parse on the reply.
        var serviceRequest = [UInt8](repeating: 0, count: 128)
        serviceRequest.withUnsafeMutableBytes { requestStorage in
          measure(
            "attestation service request encode (\(certificateBytes) cert bytes)",
            iterations: iterations
          ) { _ in
            if let length = try? AttestationProtocol.encodeRequestAttestation(
              nonce: statement.nonce, into: requestStorage)
            {
              decoded &+= UInt64(length)
            }
          }
        }

        var serviceReply = [UInt8](repeating: 0, count: total + 64)
        let replyLength = serviceReply.withUnsafeMutableBytes { replyStorage -> Int in
          var encoder = MessageEncoder(
            bytes: replyStorage,
            header: MessageHeader(
              transactionId: 1, ordinal: AttestationProtocol.requestAttestation,
              flags: [.response], version: AttestationProtocol.version))
          encoder.put(bytes: UnsafeRawBufferPointer(
            start: wire.baseAddress, count: wire.count))
          return (try? encoder.finish()) ?? 0
        }
        serviceReply.withUnsafeBytes { replyStorage in
          let replyWire = UnsafeRawBufferPointer(rebasing: replyStorage[..<replyLength])
          measure(
            "attestation service reply decode (\(certificateBytes) cert bytes)",
            iterations: iterations
          ) { _ in
            if let statement = try? AttestationProtocol.requestAttestationReply(
              bytes: replyWire, handles: UnsafeBufferPointer(start: nil, count: 0),
              transactionId: 1)
            {
              decoded &+= UInt64(statement.nonce.count)
            }
          }
        }

        // The validation boundary composes policy, catalog lookup,
        // transcript reconstruction and the two cryptographic callbacks. A
        // one-entry catalog isolates that boundary here; catalog scaling is
        // measured separately below.
        let oneMeasurement = UnsafeMutableBufferPointer<AttestationMeasurements>.allocate(
          capacity: 1)
        oneMeasurement[0] = statement.measurements
        if let validationCatalog = AttestationMeasurementCatalog(
          sortedUnique: UnsafeBufferPointer(oneMeasurement))
        {
          measure(
            "attestation validation boundary (\(certificateBytes) cert bytes)",
            iterations: iterations / 100
          ) { _ in
            if statement.validateBound(
              expectedNonce: statement.nonce,
              trustedMeasurements: validationCatalog,
              certifiedReleaseRoot: false,
              enrolledUserRoot: true,
              measuredDeveloperMode: true,
              measuredDebugImage: false,
              transcriptStorage: transcript,
              quoteValid: { _, _ in true },
              identityChainValid: { _ in true })
            {
              decoded &+= 1
            }
          }
        }
        oneMeasurement.deallocate()
      }
    }
    transcript.deallocate()
  }

  // Verification looks measurements up in train history. The borrowing
  // catalog validates order once; these measurements exercise hit and miss
  // lookup in a 1,024-entry table without scanning it.
  let catalogCount = 1_024
  let catalogStorage = UnsafeMutableBufferPointer<AttestationMeasurements>.allocate(
    capacity: catalogCount)
  for index in 0..<catalogCount {
    catalogStorage[index] = benchMeasurements(UInt64(index) * 100)
  }
  if let catalog = AttestationMeasurementCatalog(
    sortedUnique: UnsafeBufferPointer(catalogStorage))
  {
    measure("attestation measurement catalog hit (1024 entries)", iterations: iterations) { i in
      if catalog.contains(catalogStorage[(i * 37) % catalogCount]) { decoded &+= 1 }
    }
    measure("attestation measurement catalog miss (1024 entries)", iterations: iterations) { i in
      var absent = catalogStorage[(i * 37) % catalogCount]
      absent.bootSet.w0 &+= 1
      if !catalog.contains(absent) { decoded &+= 1 }
    }
  }
  catalogStorage.deallocate()
}

// `Log.kernelText` is bounded by the answer's byte limit, not by boot
// history. Fill an unattended production ring well beyond its capacity, then
// measure small and large reads over its newest records.
if let logBytes = KernelLog.storageBytes(capacity: 1_024) {
  let logStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(logBytes), alignment: 4096)
  if let kernelLog = KernelLog(
    storage: logStorage, capacity: 1_024, filter: KernelLogFilter(defaultLevel: .trace)),
    let kernelLogReader = KernelLogTextReader(mapping: kernelLog.ringRegion)
  {
    _ = kernelLog.setUnattended(true, cpu: 0)
    for ordinal in 0..<20_000 {
      let message = Array("boot \(ordinal)".utf8)
      _ = kernelLog.log(
        .boot, .info, cpu: 0, at: { UInt64(ordinal) &* 1_000 }, length: UInt64(message.count),
        byte: { message[Int($0)] })
    }
    for limit in [256, 4096] {
      let textOut = UnsafeMutableRawBufferPointer.allocate(byteCount: limit, alignment: 8)
      measure(
        "kernel log text read (\(limit) bytes after 20,000 records)",
        iterations: limit == 256 ? 100_000 : 10_000
      ) { _ in
        decoded &+= UInt64((try? tessera.logKernelText(ring: kernelLogReader, limit: limit, out: textOut)) ?? 0)
      }
      textOut.deallocate()
    }
  }
  logStorage.deallocate()
}

print("checksum \(tessera.gate.sum &+ decoded)")
