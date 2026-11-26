import FuzzCore
import VirtioGuest

/// A device configuration space that changes under the driver: at chosen
/// accesses the device swaps one configuration for another and advances its
/// generation, as section 4.1.4.3.1 says a device does.
final class TornConfiguration {
  let versions: [[UInt8]]
  let flips: Set<Int>
  let limit: UInt64
  var current = 0
  var generation: UInt32 = 0
  var tick = 0
  var generationCalls = 0
  var readOutside = false

  init(_ bytes: inout FuzzBytes) {
    limit = UInt64(bytes.u8())
    var flips = Set<Int>()
    for _ in 0..<Int(bytes.u8() % 5) { flips.insert(Int(bytes.u8())) }
    self.flips = flips
    var versions: [[UInt8]] = []
    for _ in 0..<2 {
      let version = bytes.take(64)
      versions.append(version + [UInt8](repeating: 0, count: 64 - version.count))
    }
    self.versions = versions
  }

  private func step() {
    if flips.contains(tick) {
      current ^= 1
      generation &+= 1
    }
    tick += 1
  }
  func readGeneration() -> UInt32 {
    step()
    generationCalls += 1
    return generation
  }
  func read(_ offset: Int) -> UInt8 {
    step()
    guard offset >= 0, offset < 64, UInt64(offset) < limit else {
      readOutside = true
      return 0
    }
    return versions[current][offset]
  }
}

private func le(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  (0..<width).reduce(0) { $0 | UInt64(bytes[at + $1]) << UInt64(8 * $1) }
}

extension VirtioGuestFuzz {
  /// Device configuration read while the device rewrites it.
  static func snapshot(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let net = bytes.u8() & 1 != 0
    var e = FuzzEvaluation(outcome: net ? "net-configuration" : "block-configuration")
    let features = UInt64(bytes.u32())
    let space = TornConfiguration(&bytes)
    var matched = false
    var taken = false
    var sound = space.flips.isEmpty
    if net {
      let result = NetConfiguration.snapshot(
        features: features, configBytes: space.limit, generation: { space.readGeneration() },
        read: { space.read($0) })
      if let result {
        taken = true
        e.require(
          result.mac.count == 6 && result.mac[0] & 1 == 0 && result.mac.contains { $0 != 0 },
          "accepted-unusable-address")
        for version in space.versions {
          let link: Bool? = features & 0x1_0000 != 0 ? version[6] & 1 != 0 : nil
          let mtu: UInt16? = features & 8 != 0 ? UInt16(le(version, 10, 2)) : nil
          if result.mac == Array(version[0..<6]), result.linkUp == link, result.mtu == mtu {
            matched = true
          }
        }
      }
      let version = space.versions[0]
      sound =
        sound && features & 32 != 0 && space.limit >= 12 && version[0] & 1 == 0
        && version[0..<6].contains { $0 != 0 } && le(version, 10, 2) >= 68
    } else {
      let result = BlockConfiguration.snapshot(
        features: features, configBytes: space.limit, generation: { space.readGeneration() },
        read: { space.read($0) })
      if let result {
        taken = true
        e.require(result.features == features, "snapshot-mixes-two-configurations")
        for version in space.versions {
          var same = result.capacity == le(version, 0, 8)
          if features & 2 != 0, UInt64(result.maxSegmentBytes) != le(version, 8, 4) { same = false }
          if features & 4 != 0,
            result.maxSegments < 1 || UInt64(result.maxSegments) > le(version, 12, 4)
          {
            same = false
          }
          for (bit, base, limits) in [(UInt64(0x2000), 36, result.discard), (0x4000, 48, result.zero)] {
            guard features & bit != 0 else {
              if limits != nil { same = false }
              continue
            }
            if limits?.capacity != le(version, 0, 8)
              || limits.map({ UInt64($0.sectors) }) != le(version, base, 4)
              || limits.map({ UInt64($0.segments) }) != le(version, base + 4, 4)
            {
              same = false
            }
          }
          if same { matched = true }
        }
      }
      let version = space.versions[0]
      sound =
        sound && space.limit >= 57 && le(version, 0, 8) > 0 && le(version, 8, 4) > 0
        && le(version, 12, 4) > 0
    }
    e.require(!space.readOutside, "config-read-outside-device-space")
    e.require(space.generationCalls <= 64, "unbounded-register-polling")
    if taken { e.require(matched, "snapshot-mixes-two-configurations") }
    if sound { e.require(taken, "sound-configuration-refused") }
    e.edge("snapshot:\(taken):\(min(space.flips.count, 2))")
    return e
  }

