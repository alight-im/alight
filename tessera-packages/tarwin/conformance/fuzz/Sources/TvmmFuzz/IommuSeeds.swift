import FuzzCore

extension TvmmIommuFuzz {
  /// Scripts as the harness reads them.
  enum IommuScript {
    /// Options: 1 interrupts by message, 2 without MAP_UNMAP, 4 without
    /// PROBE, 8 without MMIO, 16 stopping before DRIVER_OK.
    static func bringUp(_ options: UInt8 = 0) -> [UInt8] { [0, options] }
    /// Domains: 0 to 3 from the first of the range, 0x40 zero, 0x80 one
    /// past the range. Endpoints: 0 to 3 the machine's, 4 and 5 unknown.
    static func attach(_ domain: UInt8, _ endpoint: UInt8, defect: UInt8 = 0) -> [UInt8] {
      [1, domain, endpoint, defect]
    }
    static func detach(_ domain: UInt8, _ endpoint: UInt8, defect: UInt8 = 0) -> [UInt8] {
      [2, domain, endpoint, defect]
    }
    /// `at`: bits 5 to 7 choose the base (0, below the reserved range,
    /// below the MSI doorbell, below 4 GiB, below the top, 1 MiB, guest
    /// memory, the device window), bits 0 to 4 the page from it.
    /// `to`: 0 to 15 a page of guest memory, 0x40 to 0x47 a page of the
    /// device window, 0x80 to 0x83 below memory, above it, the gap, another
    /// window; 0xc0 the address itself.
    static func map(
      _ domain: UInt8, at: UInt8, pages: UInt8 = 1, to: UInt8 = 0, flags: UInt8 = 3, defect: UInt8 = 0
    ) -> [UInt8] { [3, domain, at, pages - 1, to, flags, defect] }
    static func unmap(_ domain: UInt8, at: UInt8, pages: UInt8 = 1, defect: UInt8 = 0) -> [UInt8] {
      [4, domain, at, pages - 1, defect]
    }
    static func probe(_ endpoint: UInt8, defect: UInt8 = 0) -> [UInt8] { [5, endpoint, defect] }
    static func raw(_ bytes: [UInt8], shape: UInt8 = 0) -> [UInt8] {
      [6, shape, UInt8(bytes.count)] + bytes
    }
    /// Sizes: 0 24 bytes, 1 32, 2 8, 3 23, 4 64, 5 none. Variants: 1 in
    /// two descriptors, 2 readable, 3 outside guest memory.
    static func post(_ size: UInt8 = 0, variant: UInt8 = 0) -> [UInt8] { [7, size, variant] }
    /// Flags: 0 a read at an address, 1 a write, 2 both, 3 a read without
    /// an address, 4 none, 5 an address alone, 6 and 7 not flags.
    static func fault(reason: UInt8 = 2, flags: UInt8 = 0, endpoint: UInt8 = 0, address: UInt32 = 0x1234)
      -> [UInt8]
    {
      var writer = FuzzWriter()
      writer.u32(address)
      return [8, reason, flags, endpoint] + writer.bytes
    }
    /// 1 the host IOMMU refuses, 2 the reset, 4 the pins, 8 the interrupts.
    static func mood(_ mood: UInt8) -> [UInt8] { [9, mood] }
    static let reset: [UInt8] = [10]
    /// 0 a kick of queue `value`, 1 a resume, 2 the command register,
    /// 3 the status register.
    static func other(_ kind: UInt8, _ value: UInt8 = 0) -> [UInt8] { [11, kind, value] }
  }

