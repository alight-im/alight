import FuzzCore
import TarwinPanic

// MARK: The per-CPU capture area

extension PanicFuzz {
  static func captureSeeds() -> [[UInt8]] {
    func make(_ cpus: UInt8, _ registers: UInt8, _ frames: UInt8, _ flags: UInt8, _ ops: [[UInt8]])
      -> [UInt8]
    {
      [2, cpus, registers, frames, flags] + ops.flatMap { $0 }
    }
    let begin: UInt8 = 0
    let put: UInt8 = 1
    let append: UInt8 = 2
    let finish: UInt8 = 3
    let seal: UInt8 = 4
    let read: UInt8 = 5
    return [
      // One CPU captures and publishes; another is sealed before it answers.
      make(3, 8, 3, 0, [
        [begin, 0, 0], [put, 0, 0], [put, 0, 7], [append, 0, 1], [append, 0, 2], [finish, 0, 1],
        [read, 0, 0], [seal, 1, 1], [begin, 1, 0], [read, 1, 0], [seal, 2, 0], [read, 2, 0],
      ]),
      // Sealed while writing: the late writer goes on and then tries to publish.
      make(2, 8, 2, 0, [
        [begin, 1, 0], [put, 1, 1], [seal, 1, 1], [put, 1, 2], [append, 1, 9], [finish, 1, 2],
        [read, 1, 0], [begin, 1, 0],
      ]),
      // Offsets, frames and CPU numbers outside the geometry.
      make(2, 5, 1, 0, [
        [begin, 0, 0], [put, 0, 5], [put, 0, 200], [put, 0, 255], [append, 0, 1], [append, 0, 2],
        [put, 250, 0], [append, 255, 0], [begin, 220, 0], [finish, 230, 1], [seal, 240, 1],
        [read, 250, 0], [finish, 0, 3], [finish, 0, 1], [begin, 0, 0], [seal, 0, 1], [read, 0, 0],
      ]),
      make(1, 1, 0, 0, [[begin, 0, 0], [append, 0, 1], [finish, 0, 4], [read, 0, 0]]),
      // Storage the area must not adopt: misaligned, too short, no CPUs, no registers.
      make(2, 8, 2, 1, []), make(2, 8, 2, 2, []), make(0, 8, 2, 0, []), make(2, 0, 2, 0, []),
    ]
  }

