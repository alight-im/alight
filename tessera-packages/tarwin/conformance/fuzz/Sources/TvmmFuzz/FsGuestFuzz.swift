import FuzzCore
import TVMM

/// Malformed-input harness for tvmm's virtio-fs device (Tarwin sections
/// 24.2, 24.3 and 25.2; tvmm decisions VM-015 and VM-020): the FUSE frames
/// a guest puts on the queues and its accesses to the DAX window are input
/// from a party that is not trusted. The harness plays the guest of one
/// virtio-fs function behind the PCI bridge; the machine under it
/// (`FsMachine`) is the folder service and judges what reaches it, what
/// the guest is answered and which file bytes the window shows.
///
/// Input layout: byte 0 and 1 shape the device and the service, then a
/// script of operations, one opcode byte each followed by its fields:
/// bringing the device up as a sound driver does, a FUSE frame of a given
/// kind with given defects, the service's mood, resuming a queue, a device
/// reset, reads and writes of the window, guest memory writes, and frames
/// as large as the device said it takes.
public enum TvmmFsFuzz: FuzzTarget {
  public static let name = "tvmm-fs"
  public static let surface = "tvmm-hostile-guest"
  public static let maximumInputBytes = 320
  public static let failureVocabulary = [
    "dma-while-bus-master-off", "dma-before-driver-ok", "ring-access-outside-pinned-rings",
    "available-ring-read-out-of-order", "wrote-outside-used-ring",
    "used-ring-differs-from-transfers", "access-outside-guest-memory", "read-outside-request",
    "wrote-outside-writable-buffers", "pinned-unknown-queue", "pinned-invalid-queue",
    "pinned-queue-twice", "reset-inside-request", "interrupt-while-bus-master-off",
    "request-inside-request", "transfer-never-published", "request-differs-from-descriptors",
    "served-invalid-chain", "request-without-available-entry", "host-called-outside-request",
    "dax-install-repeated", "dax-extents-unsound", "dax-extents-above-limit",
    "dax-extents-differ-from-requests", "dax-install-without-owed-mapping",
    "dax-access-outside-window-access", "dax-access-outside-pins", "unsound-frame-reached-host",
    "init-reached-folder-service", "session-reset-differs", "host-request-differs-from-frame",
    "mapping-reached-folder-service", "dax-resolution-differs-from-frame",
    "wrote-before-completion", "mapping-changed-under-backpressure", "backpressure-without-host",
    "broken-frame-answered", "mapping-changed-by-broken-frame", "sound-frame-broke-queue",
    "reply-outside-writable-buffers", "one-way-frame-answered", "reply-header-differs",
    "unsound-frame-succeeded", "session-reset-failure-hidden", "completed-under-backpressure",
    "sound-init-refused", "init-reply-differs", "init-granted-unoffered-flag",
    "map-alignment-differs", "init-reply-carries-unknown-bytes", "reply-differs-from-host",
    "host-error-reported-as-success", "error-differs-from-host", "mapped-unresolved-file",
    "mapping-succeeded-without-pins", "mapping-refused-after-pinning",
    "mapping-refused-without-cause", "accepted-unoffered-feature", "ready-without-version-1",
    "enabled-queue-not-pinned", "enabled-invalid-queue", "pinned-queue-not-enabled",
    "unbounded-service", "sound-device-refused", "bar-size-unusable", "dax-window-not-published",
    "dax-window-published-without-window", "identity-differs", "configuration-differs-from-device",
    "sound-driver-refused", "sound-kick-refused", "sound-resume-refused",
    "published-waiting-request", "backpressure-not-rescheduled", "sound-request-not-served",
    "sound-request-without-interrupt", "interrupt-line-stuck", "window-read-differs",
    "window-write-differs", "wrote-read-only-mapping", "advertised-write-size-refused",
    "advertised-read-size-refused",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    let flags = bytes.u8()
    let shape = bytes.u8()
    let window: UInt64 = [0, 0x2000, 0x4000, 0x2000][Int(flags >> 1 & 3)]
    let bits = flags & 8 != 0 ? 9 : 12
    let machine = FsMachine(
      large: flags & 32 != 0, queueSize: [8, 4, 16, 8][Int(shape & 3)],
      queueCount: flags & 1 != 0 ? 3 : 2, windowSize: window,
      hostBits: window != 0 || shape & 4 != 0 ? bits : nil, extentLimit: flags & 16 != 0 ? 3 : 256,
      flags: [0xffff_ffff, 0x0400_03ff, 0x0000_03ff, 0][Int(flags >> 6)])
    guard let session = FsSession(machine: machine) else {
      var refused = FuzzEvaluation(outcome: "refused")
      refused.fail("sound-device-refused")
      return refused
    }
    var operations = 0
    while bytes.remaining > 0, operations < 40 {
      operations += 1
      session.step(&bytes)
    }
    return machine.evaluation
  }
}

