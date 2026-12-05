import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class FolderPort: QueueTestRAM, FileSystemHost {
  let ram = GuestAperture(base: 0, length: 4096)
  var fuseInitFlags: UInt32 = (1 << 5) | (1 << 26) | (1 << 18)
  var requests: [FuseRequest] = []
  var recordRequests = true
  var answers: [FuseHostAnswer] = []
  var resetAnswer: FuseSessionResetAnswer = .completed
  var sessionResets = 0
  var pinCount = 0
  var resetCount = 0
  var master = false
  var waiting: [(Int, Bool)] = []
  var line = false
  var pinned = false
  var daxMapAlignment: UInt16? = nil
  var daxResolution: FuseDaxResolution = .error(9)
  var daxResolutions: [(UInt64, UInt64, Bool)] = []
  var installedDax: [[DaxExtent]] = []
  var failDaxInstall = false
  var daxBytes: [UInt64: [UInt8]] = [:]

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    pinCount += 1
    return true
  }
  func reset() -> Bool {
    resetCount += 1
    return true
  }
  func setBusMaster(_ enabled: Bool) -> Bool {
    master = enabled
    return true
  }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    pinned = true
    defer { pinned = false }
    return body()
  }
  func readByte(_ address: UInt64) -> UInt8 { bytes[Int(address)] }
  func writeByte(_ address: UInt64, _ value: UInt8) {
    #expect(pinned)
    bytes[Int(address)] = value
  }
  func resolveDaxFile(nodeid: UInt64, handle: UInt64, write: Bool) -> FuseDaxResolution {
    daxResolutions.append((nodeid, handle, write))
    return daxResolution
  }
  func installDaxExtents(_ extents: [DaxExtent]) -> Bool {
    guard !failDaxInstall else { return false }
    installedDax.append(extents)
    return true
  }
  func readDaxByte(file: UInt64, offset: UInt64) -> UInt8 {
    daxBytes[file]?[Int(offset)] ?? 0
  }
  func writeDaxByte(file: UInt64, offset: UInt64, value: UInt8) {
    daxBytes[file]?[Int(offset)] = value
  }
  func resetFuseSession() -> FuseSessionResetAnswer {
    if resetAnswer == .completed { sessionResets += 1 }
    return resetAnswer
  }
  func fuseRequest(_ request: FuseRequest, writableCapacity: UInt64) -> FuseHostAnswer {
    if recordRequests { requests.append(request) }
    return answers.isEmpty ? .reply([]) : answers.removeFirst()
  }
  func schedule(queue: Int, waiting: Bool) {
    self.waiting.append((queue, waiting))
  }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) { line = asserted }
}

private func fuseInput(
  opcode: UInt32, unique: UInt64, nodeid: UInt64 = 1, payload: [UInt8] = [],
  order: FuseByteOrder = .little, uid: UInt32 = 1000, gid: UInt32 = 1001, pid: UInt32 = 77
) -> [UInt8] {
  var bytes: [UInt8] = []
  order.append32(UInt32(40 + payload.count), to: &bytes)
  order.append32(opcode, to: &bytes)
  order.append64(unique, to: &bytes)
  order.append64(nodeid, to: &bytes)
  order.append32(uid, to: &bytes)
  order.append32(gid, to: &bytes)
  order.append32(pid, to: &bytes)
  order.append32(0, to: &bytes)
  bytes.append(contentsOf: payload)
  return bytes
}

private func initPayload(minor: UInt32, flags: UInt32, order: FuseByteOrder = .little) -> [UInt8] {
  var bytes: [UInt8] = []
  order.append32(7, to: &bytes)
  order.append32(minor, to: &bytes)
  order.append32(4096, to: &bytes)
  order.append32(flags, to: &bytes)
  return bytes
}

private func post(
  _ host: FolderPort, _ input: [UInt8], at address: UInt64 = 128, writable: UInt64 = 256
) -> [Segment] {
  for (index, byte) in input.enumerated() { host.bytes[Int(address) + index] = byte }
  var spans = [Segment(address: address, length: UInt64(input.count), writable: false)]
  if writable != 0 {
    spans.append(Segment(address: 1024, length: writable, writable: true))
  }
  return spans
}

private func initialize(
  _ host: FolderPort, state: FuseSessionState, order: FuseByteOrder = .little,
  dax: VirtioFSDaxState? = nil
) -> QueueTransfer {
  VirtioFS.transfer(
    segments: post(host, fuseInput(
      opcode: 26, unique: 0x1122_3344_5566_7788,
      payload: initPayload(minor: 34, flags: (1 << 5) | (1 << 26) | (1 << 18), order: order),
      order: order)),
    highPriority: false, host: host, state: state, dax: dax)
}