  static let blockCapacities: [UInt32] = [8, 0x1000, 0, 1, 0xffff_ffff, 2048, 16, 0x20_0000]
  static let blockBytes: [UInt32] = [512, 4096, 0, 100, 1024, 0xffff_fe00, 513, 8192]
  static let completionLengths: [UInt32] = [0, 1, 513, 4097, 2, 512, 0xffff_ffff, 13]

  /// One virtio-blk request and the completion a device gives it.
  static func block(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var e = FuzzEvaluation(outcome: "block")
    let size = ringSize(bytes.u8())
    let features = UInt64(bytes.u16())
    let capacity = UInt64(bytes.pick(blockCapacities))
    let op: GuestBlockOp = [.read, .write, .flush, .discard, .writeZeroes][Int(bytes.u8() % 5)]
    let sectorByte = bytes.u8()
    let sector = sectorByte & 0x80 != 0 ? bytes.u64() : UInt64(sectorByte)
    let length = bytes.pick(blockBytes)
    let header = bytes.address()
    let data = bytes.address()
    let status = bytes.address()
    let prefill = Int(bytes.u8()) % (size + 1)

    var queue = SplitQueue()
    guard queue.initialize(size) else {
      e.fail("ring-size-differs-from-rules")
      return e
    }
    let memory = RingMemory(size: size)
    var oracle = RingOracle(size: size)
    for index in 0..<prefill {
      let part = Segment(iova: 0x10_0000 + UInt64(index) * 64, length: 64, deviceWrites: true)
      let took = queue.submit(
        UInt64(index) + 1, [part], { memory.descriptor($0, $1, $2, $3, $4) },
        { memory.available($0, $1) }, { memory.publish($0) })
      oracle.judgeSubmit(accepted: took, cookie: UInt64(index) + 1, parts: [part], events: memory.take(), &e)
    }

    var forbidden: String?
    let transfers = op == .read || op == .write
    if op == .discard || op == .writeZeroes {
      forbidden = "range-request-without-limits"
    } else if op == .write, features & 32 != 0 {
      forbidden = "write-to-read-only-device"
    } else if transfers,
      length == 0 || length % 512 != 0 || sector >= capacity
        || UInt64(length / 512) > capacity - sector
    {
      forbidden = "request-outside-capacity"
    } else if op == .flush, features & 512 == 0 {
      forbidden = "flush-without-feature"
    } else if !fits(header, 16) || !disjoint(header, 16, status, 1)
      || (transfers
        && (!fits(data, UInt64(length)) || !disjoint(data, UInt64(length), header, 16)
          || !disjoint(data, UInt64(length), status, 1)))
    {
      forbidden = "request-buffers-overlap"
    }
    var parts = [Segment(iova: header, length: 16, deviceWrites: false)]
    if transfers { parts.append(Segment(iova: data, length: length, deviceWrites: op == .read)) }
    parts.append(Segment(iova: status, length: 1, deviceWrites: true))

    var headers: [[UInt64]] = []
    var statuses: [[UInt64]] = []
    let packet = BlockPacket(
      op: op, sector: sector, bytes: length, header: header, data: data, status: status)
    let accepted = submitBlock(
      &queue, 0x99, packet, capacity, features, { headers.append([$0, UInt64($1), $2]) },
      { statuses.append([$0, UInt64($1)]) }, { memory.descriptor($0, $1, $2, $3, $4) },
      { memory.available($0, $1) }, { memory.publish($0) })
    if accepted {
      if let forbidden { e.fail(forbidden) }
      let kind: UInt64 = op == .write ? 1 : op == .flush ? 4 : 0
      e.require(headers == [[header, kind, sector]], "header-differs-from-request")
      e.require(
        statuses.count == 1 && statuses[0][0] == status && statuses[0][1] > 2,
        "status-not-poisoned")
    } else if forbidden == nil, features & 6 == 0, size - prefill >= parts.count,
      op != .flush || (length == 0 && sector == 0), length <= 0xffff_ffff - 17
    {
      e.fail("sound-request-refused")
    }
    oracle.judgeSubmit(accepted: accepted, cookie: 0x99, parts: parts, events: memory.take(), &e)
    e.edge("block:\(op):\(accepted):\(forbidden ?? "-")")

    let code = bytes.u8()
    let written = bytes.pick(completionLengths)
    let expected: GuestBlockResult
    let exact = op == .read ? UInt64(length) + 1 : 1
    if written == 0 {
      expected = .protocolError
    } else if code == 0 {
      expected = UInt64(written) == exact ? .ok : .protocolError
    } else {
      expected = code == 1 ? .mediaError : code == 2 ? .unsupported : .protocolError
    }
    let completion = blockCompletion(code, op, length, written)
    e.require(completion == expected, "completion-differs-from-status")
    e.edge("block:completion:\(completion)")
    return e
  }