  static func capture(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let cpuCount = UInt32(bytes.u8() % 5)
    let registerCapacity = UInt32(bytes.u8() % 20)
    let frameCapacity = UInt32(bytes.u8() % 5)
    let flags = bytes.u8()
    // The harness's own arithmetic for the area: a 16-byte header, the
    // registers rounded to 8, then the frames, per CPU.
    let geometrySound = cpuCount > 0 && registerCapacity > 0
    let needed = Int(cpuCount) * (16 + Int((registerCapacity + 7) & ~7) + Int(frameCapacity) * 8)
    let reported = PanicCaptureArea.bytesRequired(
      cpuCount: cpuCount, registerCapacity: registerCapacity, frameCapacity: frameCapacity)
    var evaluation = FuzzEvaluation(outcome: "capture")
    evaluation.require(
      geometrySound ? (reported ?? 0) >= needed : reported == nil, "area-adopted-bad-storage")
    let size = reported ?? needed
    let guardBytes = 64
    let whole = UnsafeMutableRawBufferPointer.allocate(byteCount: size + 2 * guardBytes, alignment: 8)
    defer { whole.deallocate() }
    for index in 0..<whole.count { whole[index] = 0xa5 }
    let misaligned = flags & 1 != 0
    let short = flags & 2 != 0 && size > 0
    let offset = guardBytes + (misaligned ? 1 : 0)
    let given = short ? size - 1 : size - (misaligned ? 1 : 0)
    let storage = UnsafeMutableRawBufferPointer(rebasing: whole[offset..<(offset + max(given, 0))])
    let adopted = PanicCaptureArea(
      storage: storage, cpuCount: cpuCount, registerCapacity: registerCapacity,
      frameCapacity: frameCapacity)
    func guardsIntact() -> Bool {
      for index in 0..<guardBytes where whole[index] != 0xa5 { return false }
      for index in (offset + max(given, 0))..<whole.count where whole[index] != 0xa5 { return false }
      return true
    }
    guard let area = adopted else {
      evaluation.edge("capture:refused:\(geometrySound):\(misaligned):\(short)")
      evaluation.require(guardsIntact(), "wrote-outside-area")
      return evaluation
    }
    evaluation.require(geometrySound && !misaligned && !short, "area-adopted-bad-storage")
    guard geometrySound && !misaligned && !short else { return evaluation }

    struct Slot {
      var state = 0  // 0 empty, 1 writing, 2 published, 3 unresponsive, 4 offline
      var late = false
      var registers: [UInt8] = []
      var registerCount: UInt32 = 0
      var frames: [UInt64] = []
      var source: UInt8 = 0
    }
    var slots = [Slot](repeating: Slot(), count: Int(cpuCount))
    for index in slots.indices { slots[index].registers = [UInt8](repeating: 0, count: Int(registerCapacity)) }
    func check(_ cpu: UInt32, _ evaluation: inout FuzzEvaluation) {
      let status = area.status(cpu: cpu)
      guard cpu < cpuCount else {
        evaluation.require(
          status == .offline && !area.isCaptured(cpu: cpu) && area.registerByteCount(cpu: cpu) == 0
            && area.frameCount(cpu: cpu) == 0 && area.frame(cpu: cpu, index: 0) == 0
            && area.registerByte(cpu: cpu, offset: 0) == 0, "capture-read-differs")
        return
      }
      let slot = slots[Int(cpu)]
      let published = slot.state == 2
      var same = area.isCaptured(cpu: cpu) == published
      switch status {
      case .captured(let source): same = same && published && source.rawValue == slot.source
      case .offline: same = same && slot.state == 4
      case .unresponsive: same = same && slot.state != 2 && slot.state != 4
      }
      // An unpublished slot's bytes are never part of the record.
      let registers = published ? slot.registerCount : 0
      let frames = published ? UInt32(slot.frames.count) : 0
      same = same && area.registerByteCount(cpu: cpu) == registers && area.frameCount(cpu: cpu) == frames
        && area.recordRegisterByteCount(cpu: cpu) == registers + 1
      for index in 0..<(registerCapacity + 2) {
        let expected = index < registers ? slot.registers[Int(index)] : 0
        same = same && area.registerByte(cpu: cpu, offset: index) == expected
          && area.recordRegisterByte(cpu: cpu, offset: index + 1) == expected
      }
      for index in 0..<(frameCapacity + 2) {
        same = same && area.frame(cpu: cpu, index: index) == (index < frames ? slot.frames[Int(index)] : 0)
      }
      let statusByte: UInt8 = published ? slot.source : slot.state == 4 ? 0xfe : 0xff
      same = same && area.recordRegisterByte(cpu: cpu, offset: 0) == statusByte
      evaluation.require(same, "capture-read-differs")
    }

    var steps = 0
    while !bytes.exhausted && steps < 48 {
      steps += 1
      let operation = bytes.u8() % 6
      let cpuCode = bytes.u8()
      let argument = bytes.u8()
      let cpu: UInt32 =
        cpuCode < 200 ? UInt32(cpuCode) % cpuCount : cpuCode == 255 ? .max : cpuCount + UInt32(cpuCode - 200)
      let inside = cpu < cpuCount
      let writing = inside && (slots[Int(cpu)].state == 1 || slots[Int(cpu)].late)
      switch operation {
      case 0:
        let claimed = area.begin(cpu: cpu)
        let expected = inside && slots[Int(cpu)].state == 0
        evaluation.require(claimed == expected, "capture-step-differs")
        if expected { slots[Int(cpu)].state = 1 }
        evaluation.edge("capture:begin:\(inside ? slots[Int(cpu)].state : -1):\(claimed)")
      case 1:
        // Register bytes are written only by a CPU that claimed its slot.
        guard writing || !inside else { continue }
        let offset: UInt32 = argument < 128 ? UInt32(argument) % (registerCapacity + 2) : argument == 255 ? .max : registerCapacity + UInt32(argument)
        let stored = area.putRegisterByte(cpu: cpu, offset: offset, argument ^ 0x5c)
        let expected = inside && offset < registerCapacity
        evaluation.require(stored == expected, "capture-step-differs")
        if expected && slots[Int(cpu)].state == 1 {
          slots[Int(cpu)].registers[Int(offset)] = argument ^ 0x5c
          slots[Int(cpu)].registerCount = max(slots[Int(cpu)].registerCount, offset + 1)
        }
        evaluation.edge("capture:put:\(inside):\(stored)")
      case 2:
        guard writing || !inside else { continue }
        let value = 0xffff_8000_0000_0000 | UInt64(argument)
        let stored = area.appendFrame(cpu: cpu, value)
        if inside && slots[Int(cpu)].state == 1 {
          let expected = slots[Int(cpu)].frames.count < Int(frameCapacity)
          evaluation.require(stored == expected, "capture-step-differs")
          if expected { slots[Int(cpu)].frames.append(value) }
        } else if !inside {
          evaluation.require(!stored, "capture-step-differs")
        }
        evaluation.edge("capture:frame:\(inside):\(stored)")
      case 3:
        guard let source = PanicStopSource(rawValue: 1 + argument % 4) else { continue }
        let published = area.finish(cpu: cpu, source: source)
        let expected = inside && slots[Int(cpu)].state == 1
        evaluation.require(published == expected, "capture-step-differs")
        if expected {
          slots[Int(cpu)].state = 2
          slots[Int(cpu)].source = source.rawValue
        }
        if inside { slots[Int(cpu)].late = false }
        evaluation.edge("capture:finish:\(inside ? slots[Int(cpu)].state : -1):\(published)")
      case 4:
        let online = argument & 1 != 0
        if inside, slots[Int(cpu)].state < 2 {
          slots[Int(cpu)].late = slots[Int(cpu)].state == 1
          slots[Int(cpu)].state = online ? 3 : 4
        }
        let status = area.seal(cpu: cpu, online: online)
        evaluation.require(status == area.status(cpu: cpu), "capture-step-differs")
        evaluation.edge("capture:seal:\(inside ? slots[Int(cpu)].state : -1):\(slots.indices.contains(Int(cpu)) && slots[Int(cpu)].late)")
        check(cpu, &evaluation)
      default:
        check(cpu, &evaluation)
      }
    }
    for cpu in 0..<cpuCount { check(cpu, &evaluation) }
    evaluation.require(guardsIntact(), "wrote-outside-area")
    return evaluation
  }
}

