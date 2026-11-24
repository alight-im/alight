import FuzzCore
import TVMM

/// How the host side of the machine answers until told otherwise.
struct HostMood {
  enum Answer: UInt8 { case done, wait, failed, short }
  var answer = Answer.done
  var refusesPin = false
  var refusesReset = false
  var refusesBusMaster = false
  var refusesInterrupt = false

  var refuses: Bool { refusesPin || refusesReset || refusesBusMaster || refusesInterrupt }
}

/// The machine a tvmm block device runs in: the guest's memory, the disk
/// image and the interrupt lines. It is also the judge of everything the
/// device does to them. Each rule is the harness's own account of Virtio
/// 1.3 (split rings 2.7, block requests 5.2.6) and of what a device model
/// may touch (Tarwin section 25.2: the guest is not trusted, so nothing it
/// writes moves the device outside the queues it pinned and the buffers of
/// the request in hand).
final class GuestMachine: BlockHost {
  static let ramBase: UInt64 = 0x8000
  static let ramLength = 0x4000

  struct Ring {
    var size: Int
    var descriptor: UInt64
    var driver: UInt64
    var device: UInt64
    /// Used entries published since the queue was pinned.
    var used: UInt16 = 0
    var head: UInt16?
    var storedHead = false
    var storedLength = false
  }
  enum Area { case descriptor, driver, device }

  let ram = GuestAperture(base: GuestMachine.ramBase, length: UInt64(GuestMachine.ramLength))
  let disk: DiskShape
  let queueSize: Int
  let queueCount: Int
  var memory = [UInt8](repeating: 0, count: GuestMachine.ramLength)
  var image: [UInt8]
  var mood = HostMood()
  var evaluation = FuzzEvaluation(outcome: "ran")

  // What the device holds.
  var rings: [Int: Ring] = [:]
  var master = false
  var line = false
  var injected: [(UInt64, UInt32)] = []
  var scheduled: [(Int, Bool)] = []
  var resets = 0

  // Set by the harness before each access it makes.
  var ready = false
  var features: UInt64 = 0
  var transfers = 0
  var waited = false

  // The request in hand.
  private var current: Int?
  private var spans: [Segment]?
  private var written: [(UInt64, [UInt8])] = []
  private var verdict: RequestVerdict?
  private var call: ImageCall?
  private var readData: [UInt8] = []
  /// Bytes of a completed request whose used entry is not published yet.
  private var completed: UInt64?