final class FsSession {
  static let slot = 3
  static let apertureBase: UInt64 = 0xc000_0000
  static let apertureLength: UInt64 = 0x10_0000
  static let tag: [UInt8] = Array("fuzz".utf8)

  let machine: FsMachine
  let bridge: VirtioPCIBridge
  let fs: VirtioFS
  var barBase: UInt64 = 0
  /// Where shared-memory region 0 is in the BAR, as its capability says.
  var windowOffset: UInt64?
  var up = false
  /// A sound driver brought the device up and nothing since was done to
  /// the transport that a sound driver would not do.
  var honest = false
  var interruptsByMessage = false
  /// Queues every frame so far was owed an answer on.
  var sound = [false, false, false]
  var available: [UInt16] = [0, 0, 0]
  var used: [UInt16] = [0, 0, 0]
  var sequence = [0, 0, 0]
  var unique: UInt64 = 0x5100
  /// What it is called when a sound frame is not consumed.
  var unserved = "sound-request-not-served"

  init?(machine: FsMachine) {
    self.machine = machine
    guard
      let bridge = VirtioPCIBridge(
        aperture: GuestAperture(base: Self.apertureBase, length: Self.apertureLength)),
      let fs = VirtioFS(
        queueSize: UInt16(machine.queueSize), requestQueues: machine.queueCount - 1, vectors: 2,
        tag: Self.tag, host: machine, daxWindowSize: machine.windowSize,
        daxExtentLimit: machine.extentLimit),
      bridge.install(fs.function, slot: Self.slot)
    else { return nil }
    self.bridge = bridge
    self.fs = fs
    _ = configWrite(0x10, 4, 0xffff_ffff)
    let mask = configRead(0x10, 4) ?? 0
    let barSize = UInt64(~UInt32(truncatingIfNeeded: mask & ~0xf)) + 1
    require(
      barSize >= 8192 && barSize & (barSize - 1) == 0 && barSize <= Self.apertureLength / 2,
      "bar-size-unusable")
    barBase = Self.apertureBase + barSize
    _ = configWrite(0x10, 4, 0)
    require(configRead(0, 4) == 0x105a_1af4, "identity-differs")
    // Virtio 1.3 section 4.1.4.7: a shared-memory capability (type 8) names
    // the region's id, its place in a BAR and its length.
    var pointer = configRead(0x34, 1) ?? 0
    var steps = 0
    while pointer >= 0x40, pointer < 0xf0, steps < 16 {
      steps += 1
      let head = configRead(pointer & ~3, 4) ?? 0
      let shift = (pointer & 3) * 8
      let id = head >> shift & 0xff
      let next = head >> (shift + 8) & 0xff
      if id == 9, pointer % 4 == 0, head >> 24 == 8 {
        let place = configRead(pointer + 4, 4) ?? 0
        let offset = (configRead(pointer + 8, 4) ?? 0) | (configRead(pointer + 16, 4) ?? 0) << 32
        let length = (configRead(pointer + 12, 4) ?? 0) | (configRead(pointer + 20, 4) ?? 0) << 32
        require(machine.windowSize != 0, "dax-window-published-without-window")
        if place & 0xff == 0, place >> 8 & 0xff == 0, length == machine.windowSize,
          offset % 4096 == 0, offset <= barSize, length <= barSize - offset
        {
          windowOffset = offset
        }
      }
      pointer = next
    }
    require((windowOffset != nil) == (machine.windowSize != 0), "dax-window-not-published")
  }

