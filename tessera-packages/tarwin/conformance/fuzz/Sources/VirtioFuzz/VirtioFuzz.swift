import FuzzCore
import VirtioGuest

/// Malformed-input harness for the virtio guest drivers (Tarwin sections
/// 22.2 and 25.2: a device is outside the trusted computing base, and what
/// it writes into shared rings and registers is input). The harness plays
/// the device: it answers register reads, rewrites its configuration while
/// the driver reads it, and returns buffers the driver never gave it.
///
/// Input layout: byte 0 picks the surface, the rest is that surface's
/// script (see each function). Addresses and sizes are one selector byte
/// into a table of boundary values, or raw when bit 7 is set, so a mutation
/// moves between meaningful cases.
///
/// Every judgement comes from the harness's own account of the virtio 1.2
/// text: which descriptors a device holds, how much it may write, where the
/// structures of a transport lie. Nothing is compared with a second run of
/// the driver.
public enum VirtioGuestFuzz: FuzzTarget {
  public static let name = "virtio-guest"
  public static let surface = "virtio-hostile-device"
  public static let maximumInputBytes = 640
  public static let failureVocabulary = [
    "ring-size-differs-from-rules", "refused-submit-published", "available-ring-differs",
    "descriptor-overwrote-live-chain", "chain-differs-from-segments", "submit-differs-from-rules",
    "completed-unowned-buffer", "completed-more-than-writable", "consume-differs-from-rules",
    "used-read-outside-ring", "restart-order-differs", "counters-differ", "accepted-bad-buffer",
    "sound-buffer-refused", "poll-differs-from-rules", "released-without-drain",
    "drained-uncompleted-buffer", "release-differs-from-rules", "unbounded-register-polling",
    "accessed-unknown-register", "driver-ok-before-queues", "negotiated-without-isolation",
    "negotiated-unoffered-feature", "driver-features-differ-from-result",
    "negotiated-without-features-ok", "wrote-registers-for-invalid-queue",
    "installed-invalid-queue-memory", "queue-larger-than-device-maximum",
    "installed-over-ready-queue", "queue-enabled-before-addresses",
    "queue-registers-differ-from-memory", "sound-queue-refused", "wrote-to-foreign-device",
    "sound-device-refused", "ready-without-device-acknowledgement", "sound-transport-refused",
    "accepted-broken-capability-list", "window-not-first-capability", "window-outside-bar",
    "window-not-in-capability-list", "doorbell-outside-notify-window", "queue-beyond-device-count",
    "access-differs-from-common-layout", "accepted-unusable-address",
    "snapshot-mixes-two-configurations", "config-read-outside-device-space",
    "sound-configuration-refused", "range-request-without-limits", "write-to-read-only-device",
    "request-outside-capacity", "flush-without-feature", "request-buffers-overlap",
    "header-differs-from-request", "status-not-poisoned", "sound-request-refused",
    "completion-differs-from-status", "frame-size-outside-limits", "scatter-differs-from-frame",
    "checksum-outside-frame", "transmit-header-differs-from-layout",
    "received-more-than-buffer", "completion-differs-from-rules", "checksum-offset-differs",
    "event-read-past-written", "events-differ-from-bytes", "config-read-past-size",
    "accepted-malformed-configuration", "inventory-differs-from-device",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 8 {
    case 0: return ring(&bytes)
    case 1: return mmio(&bytes)
    case 2: return pci(&bytes)
    case 3: return block(&bytes)
    case 4: return net(&bytes)
    case 5: return Self.input(&bytes)
    case 6: return owners(&bytes)
    default: return snapshot(&bytes)
    }
  }

  static func bytes(_ build: (inout FuzzWriter) -> Void) -> [UInt8] {
    var writer = FuzzWriter()
    build(&writer)
    return writer.bytes
  }

