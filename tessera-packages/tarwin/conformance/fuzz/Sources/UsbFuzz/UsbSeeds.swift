import FuzzCore

enum UsbSeeds {
  // Speed bytes, in the order of `UsbModel.Speed.allCases`.
  static let full: UInt8 = 0
  static let low: UInt8 = 1
  static let high: UInt8 = 2
  static let superSpeed: UInt8 = 3

  static func deviceDescriptor(release: UInt16, packet: UInt8, configurations: UInt8 = 1) -> [UInt8] {
    [
      18, 1, UInt8(release & 0xff), UInt8(release >> 8), 0, 0, 0, packet, 0x34, 0x12, 0x78, 0x56,
      0x00, 0x01, 1, 2, 3, configurations,
    ]
  }

  static func keyboard() -> [UInt8] {
    var writer = UsbConfigurationWriter()
    writer.interface(0, endpoints: 1, class: 3, subclass: 1, protocol: 1)
    writer.raw([9, 0x21, 0x11, 0x01, 0, 1, 0x22, 63, 0])
    writer.endpoint(0x81, attributes: 3, packet: 8, interval: 10)
    return writer.finish(attributes: 0xa0)
  }

  static func disk(packet: UInt16, companions: Bool = false) -> [UInt8] {
    var writer = UsbConfigurationWriter()
    writer.interface(0, endpoints: 2, class: 8, subclass: 6, protocol: 0x50)
    writer.endpoint(0x81, attributes: 2, packet: packet)
    if companions { writer.companion(burst: 15, attributes: 4) }
    writer.endpoint(0x02, attributes: 2, packet: packet)
    if companions { writer.companion(burst: 15) }
    return writer.finish(power: 112)
  }

  /// An NCM adapter: an association of a communication interface, with its
  /// class descriptors and notification endpoint, and a data interface of
  /// two settings.
  static func adapter(model: UInt8 = 0x0d) -> [UInt8] {
    var writer = UsbConfigurationWriter()
    writer.raw([8, 0x0b, 0, 2, 2, model, 0, 0])
    writer.interface(0, endpoints: 1, class: 2, subclass: model, protocol: 0)
    writer.raw([5, 0x24, 0x00, 0x10, 0x01])
    writer.raw([5, 0x24, 0x06, 0, 1])
    writer.raw([13, 0x24, 0x0f, 4, 0, 0, 0, 0, 0xea, 0x05, 0, 0, 0])
    if model == 0x0d { writer.raw([6, 0x24, 0x1a, 0x00, 0x01, 0x09]) }
    writer.endpoint(0x83, attributes: 3, packet: 16, interval: 8)
    writer.interface(1, alternate: 0, endpoints: 0, class: 0x0a, subclass: 0, protocol: 1)
    writer.interface(1, alternate: 1, endpoints: 2, class: 0x0a, subclass: 0, protocol: 1)
    writer.endpoint(0x81, attributes: 2, packet: 512)
    writer.endpoint(0x02, attributes: 2, packet: 512)
    return writer.finish(attributes: 0xc0)
  }

  static func camera() -> [UInt8] {
    var writer = UsbConfigurationWriter()
    writer.interface(0, endpoints: 0, class: 14, subclass: 2, protocol: 0)
    writer.interface(0, alternate: 1, endpoints: 1, class: 14, subclass: 2, protocol: 0)
    writer.endpoint(0x82, attributes: 5, packet: 0x1400, interval: 1)
    writer.interface(1, endpoints: 1, class: 14, subclass: 1, protocol: 0)
    writer.endpoint(0x83, attributes: 3, packet: 16, interval: 6)
    return writer.finish()
  }