private func setupMappingPayload(
  handle: UInt64, fileOffset: UInt64, length: UInt64, flags: UInt64, windowOffset: UInt64
) -> [UInt8] {
  var bytes: [UInt8] = []
  FuseByteOrder.little.append64(handle, to: &bytes)
  FuseByteOrder.little.append64(fileOffset, to: &bytes)
  FuseByteOrder.little.append64(length, to: &bytes)
  FuseByteOrder.little.append64(flags, to: &bytes)
  FuseByteOrder.little.append64(windowOffset, to: &bytes)
  return bytes
}

private func removeMappingPayload(_ ranges: [(UInt64, UInt64)]) -> [UInt8] {
  var bytes: [UInt8] = []
  FuseByteOrder.little.append32(UInt32(ranges.count), to: &bytes)
  for range in ranges {
    FuseByteOrder.little.append64(range.0, to: &bytes)
    FuseByteOrder.little.append64(range.1, to: &bytes)
  }
  return bytes
}

@Test func virtioFsPublishesTagAndReadOnlyRequestQueueConfiguration() throws {
  let host = FolderPort()
  let device = try #require(
    VirtioFS(queueSize: 8, requestQueues: 3, vectors: 5, tag: Array("granted".utf8), host: host))
  #expect(device.requestQueueCount == 3)
  #expect(device.function.read(256, 4) == 0x6e617267)  // "gran"
  #expect(device.function.read(260, 4) == 0x00646574)  // "ted\0"
  #expect(device.function.read(292, 4) == 3)
  #expect(!device.function.write(256, 1, 65))
  #expect(VirtioFS(queueSize: 8, requestQueues: 0, vectors: 5, tag: [65], host: host) == nil)
  #expect(VirtioFS(queueSize: 8, requestQueues: 1, vectors: 5, tag: [0], host: host) == nil)
  #expect(VirtioFS(queueSize: 8, requestQueues: 1, vectors: 5, tag: [0xc0, 0x80], host: host) == nil)
  // A requested DAX window is compositionally impossible without an aligned,
  // pinnable folder-service object; refusing creation is safer than exposing a
  // region whose mappings cannot be authoritative.
  #expect(
    VirtioFS(
      queueSize: 8, requestQueues: 1, vectors: 5, tag: [65], host: host,
      daxWindowSize: 4096) == nil)
  host.daxMapAlignment = 12
  #expect(
    VirtioFS(
      queueSize: 8, requestQueues: 1, vectors: 5, tag: [65], host: host,
      daxWindowSize: 4097) == nil)
}

@Test func virtioFsInitNegotiatesEndiannessAndFiltersUnavailableDaxAlignment() throws {
  let host = FolderPort()
  let state = FuseSessionState()
  #expect(initialize(host, state: state) == .complete(80))
  #expect(state.initialized && state.byteOrder == .little)
  #expect(vword(host.bytes, 1024, 4) == 80)
  #expect(vword(host.bytes, 1028, 4) == 0)
  #expect(vword(host.bytes, 1032, 8) == 0x1122_3344_5566_7788)
  #expect(vword(host.bytes, 1040, 4) == 7)
  #expect(vword(host.bytes, 1044, 4) == 34)
  // BIG_WRITES and PARALLEL_DIROPS survive; MAP_ALIGNMENT does not because
  // this device did not publish shared-memory region zero.
  #expect(vword(host.bytes, 1052, 4) == (1 << 5) | (1 << 18))

  let bigHost = FolderPort()
  let bigState = FuseSessionState()
  #expect(initialize(bigHost, state: bigState, order: .big) == .complete(80))
  #expect(bigState.byteOrder == .big)
  #expect(Array(bigHost.bytes[1024..<1028]) == [0, 0, 0, 80])
  #expect(Array(bigHost.bytes[1040..<1044]) == [0, 0, 0, 7])
  #expect(Array(bigHost.bytes[1044..<1048]) == [0, 0, 0, 34])
}

