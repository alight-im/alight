import FuzzCore
import TVMM

/// Malformed-input harness for tvmm's device models (Tarwin sections 24.2,
/// 24.3 and 25.2): a guest is not trusted, and every register it writes and
/// every byte of the rings and buffers it shares is input. The harness
/// plays the guest of one virtio-blk function behind the PCI bridge, and
/// the machine under it (`GuestMachine`) judges what the device model does
/// to guest memory, to the disk image and to the interrupt lines.
///
/// Input layout: byte 0 and 1 shape the disk and the queues, then a script
/// of operations, one opcode byte each followed by its fields: raw
/// configuration-space and BAR accesses, guest memory writes, edits of
/// descriptors and of the available ring, the host refusing or delaying,
/// hot removal, and two things a sound driver does, bringing the device up
/// and sending a request. After a sound bring-up, and until the guest does
/// anything else, the device owes a sound driver's requests their answers.
public enum TvmmBlockFuzz: FuzzTarget {
  public static let name = "tvmm-block"
  public static let surface = "tvmm-hostile-guest"
  public static let maximumInputBytes = 384
  public static let failureVocabulary = [
    "dma-while-bus-master-off", "dma-before-driver-ok", "ring-access-outside-pinned-rings",
    "available-ring-read-out-of-order", "wrote-outside-used-ring",
    "used-ring-differs-from-transfers", "access-outside-guest-memory", "read-outside-request",
    "wrote-outside-writable-buffers", "pinned-unknown-queue", "pinned-invalid-queue",
    "pinned-queue-twice", "pinned-queue-not-negotiated", "reset-inside-request",
    "interrupt-while-bus-master-off", "request-inside-request", "transfer-never-published",
    "request-differs-from-descriptors", "served-invalid-chain", "request-without-available-entry",
    "pinned-unanswerable-request", "backpressure-without-host", "wrote-before-completion",
    "answerable-request-broke-queue", "reply-length-differs", "reply-outside-writable-buffers",
    "completed-under-backpressure", "status-differs-from-outcome", "read-data-differs-from-image",
    "reply-carries-bytes-nobody-asked-for", "sound-request-refused", "status-differs-from-rules",
    "image-access-outside-request", "image-call-repeated", "image-call-differs-from-request",
    "image-access-outside-disk", "wrote-read-only-image", "accepted-unoffered-feature",
    "ready-without-version-1", "enabled-queue-not-pinned", "enabled-invalid-queue",
    "pinned-queue-not-enabled", "bus-master-differs-from-command", "unbounded-service",
    "accepted-invalid-config-access", "absent-function-answered", "identity-differs",
    "bar-decode-differs", "bar-size-unusable", "offered-features-differ-from-disk",
    "configuration-differs-from-disk", "sound-driver-refused", "sound-kick-refused",
    "sound-resume-refused", "published-waiting-request", "backpressure-not-rescheduled",
    "sound-request-not-served", "used-ring-differs-from-requests",
    "sound-request-without-interrupt", "interrupt-line-stuck", "removed-function-kept-pins",
    "removed-function-kept-bus-master", "quarantined-function-visible", "sound-device-refused",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    let flags = bytes.u8()
    let shape = bytes.u8()
    let disk = DiskShape(
      sectors: [8, 16, 24, 1][Int(shape & 3)], readOnly: flags & 1 != 0, flush: flags & 2 != 0,
      discard: flags & 4 != 0, zeroes: flags & 8 != 0, maximumRanges: [4, 1, 2, 4][Int(shape >> 2 & 3)],
      maximumSectors: [8, 1, 32, 4][Int(shape >> 4 & 3)], unmapZeroes: flags & 16 != 0)
    guard
      let session = BlockSession(
        disk: disk, queueSize: [4, 8, 16, 16][Int(flags >> 6)], queueCount: flags & 32 != 0 ? 2 : 1)
    else {
      var refused = FuzzEvaluation(outcome: "refused")
      refused.fail("sound-device-refused")
      return refused
    }
    var operations = 0
    while bytes.remaining > 0, operations < 48 {
      operations += 1
      session.step(&bytes)
    }
    return session.machine.evaluation
  }
}

final class BlockSession {
  static let slot = 3
  static let apertureBase: UInt64 = 0xc000_0000
  static let apertureLength: UInt64 = 0x10_0000
  static let barBase: UInt64 = 0xc000_4000