  /// The script of a device: flags, identity, offered features, queue
  /// limits and the reads it lies about.
  static func deviceScript(
    flags: UInt8 = 0x30, id: UInt32 = 2, offered: UInt64 = 0x3_0000_0264, maximum: UInt8 = 2,
    queues: UInt8 = 2, notify: UInt16 = 1, lies: [(UInt8, UInt32)] = []
  ) -> [UInt8] {
    bytes { w in
      w.u8(flags)
      w.u32(id)
      w.u64(offered)
      w.u8(maximum)
      w.u8(queues)
      w.u16(notify)
      w.u8(UInt8(lies.count))
      for lie in lies {
        w.u8(lie.0)
        w.u32(lie.1)
      }
    }
  }

  static func pciConfiguration(_ patch: (inout [UInt8]) -> Void = { _ in }) -> [UInt8] {
    var config = [UInt8](repeating: 0, count: 256)
    config[0...3] = [0xf4, 0x1a, 0x42, 0x10]
    config[6] = 0x10
    config[0x34] = 0x40
    func capability(_ at: Int, _ next: UInt8, _ length: UInt8, _ kind: UInt8, _ offset: UInt32, _ size: UInt32) {
      config[at...at + 4] = [9, next, length, kind, 0]
      for i in 0..<4 {
        config[at + 8 + i] = UInt8(truncatingIfNeeded: offset >> UInt32(8 * i))
        config[at + 12 + i] = UInt8(truncatingIfNeeded: size >> UInt32(8 * i))
      }
    }
    capability(0x40, 0x50, 16, 1, 0, 56)
    capability(0x50, 0x64, 20, 2, 0x100, 0x100)
    config[0x60] = 4
    capability(0x64, 0x74, 16, 3, 0x200, 4)
    capability(0x74, 0, 16, 4, 0x300, 0x40)
    patch(&config)
    return config
  }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    // Rings: a buffer returned honestly; entries naming nothing, the same
    // buffer twice, more bytes than were writable; an index that jumps.
    let submit: [UInt8] = [0, 2, 0x00, 0x59]
    out.append([0, 2] + submit + [3, 0, 100, 0, 0, 0, 4, 4, 5, 0])
    out.append([0, 2] + submit + [2, 9, 0, 0, 0, 0, 0, 0, 0, 4] + submit + [4])
    out.append([0, 2] + submit + [1, 5, 0, 4])
    out.append([0, 2] + submit + [3, 0x80, 0xff, 0xff, 0xff, 0xff, 4])
    out.append([0, 2] + submit + [3, 0, 0, 0, 0, 0, 4, 2, 0, 0, 0, 0, 0, 0, 0, 0, 4])
    out.append([0, 2] + submit + [2, 1, 0, 0, 0, 0, 0, 0, 0, 4])
    out.append([0, 1] + submit + submit + [5, 0] + submit + [5, 1])
    out.append([0, 2, 0, 2, 0x40, 0x00, 0, 1, 0x20, 0, 1, 0x06, 0, 0, 0, 1, 0x28, 0, 3, 0, 0, 0x28])
    for size in [[0x80, 3, 0], [0x80, 0, 0], [0x81, 0, 0], [0x80, 0, 0x80], [0x82, 1, 0]] as [[UInt8]] {
      out.append([0] + size)
    }

    // MMIO: an honest device, then each way of not being one.
    let queue: [UInt8] = [0, 0, 1, 2]
    func mmio(_ device: [UInt8], wanted: UInt32 = 2, index: UInt8 = 0, _ memory: [UInt8] = queue) -> [UInt8] {
      [1] + device + bytes { w in
        w.u32(wanted)
        w.u64(0x264)
        w.u8(index)
      } + memory
    }
    out.append(mmio(deviceScript()))
    out.append(mmio(deviceScript(offered: 0x1_0000_0264)))
    out.append(mmio(deviceScript(flags: 0x31)))
    out.append(mmio(deviceScript(), wanted: 1))
    out.append(mmio(deviceScript(), wanted: 0))
    for lie in [(0, 0x1234), (1, 1), (6, 3), (6, 0x0f), (7, 0), (8, 1), (9, 4), (10, 0), (13, 11)] as [(UInt8, UInt32)] {
      out.append(mmio(deviceScript(lies: [lie])))
    }
    for memory in [[0, 0, 4, 2], [0, 3, 1, 2], [5, 0, 1, 2], [3, 0, 1, 2], [0, 5, 1, 2], [4, 0, 1, 2]] as [[UInt8]] {
      out.append(mmio(deviceScript(), memory))
    }
    out.append(mmio(deviceScript(), index: 3))