@Test func virtioFsNormalRequestsUseTheSessionAndAtomicFolderBackpressure() {
  let host = FolderPort()
  let state = FuseSessionState()
  _ = initialize(host, state: state)
  let lookup = fuseInput(opcode: 1, unique: 9, nodeid: 1, payload: Array("file\0".utf8))
  host.answers = [.wait]
  host.bytes[1024] = 0
  #expect(
    VirtioFS.transfer(
      segments: post(host, lookup), highPriority: false, host: host, state: state)
      == .waitForHost)
  #expect(host.requests.count == 1)
  #expect(host.requests[0].opcode == 1 && host.requests[0].payload == Array("file\0".utf8))
  #expect(host.bytes[1024] == 0)

  host.answers = [.reply([0xaa, 0xbb])]
  #expect(
    VirtioFS.transfer(
      segments: post(host, lookup), highPriority: false, host: host, state: state)
      == .complete(18))
  #expect(vword(host.bytes, 1024, 4) == 18)
  #expect(vword(host.bytes, 1032, 8) == 9)
  #expect(Array(host.bytes[1040..<1042]) == [0xaa, 0xbb])

  host.answers = [.error(2)]
  #expect(
    VirtioFS.transfer(
      segments: post(host, lookup), highPriority: false, host: host, state: state)
      == .complete(16))
  #expect(vword(host.bytes, 1028, 4) == UInt64(UInt32(0) &- 2))
  // A normal request is never accepted on hiprio, and a high-priority opcode
  // is never accepted on a request queue.
  let forget = fuseInput(opcode: 2, unique: 10, payload: [1, 0, 0, 0, 0, 0, 0, 0])
  let before = host.requests.count
  #expect(
    VirtioFS.transfer(
      segments: post(host, lookup, writable: 0), highPriority: true, host: host, state: state)
      == .invalid)
  #expect(
    VirtioFS.transfer(
      segments: post(host, forget, writable: 0), highPriority: false, host: host, state: state)
      == .invalid)
  #expect(host.requests.count == before)
}

@Test func virtioFsForgetIsOneWayAndRetainedAcrossFolderBackpressure() {
  let host = FolderPort()
  let state = FuseSessionState()
  _ = initialize(host, state: state)
  let forget = fuseInput(opcode: 2, unique: 44, nodeid: 9, payload: [3, 0, 0, 0, 0, 0, 0, 0])
  host.answers = [.wait]
  #expect(
    VirtioFS.transfer(
      segments: post(host, forget, writable: 0), highPriority: true, host: host, state: state)
      == .waitForHost)
  #expect(host.requests.count == 1 && host.requests[0].highPriority)

  host.answers = [.reply([])]
  #expect(
    VirtioFS.transfer(
      segments: post(host, forget, writable: 0), highPriority: true, host: host, state: state)
      == .complete(0))
  #expect(host.requests.count == 2)
  // Linux submits no device-writable output half for one-way forget messages.
  #expect(
    VirtioFS.transfer(
      segments: post(host, forget), highPriority: true, host: host, state: state)
      == .invalid)

  var batchPayload: [UInt8] = [1, 0, 0, 0, 0, 0, 0, 0]
  batchPayload.append(contentsOf: [
    9, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0,
  ])
  let batch = fuseInput(opcode: 42, unique: 45, payload: batchPayload)
  host.answers = [.reply([])]
  #expect(
    VirtioFS.transfer(
      segments: post(host, batch, writable: 0), highPriority: true, host: host, state: state)
      == .complete(0))
  var badBatch = batch
  badBatch[40] = 2
  let before = host.requests.count
  #expect(
    VirtioFS.transfer(
      segments: post(host, badBatch, writable: 0), highPriority: true, host: host, state: state)
      == .invalid)
  #expect(host.requests.count == before)
}

@Test func virtioFsReinitIsAtomicAcrossSessionTeardown() {
  let host = FolderPort()
  let state = FuseSessionState()
  _ = initialize(host, state: state)
  host.resetAnswer = .wait
  #expect(initialize(host, state: state) == .waitForHost)
  #expect(host.sessionResets == 0 && state.initialized)

  host.resetAnswer = .completed
  #expect(initialize(host, state: state) == .complete(80))
  #expect(host.sessionResets == 1 && state.initialized)

  host.resetAnswer = .failed
  #expect(initialize(host, state: state) == .complete(16))
  #expect(host.sessionResets == 1 && state.initialized)
  #expect(vword(host.bytes, 1028, 4) == UInt64(UInt32(0) &- 5))
}