  static func descriptors() -> [[UInt8]] {
    var seeds: [[UInt8]] = [
      [0, full] + deviceDescriptor(release: 0x0110, packet: 8),
      [0, low] + deviceDescriptor(release: 0x0110, packet: 8),
      [0, high] + deviceDescriptor(release: 0x0200, packet: 64),
      [0, superSpeed] + deviceDescriptor(release: 0x0320, packet: 9),
      // No configuration; a packet size no speed has; a release below the speed.
      [0, high] + deviceDescriptor(release: 0x0200, packet: 64, configurations: 0),
      [0, full] + deviceDescriptor(release: 0x0200, packet: 12),
      [0, superSpeed] + deviceDescriptor(release: 0x0210, packet: 9),
      [1, low] + keyboard(), [1, full] + keyboard(), [1, high] + disk(packet: 512),
      // The same with a port that can supply what they ask for.
      [1, full + 125] + keyboard(), [1, high + 125] + disk(packet: 512), [1, high + 125] + adapter(),
      [1, full] + disk(packet: 64), [1, superSpeed] + disk(packet: 1024, companions: true),
      [1, high] + adapter(), [1, high] + adapter(model: 6), [1, high] + camera(),
      // A SuperSpeed device that left its companions out.
      [1, superSpeed] + disk(packet: 1024),
    ]
    // The same endpoint in two interfaces.
    var shared = UsbConfigurationWriter()
    shared.interface(0, endpoints: 1, class: 3, subclass: 0, protocol: 0)
    shared.endpoint(0x81, attributes: 3, packet: 8, interval: 10)
    shared.interface(1, endpoints: 1, class: 3, subclass: 0, protocol: 0)
    shared.endpoint(0x81, attributes: 3, packet: 8, interval: 10)
    seeds.append([1, full] + shared.finish())
    // A total length that claims more than was sent; a descriptor of length zero.
    var long = disk(packet: 512)
    long[2] &+= 7
    seeds.append([1, high] + long)
    var zero = keyboard()
    zero[18] = 0
    seeds.append([1, full] + zero)
    // An interface that declares more endpoints than follow.
    var missing = disk(packet: 512)
    missing[13] = 3
    seeds.append([1, high] + missing)
    // A Union descriptor that names an interface the configuration lacks.
    var stray = adapter()
    stray[9 + 8 + 9 + 5 + 4] = 9
    seeds.append([1, high] + stray)
    // Hardware addresses: a station, a group, not hexadecimal.
    func text(_ digits: String) -> [UInt8] { [26, 3] + digits.utf8.flatMap { [$0, 0] } }
    seeds.append([2, 0] + text("02a1B2c3D4e5"))
    seeds.append([2, 0] + text("01005e000001"))
    seeds.append([2, 0] + text("02a1B2c3D4eg"))
    seeds.append([2, 0] + text("000000000000"))
    return seeds
  }

  // MARK: Transfer blocks

  static func block(_ frames: [Int], tables: Int = 1) -> [UInt8] {
    var writer = FuzzWriter()
    writer.append([0x4e, 0x43, 0x4d, 0x48])
    writer.u16(12)
    writer.u16(7)
    writer.u16(0)
    writer.u16(0)
    var placed: [(Int, Int)] = []
    for (index, size) in frames.enumerated() {
      while writer.bytes.count % 4 != 2 { writer.u8(0) }
      placed.append((writer.bytes.count, size))
      writer.append((0..<size).map { UInt8(truncatingIfNeeded: $0 + index) })
    }
    var link = 10
    let perTable = max(1, (placed.count + tables - 1) / tables)
    for table in 0..<tables {
      while writer.bytes.count % 4 != 0 { writer.u8(0) }
      let entries = placed.dropFirst(table * perTable).prefix(perTable)
      writer.put(UInt64(writer.bytes.count), at: link, width: 2)
      writer.append([0x4e, 0x43, 0x4d, 0x30])
      writer.u16(UInt16(8 + 4 * max(2, entries.count + 1)))
      link = writer.bytes.count
      writer.u16(0)
      for (offset, size) in entries {
        writer.u16(UInt16(offset))
        writer.u16(UInt16(size))
      }
      writer.u16(0)
      writer.u16(0)
      if entries.isEmpty { writer.u32(0) }
    }
    writer.put(UInt64(writer.bytes.count), at: 8, width: 2)
    return writer.bytes
  }

