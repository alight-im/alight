import Foundation
import NVMeDriver
import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinIPC

private final class NVMeModel: NVMeAccess {
  let q: QTest, base: UInt64, barBytes: UInt64, bias: UInt64, privateBytes: UInt64
  init(_ q: QTest, base: UInt64, bytes: UInt64, bias: UInt64, privateBytes: UInt64 = 0x6000) {
    self.q = q
    self.base = base
    barBytes = bytes
    self.bias = bias
    self.privateBytes = privateBytes
  }
  func register(_ offset: UInt64) -> UInt32 { UInt32(q.read("l", base + offset)) }
  func setRegister(_ offset: UInt64, _ value: UInt32) { q.write("l", base + offset, value) }
  private func privateFrame(_ addr: UInt64) -> UInt64 {
    precondition(
      ((bias + 0x100000)..<(bias + 0x100000 + privateBytes)).contains(addr) && addr % 4 == 0)
    return addr - bias
  }
  func load(_ addr: UInt64) -> UInt32 { UInt32(q.read("l", privateFrame(addr))) }
  func store(_ addr: UInt64, _ v: UInt32) { q.write("l", privateFrame(addr), v) }
  func acquire() {}
  func release() {}  // qtest commands complete in order
  func nowNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
  func pause() { _ = q.send("clock_step 1000000") }
}
private struct NVMeMqLane {
  let lba: UInt64, list: UInt64, data: UInt64
}

private func nvmeMqPattern(_ lane: UInt32) -> Data {
  let seed = lane == 0 ? 0xa5 : 0x3c
  return Data((0..<512).map { UInt8(truncatingIfNeeded: ($0 ^ seed) & 255) })
}

private func nvmeMqHex(_ data: Data) -> String {
  data.map { String(format: "%02x", $0) }.joined()
}

/// Publish one request on each hardware queue before polling either. NVMe
/// queue pairs complete independently, so completion order is not part of the
/// fixture: each lane must return exactly its own operation through its own
/// wire queue.
private func runNVMeMqPhase(
  _ q: QTest, io: NVMeModel, dev: inout NVMeController, channel: BlockMultiChannel,
  lanes: [NVMeMqLane], op: BlockOp, firstKey: UInt64
) throws {
  var operations: [(lane: UInt32, id: UInt64, key: UInt64)] = []
  for index in lanes.indices {
    let lane = UInt32(index)
    let fixture = lanes[index]
    let key = firstKey + UInt64(index)
    if op == .write {
      _ = q.send("write \(fixture.data) 512 0x" + nvmeMqHex(nvmeMqPattern(lane)))
    } else {
      _ = q.send("memset \(fixture.data) 512 0")
    }
    q.write("q", fixture.list, fixture.data)
    q.write("l", fixture.list + 8, 512)
    q.write("l", fixture.list + 12, 0)
    let id = try channel.submit(
      BlockCommand(op: op, lba: fixture.lba, blocks: 1, qos: .interactive, queue: lane),
      key: key, payload: BlockPayload(list: fixture.list, vectors: 1))
    var record = RingRecord()
    try q.require(
      channel.publish(queue: lane, record: &record) == id,
      "Scheduler published the wrong NVMe operation on queue \(lane)")
    try dev.submit(
      record,
      allows: { address, bytes, writable in
        (address == fixture.list && bytes == 16 && !writable)
          || (address == fixture.data && bytes == 512 && writable == (op == .read))
      },
      readVector: { address in
        guard q.read("l", address + 12) == 0 else { return nil }
        return BlockDmaVector(address: q.read("q", address), bytes: UInt32(q.read("l", address + 8)))
      })
    operations.append((lane: lane, id: id, key: key))
  }

  var completions: [UInt32: BlockCompletion] = [:]
  let deadline = ContinuousClock.now + .seconds(3)
  while completions.count < operations.count {
    for operation in operations where completions[operation.lane] == nil {
      if let done = try dev.poll(queue: operation.lane) {
        try q.require(
          done.id == operation.id && done.queue == operation.lane,
          "NVMe completion crossed hardware queues")
        completions[operation.lane] = done
      }
    }
    try q.require(.now < deadline, "NVMe multi-queue completion timed out")
    io.pause()
  }

  for operation in operations {
    try channel.finish(completions[operation.lane]!, id: operation.id, key: operation.key, bytes: 512) {
      $0 == operation.id
    }
  }
  if op == .read {
    for operation in operations {
      let fixture = lanes[Int(operation.lane)]
      try q.require(
        q.send("read \(fixture.data) 512") == "0x" + nvmeMqHex(nvmeMqPattern(operation.lane)),
        "NVMe queue \(operation.lane) readback bytes differ")
    }
  }
}