/// §24.4 stopped state for virtio-fs: a device whose guest has not opened a
/// FUSE session is exactly its transport queues. The record carries those
/// queues into a fresh device of the same shape; once INIT creates folder
/// service state the device honestly refuses capture rather than detaching
/// the session from its nodes, handles and pins.
@Test func virtioFsStoppedStateMovesAnUnusedDeviceAndRefusesAnOpenSession() throws {
  let host = FolderPort()
  let device = try #require(
    VirtioFS(queueSize: 4, requestQueues: 1, vectors: 3, tag: Array("shared".utf8), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 1536) && put(40, 8, 1664) && put(48, 8, 1728))
  try #require(put(28, 2, 1))
  try #require(put(22, 2, 1) && put(32, 8, 0) && put(40, 8, 128) && put(48, 8, 256))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  #expect(host.pinCount == 2)

  let state = try #require(device.function.stoppedState())
  let restoredHost = FolderPort()
  let restored = try #require(
    VirtioFS(
      queueSize: 4, requestQueues: 1, vectors: 3, tag: Array("shared".utf8), host: restoredHost))
  #expect(restored.function.restoreStoppedState(state))
  #expect(restoredHost.pinCount == 2)
  #expect(restoredHost.master)
  #expect(restored.function.stoppedState() == state)

  // A record for another device shape or one carrying trailing bytes is not
  // partially installed.
  let otherHost = FolderPort()
  let other = try #require(
    VirtioFS(queueSize: 4, requestQueues: 2, vectors: 3, tag: Array("shared".utf8), host: otherHost))
  #expect(!other.function.restoreStoppedState(state))
  #expect(!restored.function.restoreStoppedState(state + [0]))
  #expect(otherHost.pinCount == 0)

  // Complete INIT through the device's own FUSE transfer path. The backend's
  // session is internal, so drive the queue the same way the guest does.
  let initFrame = fuseInput(
    opcode: 26, unique: 0x1122_3344_5566_7788,
    payload: initPayload(minor: 40, flags: 1 << 5))
  for (index, byte) in initFrame.enumerated() { host.bytes[512 + index] = byte }
  host.put(0, 512, 8)
  host.put(8, UInt64(initFrame.count), 4)
  host.put(12, 1, 2)
  host.put(14, 1, 2)
  host.put(16, 1024, 8)
  host.put(24, 256, 4)
  host.put(28, 2, 2)
  host.put(132, 0, 2)
  host.put(130, 1, 2)
  #expect(put(4100, 2, 1))
  #expect(host.load16Acquire(258) == 1)
  #expect(device.function.stoppedState() == nil)
}

private func fsTimerNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func fileSystemScaleBatchesAreConstant(_ times: [UInt64], floor: UInt64) -> Bool {
  // Timing noise can only add time. Compare post-warm-up batch minima so a
  // shared-host scheduling burst does not masquerade as algorithmic growth.
  let samples = times.dropFirst()
  guard samples.count >= 4 else { return false }
  let half = samples.count / 2
  guard let early = samples.prefix(half).min(), let late = samples.suffix(half).min()
  else { return false }
  return late <= max(early * 2, floor)
}

/// §1.3/workspace scale rule for §24.3 virtio-fs: validating and transporting
/// one bounded FUSE frame costs proportionally to that frame, not to the
/// number of frames the session has already transported.
@Test func virtioFsTransportCostDoesNotGrowWithProcessedFrames() {
  let host = FolderPort()
  let state = FuseSessionState()
  _ = initialize(host, state: state)
  host.recordRequests = false
  let lookup = fuseInput(opcode: 1, unique: 9, nodeid: 1, payload: Array("file\0".utf8))
  let spans = post(host, lookup)
  var times: [UInt64] = []
  var completed = 0
  var start = fsTimerNanoseconds()
  for iteration in 0..<6_000 {
    if VirtioFS.transfer(segments: spans, highPriority: false, host: host, state: state)
      == .complete(16)
    { completed += 1 }
    if (iteration + 1) % 500 == 0 {
      let end = fsTimerNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(completed == 6_000)
  print("virtio-fs transport batch times (ns per 500): \(times)")
  #expect(fileSystemScaleBatchesAreConstant(times, floor: 500_000))
}

@Test func virtioFsRejectsMalformedFramesBeforeFolderEffects() {
  let host = FolderPort()
  let state = FuseSessionState()
  var initFrame = fuseInput(
    opcode: 26, unique: 1, payload: initPayload(minor: 34, flags: 0))
  initFrame[0] = 0xff
  #expect(
    VirtioFS.transfer(
      segments: post(host, initFrame), highPriority: false, host: host, state: state)
      == .invalid)
  #expect(!state.initialized && host.requests.isEmpty)

  initFrame = fuseInput(opcode: 26, unique: 1, payload: initPayload(minor: 34, flags: 0))
  var mixed = post(host, initFrame)
  mixed.insert(Segment(address: 2048, length: 4, writable: false), at: 1)
  #expect(
    VirtioFS.transfer(segments: mixed, highPriority: false, host: host, state: state)
      == .invalid)
  #expect(!state.initialized && host.requests.isEmpty)

  let oldMinor = fuseInput(
    opcode: 26, unique: 2, payload: initPayload(minor: 33, flags: 0))
  #expect(
    VirtioFS.transfer(
      segments: post(host, oldMinor), highPriority: false, host: host, state: state)
      == .complete(16))
  #expect(!state.initialized && host.requests.isEmpty)
  #expect(vword(host.bytes, 1028, 4) == UInt64(UInt32(0) &- 71))
}