  static func parameters(
    inMax: UInt32 = 16384, outMax: UInt32 = 16384, divisor: UInt16 = 4, remainder: UInt16 = 0,
    alignment: UInt16 = 4, datagrams: UInt16 = 0
  ) -> [UInt8] {
    var writer = FuzzWriter()
    writer.u16(28)
    writer.u16(1)
    writer.u32(inMax)
    writer.u16(4)
    writer.u16(0)
    writer.u16(4)
    writer.u16(0)
    writer.u32(outMax)
    writer.u16(divisor)
    writer.u16(remainder)
    writer.u16(alignment)
    writer.u16(datagrams)
    return writer.bytes
  }

  static func blocks() -> [[UInt8]] {
    func received(_ block: [UInt8], limit: UInt16 = 1514) -> [UInt8] {
      [0, UInt8(limit & 0xff), UInt8(limit >> 8)] + block
    }
    func built(_ parameters: [UInt8], limit: UInt16, more: Bool, packet: UInt8, _ sizes: [UInt16])
      -> [UInt8]
    {
      var writer = FuzzWriter()
      writer.u8(1)
      writer.append(parameters)
      writer.u16(limit)
      writer.u8(more ? 1 : 0)
      writer.u8(packet)
      writer.u16(0x1234)
      for size in sizes { writer.u16(size) }
      return writer.bytes
    }
    var seeds = [
      received(block([60])), received(block([60, 600, 14])), received(block([64, 64, 64, 64], tables: 2)),
      received(block([])), received(block([200]), limit: 100), received(block([13])),
    ]
    // A table that points at itself; a frame that ends past the block; a
    // block length beyond the transfer; a table without its terminator.
    var loop = block([60])
    let table = Int(loop[10]) | Int(loop[11]) << 8
    loop[table + 6] = loop[10]
    loop[table + 7] = loop[11]
    seeds.append(received(loop))
    var past = block([60])
    past[table + 10] = 0xff
    past[table + 11] = 0x7f
    seeds.append(received(past))
    var beyond = block([60])
    beyond[8] &+= 4
    seeds.append(received(beyond))
    var open = block([60, 60, 60])
    let last = open.count - 4
    open[last] = 12
    open[last + 2] = 14
    seeds.append(received(open))
    seeds += [
      built(parameters(), limit: 16384, more: false, packet: 2, [60, 1514, 64]),
      built(parameters(outMax: 2048), limit: 2048, more: false, packet: 2, [1514, 1514, 400]),
      built(parameters(divisor: 8, remainder: 2, alignment: 16, datagrams: 2), limit: 4096,
        more: false, packet: 1, [60, 60, 60]),
      built(parameters(outMax: 1 << 20, divisor: 1500, remainder: 1499, alignment: 32768),
        limit: 0xffff, more: true, packet: 3, [1514, 1514, 1514, 1514]),
      built(parameters(), limit: 100, more: false, packet: 0, [600, 5]),
      // Parameters no block could follow.
      built(parameters(divisor: 0), limit: 4096, more: false, packet: 0, [60]),
      built(parameters(alignment: 6), limit: 4096, more: false, packet: 0, [60]),
      built(parameters(inMax: 1024), limit: 4096, more: false, packet: 0, [60]),
    ]
    return seeds
  }

  // MARK: Mass storage