func testNVMeMultiQueue(binary: String, disk: URL) throws {
  do {
    let q = try QTest(
      binary: binary, machine: .x64, disk: disk, translated: false, neighbors: false,
      storage: .nvme)
    defer { q.close() }
    guard let node = q.pciNodes.first(where: { $0.device.deviceClass == 0x010802 }),
      case .pci(0, let bdf) = node.device.location
    else { throw Failure("No NVM Express function") }
    let (_, bars, sizes) = try assignTestBars(q, bdf: bdf, identity: UInt32(node.device.identity))
    let io = NVMeModel(q, base: bars[0], bytes: sizes[0], bias: 0, privateBytes: 0x9000)
    guard
      let extra = NVMeIOQueuePages(
        submission: 0x106000, completion: 0x107000, prpLists: [0x108000]),
      let pages = NVMePages(
        adminSubmission: 0x100000, adminCompletion: 0x101000,
        submission: 0x102000, completion: 0x103000,
        identify: 0x104000, prpLists: [0x105000], ioQueues: [extra])
    else { throw Failure("Invalid two-queue NVMe page composition") }
    var dev = try NVMeController.start(io, pages: pages, depth: 2, epoch: 1) {
      $0.count == 1 ? $0[0] : nil
    }
    try q.require(dev.queueCount == 2, "QEMU did not establish both NVMe I/O queue pairs")
    let channel = BlockMultiChannel(limits: dev.limits, queueCount: 2)
    let lanes = [
      NVMeMqLane(lba: 7, list: 0x143000, data: 0x141000),
      NVMeMqLane(lba: 9, list: 0x153000, data: 0x151000),
    ]
    try runNVMeMqPhase(
      q, io: io, dev: &dev, channel: channel, lanes: lanes, op: .write, firstKey: 1)
    try runNVMeMqPhase(
      q, io: io, dev: &dev, channel: channel, lanes: lanes, op: .read, firstKey: 11)

    // Flush is device-wide but still travels through exactly the hardware
    // queue its ring record names. Queue zero therefore proves a zero-length
    // command beside the multi-queue data path and makes the backing-file
    // check below a durability check rather than a write-cache accident.
    var flushRecord = RingRecord()
    let flushID = try channel.submit(
      BlockCommand(op: .flush, lba: 0, blocks: 0, qos: .interactive, queue: 0),
      key: 21, payload: BlockPayload())
    try q.require(
      channel.publish(queue: 0, record: &flushRecord) == flushID,
      "Flush did not reach NVMe queue zero's ring")
    try dev.submit(flushRecord, allows: { _, _, _ in false }, readVector: { _ in nil })
    let deadline = ContinuousClock.now + .seconds(3)
    var flushDone: BlockCompletion?
    while flushDone == nil {
      flushDone = try dev.poll(queue: 0)
      try q.require(.now < deadline, "NVMe multi-queue flush timed out")
      io.pause()
    }
    try q.require(
      flushDone?.queue == 0, "NVMe flush completed on the wrong hardware queue")
    try channel.finish(flushDone!, id: flushID, key: 21, bytes: 0) { $0 == flushID }
    try q.require(channel.notifications == 5, "Expected one wake per NVMe multi-queue operation")
    try dev.shutdown(timeoutNs: 2_000_000_000)
    try q.require(io.register(28) & 1 == 0, "NVMe still ready after multi-queue shutdown")
  }
  var expected = Data(repeating: 0x6c, count: 1 << 20)
  for lane in 0..<UInt32(2) {
    let offset = Int(lane == 0 ? 7 : 9) * 512
    expected.replaceSubrange(offset..<offset + 512, with: nvmeMqPattern(lane))
  }
  guard try Data(contentsOf: disk) == expected else {
    throw Failure("NVMe multi-queue backing disk differs")
  }
}