    // PCI: the four structures, then lists and windows that are not sound.
    func pci(_ device: [UInt8], index: UInt8 = 0, bars: [UInt8] = [0, 1, 1, 1, 1, 1], _ config: [UInt8]) -> [UInt8] {
      [2] + device + bytes { w in
        w.u16(2)
        w.u64(0x264)
        w.u8(index)
      } + queue + bars + config
    }
    out.append(pci(deviceScript(), pciConfiguration()))
    out.append(pci(deviceScript(), index: 1, pciConfiguration()))
    out.append(pci(deviceScript(notify: 0x100), pciConfiguration()))
    out.append(pci(deviceScript(lies: [(3, 3)]), pciConfiguration()))
    out.append(pci(deviceScript(), bars: [3, 1, 1, 1, 1, 1], pciConfiguration()))
    out.append(pci(deviceScript(), pciConfiguration { $0[0x75] = 0x40 }))
    out.append(pci(deviceScript(), pciConfiguration { $0[0x51] = 0x74 }))
    out.append(pci(deviceScript(), pciConfiguration { $0[0x44] = 7 }))
    out.append(pci(deviceScript(), pciConfiguration { $0[0x34] = 0x10 }))
    out.append(pci(deviceScript(), pciConfiguration { $0[0x60] = 3 }))
    out.append(pci(deviceScript(), pciConfiguration { $0[0x52] = 16 }))
    out.append(pci(deviceScript(), pciConfiguration { $0[0x75] = 0xfc; $0[0xfc] = 9; $0[0xfe] = 16 }))
    out.append(pci(deviceScript(), pciConfiguration { $0[2] = 0x41 }))
    out.append(pci(deviceScript(), pciConfiguration { $0[0x58] = 0xff; $0[0x59] = 0x0f }))

    // Block: each request kind, each reason to refuse, each completion.
    func block(features: UInt16 = 0x200, op: UInt8, sector: [UInt8] = [5], length: UInt8 = 0, data: UInt8 = 1, prefill: UInt8 = 0, code: UInt8 = 0, written: UInt8 = 2) -> [UInt8] {
      [3, 2, UInt8(features & 0xff), UInt8(features >> 8), 1, op] + sector + [length, 0, data, 2, prefill, code, written]
    }
    out.append(block(op: 0))
    out.append(block(op: 1, written: 1))
    out.append(block(op: 2, sector: [0], length: 2, written: 1))
    out.append(block(features: 0, op: 2, sector: [0], length: 2))
    out.append(block(features: 32, op: 1))
    out.append(block(op: 3))
    out.append(block(op: 0, sector: [0x80, 0, 0x10, 0, 0, 0, 0, 0, 0]))
    out.append(block(op: 0, sector: [0x80, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff]))
    out.append(block(op: 0, length: 3))
    out.append(block(op: 0, data: 3))
    out.append(block(op: 0, data: 4))
    out.append(block(op: 0, prefill: 2))
    out.append(block(features: 0x206, op: 0))
    for (code, written) in [(1, 1), (2, 1), (9, 1), (0, 0), (0, 1), (0, 5)] as [(UInt8, UInt8)] {
      out.append(block(op: 0, code: code, written: written))
    }

