import FuzzCore

extension TvmmBlockFuzz {
  /// Scripts as the harness reads them.
  enum Script {
    static func bringUp(_ options: UInt8 = 0) -> [UInt8] { [5, options] }
    static func request(
      queue: UInt8 = 0, kind: UInt8, sector: UInt8 = 0, count: UInt8 = 1, variant: UInt8 = 0,
      pattern: UInt8 = 0x33
    ) -> [UInt8] { [6, queue, kind, sector, count, variant, pattern] }
    static func mood(_ mood: UInt8) -> [UInt8] { [7, mood] }
    static func resume(_ queue: UInt8 = 0) -> [UInt8] { [8, queue] }
    static let reset: [UInt8] = [9]
    static let replug: [UInt8] = [10]
    static func common(_ field: UInt8, _ value: UInt64) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(11)
      writer.u8(field)
      writer.u64(value)
      return writer.bytes
    }
    static func configWrite(_ register: UInt8, _ mods: UInt8, _ value: UInt32) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(0)
      writer.u8(register)
      writer.u8(mods)
      writer.u32(value)
      return writer.bytes
    }
    static func configRead(_ register: UInt8, _ mods: UInt8) -> [UInt8] { [1, register, mods] }
    static func barWrite(_ offset: UInt16, _ mods: UInt8, _ value: UInt64) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(2)
      writer.u16(offset)
      writer.u8(mods)
      writer.u64(value)
      return writer.bytes
    }
    static func barRead(_ offset: UInt16, _ mods: UInt8) -> [UInt8] {
      [3, UInt8(offset & 255), UInt8(offset >> 8), mods]
    }
    static func descriptor(
      queue: UInt8 = 0, index: UInt8, at: UInt16, mods: UInt8, length: UInt16, next: UInt8
    ) -> [UInt8] {
      [12, queue, index, UInt8(at & 255), UInt8(at >> 8), mods]
        + (mods & 0x40 != 0 ? [UInt8(length & 255)] : [UInt8(length & 255), UInt8(length >> 8)])
        + [next]
    }
    static func available(queue: UInt8 = 0, slot: UInt8, head: UInt8, index: UInt16) -> [UInt8] {
      [13, queue, slot, head, UInt8(index & 255), UInt8(index >> 8)]
    }
  }

  public static func seeds() -> [[UInt8]] {
    typealias S = Script
    // Flags: read-only 1, flush 2, discard 4, zeroes 8, unmap 16, two queues 32, size in bits 6-7.
    let full: [UInt8] = [0x9e, 0x01]
    let two: [UInt8] = [0xbe, 0x02]
    let readOnly: [UInt8] = [0x43, 0x00]
    let plain: [UInt8] = [0x00, 0x00]
    var out: [[UInt8]] = []

    // A sound driver: every request kind, on both queues, with either kind of interrupt.
    out.append(
      full + S.bringUp() + S.request(kind: 1, sector: 2, count: 2) + S.request(kind: 0, sector: 2, count: 2)
        + S.request(kind: 2) + S.request(kind: 3, sector: 4, count: 2)
        + S.request(kind: 4, sector: 1, count: 3) + S.request(kind: 0, sector: 0, count: 4))
    out.append(
      two + S.bringUp(16) + S.request(queue: 1, kind: 1, sector: 20, count: 4)
        + S.request(queue: 0, kind: 7, sector: 20, count: 4) + S.request(queue: 1, kind: 4, count: 1, variant: 0x41))
    out.append(
      two + S.bringUp(8 | 4) + S.request(kind: 0, count: 1, variant: 16) + S.request(queue: 1, kind: 0)
        + S.request(kind: 0, count: 1) + S.request(kind: 0, count: 1) + S.request(kind: 0, count: 1)
        + S.request(kind: 1, count: 1) + S.request(kind: 0, count: 1))
    // Requests a device answers with an error and no effect.
    out.append(
      full + S.bringUp() + S.request(kind: 0, sector: 15, count: 2) + S.request(kind: 1, count: 1, variant: 1)
        + S.request(kind: 0, count: 1, variant: 2) + S.request(kind: 5) + S.request(kind: 6, pattern: 9)
        + S.request(kind: 3, sector: 2, count: 1, variant: 1) + S.request(kind: 4, sector: 2, count: 1, variant: 2)
        + S.request(kind: 3, sector: 14, count: 4) + S.request(kind: 3, count: 1, variant: 32)
        + S.request(kind: 2, variant: 1) + S.request(kind: 0, count: 0) + S.request(kind: 1, count: 0))
    out.append(
      readOnly + S.bringUp() + S.request(kind: 1, count: 1) + S.request(kind: 0, count: 1)
        + S.request(kind: 3, count: 1) + S.request(kind: 2))
    out.append(
      plain + S.bringUp() + S.request(kind: 2) + S.request(kind: 3, count: 1) + S.request(kind: 4, count: 1)
        + S.request(kind: 1, sector: 7, count: 1) + S.request(kind: 0, sector: 7, count: 1))
    out.append(full + S.bringUp(3) + S.request(kind: 2) + S.request(kind: 3, count: 1) + S.request(kind: 0))
    // A host that delays, fails and answers short.
    out.append(
      full + S.bringUp() + S.mood(1) + S.request(kind: 1, sector: 3, count: 1) + S.resume() + S.mood(0)
        + S.resume() + S.mood(2) + S.request(kind: 0, sector: 3, count: 1) + S.mood(3)
        + S.request(kind: 0, sector: 3, count: 1) + S.mood(0) + S.request(kind: 0, sector: 3, count: 1))
    out.append(
      full + S.bringUp(16) + S.mood(1) + S.request(kind: 2) + S.configWrite(4, 1, 2)
        + S.configWrite(4, 1, 6) + S.mood(0) + S.resume())
    // Reset and hot removal with requests outstanding; a host that refuses them.
    out.append(
      full + S.bringUp() + S.mood(1) + S.request(kind: 0) + S.reset + S.mood(0) + S.bringUp(16)
        + S.request(kind: 0) + S.replug + S.bringUp() + S.request(kind: 1, count: 1))
    out.append(full + S.bringUp() + S.mood(8) + S.replug + S.configRead(0, 2) + S.mood(0) + S.replug + S.bringUp())
    out.append(full + S.mood(4) + S.bringUp() + S.mood(16) + S.bringUp() + S.mood(32) + S.bringUp(16) + S.request(kind: 0))
    // Chains that are not requests: no status, a loop, buffers outside
    // memory, over the rings, readable after writable, indirect.
    out.append(full + S.bringUp() + S.request(kind: 1, count: 1, variant: 4) + S.request(kind: 0))
    out.append(full + S.bringUp() + S.request(kind: 0, count: 1, variant: 8))
    out.append(
      full + S.bringUp() + S.descriptor(index: 0, at: 0x1000, mods: 1, length: 16, next: 1)
        + S.descriptor(index: 1, at: 0x3f00, mods: 2, length: 513, next: 0) + S.available(slot: 0, head: 0, index: 1))
    out.append(
      full + S.bringUp() + S.descriptor(index: 0, at: 0x1000, mods: 1, length: 16, next: 1)
        + S.descriptor(index: 1, at: 0x0200, mods: 2, length: 513, next: 0) + S.available(slot: 0, head: 0, index: 1)
        + S.available(slot: 1, head: 0, index: 2))
    out.append(
      full + S.bringUp() + S.descriptor(index: 0, at: 0x1000, mods: 3, length: 16, next: 1)
        + S.descriptor(index: 1, at: 0x1040, mods: 0, length: 512, next: 0) + S.available(slot: 0, head: 0, index: 1))
    out.append(
      full + S.bringUp() + S.descriptor(index: 0, at: 0x1000, mods: 4, length: 16, next: 0)
        + S.available(slot: 0, head: 0, index: 1))
    out.append(
      full + S.bringUp() + S.descriptor(index: 2, at: 0xfff0, mods: 0x82, length: 64, next: 0)
        + S.available(slot: 0, head: 2, index: 1))
    out.append(
      full + S.bringUp() + S.descriptor(index: 0, at: 0x1000, mods: 0x42, length: 0xff, next: 0)
        + S.available(slot: 0, head: 0, index: 1))
    // An available index that runs ahead, a head outside the table.
    out.append(full + S.bringUp() + S.available(slot: 0, head: 0, index: 0x8000))
    out.append(full + S.bringUp() + S.available(slot: 0, head: 200, index: 1))
    // The common configuration out of order: queues over each other, outside
    // memory, misaligned, enabled twice, features nobody offered, status
    // bits taken back, a queue that does not exist.
    out.append(
      full + S.bringUp() + S.reset + S.common(5, 1) + S.common(5, 3) + S.common(2, 0) + S.common(3, 0xffff_ffff)
        + S.common(2, 1) + S.common(3, 1) + S.common(5, 11) + S.common(6, 0) + S.common(10, 0x8000)
        + S.common(11, 0x8040) + S.common(12, 0x8080) + S.common(9, 1) + S.common(5, 15)
        + S.available(slot: 0, head: 0, index: 1))
    out.append(
      full + S.bringUp() + S.reset + S.common(5, 1) + S.common(5, 3) + S.common(2, 1) + S.common(3, 1)
        + S.common(5, 11) + S.common(10, 0xffff_ffff_ffff_f000) + S.common(11, 0x8101) + S.common(12, 0xbff0)
        + S.common(9, 1) + S.common(7, 3) + S.common(7, 32) + S.common(6, 7) + S.common(9, 1) + S.common(5, 3)
        + S.common(5, 0x8f) + S.common(5, 15))
    out.append(
      two + S.bringUp(4) + S.common(6, 1) + S.common(9, 1) + S.request(queue: 1, kind: 0)
        + S.common(6, 0) + S.common(9, 1) + S.common(10, 0x9000) + S.common(8, 5))
    // Configuration space: the BAR moved and sized, memory decoding and bus
    // mastering off under a live queue, interrupts of each kind switched
    // under each other, the configuration-access capability, an empty slot.
    out.append(
      full + S.bringUp() + S.configWrite(0x10, 2, 0xffff_ffff) + S.configRead(0x10, 2) + S.barRead(20, 0)
        + S.configWrite(0x10, 2, 0xc000_8000) + S.barRead(20, 0) + S.configWrite(4, 1, 0) + S.barRead(20, 0)
        + S.request(kind: 0) + S.configWrite(4, 1, 2) + S.request(kind: 0) + S.configWrite(4, 1, 0x406))
    out.append(
      full + S.bringUp(16) + S.configWrite(0xa6, 0, 1) + S.configWrite(0x9a, 1, 0xc000) + S.request(kind: 0)
        + S.barWrite(8192 + 12, 2, 1) + S.barWrite(8192 + 28, 2, 1) + S.request(kind: 0) + S.barRead(8224, 3)
        + S.configWrite(0x9a, 1, 0x8000) + S.barWrite(8192 + 28, 2, 0))
    out.append(
      full + S.bringUp() + S.configWrite(0x88, 0, 0) + S.configWrite(0x90, 2, 2) + S.configWrite(0x8c, 2, 4096)
        + S.configWrite(0x94, 1, 0) + S.configWrite(0x8c, 2, 20) + S.configWrite(0x90, 2, 1)
        + S.configRead(0x94, 0) + S.configWrite(0x94, 0, 0) + S.configWrite(0x8c, 2, 0xffff_fffc)
        + S.configWrite(0x90, 2, 4) + S.configRead(0x94, 2))
    out.append(
      full + S.configRead(0, 2) + S.configRead(0, 6) + S.configRead(0, 34) + S.configRead(1, 1) + S.configRead(0, 3)
        + S.configRead(0x10, 10) + S.configWrite(4, 5, 6) + S.configWrite(0, 3, 0) + S.barRead(0, 4)
        + S.barRead(0, 16) + S.barRead(1, 2 | 8) + S.barWrite(0xffff, 4 | 3, 0) + S.barRead(64, 0)
        + S.barRead(256, 3) + S.barRead(300, 2) + S.barWrite(256, 0, 1) + S.barRead(8192, 3) + S.barRead(8232, 3))
    return out
  }
}