func testNVMe(binary: String, disk: URL, translated: Bool, discard: Bool = false,
              volume: NVMeVolumeScenario? = nil) throws {
  let pattern = (0..<12288).map { UInt8(truncatingIfNeeded: ($0 &* 37) ^ ($0 >> 8)) }
  let trace = disk.appendingPathExtension("trace")
  defer { if discard { try? FileManager.default.removeItem(at: trace) } }
  do {
    let q = try QTest(
      binary: binary, machine: .x64, disk: disk, translated: translated, neighbors: false,
      extraDevices: discard ? ["-D", trace.path, "-trace", "pci_nvme_dsm*"] : volume?.devices ?? [],
      storage: .nvme, unmap: discard
    )
    defer { q.close() }
    guard let node = q.pciNodes.first(where: { $0.device.deviceClass == 0x010802 }),
      case .pci(0, let bdf) = node.device.location
    else { throw Failure("No NVM Express function") }
    let dma =
      translated
      ? try TranslatedDisk(
        q, requester: bdf,
        queues: [
          (0x100000, .deviceRead), (0x101000, .deviceWrite),
          (0x102000, .deviceRead), (0x103000, .deviceWrite),
          (0x104000, .deviceWrite), (0x105000, .deviceRead),
        ]) : nil
    let bias = dma?.bias ?? 0
    let (_, bars, sizes) = try assignTestBars(q, bdf: bdf, identity: UInt32(node.device.identity))
    let io = NVMeModel(q, base: bars[0], bytes: sizes[0], bias: bias)
    let pages = NVMePages(
      adminSubmission: bias + 0x100000, adminCompletion: bias + 0x101000,
      submission: bias + 0x102000, completion: bias + 0x103000,
      identify: bias + 0x104000, prpLists: [bias + 0x105000])!
    var dev = try NVMeController.start(io, pages: pages, depth: 2, epoch: 1) {
      $0.count == 1 ? $0[0] : nil
    }
    try q.require(
      dev.limits.capacity == 2048 && dev.limits.blockBytes == 512 && dev.limits.zero,
      "Missing expected namespace geometry or Write Zeroes support")
    let channel = BlockChannel(limits: dev.limits)
    if let volume, let dma {
      try volume.run(q, controller: &dev, dma: dma, channel: channel)
      try dev.shutdown(timeoutNs: 2_000_000_000)
      try q.require(io.register(28) & 1 == 0, "NVMe still ready after volume stop")
      try dma.close(q)
      return
    }
    if discard {
      try q.require(dev.limits.discard && dev.maxDiscardBlocks >= 8,
        "No eight-LBA Dataset Management range: limit \(dev.maxDiscardBlocks)")
    }
    let first: UInt64 = 0x111f00
    let spans: [(UInt64, Int)] = [(first, 256), (0x116000, 8192), (0x10c000, 3840)]
    let dataPages: [UInt64] = [0x111000, 0x116000, 0x117000, 0x10c000]
    let readDelta: UInt64 = translated ? 0x40000 : 0
    let list: UInt64 = 0x120000
    var guardAddrs: [UInt64] = []
    var offset = 0
    for (i, span) in spans.enumerated() {
      let (addr, n) = span
      let at = list + UInt64(i * 16)
      q.write("q", at, bias + addr)
      q.write("l", at + 8, UInt32(n))
      q.write("l", at + 12, 0)
      guardAddrs += [addr - 1, addr + UInt64(n)]
      _ = q.send(
        "b64write \(addr) \(n) " + Data(pattern[offset..<offset + n]).base64EncodedString())
      offset += n
    }
    for g in guardAddrs { q.write("b", g, 0xcd) }
    for (stamp, vector, permission) in [
      (UInt64(2), first, true), (1, 0x100000, true), (1, first, false),
    ] {
      let req = BlockRequest(
        id: 9, epoch: stamp, lba: 0, blocks: 1, queue: 0, op: .read, qos: .standard,
        payload: BlockPayload(list: list, vectors: 1))!
      do {
        try dev.submit(
          req.record(), allows: { addr, _, _ in addr == list || permission },
          readVector: { _ in BlockDmaVector(address: bias + vector, bytes: 512) })
        throw Failure("Accepted stale epoch, queue alias or denied DMA")
      } catch NVMeError.configuration {}
    }
    var key: UInt64 = 0
    for (lba, blocks): (UInt64, UInt64) in [(0, 9), (dev.limits.capacity - 1, 2)] {
      let request = BlockRequest(
        id: 10, epoch: 1, lba: lba, blocks: blocks, queue: 0,
        op: .zero, qos: .standard, payload: BlockPayload())!
      do {
        try dev.submit(request.record(), allows: { _, _, _ in false }, readVector: { _ in nil })
        throw Failure("Accepted out-of-range or oversize Write Zeroes")
      } catch NVMeError.configuration {}
    }
    let commands: [(BlockOp, UInt64, UInt64)] = [(.fua, 23, 24), (.zero, 25, 3)]
      + (discard ? [(.discard, 64, 8)] : []) + [(.flush, 0, 0), (.read, 23, 24)]
    for (op, lba, blocks) in commands {
      key += 1
      let data = op == .fua || op == .read
      if op == .read {
        for (addr, n) in spans {
          if translated { _ = q.send("memset \(addr) \(n) 0xa7") }
          _ = q.send("memset \(addr+readDelta) \(n) 0")
        }
        for addr in guardAddrs { q.write("b", addr + readDelta, 0xcd) }
      }
      if data, let dma {
        for page in dataPages {
          try dma.mapData(
            page: page, frame: page + (op == .read ? readDelta : 0),
            access: op == .read ? .deviceWrite : .deviceRead)
        }
      }
      var record = RingRecord()
      let id = try channel.request(
        BlockCommand(
          op: op, lba: lba, blocks: blocks, qos: .interactive, queue: 0),
        key: key,
        payload: data ? BlockPayload(list: list, vectors: 3) : BlockPayload(), record: &record)
      try dev.submit(
        record,
        allows: { a, n, w in
          data
            && ((a == list && n == 48 && !w)
              || (w == (op == .read) && spans.contains { a == bias + $0.0 && n == UInt64($0.1) }))
        },
        readVector: { at in
          guard q.read("l", at + 12) == 0 else { return nil }
          return BlockDmaVector(address: q.read("q", at), bytes: UInt32(q.read("l", at + 8)))
        })
      let end = ContinuousClock.now + .seconds(3)
      while true {
        if let packet = try dev.poll() {
          try channel.finish(packet, id: id, key: key, bytes: data ? UInt64(pattern.count) : 0) {
            guard $0 == id else { return false }
            guard let dma, data else { return true }
            return dataPages.allSatisfy { page in
              dma.retireData(page: page, frame: page + (op == .read ? readDelta : 0))
            }
          }
          break
        }
        try q.require(.now < end, "NVMe I/O timed out")
        io.pause()
      }
    }
    var readback = Data()
    for (addr, n) in spans {
      if translated {
        try q.require(
          Data(base64Encoded: q.send("b64read \(addr) \(n)")) == Data(repeating: 0xa7, count: n),
          "NVMe read touched retired source frame")
      }
      guard let chunk = Data(base64Encoded: q.send("b64read \(addr+readDelta) \(n)")),
        chunk.count == n
      else {
        throw Failure("Short NVMe DMA readback")
      }
      readback.append(chunk)
    }
    var afterZero = Data(pattern)
    afterZero.resetBytes(in: 2 * 512..<5 * 512)
    try q.require(
      readback == afterZero
        && channel.notifications == commands.count
        && guardAddrs.allSatisfy { q.read("b", $0) == 0xcd && q.read("b", $0 + readDelta) == 0xcd },
      "NVMe DMA readback/guard mismatch")
    try dev.shutdown(timeoutNs: 2_000_000_000)
    try q.require(io.register(28) & 1 == 0, "NVMe still ready after shutdown")
    if let dma {
      try q.require(
        dma.retired == 8 && q.read("l", 0xfed9_0034) == 0,
        "Missing NVMe mapping retirements or VT-d fault")
      try dma.close(q)
    }
  }
  var expected = Data(repeating: 0x6c, count: 1 << 20)
  expected.replaceSubrange(23 * 512..<47 * 512, with: pattern)
  expected.resetBytes(in: 25 * 512..<28 * 512)
  let result = try Data(contentsOf: disk)
  if discard {
    let events = try String(contentsOf: trace, encoding: .utf8).split(separator: "\n")
    let deallocations = events.filter { $0.contains("pci_nvme_dsm_deallocate ") }
    guard deallocations.count == 1, deallocations[0].hasSuffix("slba 64 nlb 8"),
      events.contains(where: { $0.hasSuffix("pci_nvme_dsm nr 1 attr 0x4") }),
      !events.contains(where: { $0.contains("pci_nvme_dsm_single_range_limit_exceeded") }),
      result.count == expected.count,
      result.prefix(64 * 512) == expected.prefix(64 * 512),
      result[(72 * 512)...] == expected[(72 * 512)...]
    else { throw Failure("DSM trace, extent or adjacent backing bytes did not match") }
  } else if result != expected {
    throw Failure("NVMe persisted the wrong blocks")
  }
}