  static let frameLimits: [UInt32] = [1514, 9014, 60, 1526, 14, 65553, 65554, 0]
  static let frameBytes: [UInt32] = [1514, 64, 14, 13, 60, 9014, 1526, 1500]
  static let frameWritten: [UInt32] = [0, 12, 26, 1526, 72, 25, 0xffff_ffff, 76]

  /// Virtio 1.2 section 5.1.6: the twelve-byte header before every frame.
  static func netHeader(start: UInt16?, offset: UInt16?) -> [UInt8] {
    var header = [UInt8](repeating: 0, count: 12)
    if let start, let offset {
      header[0] = 1
      header[6] = UInt8(truncatingIfNeeded: start)
      header[7] = UInt8(start >> 8)
      header[8] = UInt8(truncatingIfNeeded: offset)
      header[9] = UInt8(offset >> 8)
    }
    return header
  }

  /// One virtio-net buffer, the completion a device gives it, and the
  /// checksum position found in a frame.
  static func net(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    if bytes.u8() & 1 != 0 { return checksumPosition(&bytes) }
    var e = FuzzEvaluation(outcome: "net")
    let size = ringSize(bytes.u8())
    let flags = bytes.u8()
    let receive = flags & 1 != 0
    let limit = bytes.pick(frameLimits)
    let header = bytes.address()
    let frame = flags & 4 != 0 ? 0 : bytes.address()
    let length = bytes.pick(frameBytes)
    let start: UInt16? = flags & 2 != 0 ? bytes.u16() : nil
    let offset: UInt16? = flags & 2 != 0 || flags & 8 != 0 ? bytes.u16() : nil
    var scatter: [Segment]?
    if flags & 4 != 0 {
      scatter = []
      for _ in 0..<Int(bytes.u8() % 4) {
        scatter!.append(
          Segment(
            iova: bytes.address() &+ 0x4000, length: bytes.pick([14, 50, 1500, 1, 0, 64, 46, 10]),
            deviceWrites: flags & 16 != 0))
      }
    }
    var queue = SplitQueue()
    guard queue.initialize(size) else {
      e.fail("ring-size-differs-from-rules")
      return e
    }
    let memory = RingMemory(size: size)
    var oracle = RingOracle(size: size)
    let payload = scatter ?? [Segment(iova: frame, length: length, deviceWrites: receive)]
    let parts = [Segment(iova: header, length: 12, deviceWrites: receive)] + payload

    var forbidden: String?
    if length < 14 || length > limit || (receive && length < limit) {
      forbidden = "frame-size-outside-limits"
    } else if !fits(header, 12)
      || !payload.allSatisfy({
        fits($0.iova, UInt64($0.length)) && disjoint($0.iova, UInt64($0.length), header, 12)
      })
    {
      forbidden = "request-buffers-overlap"
    } else if let scatter,
      receive || scatter.contains(where: \.deviceWrites)
        || scatter.reduce(0, { $0 + UInt64($1.length) }) != UInt64(length)
    {
      forbidden = "scatter-differs-from-frame"
    } else if (start == nil) != (offset == nil) {
      forbidden = "checksum-outside-frame"
    } else if !receive, let start, let offset, UInt32(start) + UInt32(offset) + 2 > length {
      forbidden = "checksum-outside-frame"
    }
    var stored: [(UInt64, [UInt8])] = []
    let packet = NetPacket(
      header: header, frame: frame, bytes: length, checksumStart: start, checksumOffset: offset,
      payloadSegments: scatter)
    let accepted = submitFrame(
      &queue, 0x77, packet, receive, limit, { stored.append(($0, $1)) },
      { memory.descriptor($0, $1, $2, $3, $4) }, { memory.available($0, $1) },
      { memory.publish($0) })
    if accepted {
      if let forbidden { e.fail(forbidden) }
      let expected = receive ? netHeader(start: nil, offset: nil) : netHeader(start: start, offset: offset)
      e.require(
        stored.count == 1 && stored[0].0 == header && stored[0].1 == expected,
        "transmit-header-differs-from-layout")
    } else if forbidden == nil, limit <= 9014, size >= parts.count {
      e.fail("sound-request-refused")
    }
    oracle.judgeSubmit(accepted: accepted, cookie: 0x77, parts: parts, events: memory.take(), &e)
    e.edge("net:\(receive):\(accepted):\(scatter != nil):\(start != nil):\(forbidden ?? "-")")

    let written = bytes.pick(frameWritten)
    let reported = bytes.u8()
    let gso = bytes.u8()
    let offload = flags & 32 != 0
    switch frameResult(receive, length, written, reported, gso, checksumOffload: offload) {
    case .invalid: e.edge("net:completion:invalid")
    case .sent:
      e.require(!receive && written == 0, "completion-differs-from-rules")
      e.edge("net:completion:sent")
    case .received(let count, let offloads, let segment):
      e.require(
        written >= 12 && count == written - 12 && count <= length, "received-more-than-buffer")
      e.require(
        receive && count >= 14 && gso == 0 && segment == 0
          && (offloads == 0 || (offload && reported & 3 != 0)), "completion-differs-from-rules")
      e.edge("net:completion:received:\(offloads)")
    }
    return e
  }