  func require(_ condition: Bool, _ name: String) { machine.evaluation.require(condition, name) }
  func edge(_ name: String) { machine.evaluation.edge(name) }

  // MARK: The guest's accesses

  private func prepare() {
    machine.ready = fs.function.common.transport.ready()
    machine.transfers = 0
    machine.waited = false
    machine.broke = false
    machine.scheduled = []
  }

  private func settle() {
    let common = fs.function.common
    require(common.transport.accepted & ~common.transport.offered == 0, "accepted-unoffered-feature")
    require(
      !common.transport.ready() || common.transport.accepted & (1 << 32) != 0,
      "ready-without-version-1")
    for (index, queue) in common.queues.enumerated() {
      let ring = machine.rings[index]
      if queue.enabled {
        require(machine.sound(queue), "enabled-invalid-queue")
        require(
          ring?.size == Int(queue.size) && ring?.descriptor == queue.descriptor
            && ring?.driver == queue.driver && ring?.device == queue.device,
          "enabled-queue-not-pinned")
      } else {
        require(ring == nil, "pinned-queue-not-enabled")
      }
    }
    require(machine.transfers <= 64, "unbounded-service")
  }

  func configRead(_ register: UInt64, _ width: Int) -> UInt64? {
    prepare()
    let value = bridge.configRead(offset: UInt64(Self.slot) << 15 | register, width: width)
    settle()
    return value
  }

  func configWrite(_ register: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    prepare()
    let done = bridge.configWrite(offset: UInt64(Self.slot) << 15 | register, width: width, value: value)
    settle()
    return done
  }

  func barRead(_ offset: UInt64, _ width: Int) -> PCIMMIOReadResult {
    prepare()
    let result = bridge.readDecoding(address: barBase + offset, width: width)
    settle()
    return result
  }

  func barWrite(_ offset: UInt64, _ width: Int, _ value: UInt64) -> PCIMMIOWriteResult {
    prepare()
    let result = bridge.writeDecoding(address: barBase + offset, width: width, value: value)
    settle()
    return result
  }

  // MARK: The script

  func step(_ bytes: inout FuzzBytes) {
    switch bytes.u8() % 10 {
    case 0: bringUp(bytes.u8())
    case 1:
      let queue = Int(bytes.u8()) % machine.queueCount
      frame(
        queue: queue, kind: bytes.u8(), variant: bytes.u8(), a: bytes.u8(), b: bytes.u8(),
        c: bytes.u8(), d: bytes.u8(), raw: &bytes)
    case 2:
      let first = bytes.u8()
      let second = bytes.u8()
      machine.mood.request = FsMood.Request(rawValue: first & 7) ?? .reply
      machine.mood.reset = [.completed, .wait, .failed, .completed][Int(first >> 3 & 3)]
      machine.mood.resolveWaits = first & 32 != 0
      machine.mood.refusesInstall = first & 64 != 0
      machine.mood.refusesInterrupt = first & 128 != 0
      machine.mood.replySize = Int(second & 63)
      machine.mood.errorCode = 1 + UInt32(second & 63)
      machine.mood.refusesPin = second & 64 != 0
      machine.mood.refusesReset = second & 128 != 0
      if machine.mood.refuses { honest = false }
      edge("mood:\(first & 7):\(first >> 3 & 3)")
    case 3:
      let queue = Int(bytes.u8()) % machine.queueCount
      prepare()
      let resumed = fs.resume(queue: queue)
      settle()
      edge("resume:\(resumed)")
      if machine.broke { sound[queue] = false }
      if honest, sound[queue] {
        require(resumed, "sound-resume-refused")
        served(queue)
      }
    case 4:
      let result = barWrite(20, 1, 0)
      honest = false
      if result == .completed { forget() }
      edge("reset:\(result)")
    case 5:
      let offset = UInt64(bytes.u16())
      window(offset: offset, width: 1 << Int(bytes.u8() & 3), value: nil)
    case 6:
      let offset = UInt64(bytes.u16())
      let width = 1 << Int(bytes.u8() & 3)
      window(offset: offset, width: width, value: bytes.u64())
    case 7:
      let offset = UInt64(bytes.u16()) % 0x4000
      let data = bytes.take(Int(bytes.u8() & 31))
      honest = false
      machine.poke(FsMachine.ramBase + offset, data)
      edge("poke")
    case 8: limit(read: bytes.u8() & 1 != 0)
    default:
      let queue = Int(bytes.u8()) % machine.queueCount
      kick(queue)
    }
  }