@Test func virtioFsPciServicesHiprioAndRequestQueuesIndependently() throws {
  let host = FolderPort()
  let device = try #require(
    VirtioFS(queueSize: 4, requestQueues: 1, vectors: 3, tag: Array("shared".utf8), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))

  // Queue zero is hiprio; queue one is the sole normal request queue.
  try #require(put(22, 2, 0) && put(32, 8, 1536) && put(40, 8, 1664) && put(48, 8, 1728))
  try #require(put(28, 2, 1))
  try #require(put(22, 2, 1) && put(32, 8, 0) && put(40, 8, 128) && put(48, 8, 256))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  #expect(host.pinCount == 2)

  // INIT on request queue one: one readable header/input descriptor chained
  // to one writable output descriptor.
  let initFrame = fuseInput(
    opcode: 26, unique: 0x1122_3344_5566_7788,
    payload: initPayload(minor: 40, flags: 1 << 5))
  for (index, byte) in initFrame.enumerated() { host.bytes[512 + index] = byte }
  host.put(0, 512, 8)
  host.put(8, UInt64(initFrame.count), 4)
  host.put(12, 1, 2)
  host.put(14, 1, 2)
  host.put(16, 1024, 8)
  host.put(24, 256, 4)
  host.put(28, 2, 2)
  host.put(130, 1, 2)
  #expect(put(4096 + 4, 2, 1))
  #expect(host.load16Acquire(258) == 1)
  #expect(vword(host.bytes, 264, 4) == 80)
  #expect(vword(host.bytes, 1044, 4) == 34)

  // A one-way FORGET on hiprio queue zero completes with used length zero;
  // it neither needs nor accepts a second kick or a writable output half.
  let forget = fuseInput(opcode: 2, unique: 44, nodeid: 9, payload: [3, 0, 0, 0, 0, 0, 0, 0])
  for (index, byte) in forget.enumerated() { host.bytes[2048 + index] = byte }
  host.put(1536, 2048, 8)
  host.put(1544, UInt64(forget.count), 4)
  host.put(1548, 0, 2)
  host.put(1666, 1, 2)
  host.answers = [.reply([])]
  #expect(put(4096, 2, 0))
  #expect(host.load16Acquire(1730) == 1)
  #expect(vword(host.bytes, 1736, 4) == 0)
  #expect(host.requests.last?.opcode == 2 && host.requests.last?.highPriority == true)
}

@Test func virtioFsPciRetriesARetainedFrameWithItsExactBytes() throws {
  let host = FolderPort()
  let device = try #require(
    VirtioFS(queueSize: 4, requestQueues: 1, vectors: 3, tag: Array("shared".utf8), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 1) && put(32, 8, 0) && put(40, 8, 128) && put(48, 8, 256))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  #expect(host.pinCount == 1)

  // Initialize the session through request queue one.
  let initFrame = fuseInput(
    opcode: 26, unique: 0x1122_3344_5566_7788,
    payload: initPayload(minor: 40, flags: 1 << 5))
  for (index, byte) in initFrame.enumerated() { host.bytes[512 + index] = byte }
  host.put(0, 512, 8)
  host.put(8, UInt64(initFrame.count), 4)
  host.put(12, 1, 2)
  host.put(14, 1, 2)
  host.put(16, 1024, 8)
  host.put(24, 256, 4)
  host.put(28, 2, 2)
  host.put(132, 0, 2)
  host.put(130, 1, 2)
  #expect(put(4100, 2, 1))
  #expect(host.load16Acquire(258) == 1)

  // A lookup is refused by the folder service before effect. Its frame and
  // descriptor chain are still uncompleted driver memory, so both may then
  // be overwritten before the service becomes ready.
  let lookup = fuseInput(opcode: 1, unique: 9, nodeid: 1, payload: Array("file\0".utf8))
  for (index, byte) in lookup.enumerated() { host.bytes[640 + index] = byte }
  host.put(32, 640, 8)
  host.put(40, UInt64(lookup.count), 4)
  host.put(44, 1, 2)
  host.put(46, 3, 2)
  host.put(48, 1500, 8)
  host.put(56, 256, 4)
  host.put(60, 2, 2)
  host.put(134, 2, 2)
  host.put(130, 2, 2)
  host.answers = [.wait]
  #expect(put(4100, 2, 1))
  #expect(host.requests.count == 1 && host.requests[0].payload == Array("file\0".utf8))
  #expect(host.waiting.last?.0 == 1 && host.waiting.last?.1 == true)
  #expect(host.load16Acquire(258) == 1)

  let mutated = fuseInput(opcode: 1, unique: 9, nodeid: 1, payload: Array("evil\0".utf8))
  for (index, byte) in mutated.enumerated() { host.bytes[640 + index] = byte }
  host.put(32, 3000, 8)
  host.answers = [.reply([0xaa])]
  #expect(device.resume(queue: 1))
  #expect(host.requests.count == 2)
  #expect(host.requests.map(\.payload) == [Array("file\0".utf8), Array("file\0".utf8)])
  #expect(host.load16Acquire(258) == 2)
  #expect(vword(host.bytes, 268, 4) == 2 && vword(host.bytes, 272, 4) == 17)
  #expect(host.bytes[1516] == 0xaa)
}