  let machine: GuestMachine
  let bridge: VirtioPCIBridge
  let backing: BlockFeatures
  var block: VirtioBlock
  var barSize: UInt64 = 0
  var plugged = true
  /// A sound driver brought the device up and the guest has done nothing
  /// since that a sound driver would not.
  var honest = false
  var honestQueues = 0
  var interruptsByMessage = false
  var size = [0, 0]
  var available: [UInt16] = [0, 0]
  var used: [UInt16] = [0, 0]
  var sequence = [0, 0]
  var outstanding: [[(UInt16, UInt32)]] = [[], []]

  init?(disk: DiskShape, queueSize: Int, queueCount: Int) {
    machine = GuestMachine(disk: disk, queueSize: queueSize, queueCount: queueCount)
    backing = BlockFeatures(
      capacity: disk.sectors, readOnly: disk.readOnly, flush: disk.flush, discard: disk.discard,
      zero: disk.zeroes, maxRanges: disk.maximumRanges, maxSectors: disk.maximumSectors,
      unmapZeroes: disk.unmapZeroes)
    guard
      let bridge = VirtioPCIBridge(
        aperture: GuestAperture(base: Self.apertureBase, length: Self.apertureLength)),
      let block = VirtioBlock(
        queueSize: UInt16(queueSize), queues: queueCount, vectors: 2, backing: backing,
        host: machine),
      bridge.install(block.function, slot: Self.slot)
    else { return nil }
    self.bridge = bridge
    self.block = block
    // The size of the BAR, found as firmware finds it.
    _ = configWrite(0x10, 4, 0xffff_ffff)
    let mask = configRead(0x10, 4) ?? 0
    barSize = UInt64(~UInt32(truncatingIfNeeded: mask & ~0xf)) + 1
    require(
      barSize >= 8192 && barSize & (barSize - 1) == 0 && barSize <= Self.apertureLength,
      "bar-size-unusable")
    _ = configWrite(0x10, 4, 0)
  }

  func require(_ condition: Bool, _ name: String) { machine.evaluation.require(condition, name) }
  func edge(_ name: String) { machine.evaluation.edge(name) }

  // MARK: The guest's accesses

  private func prepare() {
    let transport = block.function.common.transport
    machine.ready = transport.ready()
    machine.features = transport.accepted
    machine.transfers = 0
    machine.waited = false
    machine.scheduled = []
  }

  /// What holds between any two accesses of the guest.
  private func settle() {
    let common = block.function.common
    require(common.transport.accepted & ~common.transport.offered == 0, "accepted-unoffered-feature")
    require(
      !common.transport.ready() || common.transport.accepted & (1 << 32) != 0,
      "ready-without-version-1")
    var enabled = 0
    for (index, queue) in common.queues.enumerated() {
      let ring = machine.rings[index]
      if queue.enabled {
        enabled += 1
        require(machine.sound(queue), "enabled-invalid-queue")
        require(
          ring?.size == Int(queue.size) && ring?.descriptor == queue.descriptor
            && ring?.driver == queue.driver && ring?.device == queue.device,
          "enabled-queue-not-pinned")
      } else {
        require(ring == nil, "pinned-queue-not-enabled")
      }
    }
    if plugged, let command = bridge.configRead(offset: UInt64(Self.slot) << 15 | 4, width: 2) {
      require((command & 4 != 0) == machine.master, "bus-master-differs-from-command")
    }
    require(machine.transfers <= 64, "unbounded-service")
    edge("state:\(common.transport.status):\(enabled)")
  }

  func configRead(_ register: UInt64, _ width: Int, slot: Int = BlockSession.slot) -> UInt64? {
    prepare()
    let value = bridge.configRead(offset: UInt64(slot) << 15 | register, width: width)
    settle()
    return value
  }

  func configWrite(_ register: UInt64, _ width: Int, _ value: UInt64, slot: Int = BlockSession.slot)
    -> Bool
  {
    prepare()
    let done = bridge.configWrite(offset: UInt64(slot) << 15 | register, width: width, value: value)
    settle()
    return done
  }

  func barRead(_ address: UInt64, _ width: Int) -> PCIMMIOReadResult {
    prepare()
    let result = bridge.readDecoding(address: address, width: width)
    settle()
    return result
  }

  func barWrite(_ address: UInt64, _ width: Int, _ value: UInt64) -> PCIMMIOWriteResult {
    prepare()
    let result = bridge.writeDecoding(address: address, width: width, value: value)
    settle()
    return result
  }