  static func storage() -> [[UInt8]] {
    struct Request {
      var kind: UInt8
      var place: UInt8
      var raw: UInt64 = 0x0102_0304_0506_0708
    }
    func device(
      flags: UInt8 = 0x12, pipes: UInt8 = 0x12, units: UInt8 = 0, unit: UInt8 = 0,
      exponent: UInt8 = 0, extent: UInt32 = 2047, blockBytes: UInt32? = nil, quirk: UInt8 = 0,
      lies: [(UInt8, UInt8, UInt32)] = [], _ requests: [Request]
    ) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(blockBytes == nil ? flags : flags | 0x80)
      writer.u8(pipes)
      writer.u8(units)
      writer.u8(unit)
      writer.u8(exponent)
      writer.u32(extent)
      if let blockBytes { writer.u32(blockBytes) }
      writer.u8(quirk)
      writer.u8(0x5a)
      writer.u8(UInt8(lies.count))
      for (ordinal, kind, argument) in lies {
        writer.u8(ordinal)
        writer.u8(kind)
        writer.u32(argument)
      }
      for request in requests {
        writer.u8(request.kind)
        writer.u8(request.place)
        writer.u64(request.raw)
      }
      return writer.bytes
    }
    let everything = [
      Request(kind: 0, place: 0x00), Request(kind: 2, place: 0x10), Request(kind: 0, place: 0x10),
      Request(kind: 0x42, place: 0x31), Request(kind: 4, place: 0), Request(kind: 5, place: 0x26),
      Request(kind: 0, place: 0x02), Request(kind: 2, place: 0x03),
    ]
    let readWrite = [
      Request(kind: 0, place: 0x10), Request(kind: 2, place: 0x10), Request(kind: 0, place: 0x10),
      Request(kind: 4, place: 0),
    ]
    var seeds = [
      device(everything),
      // Write-protected; a unit attention at power-on; failures that stall.
      device(flags: 0x13, everything), device(flags: 0x16, readWrite),
      device(flags: 0x36, readWrite), device(flags: 0x3a, readWrite),
      // No logical block provisioning: the pages are refused, with a stall.
      device(flags: 0x22, everything), device(flags: 0x02, everything),
      device(flags: 0x32, readWrite + [Request(kind: 5, place: 0x10)]),
      // Beyond 2^32 blocks; 4 KiB blocks; a hub of units; a Get Max LUN that stalls.
      device(flags: 0x52, extent: 4096, [Request(kind: 0, place: 0x11), Request(kind: 2, place: 0x15)]),
      device(exponent: 3, everything), device(units: 3, unit: 2, readWrite),
      device(units: 0xff, readWrite),
      // A unit the device does not have; more units than the class allows.
      device(units: 1, unit: 2, readWrite), device(units: 0x90, unit: 3, readWrite),
      // Geometry no disk has; a capacity of 2^64 blocks; short answers.
      device(blockBytes: 0, readWrite), device(blockBytes: 3000, readWrite),
      device(blockBytes: 1 << 20, readWrite), device(flags: 0x52, extent: .max, readWrite),
      device(quirk: 2, readWrite), device(quirk: 3, readWrite), device(quirk: 1, everything),
      device(quirk: 5, everything),
      // Requests with no blocks, with more than a transfer holds, far away.
      device([
        Request(kind: 0, place: 0xf0), Request(kind: 0, place: 0xe0),
        Request(kind: 2, place: 0x14, raw: .max), Request(kind: 0x82, place: 0x10),
      ]),
    ]
    // One lie at each transport call of the first read (calls 21 to 23) and
    // of the write after it, and at calls of the attachment.
    for kind in UInt8(0)..<10 {
      for ordinal in [UInt8(21), 22, 23, 25] {
        seeds.append(device(lies: [(ordinal, kind, 0x0000_0107)], readWrite))
      }
    }
    for ordinal in [UInt8(0), 1, 2, 3, 5, 7, 8, 10, 13, 19] {
      seeds.append(device(lies: [(ordinal, UInt8(ordinal % 4), 5)], readWrite))
    }
    // A status wrapper that stalls twice; a failed transfer whose reset
    // recovery fails too.
    seeds.append(device(lies: [(23, 1, 0), (25, 1, 0)], readWrite))
    seeds.append(device(lies: [(22, 0, 0), (23, 0, 0)], readWrite))
    seeds.append(device(lies: [(23, 6, 0), (25, 0, 0)], readWrite))
    return seeds
  }
}