    // Net: transmit, transmit with a checksum to finish, scatter, receive.
    func net(flags: UInt8, limit: UInt8 = 0, length: UInt8 = 1, checksum: [UInt8] = [], scatter: [UInt8] = [], completion: [UInt8] = [0, 0, 0]) -> [UInt8] {
      [4, 0, 2, flags, limit, 0] + (flags & 4 != 0 ? [] : [1]) + [length] + checksum + scatter + completion
    }
    out.append(net(flags: 0))
    out.append(net(flags: 2, checksum: [34, 0, 16, 0]))
    out.append(net(flags: 2, checksum: [60, 0, 16, 0]))
    out.append(net(flags: 8, checksum: [16, 0]))
    out.append(net(flags: 4, scatter: [2, 1, 0, 2, 1]))
    out.append(net(flags: 4, scatter: [2, 1, 0, 2, 2]))
    out.append(net(flags: 20, scatter: [2, 1, 0, 2, 1]))
    out.append(net(flags: 5, length: 0, scatter: [1, 1, 2]))
    out.append(net(flags: 1, length: 0, completion: [3, 0, 0]))
    out.append(net(flags: 0x21, length: 0, completion: [3, 2, 0]))
    out.append(net(flags: 1, length: 0, completion: [3, 2, 0]))
    out.append(net(flags: 1, length: 0, completion: [3, 0, 1]))
    out.append(net(flags: 1, length: 0, completion: [6, 0, 0]))
    out.append(net(flags: 1, length: 1))
    out.append(net(flags: 0, length: 3))
    out.append(net(flags: 0, limit: 6, length: 0))
    func frame(_ type: UInt16, _ network: [UInt8], _ transport: Int) -> [UInt8] {
      [4, 1] + [UInt8](repeating: 2, count: 12) + [UInt8(type >> 8), UInt8(type & 0xff)] + network
        + [UInt8](repeating: 0, count: transport)
    }
    func ipv4(_ first: UInt8, proto: UInt8, fragment: UInt8 = 0) -> [UInt8] {
      var header = [UInt8](repeating: 0, count: Int(first & 15) * 4)
      header[0] = first
      header[6] = fragment
      header[9] = proto
      return header
    }
    var ipv6 = [UInt8](repeating: 0, count: 40)
    ipv6[0] = 0x60
    ipv6[6] = 6
    out.append(frame(0x0800, ipv4(0x45, proto: 6), 20))
    out.append(frame(0x0800, ipv4(0x46, proto: 17), 8))
    out.append(frame(0x0800, ipv4(0x45, proto: 6), 17))
    out.append(frame(0x0800, ipv4(0x45, proto: 17, fragment: 0x20), 8))
    out.append(frame(0x0800, ipv4(0x45, proto: 1), 8))
    out.append(frame(0x86dd, ipv6, 20))
    out.append(frame(0x0806, ipv4(0x45, proto: 6), 20))