@Test func virtioFsDaxPublishesSharedMemoryAndAccessesPinnedFileBytes() throws {
  let host = FolderPort()
  host.daxMapAlignment = 12
  host.daxResolution = .file(FuseDaxFile(file: 7, size: 16384, writable: true))
  host.daxBytes[7] = [UInt8](repeating: 0, count: 16384)
  host.daxBytes[7]?[4096] = 0xaa
  host.daxBytes[7]?[4097] = 0xbb
  host.daxBytes[7]?[4098] = 0xcc
  host.daxBytes[7]?[4099] = 0xdd
  let device = try #require(
    VirtioFS(
      queueSize: 8, requestQueues: 1, vectors: 3, tag: Array("shared".utf8), host: host,
      daxWindowSize: 8192, daxExtentLimit: 4, daxEpoch: 9))
  let dax = try #require(device.daxState)

  // One 24-byte virtio shared-memory capability is appended after MSI. It is
  // region ID zero in BAR zero, page-aligned after the transport registers.
  #expect(device.function.configRead(0xa5, 1) == 0xb4)
  #expect(device.function.configRead(0xb4, 4) == 0x0818_0009)
  #expect(device.function.configRead(0xb8, 4) == 0)
  #expect(device.function.configRead(0xbc, 4) == 0x3000)
  #expect(device.function.configRead(0xc0, 4) == 8192)
  #expect(device.function.configRead(0xc4, 4) == 0)
  #expect(device.function.configRead(0xc8, 4) == 0)

  let state = FuseSessionState()
  #expect(initialize(host, state: state, dax: dax) == .complete(80))
  #expect(state.daxMapAlignment == 12)
  #expect(vword(host.bytes, 1052, 4) & (1 << 26) != 0)
  #expect(vword(host.bytes, 1070, 2) == 12)

  let setup = fuseInput(
    opcode: 48, unique: 61, nodeid: 22,
    payload: setupMappingPayload(
      handle: .max, fileOffset: 4096, length: 8192, flags: 3, windowOffset: 0))
  #expect(
    VirtioFS.transfer(segments: post(host, setup), highPriority: false, host: host, state: state,
      dax: dax) == .complete(16))
  #expect(host.daxResolutions.count == 1)
  #expect(host.daxResolutions[0].0 == 22 && host.daxResolutions[0].1 == .max)
  #expect(host.daxResolutions[0].2)
  #expect(dax.window.live.count == 1)
  #expect(dax.window.live[0].start == 0 && dax.window.live[0].end == 8192)
  #expect(dax.window.live[0].file == 7 && dax.window.live[0].offset == 4096)
  #expect(host.installedDax.count == 1)

  // The BAR-relative window starts at 0x3000. CPU-memory reads and writes use
  // the pinned file offset, never guest-supplied path state or stale bytes.
  #expect(device.function.read(0x3000, 4) == 0xddcc_bbaa)
  #expect(device.function.write(0x3000, 4, 0x1122_3344))
  #expect(host.daxBytes[7]?[4096] == 0x44)
  #expect(host.daxBytes[7]?[4097] == 0x33)
  #expect(host.daxBytes[7]?[4098] == 0x22)
  #expect(host.daxBytes[7]?[4099] == 0x11)

  // Replacing the second half with a read-only mapping splits ownership and
  // rejects the write before any byte of a scalar store is committed.
  let readonly = fuseInput(
    opcode: 48, unique: 62, nodeid: 22,
    payload: setupMappingPayload(
      handle: .max, fileOffset: 0, length: 4096, flags: 2, windowOffset: 4096))
  #expect(
    VirtioFS.transfer(segments: post(host, readonly), highPriority: false, host: host,
      state: state, dax: dax) == .complete(16))
  #expect(dax.window.live.count == 2)
  host.daxBytes[7]?[0] = 0x5a
  #expect(device.function.read(0x4000, 1) == 0x5a)
  host.daxBytes[7]?[1] = 0
  #expect(!device.function.write(0x4000, 2, 0xffff))
  #expect(host.daxBytes[7]?[0] == 0x5a && host.daxBytes[7]?[1] == 0)

  // DESTROY ends handle and mapping authority. Unmapped window bytes are
  // undefined; this device deliberately never exposes stale file bytes there.
  host.answers = [.reply([])]
  let destroy = fuseInput(opcode: 38, unique: 63, nodeid: 1)
  #expect(
    VirtioFS.transfer(segments: post(host, destroy), highPriority: false, host: host,
      state: state, dax: dax) == .complete(16))
  #expect(!state.initialized && dax.window.live.isEmpty)
  #expect(device.function.read(0x3000, 4) == 0)
}