  static func checksumPosition(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var e = FuzzEvaluation(outcome: "checksum-position")
    let frame = bytes.rest()
    func byte(_ at: Int) -> UInt8? {
      at >= 0 && at < frame.count ? frame[at] : nil
    }
    func word(_ at: Int) -> UInt16? {
      guard let high = byte(at), let low = byte(at + 1) else { return nil }
      return UInt16(high) << 8 | UInt16(low)
    }

    // Independent oracle for the virtio checksum placement contract: skip
    // every complete provider tag, reject fragmented or hidden transport
    // headers, walk the length-determined IPv6 extension chain, and require a
    // TCP header large enough for its own data offset before accepting TCP.
    var expected: (UInt16, UInt16)?
    if frame.count >= 14, let initialType = word(12) {
      var type = initialType
      var network = 14
      var tagsAreComplete = true
      while type == 0x8100 || type == 0x88a8 || type == 0x9100 {
        guard let encapsulated = word(network + 2) else {
          tagsAreComplete = false
          break
        }
        type = encapsulated
        network += 4
      }
      if tagsAreComplete {
        var transport: (start: Int, proto: UInt8)?
        if type == 0x0800, network + 20 <= frame.count, let first = byte(network),
          first >> 4 == 4, let fragmentWord = word(network + 6), let ipv4Proto = byte(network + 9)
        {
          let header = Int(first & 15) * 4
          if header >= 20, network + header <= frame.count, fragmentWord & 0x3fff == 0 {
            transport = (network + header, ipv4Proto)
          }
        } else if type == 0x86dd, network + 40 <= frame.count, let first = byte(network),
          first >> 4 == 6, let firstNext = byte(network + 6)
        {
          var next = firstNext
          var cursor = network + 40
          var chainIsUsable = true
          while next == 0 || next == 43 || next == 44 || next == 51 || next == 60
            || next == 135 || next == 139 || next == 140
          {
            if next == 44 {
              chainIsUsable = false
              break
            }
            guard let following = byte(cursor), let encodedLength = byte(cursor + 1) else {
              chainIsUsable = false
              break
            }
            let length = next == 51 ? (Int(encodedLength) + 2) * 4 : (Int(encodedLength) + 1) * 8
            guard length >= 8, cursor + length <= frame.count else {
              chainIsUsable = false
              break
            }
            next = following
            cursor += length
          }
          if chainIsUsable { transport = (cursor, next) }
        }
        if let transport {
          if transport.proto == 6, transport.start + 20 <= frame.count,
            let dataOffset = byte(transport.start + 12)
          {
            let header = Int(dataOffset >> 4) * 4
            if header >= 20, transport.start + header <= frame.count,
              transport.start + 17 < frame.count, transport.start <= 65535
            {
              expected = (UInt16(transport.start), 16)
            }
          } else if transport.proto == 17, transport.start + 8 <= frame.count,
            transport.start + 7 < frame.count, transport.start <= 65535
          {
            expected = (UInt16(transport.start), 6)
          }
        }
      }
    }
    let result = netTransportChecksumOffsets(frame)
    e.require(
      result?.start == expected?.0 && result?.offset == expected?.1, "checksum-offset-differs")
    if let result {
      e.require(
        Int(result.start) + Int(result.offset) + 2 <= frame.count, "checksum-outside-frame")
    }
    e.edge("checksum:\(result.map { "\($0.offset)" } ?? "none")")
    return e
  }