  private func forget() {
    available = [0, 0, 0]
    used = [0, 0, 0]
  }

  // MARK: A sound driver

  private func rings(_ queue: Int) -> (descriptor: UInt64, driver: UInt64, device: UInt64) {
    let base = FsMachine.ramBase + UInt64(queue) * 0x400
    return (base, base + 0x100, base + 0x200)
  }

  /// Virtio 1.3 sections 3.1.1 and 4.1.4, from a function in any state.
  private func bringUp(_ options: UInt8) {
    let willing = !machine.mood.refuses
    var done = true
    func write(_ offset: UInt64, _ width: Int, _ value: UInt64) {
      done = barWrite(offset, width, value) == .completed && done
    }
    func read(_ offset: UInt64, _ width: Int) -> UInt64? {
      guard case .value(let value) = barRead(offset, width) else {
        done = false
        return nil
      }
      return value
    }
    done = configWrite(0x9a, 2, 0) && done
    done = configWrite(0xa6, 1, 0) && done
    done = configWrite(4, 2, 6) && done
    done = configWrite(0x10, 4, barBase) && done
    up = done
    write(20, 1, 0)
    forget()
    machine.memory = [UInt8](repeating: 0, count: machine.ramLength)
    write(20, 1, 1)
    write(20, 1, 3)
    write(0, 4, 0)
    let low = read(4, 4) ?? 0
    write(0, 4, 1)
    let offered = (read(4, 4) ?? 0) << 32 | low
    write(8, 4, 0)
    write(12, 4, offered & 0xffff_ffff)
    write(8, 4, 1)
    write(12, 4, offered >> 32)
    write(20, 1, 11)
    done = read(20, 1) == 11 && done
    interruptsByMessage = options & 1 != 0
    if interruptsByMessage {
      done = configWrite(0x9a, 2, 0x8000) && done
      let table = (configRead(0x9c, 4) ?? 0) & ~7
      for vector in 0..<2 as Range<UInt64> {
        write(table + 16 * vector, 4, 0xfee0_0000 + vector << 12)
        write(table + 16 * vector + 4, 4, 0)
        write(table + 16 * vector + 8, 4, 0x40 + vector)
        write(table + 16 * vector + 12, 4, 0)
      }
      write(16, 2, 0)
    }
    for queue in 0..<machine.queueCount {
      let ring = rings(queue)
      write(22, 2, UInt64(queue))
      write(32, 8, ring.descriptor)
      write(40, 8, ring.driver)
      write(48, 8, ring.device)
      if interruptsByMessage { write(26, 2, 1) }
      write(28, 2, 1)
    }
    write(20, 1, 15)
    if done {
      // Virtio 1.3 section 5.11.4: the tag and the number of request queues.
      require(
        read(256, 4) == 0x7a7a_7566 && read(260, 4) == 0
          && read(256 + 36, 4) == UInt64(machine.queueCount - 1),
        "configuration-differs-from-device")
    }
    if willing { require(done, "sound-driver-refused") }
    honest = willing && done
    sound = [honest, honest, honest]
    edge("bring-up:\(done):\(interruptsByMessage)")
  }

  private func kick(_ queue: Int) {
    guard up else { return }
    let result = barWrite(4096 + 4 * UInt64(queue), 2, UInt64(queue))
    edge("kick:\(result)")
    if machine.broke { sound[queue] = false }
    if honest, sound[queue] {
      let limit = unserved != "sound-request-not-served"
      require(result == .completed, limit ? unserved : "sound-kick-refused")
      served(queue)
    }
  }