@Test func virtioFsDaxValidationBackpressureAndInstallFailureArePreEffect() {
  let host = FolderPort()
  host.daxMapAlignment = 12
  let dax = VirtioFSDaxState(size: 8192, align: 4096, extentLimit: 2, epoch: 3)
  let state = FuseSessionState()
  #expect(initialize(host, state: state, dax: dax) == .complete(80))

  func setup(length: UInt64 = 4096, flags: UInt64 = 3, window: UInt64 = 0) -> [UInt8] {
    fuseInput(
      opcode: 48, unique: 70, nodeid: 22,
      payload: setupMappingPayload(
        handle: .max, fileOffset: 4096, length: length, flags: flags, windowOffset: window))
  }
  host.daxResolution = .file(FuseDaxFile(file: 7, size: 8192, writable: true))

  // Malformed operation payloads are negative FUSE replies, not transport
  // corruption, and they never reach folder-handle resolution.
  #expect(
    VirtioFS.transfer(
      segments: post(host, setup(length: 1)), highPriority: false, host: host, state: state,
      dax: dax) == .complete(16))
  #expect(vword(host.bytes, 1028, 4) == UInt64(UInt32(0) &- 22))
  #expect(host.daxResolutions.isEmpty)
  #expect(
    VirtioFS.transfer(
      segments: post(host, setup(flags: 0)), highPriority: false, host: host, state: state,
      dax: dax) == .complete(16))
  #expect(vword(host.bytes, 1028, 4) == UInt64(UInt32(0) &- 22))
  #expect(host.daxResolutions.isEmpty)

  // Definite folder backpressure retains the descriptor before any window or
  // installation transition.
  host.daxResolution = .wait
  #expect(
    VirtioFS.transfer(
      segments: post(host, setup()), highPriority: false, host: host, state: state, dax: dax)
      == .waitForHost)
  #expect(host.daxResolutions.count == 1 && dax.window.live.isEmpty && host.installedDax.isEmpty)

  // A failed atomic pin installation leaves the prior (empty) extent set and
  // reports resource exhaustion rather than exposing an unpinned file range.
  host.daxResolution = .file(FuseDaxFile(file: 7, size: 8192, writable: true))
  host.failDaxInstall = true
  #expect(
    VirtioFS.transfer(
      segments: post(host, setup()), highPriority: false, host: host, state: state, dax: dax)
      == .complete(16))
  #expect(vword(host.bytes, 1028, 4) == UInt64(UInt32(0) &- 12))
  #expect(dax.window.live.isEmpty && host.installedDax.isEmpty)
}

@Test func virtioFsDaxRemoveMappingIsAtomicAndSplitsOnlyAfterValidation() throws {
  let host = FolderPort()
  host.daxMapAlignment = 12
  host.daxResolution = .file(FuseDaxFile(file: 7, size: 16384, writable: true))
  let dax = VirtioFSDaxState(size: 16384, align: 4096, extentLimit: 4, epoch: 4)
  let state = FuseSessionState()
  #expect(initialize(host, state: state, dax: dax) == .complete(80))
  let setup = fuseInput(
    opcode: 48, unique: 80, nodeid: 22,
    payload: setupMappingPayload(
      handle: .max, fileOffset: 0, length: 16384, flags: 2, windowOffset: 0))
  #expect(
    VirtioFS.transfer(segments: post(host, setup), highPriority: false, host: host, state: state,
      dax: dax) == .complete(16))
  try #require(dax.window.live.count == 1)

  // Overlapping removal ranges are order-dependent and therefore invalid as
  // one atomic batch. Neither the extent snapshot nor installed pins change.
  let overlapping = fuseInput(
    opcode: 49, unique: 81, nodeid: 22,
    payload: removeMappingPayload([(4096, 8192), (8192, 4096)]))
  #expect(
    VirtioFS.transfer(
      segments: post(host, overlapping), highPriority: false, host: host, state: state,
      dax: dax) == .complete(16))
  #expect(vword(host.bytes, 1028, 4) == UInt64(UInt32(0) &- 22))
  #expect(dax.window.live.count == 1 && host.installedDax.count == 1)

  // A valid middle removal splits the original extent into two disjoint
  // pinned extents in one response.
  let removeMiddle = fuseInput(
    opcode: 49, unique: 82, nodeid: 22, payload: removeMappingPayload([(4096, 4096)]))
  #expect(
    VirtioFS.transfer(
      segments: post(host, removeMiddle), highPriority: false, host: host, state: state,
      dax: dax) == .complete(16))
  #expect(vword(host.bytes, 1028, 4) == 0)
  try #require(dax.window.live.count == 2)
  #expect(dax.window.live[0].start == 0 && dax.window.live[0].end == 4096)
  #expect(dax.window.live[1].start == 8192 && dax.window.live[1].end == 16384)
  #expect(dax.window.live[1].offset == 8192)
  #expect(host.installedDax.count == 2)

  // A read-only extent rejects writes before committing even the first byte.
  let deviceState = dax
  let writePosition = UInt64(8192)
  #expect(deviceState.window.extent(at: writePosition)?.writable == false)
}