// MARK: The firmware watchdog table

final class RegisterLog {
  struct Access {
    var write: Bool
    var space: UInt8
    var address: UInt64
    var width: UInt8
    var value: UInt32
  }
  var accesses: [Access] = []
  var readValue: UInt32 = 0
}

struct LoggedRegisters: WatchdogRegisterIO {
  let log: RegisterLog
  mutating func read(space: UInt8, address: UInt64, width: UInt8) -> UInt32 {
    log.accesses.append(.init(write: false, space: space, address: address, width: width, value: 0))
    return log.readValue
  }
  mutating func write(space: UInt8, address: UInt64, width: UInt8, _ value: UInt32) {
    log.accesses.append(.init(write: true, space: space, address: address, width: width, value: value))
  }
}

extension PanicFuzz {
  struct TableEntry {
    var action: UInt8
    var operation: UInt8
    var space: UInt8 = 1
    var bits: UInt8 = 32
    var shift: UInt8 = 0
    var access: UInt8 = 3
    var address: UInt64
    var value: UInt32 = 0
    var mask: UInt32 = 0xffff_ffff
  }

  static func table(period: UInt32, maximum: UInt32, minimum: UInt32, flags: UInt8, _ entries: [TableEntry])
    -> [UInt8]
  {
    var writer = FuzzWriter()
    for byte in [0x57, 0x44, 0x41, 0x54] as [UInt8] { writer.u8(byte) }
    writer.u32(UInt32(68 + 24 * entries.count))
    while writer.bytes.count < 48 { writer.u8(0) }
    writer.u32(period)
    writer.u32(maximum)
    writer.u32(minimum)
    writer.u8(flags)
    while writer.bytes.count < 64 { writer.u8(0) }
    writer.u32(UInt32(entries.count))
    for entry in entries {
      writer.u8(entry.action)
      writer.u8(entry.operation)
      writer.u16(0)
      writer.u8(entry.space)
      writer.u8(entry.bits)
      writer.u8(entry.shift)
      writer.u8(entry.access)
      writer.u64(entry.address)
      writer.u32(entry.value)
      writer.u32(entry.mask)
    }
    return writer.bytes
  }