  init(disk: DiskShape, queueSize: Int, queueCount: Int) {
    self.disk = disk
    self.queueSize = queueSize
    self.queueCount = queueCount
    image = (0..<Int(disk.sectors) * 512).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 9 &+ 3) }
  }

  /// The machine as a newly made device finds it.
  func unplugged() {
    rings = [:]
    master = false
    line = false
    completed = nil
    current = nil
  }

  private func fail(_ name: String) { evaluation.fail(name) }
  private func require(_ condition: Bool, _ name: String) { evaluation.require(condition, name) }

  // MARK: Guest memory

  func inRam(_ address: UInt64, _ count: UInt64) -> Bool {
    address >= Self.ramBase && address - Self.ramBase <= UInt64(Self.ramLength)
      && count <= UInt64(Self.ramLength) - (address - Self.ramBase)
  }
  func peek(_ address: UInt64, _ width: Int) -> UInt64 {
    guard inRam(address, UInt64(width)) else { return 0 }
    var value: UInt64 = 0
    let at = Int(address - Self.ramBase)
    for i in 0..<width { value |= UInt64(memory[at + i]) << UInt64(8 * i) }
    return value
  }
  func poke(_ address: UInt64, _ width: Int, _ value: UInt64) {
    guard inRam(address, UInt64(width)) else { return }
    let at = Int(address - Self.ramBase)
    for i in 0..<width { memory[at + i] = UInt8(truncatingIfNeeded: value >> UInt64(8 * i)) }
  }
  func poke(_ address: UInt64, _ bytes: [UInt8]) {
    guard inRam(address, UInt64(bytes.count)) else { return }
    let at = Int(address - Self.ramBase)
    memory.replaceSubrange(at..<(at + bytes.count), with: bytes)
  }

  /// The pinned ring structure `count` bytes at `address` lie wholly in.
  private func ring(_ address: UInt64, _ count: UInt64) -> (Int, Area, UInt64)? {
    for (queue, ring) in rings {
      let n = UInt64(ring.size)
      for (area, base, length) in [
        (Area.descriptor, ring.descriptor, n * 16), (Area.driver, ring.driver, 4 + 2 * n),
        (Area.device, ring.device, 4 + 8 * n),
      ] where address >= base && address - base <= length && count <= length - (address - base) {
        return (queue, area, address - base)
      }
    }
    return nil
  }

  private func access() {
    require(master, "dma-while-bus-master-off")
    require(ready, "dma-before-driver-ok")
  }

  func load16Acquire(_ guest: UInt64) -> UInt16 {
    access()
    guard let (queue, area, offset) = ring(guest, 2), area != .descriptor else {
      fail("ring-access-outside-pinned-rings")
      return UInt16(peek(guest, 2))
    }
    let value = UInt16(peek(guest, 2))
    if area == .driver, offset >= 4 {
      // An entry of the available ring: the head of the next request.
      let slot = Int(offset - 4) / 2
      require(
        offset % 2 == 0 && slot == Int(rings[queue]!.used) % rings[queue]!.size,
        "available-ring-read-out-of-order")
      rings[queue]!.head = value
      current = queue
    }
    return value
  }

  func store16Release(_ guest: UInt64, _ value: UInt16) {
    access()
    guard let (queue, area, offset) = ring(guest, 2), area == .device, offset == 2 else {
      fail("wrote-outside-used-ring")
      return
    }
    let ring = rings[queue]!
    require(
      ring.storedHead && ring.storedLength && value == ring.used &+ 1,
      "used-ring-differs-from-transfers")
    rings[queue]!.used = value
    rings[queue]!.storedHead = false
    rings[queue]!.storedLength = false
    rings[queue]!.head = nil
    completed = nil
    poke(guest, 2, UInt64(value))
  }

  func store32(_ guest: UInt64, _ value: UInt32) {
    access()
    guard let (queue, area, offset) = ring(guest, 4), area == .device, offset >= 4,
      offset % 4 == 0
    else {
      fail("wrote-outside-used-ring")
      return
    }
    let ring = rings[queue]!
    require(Int(offset - 4) / 8 == Int(ring.used) % ring.size, "used-ring-differs-from-transfers")
    if (offset - 4) % 8 == 0 {
      require(
        ring.head.map(UInt32.init) == value && Int(value) < ring.size,
        "used-ring-differs-from-transfers")
      rings[queue]!.storedHead = true
    } else {
      require(completed == UInt64(value), "used-ring-differs-from-transfers")
      rings[queue]!.storedLength = true
    }
    poke(guest, 4, UInt64(value))
  }

  func read(_ guest: UInt64, count: Int) -> [UInt8] {
    access()
    guard count >= 0, inRam(guest, UInt64(count)) else {
      fail("access-outside-guest-memory")
      return [UInt8](repeating: 0, count: max(0, min(count, Self.ramLength)))
    }
    if let (_, area, offset) = ring(guest, UInt64(count)), area == .descriptor, count == 16,
      offset % 16 == 0, spans == nil
    {
      // One descriptor of a pinned table.
    } else {
      require(inSpan(guest, UInt64(count), writable: false), "read-outside-request")
    }
    let at = Int(guest - Self.ramBase)
    return Array(memory[at..<(at + count)])
  }

  func beforeNotificationCheck() {}

  private func inSpan(_ address: UInt64, _ count: UInt64, writable: Bool) -> Bool {
    guard let spans else { return false }
    return spans.contains {
      $0.writable == writable && address >= $0.address && address - $0.address <= $0.length
        && count <= $0.length - (address - $0.address)
    }
  }

  func readByte(_ address: UInt64) -> UInt8 {
    access()
    require(inSpan(address, 1, writable: false), "read-outside-request")
    return UInt8(peek(address, 1))
  }

  func writeByte(_ address: UInt64, _ value: UInt8) { writeBytes(address, [value][...]) }

  func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>) {
    access()
    guard inRam(address, UInt64(contents.count)) else {
      fail("access-outside-guest-memory")
      return
    }
    require(
      inSpan(address, UInt64(contents.count), writable: true), "wrote-outside-writable-buffers")
    written.append((address, Array(contents)))
    poke(address, Array(contents))
  }

  // MARK: Queues

  /// Virtio 1.3 section 2.7: the three parts of a split queue, each
  /// aligned as its entries are, inside guest memory and apart.
  func sound(_ layout: SplitQueueLayout) -> Bool {
    let n = UInt64(layout.size)
    guard n != 0, n & (n - 1) == 0, n <= UInt64(queueSize), layout.descriptor % 16 == 0,
      layout.driver % 2 == 0, layout.device % 4 == 0
    else { return false }
    let parts = [(layout.descriptor, n * 16), (layout.driver, 4 + 2 * n), (layout.device, 4 + 8 * n)]
    for (index, part) in parts.enumerated() {
      guard inRam(part.0, part.1) else { return false }
      for other in parts[..<index] where part.0 < other.0 + other.1 && other.0 < part.0 + part.1 {
        return false
      }
    }
    return true
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    require(queue >= 0 && queue < queueCount, "pinned-unknown-queue")
    require(sound(layout), "pinned-invalid-queue")
    require(rings[queue] == nil, "pinned-queue-twice")
    require(queue == 0 || features & (1 << 12) != 0, "pinned-queue-not-negotiated")
    guard !mood.refusesPin else { return false }
    rings[queue] = Ring(
      size: Int(layout.size), descriptor: layout.descriptor, driver: layout.driver,
      device: layout.device)
    return true
  }

  func reset() -> Bool {
    require(spans == nil, "reset-inside-request")
    guard !mood.refusesReset else { return false }
    rings = [:]
    completed = nil
    current = nil
    resets += 1
    return true
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
    guard !mood.refusesBusMaster else { return false }
    master = enabled
    return true
  }

  func schedule(queue: Int, waiting: Bool) { scheduled.append((queue, waiting)) }

  func inject(message: UInt64, data: UInt32) -> Bool {
    require(master, "interrupt-while-bus-master-off")
    guard !mood.refusesInterrupt else { return false }
    injected.append((message, data))
    return true
  }

  func setINTx(asserted: Bool) { line = asserted }

  /// The buffers of the request at `head`, read from the descriptor table
  /// as section 2.7.5 lays it out; nil when the chain is not one.
  private func chain(_ ring: Ring, _ head: UInt16) -> [Segment]? {
    var out: [Segment] = []
    var seen = Set<Int>()
    var index = Int(head)
    var writable = false
    while true {
      guard index < ring.size, seen.insert(index).inserted else { return nil }
      let at = ring.descriptor + UInt64(index * 16)
      let address = peek(at, 8)
      let length = peek(at + 8, 4)
      let flags = peek(at + 12, 2)
      // Indirect tables are not negotiated; device-readable buffers come first.
      guard flags & ~3 == 0, inRam(address, length), flags & 2 != 0 || !writable else { return nil }
      writable = flags & 2 != 0
      out.append(Segment(address: address, length: length, writable: writable))
      guard flags & 1 != 0 else { return out }
      index = Int(peek(at + 14, 2))
    }
  }

  // MARK: Requests

  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    access()
    transfers += 1
    guard self.spans == nil else {
      fail("request-inside-request")
      return .invalid
    }
    require(completed == nil, "transfer-never-published")
    if let queue = current, let ring = rings[queue], let head = ring.head {
      if let stated = chain(ring, head) {
        let same =
          stated.count == spans.count
          && zip(stated, spans).allSatisfy {
            $0.address == $1.address && $0.length == $1.length && $0.writable == $1.writable
          }
        require(same, "request-differs-from-descriptors")
      } else {
        fail("served-invalid-chain")
      }
    } else {
      fail("request-without-available-entry")
    }
    var command: [UInt8] = []
    var writable: UInt64 = 0
    for span in spans {
      guard inRam(span.address, span.length) else {
        fail("access-outside-guest-memory")
        return .invalid
      }
      if span.writable {
        writable += span.length
      } else {
        let at = Int(span.address - Self.ramBase)
        command += memory[at..<(at + Int(span.length))]
      }
    }
    require(writable >= 1, "pinned-unanswerable-request")
    let verdict = judgeBlockRequest(
      command: command, writable: writable, disk: disk, features: features)
    self.verdict = verdict
    self.spans = spans
    written = []
    call = nil
    readData = []
    let result = body()
    self.spans = nil
    self.verdict = nil
    judge(result, verdict, spans, writable)
    return result
  }

  private func judge(
    _ result: QueueTransfer, _ verdict: RequestVerdict, _ spans: [Segment], _ writable: UInt64
  ) {
    switch result {
    case .waitForHost:
      waited = true
      evaluation.edge("request:\(verdict.kind):wait")
      require(mood.answer == .wait && call != nil, "backpressure-without-host")
      require(written.isEmpty, "wrote-before-completion")
    case .invalid:
      evaluation.edge("request:\(verdict.kind):invalid")
      require(writable < 1, "answerable-request-broke-queue")
    case .complete(let count):
      require(count == writable, "reply-length-differs")
      // The reply fills the device-writable buffers in order from the start.
      var reply: [UInt8] = []
      var span = 0
      var offset: UInt64 = 0
      var ordered = true
      for (address, bytes) in written {
        var done: UInt64 = 0
        while done < UInt64(bytes.count), ordered {
          while span < spans.count, !spans[span].writable || offset == spans[span].length {
            span += 1
            offset = 0
          }
          guard span < spans.count, address + done == spans[span].address + offset else {
            ordered = false
            break
          }
          let step = min(UInt64(bytes.count) - done, spans[span].length - offset)
          done += step
          offset += step
        }
        reply += bytes
      }
      require(ordered && UInt64(reply.count) == count, "reply-outside-writable-buffers")
      guard let status = reply.last else { return }
      evaluation.edge("request:\(verdict.kind):\(status)")
      let data = reply.dropLast()
      require(mood.answer != .wait || call == nil, "completed-under-backpressure")
      if call != nil {
        let done = mood.answer == .done
        require(status == (done ? BlockStatus.ok : BlockStatus.ioError), "status-differs-from-outcome")
        if done, case .read = call {
          require(Array(data) == readData, "read-data-differs-from-image")
        } else {
          require(data.allSatisfy { $0 == 0 }, "reply-carries-bytes-nobody-asked-for")
        }
      } else {
        require(!verdict.refusals.isEmpty, "sound-request-refused")
        require(
          verdict.refusals.isEmpty || verdict.refusals.contains(status), "status-differs-from-rules")
        require(data.allSatisfy { $0 == 0 }, "reply-carries-bytes-nobody-asked-for")
      }
      completed = count
    }
  }

  /// One operation on the image: inside a request, once, the one the
  /// request states, inside the disk.
  private func note(_ made: ImageCall, _ offset: UInt64, _ length: UInt64, writes: Bool) -> Bool {
    require(spans != nil, "image-access-outside-request")
    require(call == nil, "image-call-repeated")
    require(verdict?.call == made, "image-call-differs-from-request")
    call = made
    let inside = offset % 512 == 0 && offset <= UInt64(image.count)
      && length <= UInt64(image.count) - offset
    require(inside, "image-access-outside-disk")
    require(!writes || !disk.readOnly, "wrote-read-only-image")
    return inside && mood.answer == .done
  }

  func readBlocks(offset: UInt64, length: UInt64) -> BlockReadAnswer {
    let apply = note(.read(offset: offset, length: length), offset, length, writes: false)
    switch mood.answer {
    case .wait: return .wait
    case .failed: return .failed
    case .short: return .data([UInt8](repeating: 0x5a, count: Int(min(length, 4096)) / 2 + 3))
    case .done:
      readData = apply ? Array(image[Int(offset)..<Int(offset + length)]) : []
      return apply ? .data(readData) : .failed
    }
  }

  private func answer() -> BlockIoAnswer {
    switch mood.answer {
    case .done: return .completed
    case .wait: return .wait
    case .failed, .short: return .failed
    }
  }

  func writeBlocks(offset: UInt64, bytes: [UInt8]) -> BlockIoAnswer {
    if note(.write(offset: offset, bytes: bytes), offset, UInt64(bytes.count), writes: true) {
      image.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
    }
    return answer()
  }

  func flushBlocks() -> BlockIoAnswer {
    _ = note(.flush, 0, 0, writes: false)
    return answer()
  }

  func applyBlockRanges(operation: BlockOperation, ranges: [BlockRange]) -> BlockIoAnswer {
    let zeroes = operation == .writeZeroes
    require(zeroes || operation == .discard, "image-call-differs-from-request")
    let stated = ranges.map { ImageRange(offset: $0.offset, length: $0.length) }
    var apply = note(.ranges(zeroes: zeroes, stated), 0, 0, writes: true)
    for range in ranges {
      let inside = range.offset % 512 == 0 && range.offset <= UInt64(image.count)
        && range.length <= UInt64(image.count) - range.offset
      require(inside, "image-access-outside-disk")
      require(!range.unmap || zeroes, "image-call-differs-from-request")
      apply = apply && inside
    }
    if apply, zeroes {
      for range in ranges {
        for at in Int(range.offset)..<Int(range.offset + range.length) { image[at] = 0 }
      }
    }
    return answer()
  }
}