@Test func virtioFsDaxSessionReinitDropsEveryMapping() {
  let host = FolderPort()
  host.daxMapAlignment = 12
  host.daxResolution = .file(FuseDaxFile(file: 7, size: 8192, writable: true))
  let dax = VirtioFSDaxState(size: 4096, align: 4096, extentLimit: 1, epoch: 5)
  let state = FuseSessionState()
  #expect(initialize(host, state: state, dax: dax) == .complete(80))
  let setup = fuseInput(
    opcode: 48, unique: 90, nodeid: 22,
    payload: setupMappingPayload(
      handle: .max, fileOffset: 0, length: 4096, flags: 1, windowOffset: 0))
  #expect(
    VirtioFS.transfer(segments: post(host, setup), highPriority: false, host: host, state: state,
      dax: dax) == .complete(16))
  #expect(dax.window.live.count == 1)
  #expect(initialize(host, state: state, dax: dax) == .complete(80))
  #expect(host.sessionResets == 1 && dax.window.live.isEmpty)
}

/// What INIT tells the driver it may send and ask for, the device takes:
/// a write of the most bytes, and a read of the most, each a page to a
/// descriptor beside the headers as a driver lays them out. A driver of a
/// later minor, whose INIT is longer, is answered as well.
@Test func virtioFsTakesTheLargestRequestsItAdvertises() throws {
  let host = FolderPort()
  host.bytes = [UInt8](repeating: 0, count: 3 * 4096)
  host.recordRequests = true
  let state = FuseSessionState()
  var longInit = initPayload(minor: 39, flags: 1 << 5)
  longInit += [UInt8](repeating: 0, count: 48)
  let answered = VirtioFS.transfer(
    segments: post(host, fuseInput(opcode: 26, unique: 1, payload: longInit)),
    highPriority: false, host: host, state: state, dax: nil)
  #expect(answered == .complete(80) && state.initialized)
  let most = vword(host.bytes, 1060, 4)
  let pages = Int(vword(host.bytes, 1068, 2))
  #expect(most >= 4096 && UInt64(pages) * 4096 >= most)

  // WRITE: the header, the operation's fixed part, then the pages.
  var fixed: [UInt8] = []
  FuseByteOrder.little.append64(7, to: &fixed)
  FuseByteOrder.little.append64(0, to: &fixed)
  FuseByteOrder.little.append32(UInt32(most), to: &fixed)
  fixed += [UInt8](repeating: 0, count: 20)
  let header = Array(fuseInput(opcode: 16, unique: 2, payload: fixed).prefix(40))
  var input = header + fixed
  input.replaceSubrange(0..<4, with: (0..<4).map { UInt8(truncatingIfNeeded: (80 + most) >> ($0 * 8)) })
  for (index, byte) in input.enumerated() { host.bytes[128 + index] = byte }
  var write = [
    Segment(address: 128, length: 40, writable: false),
    Segment(address: 168, length: 40, writable: false),
  ]
  var left = most
  while left != 0 {
    write.append(Segment(address: 4096, length: min(left, 4096), writable: false))
    left -= min(left, 4096)
  }
  write.append(Segment(address: 1024, length: 16, writable: true))
  write.append(Segment(address: 1040, length: 8, writable: true))
  host.answers = [.reply([UInt8](repeating: 0, count: 8))]
  #expect(
    VirtioFS.transfer(segments: write, highPriority: false, host: host, state: state, dax: nil)
      == .complete(24))
  #expect(host.requests.last?.opcode == 16 && host.requests.last?.payload.count == 40 + Int(most))

  // READ: the reply's header, then the pages it fills.
  for (index, byte) in fuseInput(opcode: 15, unique: 3, payload: fixed).enumerated() {
    host.bytes[128 + index] = byte
  }
  var read = [
    Segment(address: 128, length: 40, writable: false),
    Segment(address: 168, length: 40, writable: false),
    Segment(address: 1024, length: 16, writable: true),
  ]
  left = most
  while left != 0 {
    read.append(Segment(address: 8192, length: min(left, 4096), writable: true))
    left -= min(left, 4096)
  }
  host.answers = [.reply([UInt8](repeating: 0x5a, count: Int(most)))]
  #expect(
    VirtioFS.transfer(segments: read, highPriority: false, host: host, state: state, dax: nil)
      == .complete(16 + most))
  #expect(host.bytes[8192] == 0x5a)
}
