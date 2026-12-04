import FuzzCore

extension TvmmFsFuzz {
  /// Scripts as the harness reads them.
  enum FsScript {
    static func bringUp(_ options: UInt8 = 0) -> [UInt8] { [0, options] }
    static func frame(
      queue: UInt8 = 1, kind: UInt8, variant: UInt8 = 0, a: UInt8 = 0, b: UInt8 = 0, c: UInt8 = 0,
      d: UInt8 = 0
    ) -> [UInt8] { [1, queue, kind, variant, a, b, c, d] }
    /// INIT of 7.34 asking for every flag.
    static func initialize(big: Bool = false, version: UInt8 = 0, variant: UInt8 = 0, d: UInt8 = 0)
      -> [UInt8]
    { frame(kind: 0, variant: variant | (big ? 128 : 0), a: version, b: 4, c: 0, d: d) }
    static func request(_ operation: UInt8, payload: UInt8 = 8, room: UInt8 = 32, variant: UInt8 = 0)
      -> [UInt8]
    { frame(kind: 1, variant: variant, a: operation, b: payload, c: room, d: 9) }
    static func oneWay(_ operation: UInt8, count: UInt8 = 2, variant: UInt8 = 0, d: UInt8 = 0)
      -> [UInt8]
    { frame(queue: 0, kind: 2, variant: variant, a: operation, b: count, c: 5, d: d) }
    /// Flags: 0 read, 1 read and write, 2 write, 3 none, 4 unknown.
    static func setup(
      handle: UInt8, file: UInt8 = 0, units: UInt8, flags: UInt8, window: UInt8, d: UInt8 = 0,
      variant: UInt8 = 0
    ) -> [UInt8] {
      frame(kind: 3, variant: variant, a: handle, b: file | units << 4, c: flags | window << 4, d: d)
    }
    static func remove(_ ranges: [(UInt8, UInt8)], d: UInt8 = 0) -> [UInt8] {
      func entry(_ index: Int) -> UInt8 {
        index < ranges.count ? ranges[index].0 | (ranges[index].1 - 1) << 4 : 0
      }
      let third = ranges.count > 2 ? ranges[2].0 << 4 : 0
      return frame(kind: 4, a: UInt8(ranges.count - 1), b: entry(0), c: entry(1), d: d | third)
    }
    static func raw(queue: UInt8 = 1, opcode: UInt32, payload: [UInt8], room: UInt8, nodeid: UInt64 = 1)
      -> [UInt8]
    {
      var writer = FuzzWriter()
      writer.u32(opcode)
      var out = frame(queue: queue, kind: 5, a: UInt8(payload.count), b: room) + writer.bytes + payload
      var tail = FuzzWriter()
      tail.u64(nodeid)
      out += tail.bytes
      return out
    }
    /// Request answers: 0 reply, 1 error, 2 error zero, 3 error out of range,
    /// 4 wait, 5 oversize. Reset answers in bits 3 and 4: 1 wait, 2 failed.
    static func mood(_ first: UInt8, _ second: UInt8 = 8) -> [UInt8] { [2, first, second] }
    static func resume(_ queue: UInt8 = 1) -> [UInt8] { [3, queue] }
    static let reset: [UInt8] = [4]
    static func read(_ offset: UInt16, width: UInt8 = 0) -> [UInt8] {
      [5, UInt8(offset & 255), UInt8(offset >> 8), width]
    }
    static func write(_ offset: UInt16, width: UInt8 = 0, _ value: UInt64) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u64(value)
      return [6, UInt8(offset & 255), UInt8(offset >> 8), width] + writer.bytes
    }
    static func poke(_ offset: UInt16, _ bytes: [UInt8]) -> [UInt8] {
      [7, UInt8(offset & 255), UInt8(offset >> 8), UInt8(bytes.count)] + bytes
    }
    static func limit(read: Bool) -> [UInt8] { [8, read ? 1 : 0] }
    static func kick(_ queue: UInt8 = 1) -> [UInt8] { [9, queue] }
  }

  public static func seeds() -> [[UInt8]] {
    typealias S = FsScript
    // Flags: two request queues 1, window in bits 1-2 (2 pages, 4 pages),
    // 512-byte units 8, three extents at most 16, large memory 32, the
    // service's flags in bits 6-7 (all, some with the window, some, none).
    let plain: [UInt8] = [0x00, 0x00]
    let two: [UInt8] = [0x01, 0x02]
    let window: [UInt8] = [0x04, 0x00]
    let small: [UInt8] = [0x0a, 0x01]
    let tight: [UInt8] = [0x14, 0x00]
    let large: [UInt8] = [0x20, 0x00]
    let silent: [UInt8] = [0x84, 0x00]
    func script(_ shape: [UInt8], _ parts: [[UInt8]]) -> [UInt8] { shape + parts.flatMap { $0 } }
    var out: [[UInt8]] = []

    // A session from INIT to DESTROY on each kind of queue.
    out.append(
      script(
        plain,
        [
          S.bringUp(), S.initialize(), S.request(0), S.request(1, payload: 0, room: 60),
          S.oneWay(0), S.oneWay(1), S.oneWay(2), S.request(2, payload: 40, room: 0),
          S.request(4, payload: 0), S.request(1),
        ]))
    out.append(
      script(
        two,
        [
          S.bringUp(1), S.initialize(big: true), S.request(0), S.frame(queue: 2, kind: 1, a: 1, b: 4, c: 20),
          S.oneWay(2, count: 3), S.initialize(version: 1), S.request(3, payload: 44, room: 8),
        ]))
    // Versions the device does not speak, and frames that are not frames.
    out.append(
      script(
        plain,
        [
          S.bringUp(), S.initialize(version: 2), S.initialize(version: 3), S.initialize(version: 5),
          S.initialize(d: 1), S.bringUp(), S.initialize(d: 2), S.bringUp(), S.request(0),
        ]))
    // INIT as a driver past 7.35 sends it, sixty-four bytes of which the
    // device reads sixteen, and one cut short of its four fields.
    out.append(
      script(
        plain,
        [
          S.bringUp(), S.initialize(version: 1, d: 8), S.request(0), S.initialize(d: 1),
          S.request(0), S.initialize(d: 4), S.bringUp(), S.request(0),
        ]))
    for variant in [1, 2, 4, 8, 12, 16, 32, 64] as [UInt8] {
      out.append(
        script(
          plain, [S.bringUp(), S.initialize(), S.request(0, variant: variant), S.request(1)]))
    }
    out.append(
      script(plain, [S.bringUp(), S.initialize(), S.frame(queue: 0, kind: 1, a: 1), S.oneWay(0)]))
    out.append(
      script(plain, [S.bringUp(), S.initialize(), S.frame(queue: 1, kind: 2, a: 0, b: 1), S.request(0)]))
    out.append(script(plain, [S.bringUp(), S.initialize(), S.oneWay(2, d: 1), S.oneWay(0)]))
    out.append(script(plain, [S.bringUp(), S.initialize(), S.oneWay(2, d: 2), S.oneWay(0)]))
    out.append(script(plain, [S.bringUp(), S.initialize(), S.oneWay(0, variant: 12), S.oneWay(0)]))
    out.append(script(plain, [S.bringUp(), S.oneWay(0)]))
    out.append(script(plain, [S.bringUp(), S.initialize(), S.request(7), S.request(6)]))
    out.append(
      script(
        plain,
        [
          S.bringUp(), S.initialize(),
          S.raw(opcode: 0x1a00_0000, payload: [0, 0, 0, 7, 0, 0, 0, 34, 0, 0, 0, 0, 0, 0, 0, 0], room: 80),
          S.request(0), S.raw(opcode: 3, payload: [1, 2, 3], room: 15),
        ]))
    // The folder service waits, fails and answers out of turn.
    out.append(
      script(
        plain,
        [
          S.bringUp(), S.initialize(), S.mood(4), S.request(0), S.kick(), S.mood(0, 20), S.resume(),
          S.mood(1, 12), S.request(1), S.mood(2), S.request(0), S.mood(3), S.request(0),
          S.mood(5), S.request(0),
        ]))
    out.append(
      script(
        plain,
        [
          S.bringUp(1), S.initialize(), S.mood(4), S.oneWay(0), S.mood(0), S.resume(0), S.mood(1),
          S.oneWay(1), S.oneWay(0),
        ]))
    out.append(
      script(
        plain,
        [
          S.bringUp(), S.initialize(), S.mood(8), S.initialize(), S.mood(0), S.resume(),
          S.mood(16), S.initialize(), S.mood(0), S.request(0),
        ]))
    // The window: mapped, read, written, unmapped.
    out.append(
      script(
        window,
        [
          S.bringUp(), S.initialize(), S.read(0, width: 2), S.setup(handle: 1, units: 2, flags: 1, window: 0),
          S.write(8, width: 3, 0x1122_3344_5566_7788), S.read(8, width: 3), S.read(0x0ffe, width: 1),
          S.setup(handle: 2, units: 1, flags: 0, window: 3), S.read(0x3000, width: 2),
          S.write(0x3004, width: 2, 9), S.write(0x2ffc, width: 3, 7), S.remove([(0, 1)]),
          S.read(8, width: 3), S.read(0x1000), S.request(4, payload: 0), S.read(0x1000, width: 3),
        ]))
    out.append(
      script(
        window,
        [
          S.bringUp(), S.initialize(), S.setup(handle: 1, file: 1, units: 3, flags: 1, window: 1),
          S.remove([(2, 1)]), S.read(0x1000), S.read(0x2000), S.read(0x3000), S.initialize(),
          S.read(0x1000), S.setup(handle: 1, units: 1, flags: 0, window: 0), S.write(0, 5), S.reset,
          S.read(0),
        ]))
    // Mappings the device owes an error.
    for (handle, flags) in [(2, 1), (3, 1), (4, 0), (5, 1), (6, 0), (7, 0), (8, 0), (9, 0), (1, 3), (1, 4)] as [(UInt8, UInt8)] {
      out.append(
        script(
          window,
          [
            S.bringUp(), S.initialize(), S.setup(handle: handle, units: 2, flags: flags, window: 1),
            S.read(0x1000), S.setup(handle: 8, units: 1, flags: 1, window: 0), S.read(0),
          ]))
    }
    for d in [1, 2, 4] as [UInt8] {
      out.append(
        script(
          window,
          [
            S.bringUp(), S.initialize(), S.setup(handle: 1, units: 1, flags: 1, window: 0, d: d),
            S.setup(handle: 1, units: 0, flags: 1, window: 0), S.setup(handle: 1, units: 3, flags: 1, window: 2),
            S.setup(handle: 1, file: 3, units: 2, flags: 1, window: 0), S.remove([(0, 1)], d: d),
            S.remove([(0, 2), (1, 1)]), S.remove([(0, 1), (2, 1), (3, 1)]), S.read(0),
          ]))
    }
    out.append(
      script(
        window,
        [
          S.bringUp(), S.initialize(), S.mood(32), S.setup(handle: 1, units: 1, flags: 1, window: 0),
          S.mood(64), S.resume(), S.read(0), S.mood(0), S.setup(handle: 1, units: 1, flags: 1, window: 0),
          S.mood(64), S.remove([(0, 1)]), S.read(0),
        ]))
    // 512-byte units, few extents, a service without the window flag.
    out.append(
      script(
        small,
        [
          S.bringUp(), S.initialize(), S.setup(handle: 8, file: 8, units: 4, flags: 1, window: 2),
          S.read(0x400, width: 3), S.setup(handle: 8, file: 9, units: 4, flags: 1, window: 0),
          S.remove([(3, 2)]), S.read(0x600), S.write(0x400, width: 1, 0xbeef),
        ]))
    out.append(
      script(
        tight,
        [
          S.bringUp(), S.initialize(), S.setup(handle: 1, units: 1, flags: 1, window: 0),
          S.setup(handle: 1, file: 2, units: 1, flags: 0, window: 1),
          S.setup(handle: 2, units: 1, flags: 0, window: 2), S.setup(handle: 1, file: 3, units: 1, flags: 1, window: 3),
          S.remove([(0, 1)]), S.setup(handle: 1, units: 4, flags: 1, window: 0), S.remove([(1, 2)]),
          S.read(0x3000),
        ]))
    out.append(
      script(
        silent,
        [
          S.bringUp(), S.initialize(), S.setup(handle: 1, units: 1, flags: 1, window: 0), S.remove([(0, 1)]),
          S.read(0),
        ]))
    out.append(script(plain, [S.bringUp(), S.initialize(), S.setup(handle: 1, units: 1, flags: 1, window: 0)]))
    // Frames as large as the device said it takes.
    out.append(script(large, [S.bringUp(), S.initialize(), S.limit(read: false), S.request(0)]))
    out.append(script(large, [S.bringUp(), S.initialize(), S.limit(read: true), S.request(0)]))
    // A guest that rewrites its rings under the device.
    out.append(
      script(
        plain,
        [
          S.bringUp(), S.initialize(), S.poke(0x0504, [7, 0]), S.poke(0x0502, [3, 0]), S.kick(),
          S.poke(0x0400, [0, 0, 0, 0, 0, 0, 0, 0x80]), S.request(0), S.reset, S.request(0),
        ]))
    return out
  }
}