  /// Puts one chain on a queue and tells the device.
  private func send(_ queue: Int, _ parts: [(UInt64, UInt64, Bool)], chained: Bool = true) {
    let ring = rings(queue)
    let slots = UInt64(machine.queueSize)
    let head = UInt64(sequence[queue]) % slots
    sequence[queue] += 1
    for (index, part) in parts.enumerated() {
      let at = ring.descriptor + (head + UInt64(index)) % slots * 16
      let last = index == parts.count - 1
      machine.poke(at, 8, part.0)
      machine.poke(at + 8, 4, part.1)
      machine.poke(at + 12, 2, (part.2 ? 2 : 0) | (last ? 0 : 1))
      machine.poke(at + 14, 2, last ? 0 : (head + UInt64(index) + 1) % slots)
    }
    machine.poke(ring.driver + 4 + 2 * (UInt64(available[queue]) % slots), 2, head)
    available[queue] &+= 1
    machine.poke(ring.driver + 2, 2, UInt64(available[queue]))
    if !chained { sound[queue] = false }
    kick(queue)
  }

  private func header(
    _ wire: FsWire, length: UInt32, opcode: UInt32, nodeid: UInt64 = 1
  ) -> [UInt8] {
    unique += 2
    return wire.put32(length) + wire.put32(opcode) + wire.put64(unique) + wire.put64(nodeid)
      + wire.put32(1000) + wire.put32(1001) + wire.put32(77) + wire.put32(0)
  }