  static func watchdogSeeds() -> [[UInt8]] {
    func make(_ flags: UInt8, _ storage: UInt8, _ timeout: UInt8, _ read: UInt32, _ table: [UInt8])
      -> [UInt8]
    {
      var writer = FuzzWriter()
      writer.u8(3)
      writer.u8(flags)
      writer.u8(storage)
      writer.u8(timeout)
      writer.u32(read)
      return writer.bytes + table
    }
    let full: [TableEntry] = [
      TableEntry(action: 0x01, operation: 2, address: 0x460, value: 1, mask: 1),
      TableEntry(action: 0x06, operation: 3, address: 0x464, mask: 0x3ff),
      TableEntry(action: 0x09, operation: 0x82, shift: 11, address: 0x468, value: 0, mask: 1),
      TableEntry(action: 0x08, operation: 0, shift: 11, address: 0x468, value: 0, mask: 1),
      TableEntry(action: 0x0b, operation: 0x82, shift: 11, address: 0x468, value: 1, mask: 1),
      TableEntry(action: 0x0a, operation: 0, shift: 11, address: 0x468, value: 1, mask: 1),
      TableEntry(action: 0x11, operation: 0x82, space: 0, bits: 8, shift: 1, access: 0, address: 0xfed0_0000, value: 0, mask: 1),
      TableEntry(action: 0x20, operation: 0, bits: 16, shift: 9, access: 2, address: 0x466, value: 1, mask: 1),
      TableEntry(action: 0x21, operation: 0x82, bits: 16, shift: 9, access: 2, address: 0x466, value: 1, mask: 1),
    ]
    let whole = table(period: 600, maximum: 1023, minimum: 2, flags: 0x81, full)
    let least = table(period: 1000, maximum: 60, minimum: 1, flags: 1, Array(full[0..<3]))
    var out: [[UInt8]] = []
    for timeout in 0..<7 as Range<UInt8> { out.append(make(1, 11, timeout, 0, whole)) }
    out.append(make(1, 11, 3, 0xffff_ffff, whole))
    out.append(make(1, 11, 3, 0x800, whole))
    out.append(make(1, 3, 3, 0, least))
    out.append(make(1, 2, 3, 0, least))  // more entries than storage
    out.append(make(0, 11, 3, 0, whole))  // checksum as built: wrong
    out.append(make(1, 11, 3, 0, table(period: 600, maximum: 1023, minimum: 2, flags: 0x80, full)))
    out.append(make(1, 11, 3, 0, table(period: 0, maximum: 1023, minimum: 2, flags: 1, full)))
    out.append(make(1, 11, 3, 0, table(period: 600, maximum: 5, minimum: 9, flags: 1, full)))
    out.append(make(1, 11, 3, 0, table(period: 600, maximum: 1023, minimum: 2, flags: 1, Array(full[1...]))))
    out.append(make(1, 11, 3, 0, Array(whole.dropLast(5))))
    var entry = full[0]
    entry.space = 2
    out.append(make(1, 11, 3, 0, table(period: 600, maximum: 1023, minimum: 2, flags: 1, [entry] + full)))
    entry = full[0]
    entry.address = 0x1_0000
    out.append(make(1, 11, 3, 0, table(period: 600, maximum: 1023, minimum: 2, flags: 1, [entry] + full)))
    entry = full[0]
    entry.operation = 4
    out.append(make(1, 11, 3, 0, table(period: 600, maximum: 1023, minimum: 2, flags: 1, [entry] + full)))
    entry = full[0]
    entry.access = 4
    out.append(make(1, 11, 3, 0, table(period: 600, maximum: 1023, minimum: 2, flags: 1, [entry] + full)))
    entry = full[0]
    entry.shift = 40
    out.append(make(1, 11, 3, 0, table(period: 600, maximum: 1023, minimum: 2, flags: 1, [entry] + full)))
    // A count field narrower than the count range the header promises.
    var narrow = full
    narrow[1].mask = 0x0f
    out.append(make(1, 11, 3, 0, table(period: 600, maximum: 1023, minimum: 2, flags: 1, narrow)))
    // A period and count range whose product is more nanoseconds than fit.
    out.append(make(1, 11, 3, 0, table(period: 0xffff_ffff, maximum: 0xffff_ffff, minimum: 1, flags: 1, full)))
    // An entry count that reaches past the table.
    var long = whole
    long[64] = 200
    out.append(make(1, 11, 3, 0, long))
    out.append(make(3, 11, 3, 0, whole + [1, 2, 3]))
    return out
  }

