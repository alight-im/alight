import FuzzCore
import TVMM

/// How the folder service and the machine answer until told otherwise.
struct FsMood {
  enum Request: UInt8 { case reply, error, zeroError, hugeError, wait, oversize }
  var request = Request.reply
  var replySize = 8
  var errorCode: UInt32 = 2
  var reset = FuseSessionResetAnswer.completed
  var resolveWaits = false
  var refusesInstall = false
  var refusesPin = false
  var refusesReset = false
  var refusesInterrupt = false

  var refuses: Bool { refusesPin || refusesReset || refusesInterrupt }
}

/// A file the folder service can pin into the window.
struct FsFile {
  var writable: Bool
  var bytes: [UInt8]
}

/// The machine a tvmm virtio-fs device runs in: the guest's memory, the
/// folder service with its files, the pins behind the DAX window and the
/// interrupt lines. It is also the judge of everything the device does to
/// them: the rings (Virtio 1.3 section 2.7), what a frame is owed
/// (`judgeFuseFrame`), and that nothing a guest writes moves the device
/// outside the queues it pinned, the buffers of the request in hand and
/// the files the service resolved for it (Tarwin section 25.2).
final class FsMachine: FileSystemHost {
  static let ramBase: UInt64 = 0x8000

  struct Ring {
    var size: Int
    var descriptor: UInt64
    var driver: UInt64
    var device: UInt64
    var used: UInt16 = 0
    var head: UInt16?
    var storedHead = false
    var storedLength = false
  }
  enum Area { case descriptor, driver, device }

  let ramLength: Int
  let ram: GuestAperture
  let queueSize: Int
  let queueCount: Int
  let windowSize: UInt64
  let hostBits: Int?
  let extentLimit: Int
  let fuseInitFlags: UInt32
  var daxMapAlignment: UInt16? { hostBits.map(UInt16.init) }

  var memory: [UInt8]
  var files: [UInt64: FsFile] = [:]
  var mood = FsMood()
  var evaluation = FuzzEvaluation(outcome: "ran")

  // What the device holds.
  var rings: [Int: Ring] = [:]
  var master = false
  var line = false
  var injected: [(UInt64, UInt32)] = []
  var scheduled: [(Int, Bool)] = []

  // The session and the window as the frames so far leave them.
  var session: FsSessionModel?
  var units: [UInt64: FsUnit] = [:]
  /// The extents the folder service holds pins for.
  var pins: [DaxExtent] = []
  var advertisedWrite: UInt64 = 0
  var advertisedPages: UInt64 = 0

  // Set by the harness before each access it makes.
  var ready = false
  var transfers = 0
  var waited = false
  var broke = false
  var windowAccess = false
  var daxReads = 0
  var daxWrites: [(UInt64, UInt64, UInt8)] = []

  // The request in hand.
  private var current: Int?
  private var spans: [Segment]?
  private var written: [(UInt64, [UInt8])] = []
  private var verdict: FsVerdict?
  private var completed: UInt64?
  private var resetCalls = 0
  private var resetAnswer: FuseSessionResetAnswer?
  private var requests: [(FsRequest, UInt64)] = []
  private var answer: FuseHostAnswer?
  private var resolves: [(UInt64, UInt64, Bool)] = []
  private var resolution: FuseDaxResolution?
  private var installs: [Bool] = []