  public static func seeds() -> [[UInt8]] {
    typealias S = IommuScript
    func script(_ flags: UInt8, _ shape: UInt8, _ steps: [[UInt8]]) -> [UInt8] {
      [flags, shape] + steps.flatMap { $0 }
    }
    let ram: UInt8 = 0xc0
    let window: UInt8 = 0xe0
    var all: [[UInt8]] = []
    // A driver's day: two endpoints in one domain, memory and a device
    // window mapped, the refusals a careless driver meets, and leaving.
    all.append(
      script(0, 0, [
        S.bringUp(), S.attach(0, 0), S.attach(0, 1), S.attach(0, 0),
        S.map(0, at: 0, pages: 2), S.map(0, at: 1, to: 4), S.map(0, at: 0x24),
        S.map(0, at: window, to: 0x40, flags: 5), S.map(0, at: ram, pages: 4, to: 0xc0, flags: 1),
        S.unmap(0, at: 0), S.unmap(0, at: 0, pages: 2), S.unmap(0, at: 0, pages: 2),
        S.detach(0, 0), S.detach(1, 1), S.detach(0, 1), S.map(0, at: 0),
      ]))
    // What the endpoints are, asked every way.
    for shape in 0..<16 as Range<UInt8> where shape < 4 || shape % 4 == 0 {
      all.append(
        script(shape & 1, shape, [
          S.bringUp(1), S.probe(0), S.probe(2), S.probe(3), S.probe(4), S.probe(0, defect: 1),
          S.probe(0, defect: 2), S.probe(0, defect: 3), S.attach(0, 3), S.attach(0, 0),
          S.attach(1, 3), S.map(1, at: window, to: 0x40, flags: 6), S.probe(1, defect: 0x20),
        ]))
    }
    // Features a driver left out.
    all.append(
      script(0, 0, [
        S.bringUp(14), S.attach(0, 0), S.map(0, at: 0), S.unmap(0, at: 0), S.probe(0),
        S.bringUp(8), S.attach(0, 0), S.map(0, at: window, to: 0x40, flags: 5), S.map(0, at: 0),
      ]))
    // Large pages, a gap in memory and room for two mappings.
    all.append(
      script(1 | 8 | 16, 0, [
        S.bringUp(), S.attach(1, 0), S.map(1, at: 0), S.map(1, at: 1, to: 2), S.map(1, at: 2, to: 0x82),
        S.map(1, at: 2, to: 1, flags: 2), S.map(1, at: 3, to: 3), S.unmap(1, at: 0, pages: 8),
        S.map(1, at: 0, pages: 2, to: 1), S.map(1, at: 0, pages: 3, to: 0), S.map(1, at: 5, to: 0x81),
        S.map(1, at: 5, to: 0x80), S.map(1, at: window, to: 0x41, flags: 4),
      ]))
    // A host IOMMU that refuses, and a reset.
    all.append(
      script(0, 0, [
        S.bringUp(), S.mood(1), S.attach(0, 0), S.mood(0), S.attach(0, 0), S.map(0, at: 0),
        S.mood(1), S.unmap(0, at: 0), S.unmap(0, at: 9), S.detach(0, 0), S.attach(0, 0),
        S.attach(1, 0), S.mood(0), S.reset, S.map(0, at: 0), S.bringUp(1), S.map(0, at: 0),
        S.attach(0, 0), S.map(0, at: 0), S.mood(2), S.reset, S.bringUp(), S.mood(4), S.bringUp(),
      ]))
    // Endpoints moving between domains, and requests that name nothing.
    all.append(
      script(0x40, 3 << 2, [
        S.bringUp(), S.attach(0, 0), S.map(0, at: 0), S.attach(1, 0), S.map(0, at: 0),
        S.attach(1, 1), S.attach(1, 2), S.attach(2, 2), S.attach(2, 3), S.attach(2, 0),
        S.detach(2, 1), S.detach(1, 2), S.attach(0x80, 0), S.attach(0x40, 0), S.attach(0, 4),
        S.attach(0, 5), S.detach(0, 4), S.attach(0, 0, defect: 1), S.attach(0, 0, defect: 2),
        S.attach(0, 0, defect: 3), S.attach(0, 0, defect: 4), S.detach(1, 0, defect: 2),
        S.detach(1, 1, defect: 3), S.map(0x80, at: 0), S.map(3, at: 0), S.unmap(0x40, at: 0),
      ]))
    // Requests in every descriptor shape, and bytes that are no request.
    all.append(
      script(0x80, 0, [S.bringUp()]
        + (1...7).flatMap { [S.attach(0, 0, defect: $0 << 4), S.bringUp()] }
        + [
          S.raw([]), S.bringUp(), S.raw([9, 0, 0, 0, 1, 0, 0, 0]), S.raw([0]), S.raw([1, 0, 0, 0]),
          S.raw([UInt8](repeating: 3, count: 36)), S.raw([UInt8](repeating: 0, count: 100), shape: 1),
          S.probe(0, defect: 0x10), S.probe(0, defect: 0x40), S.probe(0, defect: 0x50),
          S.probe(0, defect: 0x20),
        ]))
    // The edges of the input range.
    for flags in [0, 2, 4] as [UInt8] {
      all.append(
        script(flags, 0, [
          S.bringUp(), S.attach(0, 2), S.map(0, at: 0), S.map(0, at: 3), S.map(0, at: 0xa0),
          S.map(0, at: 0x7c, pages: 8, to: 0), S.map(0, at: 0x8c, pages: 4), S.map(0, at: 0x90, pages: 1),
          S.map(0, at: 4, defect: 5), S.unmap(0, at: 0, defect: 5), S.map(0, at: 6),
          S.unmap(0, at: 0, defect: 8), S.map(0, at: 0x43, to: 3), S.unmap(0, at: 0x43, defect: 9),
          S.unmap(0, at: 0x43, defect: 2), S.unmap(0, at: 0x42, pages: 3, defect: 1),
          S.unmap(0, at: 0x43, defect: 3), S.unmap(0, at: 0x43, defect: 6), S.unmap(0, at: 0x43, defect: 7),
        ]))
    }
    // MAP with every defect and flag.
    all.append(
      script(0, 0, [S.bringUp(), S.attach(0, 0)]
        + (1...9).map { S.map(0, at: 8, defect: $0) }
        + [0, 4, 7, 8, 11, 16, 19, 1, 2].enumerated().map {
          S.map(0, at: 9 + UInt8($0.offset), to: UInt8($0.offset), flags: $0.element)
        }
        + [S.map(0, at: 0x1c, pages: 8, to: 12), S.map(0, at: window, pages: 5, to: 0x40, flags: 7),
          S.map(0, at: window, pages: 4, to: 0x40, flags: 7), S.map(0, at: 0x60, to: 0x83, flags: 5),
          S.map(0, at: 0x44, pages: 1, to: 0), S.map(0, at: 0x23), S.map(0, at: 0x25),
        ]))
    // Faults: before a buffer, into one, into buffers of every shape.
    all.append(
      script(0, 0, [
        S.bringUp(), S.fault(), S.fault(reason: 1, flags: 1, endpoint: 1), S.post(), S.post(2),
        S.post(1, variant: 1), S.post(4), S.fault(reason: 0, flags: 3), S.post(3), S.post(5),
        S.fault(flags: 2, endpoint: 3), S.fault(endpoint: 4), S.fault(flags: 6), S.fault(reason: 3),
        S.fault(flags: 4), S.fault(flags: 5), S.other(0, 1), S.other(1), S.post(6), S.post(7),
      ]))
    all.append(
      script(0x80, 0, [
        S.bringUp(1), S.post(), S.post(), S.post(), S.post(), S.post(), S.fault(), S.fault(),
        S.mood(8), S.fault(), S.mood(0), S.post(0, variant: 2), S.fault(), S.post(), S.bringUp(),
        S.post(0, variant: 3), S.fault(), S.bringUp(), S.fault(), S.reset, S.post(), S.bringUp(),
        S.post(), S.other(2, 2), S.fault(), S.other(2, 6), S.fault(), S.other(3, 0x80), S.other(0, 0),
      ]))
    // A fault while the driver has not said DRIVER_OK, and after it has
    // said FAILED.
    all.append(script(0, 0, [S.bringUp(16), S.post(), S.fault(), S.attach(0, 0)]))
    all.append(script(0, 0, [S.bringUp(), S.post(), S.other(3, 0x8f), S.fault(), S.attach(0, 0)]))
    // Faults kept for a driver that says DRIVER_OK late are its first
    // events, in order; a late DRIVER_OK with nothing kept.
    all.append(
      script(0, 0, [
        S.bringUp(16), S.post(), S.post(), S.fault(), S.fault(reason: 1, flags: 1, endpoint: 1),
        S.other(3, 15), S.fault(), S.post(), S.attach(0, 0),
      ]))
    all.append(script(0, 0, [S.bringUp(17), S.other(3, 15), S.post(), S.fault(), S.attach(0, 0)]))
    return all
  }
}