  /// Where the function's BAR is, as its configuration space says.
  private var bar: UInt64 {
    (bridge.configRead(offset: UInt64(Self.slot) << 15 | 0x10, width: 4) ?? 0) & 0xffff_fff0
  }

  /// Whether the bridge owes an access at `address` to the function.
  private func decodes(_ address: UInt64) -> Bool {
    guard plugged,
      let command = bridge.configRead(offset: UInt64(Self.slot) << 15 | 4, width: 2),
      command & 2 != 0
    else { return false }
    let base = bar
    return base >= Self.apertureBase && base + barSize <= Self.apertureBase + Self.apertureLength
      && address >= base && address - base < barSize
  }

  private func region(_ offset: UInt64) -> String {
    switch offset {
    case 0..<56: return "common"
    case 64: return "isr"
    case 256..<316: return "device"
    case 4096..<4104: return "notify"
    case 8192..<8256: return "msix"
    default: return "other"
    }
  }

  // MARK: The script

  func step(_ bytes: inout FuzzBytes) {
    let opcode = bytes.u8() % 14
    switch opcode {
    case 0, 1:
      let register = UInt64(bytes.u8())
      let mods = bytes.u8()
      let width = [1, 2, 4, 8][Int(mods & 3)]
      let slot = mods & 4 != 0 ? 4 : Self.slot
      let at = register + (mods & 8 != 0 ? 0x100 : 0) + (mods & 16 != 0 ? 1 : 0)
        + (mods & 32 != 0 ? 0x1000 : 0)
      let valid = width != 8 && at % UInt64(width) == 0
      let absent = !plugged || slot != Self.slot || mods & 32 != 0
      if opcode == 0 {
        let value = UInt64(bytes.u32()) & (UInt64.max >> UInt64(64 - 8 * min(width, 4)))
        honest = false
        let done = configWrite(at, width, value, slot: slot)
        require(valid || !done, "accepted-invalid-config-access")
        require(!valid || !absent || done, "absent-function-answered")
        edge("config-write:\(at < 0x40 ? "header" : at < 0x100 ? "capabilities" : "extended"):\(done)")
      } else {
        let value = configRead(at, width, slot: slot)
        require(valid || value == nil, "accepted-invalid-config-access")
        if valid, absent {
          require(value == UInt64.max >> UInt64(64 - 8 * width), "absent-function-answered")
        }
        if valid, !absent, at == 0, width == 4 { require(value == 0x1042_1af4, "identity-differs") }
        edge("config-read:\(value == nil ? "refused" : "answered")")
      }
    case 2, 3:
      let offset = UInt64(bytes.u16())
      let mods = bytes.u8()
      let width = [1, 2, 4, 8][Int(mods & 3)]
      var address = mods & 4 != 0 ? Self.apertureBase + offset * 16 : bar + offset
      if mods & 8 != 0 { address += 1 }
      if mods & 16 != 0 { address = offset << 8 }
      let inside = address >= Self.apertureBase
        && address + UInt64(width) <= Self.apertureBase + Self.apertureLength
      let valid = inside && address % UInt64(width) == 0
      let owed = valid && decodes(address)
      let part = owed ? region(address - bar) : "none"
      if opcode == 2 {
        let value = bytes.u64() & (UInt64.max >> UInt64(64 - 8 * width))
        honest = false
        let result = barWrite(address, width, value)
        require(valid || result == .invalid, "bar-decode-differs")
        if valid {
          require(owed ? result == .completed || result == .failure : result == .hole, "bar-decode-differs")
        }
        edge("bar-write:\(part):\(result)")
      } else {
        let result = barRead(address, width)
        require(valid || result == .invalid, "bar-decode-differs")
        if valid {
          if case .value = result {
            require(owed, "bar-decode-differs")
          } else {
            require(owed ? result == .failure : result == .hole, "bar-decode-differs")
          }
        }
        edge("bar-read:\(part):\(valid ? (owed ? "owed" : "hole") : "invalid")")
      }
    case 4:
      let offset = UInt64(bytes.u16()) % UInt64(GuestMachine.ramLength)
      let data = bytes.take(Int(bytes.u8() & 31))
      honest = false
      machine.poke(GuestMachine.ramBase + offset, data)
    case 5: bringUp(bytes.u8())
    case 6:
      let queue = Int(bytes.u8() & 1)
      request(
        queue: queue, kind: bytes.u8() % 8, sector: UInt64(bytes.u8()), count: UInt64(bytes.u8() % 5),
        variant: bytes.u8(), pattern: bytes.u8())
    case 7:
      let mood = bytes.u8()
      machine.mood.answer = HostMood.Answer(rawValue: mood & 3)!
      machine.mood.refusesPin = mood & 4 != 0
      machine.mood.refusesReset = mood & 8 != 0
      machine.mood.refusesBusMaster = mood & 16 != 0
      machine.mood.refusesInterrupt = mood & 32 != 0
      if machine.mood.refuses { honest = false }
      edge("mood:\(mood & 63)")
    case 8:
      let queue = Int(bytes.u8() & 1)
      guard plugged else { return }
      prepare()
      let resumed = block.resume(queue: queue)
      settle()
      edge("resume:\(resumed)")
      if honest, queue < honestQueues {
        require(resumed, "sound-resume-refused")
        served(queue)
      }
    case 9:
      // A reset is what a sound driver may always do.
      let result = barWrite(bar + 20, 1, 0)
      if result == .completed { forget() }
      honest = false
      edge("reset:\(result)")
    case 10: replug()
    case 11:
      // One field of the common configuration.
      let fields: [(UInt64, Int)] = [
        (0, 4), (4, 4), (8, 4), (12, 4), (16, 2), (20, 1), (22, 2), (24, 2), (26, 2), (28, 2),
        (32, 8), (40, 8), (48, 8), (36, 4), (44, 4), (52, 4),
      ]
      let (offset, width) = fields[Int(bytes.u8() & 15)]
      let value = bytes.u64() & (UInt64.max >> UInt64(64 - 8 * width))
      honest = false
      let result = barWrite(bar + offset, width, value)
      edge("common:\(offset):\(result)")
    case 12:
      // One descriptor, wherever the queue's table is thought to be.
      let queue = Int(bytes.u8() & 1)
      let index = UInt64(bytes.u8() & 15)
      let where_ = bytes.u16()
      let mods = bytes.u8()
      let address = mods & 0x80 != 0
        ? 0xffff_ffff_ffff_0000 | UInt64(where_) : GuestMachine.ramBase + UInt64(where_)
      let at = rings(queue).descriptor + index * 16
      honest = false
      machine.poke(at, 8, address)
      machine.poke(at + 8, 4, mods & 0x40 != 0 ? 0xffff_ff00 | UInt64(bytes.u8()) : UInt64(bytes.u16()))
      machine.poke(at + 12, 2, UInt64(mods & 7))
      machine.poke(at + 14, 2, UInt64(bytes.u8()))
    default:
      // The available ring: an entry and the index.
      let queue = Int(bytes.u8() & 1)
      let ring = rings(queue)
      honest = false
      machine.poke(ring.driver + 4 + 2 * UInt64(bytes.u8() & 15), 2, UInt64(bytes.u8()))
      machine.poke(ring.driver + 2, 2, UInt64(bytes.u16()))
      let result = barWrite(bar + 4096 + 4 * UInt64(queue), 2, UInt64(queue))
      edge("kick:\(result)")
    }
  }