  init(
    large: Bool, queueSize: Int, queueCount: Int, windowSize: UInt64, hostBits: Int?,
    extentLimit: Int, flags: UInt32
  ) {
    ramLength = large ? 0x12_0000 : 0x4000
    ram = GuestAperture(base: Self.ramBase, length: UInt64(ramLength))
    self.queueSize = queueSize
    self.queueCount = queueCount
    self.windowSize = windowSize
    self.hostBits = hostBits
    self.extentLimit = extentLimit
    fuseInitFlags = flags
    memory = [UInt8](repeating: 0, count: ramLength)
    for (file, size, writable) in [(11, 0x4000, true), (12, 0x2000, false), (13, 0x2000, false), (14, 0x1800, true)] {
      files[UInt64(file)] = FsFile(
        writable: writable,
        bytes: (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ $0 >> 8 &+ file) })
    }
  }

  private func fail(_ name: String) { evaluation.fail(name) }
  private func require(_ condition: Bool, _ name: String) { evaluation.require(condition, name) }

  // MARK: Guest memory

  func inRam(_ address: UInt64, _ count: UInt64) -> Bool {
    address >= Self.ramBase && address - Self.ramBase <= UInt64(ramLength)
      && count <= UInt64(ramLength) - (address - Self.ramBase)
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
      return [UInt8](repeating: 0, count: max(0, min(count, ramLength)))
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
    guard !mood.refusesPin else { return false }
    rings[queue] = Ring(
      size: Int(layout.size), descriptor: layout.descriptor, driver: layout.driver,
      device: layout.device)
    return true
  }

  /// A device reset ends the session: the service drops every pin.
  func reset() -> Bool {
    require(spans == nil, "reset-inside-request")
    guard !mood.refusesReset else { return false }
    rings = [:]
    completed = nil
    current = nil
    session = nil
    units = [:]
    pins = []
    return true
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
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
      guard flags & ~3 == 0, inRam(address, length), flags & 2 != 0 || !writable else { return nil }
      writable = flags & 2 != 0
      out.append(Segment(address: address, length: length, writable: writable))
      guard flags & 1 != 0 else { return out }
      index = Int(peek(at + 14, 2))
    }
  }

  // MARK: The window

  private var unit: UInt64 { UInt64(1) << UInt64(hostBits ?? 12) }

  private func expand(_ extents: [DaxExtent]) -> [UInt64: FsUnit] {
    var out: [UInt64: FsUnit] = [:]
    for extent in extents where extent.start < extent.end && extent.end <= windowSize {
      var at = extent.start
      while at < extent.end {
        out[at / unit] = FsUnit(
          file: extent.file, offset: extent.offset + (at - extent.start), writable: extent.writable)
        at += unit
      }
    }
    return out
  }

  /// The window after the mapping operation in hand, when it is owed.
  private func unitsAfter(_ verdict: FsVerdict) -> [UInt64: FsUnit]? {
    var out = units
    switch verdict {
    case .setup(_, _, let fileOffset, let length, let write, let window):
      guard case .file(let file)? = resolution, let known = files[file.file],
        fileOffset <= file.size, length <= file.size - fileOffset,
        file.size <= UInt64(known.bytes.count), !write || (file.writable && known.writable)
      else { return nil }
      var done: UInt64 = 0
      while done < length {
        out[(window + done) / unit] = FsUnit(
          file: file.file, offset: fileOffset + done, writable: write)
        done += unit
      }
    case .remove(let ranges):
      for range in ranges {
        var done: UInt64 = 0
        while done < range.length {
          out[(range.start + done) / unit] = nil
          done += unit
        }
      }
    default: return nil
    }
    return out
  }

  func resolveDaxFile(nodeid: UInt64, handle: UInt64, write: Bool) -> FuseDaxResolution {
    require(spans != nil, "host-called-outside-request")
    resolves.append((nodeid, handle, write))
    let result: FuseDaxResolution
    if mood.resolveWaits {
      result = .wait
    } else {
      switch handle {
      case 1: result = .file(FuseDaxFile(file: 11, size: 0x4000, writable: true))
      // Opened for reading: the service refuses to resolve it for writing.
      case 2: result = write ? .error(9) : .file(FuseDaxFile(file: 12, size: 0x2000, writable: false))
      // A service that names no file.
      case 3: result = .file(FuseDaxFile(file: 0, size: 0x4000, writable: true))
      case 4: result = .error(13)
      // A service that leaves the access check to the device.
      case 5: result = .file(FuseDaxFile(file: 13, size: 0x2000, writable: false))
      // A service whose errors are not error numbers.
      case 6: result = .error(0)
      case 7: result = .error(0x8000_0001)
      // A file that ends inside a unit of the window.
      case 8: result = .file(FuseDaxFile(file: 14, size: 0x1800, writable: true))
      default: result = .error(9)
      }
    }
    resolution = result
    return result
  }

  func installDaxExtents(_ extents: [DaxExtent]) -> Bool {
    require(spans != nil, "host-called-outside-request")
    require(installs.isEmpty, "dax-install-repeated")
    var sound = true
    var previous: UInt64 = 0
    for extent in extents {
      let length = extent.end &- extent.start
      guard extent.start < extent.end, extent.start >= previous, extent.end <= windowSize,
        extent.start % unit == 0, extent.end % unit == 0, extent.offset % unit == 0,
        let file = files[extent.file], extent.offset <= UInt64(file.bytes.count),
        length <= UInt64(file.bytes.count) - extent.offset, !extent.writable || file.writable
      else {
        sound = false
        break
      }
      previous = extent.end
    }
    require(sound, "dax-extents-unsound")
    require(extents.count <= extentLimit, "dax-extents-above-limit")
    if let verdict, let owed = unitsAfter(verdict) {
      require(sound && expand(extents) == owed, "dax-extents-differ-from-requests")
    } else {
      fail("dax-install-without-owed-mapping")
    }
    let accepted = !mood.refusesInstall && sound
    installs.append(accepted)
    if accepted { pins = extents }
    return accepted
  }

  private func pinned(_ file: UInt64, _ offset: UInt64, writable: Bool) -> Bool {
    pins.contains {
      $0.file == file && offset >= $0.offset && offset - $0.offset < $0.end - $0.start
        && (!writable || $0.writable)
    }
  }

  func readDaxByte(file: UInt64, offset: UInt64) -> UInt8 {
    require(windowAccess, "dax-access-outside-window-access")
    require(pinned(file, offset, writable: false), "dax-access-outside-pins")
    daxReads += 1
    guard let bytes = files[file]?.bytes, offset < UInt64(bytes.count) else { return 0 }
    return bytes[Int(offset)]
  }

  func writeDaxByte(file: UInt64, offset: UInt64, value: UInt8) {
    require(windowAccess, "dax-access-outside-window-access")
    require(pinned(file, offset, writable: true), "dax-access-outside-pins")
    daxWrites.append((file, offset, value))
    guard let bytes = files[file]?.bytes, offset < UInt64(bytes.count) else { return }
    files[file]!.bytes[Int(offset)] = value
  }

  // MARK: The folder service

  func resetFuseSession() -> FuseSessionResetAnswer {
    require(spans != nil, "host-called-outside-request")
    resetCalls += 1
    resetAnswer = mood.reset
    // Ending the session releases every pin it had.
    if mood.reset == .completed { pins = [] }
    return mood.reset
  }

  func fuseRequest(_ request: FuseRequest, writableCapacity: UInt64) -> FuseHostAnswer {
    require(spans != nil, "host-called-outside-request")
    requests.append(
      (
        FsRequest(
          opcode: request.opcode, unique: request.unique, nodeid: request.nodeid, uid: request.uid,
          gid: request.gid, pid: request.pid, payload: request.payload,
          big: request.byteOrder == .big, highPriority: request.highPriority), writableCapacity
      ))
    let destroy = request.opcode == FsOpcode.destroy && !request.highPriority
    let result: FuseHostAnswer
    switch mood.request {
    case .wait: result = .wait
    case .error: result = .error(mood.errorCode)
    case .zeroError: result = .error(0)
    case .hugeError: result = .error(0x8000_0000 | mood.errorCode)
    case .oversize where !destroy && !request.highPriority:
      result = .reply([UInt8](repeating: 0x6f, count: Int(min(writableCapacity, 4096)) + 1))
    case .reply, .oversize:
      let size = request.highPriority ? 0 : Int(min(UInt64(mood.replySize), writableCapacity))
      result = .reply((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 0x41) })
    }
    // An accepted DESTROY releases every pin of the session.
    if destroy, case .reply = result { pins = [] }
    answer = result
    return result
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
    var input: [UInt8] = []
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
        input += memory[at..<(at + Int(span.length))]
      }
    }
    let judgement = judgeFuseFrame(
      input: input, writable: writable, highPriority: current == 0, session: session,
      windowSize: windowSize)
    verdict = judgement.verdict
    self.spans = spans
    written = []
    resetCalls = 0
    resetAnswer = nil
    requests = []
    answer = nil
    resolves = []
    resolution = nil
    installs = []
    let before = pins.count
    let result = body()
    self.spans = nil
    judge(result, judgement, spans, writable, pinsBefore: before)
    verdict = nil
    return result
  }

  /// The reply as the device wrote it: the device-writable buffers filled
  /// in order from the start.
  private func reply(_ spans: [Segment]) -> [UInt8]? {
    var out: [UInt8] = []
    var span = 0
    var offset: UInt64 = 0
    for (address, bytes) in written {
      var done: UInt64 = 0
      while done < UInt64(bytes.count) {
        while span < spans.count, !spans[span].writable || offset == spans[span].length {
          span += 1
          offset = 0
        }
        guard span < spans.count, address + done == spans[span].address + offset else { return nil }
        let step = min(UInt64(bytes.count) - done, spans[span].length - offset)
        done += step
        offset += step
      }
      out += bytes
    }
    return out
  }

  private func judge(
    _ result: QueueTransfer, _ judgement: FsJudgement, _ spans: [Segment], _ writable: UInt64,
    pinsBefore: Int
  ) {
    let verdict = judgement.verdict
    evaluation.edge("frame:\(verdict.kind):\(result == .invalid ? "invalid" : result == .waitForHost ? "wait" : "complete")")

    // What of the frame may reach the folder service.
    switch verdict {
    case .malformed, .version, .unsupportedMapping, .invalidMapping:
      require(
        resetCalls == 0 && requests.isEmpty && resolves.isEmpty && installs.isEmpty,
        "unsound-frame-reached-host")
    case .initialize:
      require(requests.isEmpty && resolves.isEmpty && installs.isEmpty, "init-reached-folder-service")
      require(resetCalls == (session == nil ? 0 : 1), "session-reset-differs")
    case .oneWay(let request):
      require(resetCalls == 0 && resolves.isEmpty && installs.isEmpty, "host-request-differs-from-frame")
      require(
        requests.count == 1 && requests[0].0 == request && requests[0].1 == 0,
        "host-request-differs-from-frame")
    case .delegate(let request):
      require(resetCalls == 0 && resolves.isEmpty && installs.isEmpty, "host-request-differs-from-frame")
      require(
        requests.count == 1 && requests[0].0 == request && requests[0].1 == writable - 16,
        "host-request-differs-from-frame")
    case .setup(let nodeid, let handle, _, _, let write, _):
      require(resetCalls == 0 && requests.isEmpty, "mapping-reached-folder-service")
      require(
        resolves.count == 1 && resolves[0].0 == nodeid && resolves[0].1 == handle
          && resolves[0].2 == write, "dax-resolution-differs-from-frame")
    case .remove:
      require(resetCalls == 0 && requests.isEmpty && resolves.isEmpty, "mapping-reached-folder-service")
    }

    switch result {
    case .waitForHost:
      waited = true
      require(written.isEmpty, "wrote-before-completion")
      require(installs.isEmpty, "mapping-changed-under-backpressure")
      let cause: Bool
      switch verdict {
      case .initialize: cause = resetAnswer == .wait
      case .oneWay, .delegate: cause = answer == .wait
      case .setup: cause = resolution == .wait
      default: cause = false
      }
      require(cause, "backpressure-without-host")
    case .invalid:
      broke = true
      require(written.isEmpty, "broken-frame-answered")
      require(!installs.contains(true), "mapping-changed-by-broken-frame")
      let allowed: Bool
      switch verdict {
      case .malformed: allowed = true
      // A one-way message the service refuses cannot be reported.
      case .oneWay:
        if case .reply(let body)? = answer { allowed = !body.isEmpty } else { allowed = answer != .wait }
      // A reply the service made larger than it was told fits.
      case .delegate:
        if case .reply(let body)? = answer {
          allowed = UInt64(body.count) > writable - 16
        } else {
          allowed = false
        }
      default: allowed = false
      }
      require(allowed, "sound-frame-broke-queue")
    case .complete(let count):
      guard let reply = reply(spans), UInt64(reply.count) == count else {
        fail("reply-outside-writable-buffers")
        completed = count
        return
      }
      completed = count
      if case .oneWay = verdict {
        require(count == 0 && answer == .reply([]), "one-way-frame-answered")
        return
      }
      guard count >= 16 else {
        fail("reply-header-differs")
        return
      }
      // `fuse_out_header`: len, error, unique, in the order of the frame.
      var errors: [UInt32] = []
      if let wire = judgement.wire {
        require(
          UInt64(wire.u32(reply, 0)) == count && wire.u64(reply, 8) == judgement.unique,
          "reply-header-differs")
        errors = [0 &- wire.u32(reply, 4)]
      } else {
        errors = [0 &- FsWire(big: false).u32(reply, 4), 0 &- FsWire(big: true).u32(reply, 4)]
      }
      let succeeded = errors.contains(0)
      let refused = count == 16 && errors.contains { $0 != 0 && $0 <= 0x7fff_ffff }
      require(succeeded != refused, "reply-header-differs")
      let wire = judgement.wire ?? FsWire(big: false)
      switch verdict {
      case .malformed, .version, .unsupportedMapping, .invalidMapping:
        require(refused, "unsound-frame-succeeded")
      case .oneWay: break
      case .initialize(let minor, let readahead, let flags):
        if resetAnswer == .failed {
          require(refused, "session-reset-failure-hidden")
          return
        }
        require(resetAnswer != .wait, "completed-under-backpressure")
        guard succeeded, count == 80 else {
          fail("sound-init-refused")
          return
        }
        let body = Array(reply[16...])
        // `fuse_init_out`: major, minor, max_readahead, flags, max_background,
        // congestion_threshold, max_write, time_gran, max_pages, map_alignment.
        require(
          wire.u32(body, 0) == 7 && wire.u32(body, 4) == min(minor, 34)
            && wire.u32(body, 8) <= readahead, "init-reply-differs")
        let granted = wire.u32(body, 12)
        require(granted & ~(flags & fuseInitFlags) == 0, "init-granted-unoffered-flag")
        let mapOwed = windowSize != 0 && hostBits != nil
          && flags & fuseInitFlags & FsOpcode.mapAlignmentFlag != 0
        require(
          (granted & FsOpcode.mapAlignmentFlag != 0) == mapOwed
            && Int(wire.u16(body, 30)) == (mapOwed ? hostBits! : 0), "map-alignment-differs")
        require(wire.u32(body, 20) != 0 && wire.u16(body, 28) != 0, "init-reply-differs")
        require(body[32...].allSatisfy { $0 == 0 }, "init-reply-carries-unknown-bytes")
        advertisedWrite = UInt64(wire.u32(body, 20))
        advertisedPages = UInt64(wire.u16(body, 28))
        // A new session starts with an empty window.
        units = [:]
        session = FsSessionModel(wire: wire, mapBits: mapOwed ? hostBits : nil)
      case .delegate(let request):
        switch answer {
        case .reply(let body)?:
          require(succeeded && Array(reply[16...]) == body, "reply-differs-from-host")
          if request.opcode == FsOpcode.destroy, succeeded {
            session = nil
            units = [:]
          }
        case .error(let error)?:
          require(refused, "host-error-reported-as-success")
          if error != 0, error <= 0x7fff_ffff {
            require(errors == [error], "error-differs-from-host")
          }
        case .wait?: fail("completed-under-backpressure")
        case nil: break
        }
      case .setup, .remove:
        let owed = unitsAfter(verdict)
        if succeeded {
          guard let owed else {
            fail("mapped-unresolved-file")
            return
          }
          // Nothing to do is the one success that needs no new pins.
          require(installs == [true] || (installs.isEmpty && owed == units), "mapping-succeeded-without-pins")
          units = owed
        } else {
          require(!installs.contains(true), "mapping-refused-after-pinning")
          var needed = pinsBefore + 2
          if case .remove(let ranges) = verdict { needed = pinsBefore + ranges.count }
          let cause = owed == nil || installs == [false] || (installs.isEmpty && needed > extentLimit)
          require(cause, "mapping-refused-without-cause")
        }
      }
    }
  }
}