  /// One FUSE frame, sound unless `variant` and `d` say otherwise.
  private func frame(
    queue: Int, kind: UInt8, variant: UInt8, a: UInt8, b: UInt8, c: UInt8, d: UInt8,
    raw: inout FuzzBytes
  ) {
    // A request the service has not finished is still the device's.
    guard available[queue] == used[queue] || !honest else {
      kick(queue)
      return
    }
    var wire = machine.session?.wire ?? FsWire(big: false)
    if variant & 16 != 0 { wire = FsWire(big: !wire.big) }
    let unit = UInt64(1) << UInt64(machine.hostBits ?? 12)
    var opcode: UInt32
    var payload: [UInt8] = []
    var room: UInt64 = 16
    var nodeid: UInt64 = 1
    switch kind % 6 {
    case 0:
      wire = FsWire(big: variant & 128 != 0)
      opcode = FsOpcode.initialize
      let version: (UInt32, UInt32) = [(7, 34), (7, 35), (7, 33), (8, 34), (7, 0xffff_ffff), (6, 40)][Int(a % 6)]
      let flags: UInt32 = [0xffff_ffff, FsOpcode.mapAlignmentFlag, 0, 0x7ff][Int(c & 3)]
      payload = wire.put32(version.0) + wire.put32(version.1) + wire.put32(UInt32(b) << 12)
        + wire.put32(flags)
      // A longer INIT, as later minors send; one of 7.36's sixty-four
      // bytes; one cut short of the four fields.
      if d & 1 != 0 { payload += [UInt8](repeating: 0, count: 8) }
      if d & 8 != 0 { payload += (0..<48).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) } }
      if d & 4 != 0 { payload.removeLast(4) }
      room = d & 2 != 0 ? 79 : 80
    case 1:
      opcode = [1, 3, 15, 16, FsOpcode.destroy, 0, 0x1234_5678, 0x1a00_0000][Int(a & 7)]
      payload = (0..<Int(b % 48)).map { UInt8(truncatingIfNeeded: $0 &+ Int(a)) }
      room = 16 + UInt64(c & 63)
      nodeid = UInt64(d)
    case 2:
      opcode = [FsOpcode.forget, FsOpcode.interrupt, FsOpcode.batchForget][Int(a % 3)]
      room = 0
      nodeid = UInt64(c)
      if opcode == FsOpcode.batchForget {
        let count = UInt32(b & 3)
        payload = wire.put32(d & 2 != 0 ? count + 1 : count) + wire.put32(0)
        for entry in 0..<UInt64(count) { payload += wire.put64(entry + 2) + wire.put64(1) }
      } else {
        payload = wire.put64(UInt64(b))
      }
      if d & 1 != 0 { payload += [0, 0, 0, 0] }
    case 3:
      opcode = FsOpcode.setupMapping
      nodeid = UInt64(a) + 100
      let flags: UInt64 = [2, 3, 1, 0, 4, 2, 3, 3][Int(c & 7)]
      payload = wire.put64(UInt64(a % 10)) + wire.put64(UInt64(b & 15) * unit + UInt64(d & 1))
        + wire.put64(UInt64(b >> 4 & 7) * unit) + wire.put64(flags)
        + wire.put64(UInt64(c >> 4) * unit + (d & 2 != 0 ? 8 : 0))
      if d & 4 != 0 { payload.removeLast(8) }
    case 4:
      opcode = FsOpcode.removeMapping
      let count = 1 + UInt32(a % 3)
      payload = wire.put32(d & 1 != 0 ? count + 1 : count)
      let entries: [(UInt64, UInt64)] = [
        (UInt64(b & 15), UInt64(b >> 4 & 3) + 1), (UInt64(c & 15), UInt64(c >> 4 & 3) + 1),
        (UInt64(d >> 4), 1),
      ]
      for entry in entries.prefix(Int(count)) {
        payload += wire.put64(entry.0 * unit + (d & 4 != 0 ? 1 : 0))
          + wire.put64(d & 2 != 0 ? 0 : entry.1 * unit)
      }
    default:
      // Header fields as they come.
      opcode = raw.u32()
      payload = raw.take(Int(a & 31))
      room = UInt64(b)
      nodeid = raw.u64()
    }
    var length = UInt32(40 + payload.count)
    if kind % 6 == 5 { length = c & 1 != 0 ? raw.u32() : length }
    if variant & 1 != 0 { length &+= 1 }
    var bytes = header(wire, length: length, opcode: opcode, nodeid: nodeid) + payload
    if variant & 64 != 0 { bytes.removeLast(bytes.count - 24) }
    switch variant >> 2 & 3 {
    case 1: room = 0
    case 2: room = 8
    case 3: room = 16
    default: break
    }
    let buffers = FsMachine.ramBase + 0x1000 + UInt64(queue) * 0x1000
    machine.poke(buffers, bytes)
    var parts: [(UInt64, UInt64, Bool)] = []
    if variant & 2 != 0, bytes.count > 20 {
      parts = [(buffers, 20, false), (buffers + 20, UInt64(bytes.count - 20), false)]
    } else {
      parts = [(buffers, UInt64(bytes.count), false)]
    }
    if room != 0 { parts.append((buffers + 0x800, room, true)) }
    // Virtio 1.3 section 2.7.4.2: device-readable buffers come first.
    let ordered = variant & 32 == 0 || room == 0
    if !ordered { parts.reverse() }
    edge("send:\(kind % 6):\(queue == 0 ? "hiprio" : "request")")
    // Less than a `fuse_in_header` is not a frame the device can read.
    send(queue, parts, chained: ordered && bytes.count >= 40)
  }

  /// A frame as large as INIT said the device takes: a WRITE of
  /// `max_write` bytes, or a READ answered into `max_pages` pages.
  private func limit(read: Bool) {
    guard machine.ramLength > 0x10_8000, honest, sound[1], available[1] == used[1],
      let session = machine.session, machine.advertisedWrite != 0,
      machine.advertisedWrite <= 0x10_0000, machine.advertisedPages <= 256,
      machine.mood.request == .reply
    else {
      edge("limit:skipped")
      return
    }
    let buffers = FsMachine.ramBase + 0x2000
    let large = FsMachine.ramBase + 0x4000
    let wire = session.wire
    unserved = read ? "advertised-read-size-refused" : "advertised-write-size-refused"
    defer { unserved = "sound-request-not-served" }
    if read {
      // `fuse_read_in` is forty bytes.
      let bytes = header(wire, length: 80, opcode: 15) + [UInt8](repeating: 0, count: 40)
      machine.poke(buffers, bytes)
      edge("limit:read")
      send(1, [(buffers, 80, false), (large, 16 + machine.advertisedPages * 4096, true)])
    } else {
      // `fuse_write_in` is forty bytes, then the data.
      let size = machine.advertisedWrite
      let bytes = header(wire, length: UInt32(80 + size), opcode: 16) + [UInt8](repeating: 0, count: 40)
      machine.poke(buffers, bytes)
      edge("limit:write")
      send(1, [(buffers, 80, false), (large, size, false), (buffers + 0x800, 24, true)])
    }
    // A queue that refused the frame is broken from here on.
    if UInt16(machine.peek(rings(1).device + 2, 2)) != available[1], !machine.waited { sound[1] = false }
  }

  /// After a notification or a resumption of a sound driver's queue: every
  /// frame the service did not delay is consumed, with an interrupt.
  private func served(_ queue: Int) {
    let ring = rings(queue)
    let published = UInt16(machine.peek(ring.device + 2, 2))
    if machine.waited {
      require(published == used[queue], "published-waiting-request")
      require(machine.scheduled.contains { $0.0 == queue && $0.1 }, "backpressure-not-rescheduled")
      return
    }
    require(published == available[queue], unserved)
    guard published != used[queue] else { return }
    used[queue] = published
    if interruptsByMessage {
      let last = machine.injected.last
      require(last?.0 == 0xfee0_1000 && last?.1 == 0x41, "sound-request-without-interrupt")
      machine.injected = []
    } else {
      require(machine.line, "sound-request-without-interrupt")
      require(barRead(64, 1) == .value(1), "sound-request-without-interrupt")
      require(!machine.line, "interrupt-line-stuck")
    }
  }

  // MARK: The window

  /// One access of the DAX window (Virtio 1.3 section 5.11.6.5; VM-020:
  /// bytes with no mapping read zero, a write that touches a read-only
  /// mapping fails whole).
  private func window(offset raw: UInt64, width: Int, value: UInt64?) {
    guard up, let windowOffset, machine.windowSize != 0 else {
      edge("window:none")
      return
    }
    let unit = UInt64(1) << UInt64(machine.hostBits ?? 12)
    let offset = raw % machine.windowSize / UInt64(width) * UInt64(width)
    var expected: UInt64 = 0
    var mapped = 0
    var blocked = false
    var writes: [(UInt64, UInt64, UInt8)] = []
    for index in 0..<UInt64(width) {
      let at = offset + index
      guard let unitHere = machine.units[at / unit], let file = machine.files[unitHere.file] else {
        continue
      }
      mapped += 1
      let place = unitHere.offset + at % unit
      if place < UInt64(file.bytes.count) { expected |= UInt64(file.bytes[Int(place)]) << (8 * index) }
      if !unitHere.writable { blocked = true }
      if let value { writes.append((unitHere.file, place, UInt8(truncatingIfNeeded: value >> (8 * index)))) }
    }
    machine.windowAccess = true
    machine.daxReads = 0
    machine.daxWrites = []
    defer { machine.windowAccess = false }
    if let value {
      let result = barWrite(windowOffset + offset, width, value & (UInt64.max >> UInt64(64 - 8 * width)))
      edge("window-write:\(mapped == 0 ? "unmapped" : blocked ? "read-only" : "mapped")")
      if blocked {
        require(result != .completed && machine.daxWrites.isEmpty, "wrote-read-only-mapping")
      } else {
        let made = machine.daxWrites.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        let owed = writes.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        require(
          result == .completed && made.count == owed.count
            && zip(made, owed).allSatisfy { $0 == $1 }, "window-write-differs")
      }
    } else {
      let result = barRead(windowOffset + offset, width)
      edge("window-read:\(mapped == 0 ? "unmapped" : "mapped")")
      require(result == .value(expected) && machine.daxReads == mapped, "window-read-differs")
    }
  }
}