  private func forget() {
    available = [0, 0]
    used = [0, 0]
    outstanding = [[], []]
  }

  // MARK: A sound driver

  private func rings(_ queue: Int) -> (descriptor: UInt64, driver: UInt64, device: UInt64) {
    let base = GuestMachine.ramBase + UInt64(queue) * 0x400
    return (base, base + 0x100, base + 0x200)
  }

  /// Virtio 1.3 sections 3.1.1 and 4.1.4, from a function in any state.
  private func bringUp(_ options: UInt8) {
    guard plugged else {
      edge("bring-up:unplugged")
      return
    }
    let sound = !machine.mood.refuses
    var done = true
    func write(_ offset: UInt64, _ width: Int, _ value: UInt64) {
      done = barWrite(Self.barBase + offset, width, value) == .completed && done
    }
    func read(_ offset: UInt64, _ width: Int) -> UInt64? {
      guard case .value(let value) = barRead(Self.barBase + offset, width) else {
        done = false
        return nil
      }
      return value
    }
    done = configWrite(0x9a, 2, 0) && done
    done = configWrite(0xa6, 1, 0) && done
    done = configWrite(4, 2, 6) && done
    done = configWrite(0x10, 4, Self.barBase) && done
    write(20, 1, 0)
    forget()
    machine.memory = [UInt8](repeating: 0, count: GuestMachine.ramLength)
    write(20, 1, 1)
    write(20, 1, 3)
    write(0, 4, 0)
    let low = read(4, 4) ?? 0
    write(0, 4, 1)
    let offered = (read(4, 4) ?? 0) << 32 | low
    if done {
      let disk = machine.disk
      func offers(_ bit: UInt64) -> Bool { offered & (1 << bit) != 0 }
      require(
        offers(32) && offers(5) == disk.readOnly && offers(9) == disk.flush
          && offers(12) == (machine.queueCount > 1) && offers(13) == disk.discard
          && offers(14) == disk.zeroes,
        "offered-features-differ-from-disk")
    }
    var wanted = offered
    if options & 1 != 0 { wanted &= ~(1 << 9) }
    if options & 2 != 0 { wanted &= ~(3 << 13) }
    if options & 4 != 0 { wanted &= ~(1 << 12) }
    write(8, 4, 0)
    write(12, 4, wanted & 0xffff_ffff)
    write(8, 4, 1)
    write(12, 4, wanted >> 32)
    write(20, 1, 11)
    done = read(20, 1) == 11 && done
    interruptsByMessage = options & 16 != 0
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
    honestQueues = wanted & (1 << 12) != 0 ? machine.queueCount : 1
    for queue in 0..<honestQueues {
      let ring = rings(queue)
      size[queue] = machine.queueSize
      write(22, 2, UInt64(queue))
      if options & 8 != 0, machine.queueSize >= 8 {
        size[queue] = machine.queueSize / 2
        write(24, 2, UInt64(size[queue]))
      }
      write(32, 8, ring.descriptor)
      write(40, 8, ring.driver)
      write(48, 8, ring.device)
      if interruptsByMessage { write(26, 2, 1) }
      write(28, 2, 1)
    }
    write(20, 1, 15)
    if done { require(read(256, 8) == machine.disk.sectors, "configuration-differs-from-disk") }
    if sound { require(done, "sound-driver-refused") }
    honest = sound && done
    edge("bring-up:\(done):\(honestQueues):\(interruptsByMessage)")
  }