  static func watchdog(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let flags = bytes.u8()
    let storageCount = Int(bytes.u8() % 13)
    let timeoutCode = bytes.u8() % 7
    let log = RegisterLog()
    log.readValue = bytes.u32()
    var table = bytes.rest()
    func u32(_ at: Int) -> UInt32 {
      var value: UInt32 = 0
      for index in 0..<4 where at + index < table.count { value |= UInt32(table[at + index]) << UInt32(8 * index) }
      return value
    }
    if flags & 2 != 0, table.count >= 8 {
      for index in 0..<4 { table[4 + index] = UInt8(truncatingIfNeeded: table.count >> (8 * index)) }
    }
    let declared = Int(u32(4))
    if flags & 1 != 0, table.count >= 68, declared <= table.count, declared > 9 {
      table[9] = 0
      var sum: UInt8 = 0
      for byte in table[0..<declared] { sum &+= byte }
      table[9] = 0 &- sum
    }
    // The harness's own reading of the table.
    var sound = table.count >= 68 && Array(table[0..<4]) == [0x57, 0x44, 0x41, 0x54]
      && declared >= 68 && declared <= table.count
    if sound {
      var sum: UInt8 = 0
      for byte in table[0..<declared] { sum &+= byte }
      sound = sum == 0 && Int(u32(64)) <= (declared - 68) / 24
    }
    struct Register: Equatable {
      var space: UInt8
      var address: UInt64
      var width: UInt8
    }
    struct Named {
      var action: UInt8
      var operation: UInt8
      var register: Register
      var shift: UInt32
      var mask: UInt32
      var usable: Bool
    }
    var named: [Named] = []
    if sound {
      for index in 0..<Int(u32(64)) {
        let base = 68 + 24 * index
        let access = table[base + 7]
        let bits = table[base + 5]
        let width: UInt8 = access == 0 ? bits / 8 : access == 3 ? 4 : access
        let register = Register(
          space: table[base + 4], address: UInt64(u32(base + 8)) | UInt64(u32(base + 12)) << 32,
          width: width)
        let usable =
          register.space <= 1 && [1, 2, 4].contains(width) && (access != 0 || bits % 8 == 0)
          && access <= 3 && (register.space == 0 || register.address <= 0xffff)
          && table[base + 6] < 32 && table[base + 1] & 0x7f <= 3
        named.append(
          Named(
            action: table[base], operation: table[base + 1], register: register,
            shift: UInt32(table[base + 6] & 31), mask: u32(base + 20), usable: usable))
      }
    }

    let guardCount = 2
    let storage = UnsafeMutableBufferPointer<WatchdogInstruction>.allocate(capacity: storageCount + guardCount)
    defer { storage.deallocate() }
    storage.initialize(repeating: WatchdogInstruction())
    let made = ChipsetWatchdog.make(
      io: LoggedRegisters(log: log),
      storage: UnsafeMutableBufferPointer(rebasing: storage[0..<storageCount]), length: table.count
    ) { $0 >= 0 && $0 < table.count ? table[$0] : 0 }

    var evaluation = FuzzEvaluation(outcome: "watchdog")
    evaluation.require(
      (storageCount..<(storageCount + guardCount)).allSatisfy { storage[$0] == WatchdogInstruction() },
      "wrote-outside-storage")
    switch made {
    case .failure(let error):
      evaluation.outcome = "watchdog:refused"
      evaluation.edge("watchdog:refused:\(error):\(sound)")
      evaluation.require(log.accesses.isEmpty, "refused-table-touched-registers")
      return evaluation
    case .success(var watchdog):
      evaluation.outcome = "watchdog:accepted"
      evaluation.edge("watchdog:accepted")
      evaluation.require(sound, "accepted-damaged-table")
      guard sound else { return evaluation }
      evaluation.require(table[60] & 1 != 0, "accepted-disabled-watchdog")
      evaluation.require(named.count <= storageCount, "instructions-over-storage")
      evaluation.require(log.accesses.isEmpty, "refused-table-touched-registers")
      let period = UInt64(u32(48)) * 1_000_000
      let limit = UInt64(u32(52))
      let (range, rangeOverflows) = period.multipliedReportingOverflow(by: limit)
      // The longest timeout the hardware can count is limit periods; the
      // kernel reads it when it pairs the watchdog with its policy, so it
      // must be answerable for every table it accepted.
      if rangeOverflows {
        evaluation.fail("watchdog-range-overflows")
        evaluation.edge("watchdog:range-overflows")
        return evaluation
      }
      evaluation.require(watchdog.maximumTimeoutNanoseconds == range, "watchdog-range-differs")
      let timeout: UInt64 = [0, 1, 1_000_000, 30_000_000_000, range, range &+ 1, .max][Int(timeoutCode)]
      let started = watchdog.start(timeoutNanoseconds: timeout)
      let startAccesses = log.accesses
      let serviced = watchdog.service()
      let stopped = watchdog.stop()
      let indication = watchdog.takeWatchdogResetIndication()
      evaluation.edge("watchdog:start:\(started):\(timeoutCode):service:\(serviced):stop:\(stopped):was:\(indication.map { "\($0)" } ?? "unknown")")
      for action in Set(named.map(\.action)).sorted() where action < 0x30 {
        evaluation.edge("watchdog:action:\(action)")
      }
      // The kernel touches exactly the registers the firmware named, the
      // way it named them, and none it cannot address.
      for access in log.accesses {
        let register = Register(space: access.space, address: access.address, width: access.width)
        let entries = named.filter { $0.register == register }
        evaluation.require(!entries.isEmpty, "register-access-outside-table")
        evaluation.require(entries.allSatisfy(\.usable) && named.allSatisfy(\.usable), "unusable-register-accessed")
        guard access.write else { continue }
        let writers = entries.filter { $0.operation & 0x7f >= 2 }
        evaluation.require(!writers.isEmpty, "register-access-outside-table")
        // Bits outside an instruction's field are zero, or the value read
        // back when the instruction preserves the register.
        let fits = writers.contains { entry in
          let field = entry.mask << entry.shift
          let rest = entry.operation & 0x80 != 0 ? log.readValue & ~field : 0
          return access.value & ~field == rest
        }
        evaluation.require(fits, "write-outside-mask")
      }
      if started {
        evaluation.require(timeout > 0 && timeout <= range && period > 0, "countdown-over-hardware-range")
        // The count the hardware was given lasts at least as long as asked.
        let counters = named.filter { $0.action == 0x06 && $0.operation & 0x7f == 3 }
        if counters.count == 1, let entry = counters.first,
          named.filter({ $0.register == entry.register && $0.operation & 0x7f >= 2 }).count == 1,
          let write = startAccesses.last(where: {
            $0.write && Register(space: $0.space, address: $0.address, width: $0.width) == entry.register
          })
        {
          let width = UInt32(entry.register.width) * 8
          let lanes: UInt32 = width == 32 ? .max : 1 << width - 1
          let visible = write.value & lanes
          let count = UInt64(visible >> entry.shift & entry.mask)
          // A count field that cannot hold every count of the range the
          // header declares (too narrow, or with holes) is firmware
          // contradicting itself; what the hardware then counts is
          // not something the table says (decision FZ-011).
          let holds = (entry.mask << entry.shift & lanes) >> entry.shift
          guard holds & (holds &+ 1) == 0, limit <= UInt64(holds) else {
            evaluation.edge("watchdog:count-field-narrower-than-range")
            return evaluation
          }
          evaluation.edge("watchdog:count:\(count == limit ? "limit" : count == UInt64(u32(56)) ? "floor" : "between")")
          evaluation.require(count <= limit && count >= UInt64(u32(56)), "countdown-over-hardware-range")
          evaluation.require(count &* period >= timeout || count.multipliedReportingOverflow(by: period).overflow, "countdown-shorter-than-asked")
        }
      }
      return evaluation
    }
  }
}