    // Input: a keyboard with two absolute axes, then devices that describe
    // themselves badly; events short of and past their buffer.
    func item(_ select: UInt8, _ subselection: UInt8, size: UInt8? = nil, _ payload: [UInt8]) -> [UInt8] {
      [select, subselection, size ?? UInt8(payload.count), UInt8(payload.count)] + payload
    }
    let axis = [UInt8](repeating: 7, count: 20)
    let keyboard = [
      item(1, 0, Array("keys".utf8)), item(3, 0, [6, 0, 1, 0, 2, 0, 3, 0]), item(0x10, 0, [1]),
      item(0x11, 1, [0xff, 0x01]), item(0x11, 3, [0x03]), item(0x12, 0, axis), item(0x12, 1, axis),
    ]
    func discovery(_ items: [[UInt8]]) -> [UInt8] { [5, 0, UInt8(items.count)] + items.flatMap { $0 } }
    out.append(discovery(keyboard))
    out.append(discovery(Array(keyboard.dropLast())))
    out.append(discovery(keyboard + [item(2, 0, [0xc3, 0x28])]))
    out.append(discovery(keyboard + [item(2, 0, size: 200, [1])]))
    out.append(discovery([item(3, 0, [1, 2, 3])]))
    out.append(discovery([item(0x11, 3, size: 40, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])]))
    out.append(discovery([item(0x11, 3, [1]), item(0x12, 0, [1, 2, 3])]))
    out.append(discovery([]))
    for (written, buffer) in [(16, 64), (20, 64), (0xffff_ffff, 16), (0, 8)] as [(UInt32, UInt32)] {
      out.append([5, 1] + bytes { w in
        w.u32(written)
        w.u32(buffer)
        w.append([1, 0, 30, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9, 9, 9, 9])
      })
    }

    // Owners: buffers returned, returned twice, never returned, and reset.
    let give: [UInt8] = [0, 1, 0, 1]
    for kind in [0, 1] as [UInt8] {
      out.append([6, kind, 2] + give + [3, 0, 16, 0, 0, 0, 4, 6, 1, 0, 6, 1, 1, 6, 1, 1] + give)
      out.append([6, kind, 2] + give + [0, 2, 1, 0, 2, 7, 0, 0, 0, 0, 0, 0, 0, 4, 6, 1, 1, 6, 2, 1])
      out.append([6, kind, 2] + give + [5, 4, 6, 1, 1] + give)
      out.append([6, kind, 0] + give + [0, 2, 1, 0, 0, 1, 0, 4, 0, 0, 0, 0, 0, 0, 5, 0])
    }
    for kind in [2, 3, 4] as [UInt8] {
      out.append([6, kind, 1, 0, 0, 1, 3, 0, 5, 0, 0, 0, 4, 6, 0, 6, 1, 0, 1, 1])
      out.append([6, kind, 1, 0, 0, 1, 3, 0, 0, 0, 0, 0, 4, 6, 1, 0, 0, 1])
      out.append([6, kind, 1, 0, 0, 1, 2, 3, 0, 0, 0, 1, 0, 0, 0, 4, 6, 1])
      out.append([6, kind, 1, 0, 0, 1, 0, 1, 1, 5, 6, 1])
    }

    // Configuration that is stable, changes once, and changes back.
    func space(net: UInt8, features: UInt32, limit: UInt8, flips: [UInt8], _ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
      [7, net] + bytes { w in
        w.u32(features)
        w.u8(limit)
        w.u8(UInt8(flips.count))
        w.append(flips)
        w.append(a + [UInt8](repeating: 0, count: 64 - a.count))
        w.append(b + [UInt8](repeating: 0, count: 64 - b.count))
      }
    }
    func disk(_ capacity: UInt8, _ segments: UInt8) -> [UInt8] {
      var config = [UInt8](repeating: 0, count: 57)
      config[1] = capacity
      config[10] = 1
      config[12] = segments
      config[36] = capacity
      config[40] = 1
      config[44] = 8
      config[48] = segments
      config[52] = 1
      config[56] = 1
      return config
    }
    for flips in [[], [3], [3, 5], [0], [20, 60, 100, 140]] as [[UInt8]] {
      out.append(space(net: 0, features: 0x6006, limit: 60, flips: flips, disk(0x10, 4), disk(0x20, 9)))
      out.append(space(net: 1, features: 0x1_0028, limit: 12, flips: flips, [2, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0xdc, 5], [2, 9, 9, 9, 9, 9, 0, 0, 0, 0, 0x28, 0x23]))
    }
    out.append(space(net: 0, features: 0x6006, limit: 40, flips: [], disk(0x10, 4), disk(0x20, 9)))
    out.append(space(net: 0, features: 0, limit: 8, flips: [], disk(0, 4), disk(0x20, 9)))
    out.append(space(net: 1, features: 0x20, limit: 6, flips: [], [3, 1, 1, 1, 1, 1], [0, 0, 0, 0, 0, 0]))
    out.append(space(net: 1, features: 0x28, limit: 12, flips: [], [2, 1, 1, 1, 1, 1, 0, 0, 0, 0, 40, 0], [2]))
    return out
  }
}