  /// One request of virtio-blk (section 5.2.6), sound unless `variant`
  /// says otherwise, and a notification.
  private func request(
    queue: Int, kind: UInt8, sector: UInt64, count: UInt64, variant: UInt8, pattern: UInt8
  ) {
    if honest, queue >= honestQueues {
      edge("request:no-queue")
      return
    }
    let ring = rings(queue)
    let slots = UInt64(size[queue] == 0 ? machine.queueSize : size[queue])
    defer {
      let result = barWrite(bar + 4096 + 4 * UInt64(queue), 2, UInt64(queue))
      edge("kick:\(result)")
      if honest {
        require(result == .completed, "sound-kick-refused")
        served(queue)
      }
    }
    // A request the host has not finished is still the device's.
    guard outstanding[queue].isEmpty else { return }
    let buffers = GuestMachine.ramBase + 0x1000 + UInt64(queue) * 0x1000
    let header = buffers
    let data = buffers + 0x40
    let status = buffers + 0xa00
    var type: UInt64
    var parts: [(UInt64, UInt64, Bool)] = []
    var first = sector
    let far = variant & 1 != 0
    let ragged: UInt64 = variant & 2 != 0 ? 100 : 0
    switch kind {
    case 0, 7:
      type = 0
      if far { first |= 1 << 40 }
      if kind == 7 {
        parts = [(data, count * 512 + ragged + 1, true)]
      } else {
        if count * 512 + ragged != 0 { parts.append((data, count * 512 + ragged, true)) }
        parts.append((status, 1, true))
      }
    case 1:
      type = 1
      if far { first |= 1 << 40 }
      let length = count * 512 + ragged
      machine.poke(data, (0..<Int(length)).map { pattern &+ UInt8(truncatingIfNeeded: $0) })
      if length != 0 { parts.append((data, length, false)) }
      parts.append((status, 1, true))
    case 2:
      type = 4
      if far { first = 1 }
      parts = [(status, 1, true)]
    case 3, 4:
      type = kind == 3 ? 11 : 13
      let ranges = 1 + UInt64(variant >> 6)
      for index in 0..<ranges {
        machine.poke(data + index * 16, 8, sector + index * count)
        machine.poke(data + index * 16 + 8, 4, variant & 32 != 0 ? 0x1_0000 : count)
        machine.poke(data + index * 16 + 12, 4, UInt64(variant & 3))
      }
      parts = [(data, ranges * 16, false), (status, 1, true)]
      first = 0
    case 5:
      type = 8
      parts = [(data, 20, true), (status, 1, true)]
    default:
      type = 2 + 3 * UInt64(pattern)
      parts = [(status, 1, true)]
    }
    machine.poke(header, 4, type)
    machine.poke(header + 4, 4, 0)
    machine.poke(header + 8, 8, first)
    if variant & 16 != 0 {
      parts.insert(contentsOf: [(header, 8, false), (header + 8, 8, false)], at: 0)
    } else {
      parts.insert((header, 16, false), at: 0)
    }
    if variant & 4 != 0 {
      parts.removeLast()
      honest = false
    }
    let head = UInt64(sequence[queue]) % slots
    sequence[queue] += 1
    var writable: UInt64 = 0
    for (index, part) in parts.enumerated() {
      let at = ring.descriptor + (head + UInt64(index)) % slots * 16
      let last = index == parts.count - 1
      var flags: UInt64 = part.2 ? 2 : 0
      if !last || variant & 8 != 0 { flags |= 1 }
      machine.poke(at, 8, part.0)
      machine.poke(at + 8, 4, part.1)
      machine.poke(at + 12, 2, flags)
      machine.poke(at + 14, 2, last ? head : (head + UInt64(index) + 1) % slots)
      if part.2 { writable += part.1 }
    }
    if variant & 8 != 0 { honest = false }
    machine.poke(ring.driver + 4 + 2 * (UInt64(available[queue]) % slots), 2, head)
    available[queue] &+= 1
    machine.poke(ring.driver + 2, 2, UInt64(available[queue]))
    outstanding[queue].append((UInt16(head), UInt32(writable)))
  }