// MARK: Recovery

extension PanicFuzz {
  static func recoverySeeds() -> [[UInt8]] {
    // Evidence byte: bit 0 signature, 1 target, 2 system image, then the
    // version (3 bits) and the counter (3 bits, bit 6 set: unreadable).
    func evidence(_ flags: UInt8, _ version: UInt8, _ floor: UInt8?) -> [UInt8] {
      [flags, version | (floor ?? 0) << 3 | (floor == nil ? 0x40 : 0)]
    }
    let good = evidence(7, 3, 3)
    var out: [[UInt8]] = []
    out.append([4, 2, 0, 0, 0] + good + [1, 1] + good + [5, 0, 5, 1, 5, 2])
    out.append([4, 2, 1, 5, 1, 5, 4])
    out.append([4, 0, 0, 0, 0] + good)
    out.append([4, 1, 0, 0, 0] + good)
    for flags in 0..<8 as Range<UInt8> { out.append([4, 2, 0, 0, 0] + evidence(flags, 3, 3) + [1, 1] + evidence(flags, 3, 3)) }
    out.append([4, 2, 0, 0, 0] + evidence(7, 2, 3) + [1, 0] + evidence(7, 2, 3))
    out.append([4, 2, 0, 0, 0] + evidence(7, 3, nil) + [1, 0] + evidence(7, 3, nil))
    out.append([4, 2, 0, 0, 2] + good + [1, 2] + good + [0, 3] + good)
    // Erase: refused without a credential, after a rejection, after a lockout.
    out.append([4, 2, 0, 3, 0, 2, 1, 3, 0, 2, 2, 3, 0])
    // Erase in order, with a step offered early, repeated and after the end.
    out.append([
      4, 2, 0, 2, 0, 3, 0, 3, 0, 5, 0, 0, 0,
    ] + good + [4, 1, 4, 0, 4, 0, 4, 2, 4, 1, 4, 2, 4, 3, 4, 2, 5, 0, 0, 0] + good + [1, 0] + good + [0, 0] + good + [3, 0])
    out.append([4, 2, 0, 2, 3, 3, 0, 4, 0, 4, 1, 4, 2, 3, 0, 2, 0, 2, 1, 3, 0])
    return out
  }