  /// virtio-input: the configuration a device describes itself with, and
  /// the events it writes.
  static func input(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    if bytes.u8() & 1 != 0 {
      var e = FuzzEvaluation(outcome: "input-decode")
      let written = bytes.u32()
      let buffer = min(bytes.u32(), 65536)
      let data = bytes.rest()
      let usable = Int(min(written, buffer))
      var outside = false
      let events = decodeInputEvents(written: written, bufferBytes: buffer) { index in
        if index < 0 || index >= usable { outside = true }
        return index >= 0 && index < data.count ? data[index] : 0
      }
      e.require(!outside, "event-read-past-written")
      var expected: [InputEvent] = []
      for index in 0..<usable / 8 {
        func byte(_ at: Int) -> UInt64 { index * 8 + at < data.count ? UInt64(data[index * 8 + at]) : 0 }
        expected.append(
          InputEvent(
            type: UInt16(byte(0) | byte(1) << 8), code: UInt16(byte(2) | byte(3) << 8),
            value: UInt32(byte(4) | byte(5) << 8 | byte(6) << 16 | byte(7) << 24)))
      }
      e.require(events == expected, "events-differ-from-bytes")
      e.edge("events:\(min(events.count, 3)):\(written > buffer)")
      return e
    }
    var e = FuzzEvaluation(outcome: "input-discovery")
    var items: [UInt16: (size: UInt8, bytes: [UInt8])] = [:]
    for _ in 0..<Int(bytes.u8() % 40) {
      let key = UInt16(bytes.u8()) << 8 | UInt16(bytes.u8())
      let size = bytes.u8()
      let payload = bytes.take(Int(bytes.u8() % 33))
      if items[key] == nil { items[key] = (size, payload) }
    }
    func item(_ select: UInt8, _ subselection: UInt8) -> [UInt8]? {
      guard let entry = items[UInt16(select) << 8 | UInt16(subselection)] else { return [] }
      guard entry.size <= 128 else { return nil }
      return (0..<Int(entry.size)).map { $0 < entry.bytes.count ? entry.bytes[$0] : 0 }
    }
    // The harness's reading of virtio 1.2 section 5.8.5.
    func model() -> InputDeviceInventory? {
      func text(_ select: UInt8) -> String?? {
        guard let raw = item(select, 0) else { return nil }
        if raw.isEmpty { return .some(nil) }
        guard let value = String(validating: raw, as: UTF8.self) else { return nil }
        return .some(value)
      }
      guard let name = text(1), let serial = text(2), let identity = item(3, 0),
        identity.isEmpty || identity.count == 8, let properties = item(0x10, 0)
      else { return nil }
      var types: [InputEventTypeCapability] = []
      var absolute: [UInt8] = []
      for type in UInt8(0)...0x1f {
        guard let bits = item(0x11, type) else { return nil }
        guard bits.contains(where: { $0 != 0 }) else { continue }
        types.append(InputEventTypeCapability(type: type, bitmap: InputBitmap(bytes: bits)))
        if type == 3 { absolute = bits }
      }
      var axes: [InputAbsoluteAxis] = []
      for code in 0..<absolute.count * 8 where absolute[code / 8] >> UInt8(code % 8) & 1 != 0 {
        guard code <= 255, let raw = item(0x12, UInt8(code)), raw.count == 20 else { return nil }
        func word(_ at: Int) -> UInt32 { UInt32(le(raw, at, 4)) }
        axes.append(
          InputAbsoluteAxis(
            axis: UInt8(code),
            info: InputAbsoluteInfo(
              minimum: word(0), maximum: word(4), fuzz: word(8), flat: word(12),
              resolution: word(16))))
      }
      func half(_ at: Int) -> UInt16 { UInt16(le(identity, at, 2)) }
      return InputDeviceInventory(
        name: name, serial: serial,
        ids: identity.isEmpty
          ? nil : InputDeviceIDs(busType: half(0), vendor: half(2), product: half(4), version: half(6)),
        properties: InputBitmap(bytes: properties), eventTypes: types, absoluteAxes: axes)
    }
    var selected: UInt16 = 0
    var selections = 0
    var outside = false
    let result = discoverInputDevice(
      select: {
        selected = UInt16($0) << 8 | UInt16($1)
        selections += 1
      },
      byte: { index in
        guard let entry = items[selected], index >= 0, index < min(Int(entry.size), 128) else {
          outside = true
          return 0
        }
        return index < entry.bytes.count ? entry.bytes[index] : 0
      }, size: { items[selected]?.size ?? 0 })
    e.require(!outside, "config-read-past-size")
    e.require(selections <= 4 + 32 + 256, "unbounded-register-polling")
    let expected = model()
    switch result {
    case .success(let inventory):
      e.require(expected != nil, "accepted-malformed-configuration")
      if let expected { e.require(inventory == expected, "inventory-differs-from-device") }
      e.edge("discovery:found:\(min(inventory.eventTypes.count, 3)):\(min(inventory.absoluteAxes.count, 2))")
    case .failure(let failure):
      e.require(expected == nil, "sound-device-refused")
      e.edge("discovery:\(failure)".prefix { $0 != "(" }.description)
    }
    return e
  }
}