  /// After a notification or a resumption of a sound driver's queue: every
  /// request the host did not delay is answered, in order, with an interrupt.
  private func served(_ queue: Int) {
    let ring = rings(queue)
    let published = UInt16(machine.peek(ring.device + 2, 2))
    if machine.waited {
      require(published == used[queue], "published-waiting-request")
      require(
        machine.scheduled.contains { $0.0 == queue && $0.1 }, "backpressure-not-rescheduled")
      return
    }
    require(published == available[queue], "sound-request-not-served")
    guard published != used[queue] else { return }
    var index = used[queue]
    while index != published, !outstanding[queue].isEmpty {
      let entry = ring.device + 4 + 8 * UInt64(Int(index) % size[queue])
      let (head, length) = outstanding[queue].removeFirst()
      require(
        machine.peek(entry, 4) == UInt64(head) && machine.peek(entry + 4, 4) == UInt64(length),
        "used-ring-differs-from-requests")
      index &+= 1
    }
    used[queue] = published
    if interruptsByMessage {
      let last = machine.injected.last
      require(last?.0 == 0xfee0_1000 && last?.1 == 0x41, "sound-request-without-interrupt")
      machine.injected = []
    } else {
      require(machine.line, "sound-request-without-interrupt")
      let cause = barRead(Self.barBase + 64, 1)
      require(cause == .value(1), "sound-request-without-interrupt")
      require(!machine.line, "interrupt-line-stuck")
    }
  }

  /// Hot removal, and a new function in the slot once the old one is gone.
  private func replug() {
    honest = false
    prepare()
    let removed = bridge.remove(slot: Self.slot)
    edge("remove:\(removed)")
    guard removed else {
      // The function is neither usable nor gone: the guest sees an empty slot.
      plugged = false
      require(
        bridge.configRead(offset: UInt64(Self.slot) << 15, width: 4) == 0xffff_ffff,
        "quarantined-function-visible")
      require(
        bridge.readDecoding(address: Self.barBase + 20, width: 1) == .hole,
        "quarantined-function-visible")
      return
    }
    require(machine.rings.isEmpty, "removed-function-kept-pins")
    require(!machine.master, "removed-function-kept-bus-master")
    machine.unplugged()
    forget()
    guard
      let next = VirtioBlock(
        queueSize: UInt16(machine.queueSize), queues: machine.queueCount, vectors: 2,
        backing: backing, host: machine),
      bridge.install(next.function, slot: Self.slot)
    else {
      machine.evaluation.fail("sound-device-refused")
      return
    }
    block = next
    plugged = true
    settle()
  }
}