  static func recovery(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let slots: [BootSlot] = [.a, .b, .recovery, .recovery]
    let bootSlot = slots[Int(bytes.u8() & 3)]
    let image: KernelImageKind = bytes.u8() & 1 == 0 ? .release : .debug
    var evaluation = FuzzEvaluation(outcome: "recovery")
    guard var session = RecoverySession(bootSlot: bootSlot, image: image) else {
      evaluation.outcome = "recovery:none"
      evaluation.edge("recovery:none")
      evaluation.require(bootSlot != .recovery, "valid-boot-set-refused")
      return evaluation
    }
    evaluation.require(bootSlot == .recovery, "recovery-outside-recovery-set")
    var confirmed = false
    var due: UInt8?
    var erased = false
    var steps = 0
    while !bytes.exhausted && steps < 40 {
      steps += 1
      let operation = bytes.u8() % 6
      let argument = bytes.u8()
      switch operation {
      case 0, 1:
        let slot = slots[Int(argument & 3)]
        let flags = bytes.u8()
        let numbers = bytes.u8()
        let version = UInt64(numbers & 7)
        let floor: UInt64? = numbers & 0x40 != 0 ? nil : UInt64(numbers >> 3 & 7)
        let found = BootSetEvidence(
          signatureValid: flags & 1 != 0, securityVersion: version, rollbackFloor: floor,
          targetMatches: flags & 2 != 0, systemImageMatches: flags & 4 != 0)
        let result =
          operation == 0 ? session.repair(slot: slot, found: found) : session.reinstall(slot: slot, installed: found)
        // A slot becomes bootable only with a boot set that is signed for
        // this device, not rolled back, and matched by its system image.
        let valid = slot != .recovery && flags & 7 == 7 && floor.map { version >= $0 } == true
        let allowed = valid && due == nil && !(operation == 0 && erased)
        switch result {
        case .success(let reset):
          evaluation.require(valid, "slot-reset-without-valid-boot-set")
          evaluation.require(due == nil, "slot-reset-during-erase")
          evaluation.require(!(operation == 0 && erased), "repair-after-erase")
          evaluation.require(reset.slot == slot && !reset.successFlag && reset.triesRemaining > 0, "slot-reset-without-valid-boot-set")
          if operation == 1 { erased = false }
          evaluation.edge("recovery:reset:\(operation):\(slot.rawValue)")
        case .failure(let refusal):
          evaluation.require(!allowed, "valid-boot-set-refused")
          evaluation.edge("recovery:refused:\(operation):\(refusal)")
        }
      case 2:
        let verdict: CredentialVerdict = [.confirmed, .rejected, .lockedOut, .notEnrolled][Int(argument & 3)]
        // Only the user's credential, or the absence of one to ask for,
        // opens the way to erasing.
        confirmed = argument & 3 == 0 || argument & 3 == 3
        evaluation.require(session.credentialChecked(verdict) == confirmed, "erase-without-confirmed-credential")
      case 3:
        switch session.beginErase() {
        case .success(let step):
          evaluation.require(confirmed && due == nil, "erase-without-confirmed-credential")
          evaluation.require(step.rawValue == 0, "erase-steps-out-of-order")
          confirmed = false
          due = 0
          evaluation.edge("recovery:erase:begun")
        case .failure(let refusal):
          evaluation.require(!(confirmed && due == nil), "valid-boot-set-refused")
          evaluation.edge("recovery:erase:\(refusal)")
        }
      case 4:
        guard let step = EraseStep(rawValue: argument & 3) else { continue }
        let next = session.eraseStepCompleted(step)
        let expected: UInt8? = due == step.rawValue && step.rawValue < 3 ? step.rawValue + 1 : nil
        evaluation.require(next?.rawValue == expected, "erase-steps-out-of-order")
        if let expected {
          due = expected == 3 ? nil : expected
          if expected == 3 { erased = true }
        }
        evaluation.edge("recovery:step:\(step.rawValue):\(next != nil)")
      default:
        guard let artifact = DiagnosticArtifact(rawValue: argument % 5) else { continue }
        let may = session.mayExport(artifact)
        evaluation.require(!(may && due != nil), "export-during-erase")
        evaluation.require(!(may && artifact == .kernelDump && image == .release), "kernel-dump-on-release-image")
        evaluation.edge("recovery:export:\(artifact.rawValue):\(may)")
      }
      evaluation.require(session.pendingEraseStep?.rawValue == due, "erase-steps-out-of-order")
    }
    return evaluation
  }
}

// MARK: Panic sequence seeds

extension PanicFuzz {
  static func sequenceSeeds() -> [[UInt8]] {
    // CPUs, owner, online, answers, answers forced, answers late, clock
    // step, record outcome, flags (debug, dump written, fail elsewhere),
    // step that fails again, poll limit.
    var out: [[UInt8]] = []
    out.append([5, 3, 0, 0x0f, 0x0f, 0, 0, 1, 2, 3, 0, 3])  // everyone answers
    out.append([5, 3, 1, 0x0f, 0x01, 0x0f, 0, 1, 1, 0, 0, 3])  // one needs the forced stop
    out.append([5, 3, 2, 0x0f, 0, 0, 0x0f, 1, 0, 1, 0, 3])  // nobody answers in time
    out.append([5, 0, 0, 1, 0, 0, 0, 1, 1, 1, 0, 1])  // one CPU
    out.append([5, 3, 0, 0x01, 0, 0, 0, 1, 1, 1, 0, 2])  // the others offline
    out.append([5, 3, 0, 0x0f, 0, 0, 0, 0, 1, 1, 0, 4])  // clock stopped
    out.append([5, 3, 0, 0x0f, 0, 0, 0, 0xfb, 1, 1, 0, 4])  // clock backwards
    out.append([5, 3, 0, 0x0f, 0, 0x0f, 0, 100, 1, 1, 0, 4])  // budget spent at once
    for site in 1..<8 as Range<UInt8> {
      out.append([5, 3, 0, 0x0f, 0x02, 0x04, 0, 1, 1, 3, site, 3])  // fails again, same CPU
      out.append([5, 3, 0, 0x0f, 0x02, 0x04, 0, 1, 1, 7, site, 3])  // another CPU panics too
    }
    return out
  }
}
