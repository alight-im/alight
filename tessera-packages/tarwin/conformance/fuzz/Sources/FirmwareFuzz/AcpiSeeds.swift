import FuzzCore

extension AcpiFuzz {
  static func raw(_ body: [UInt8], flags: UInt8 = 0, arguments: [UInt8] = [4, 9, 2, 7, 0, 1, 3, 5])
    -> [UInt8]
  {
    [1, flags] + arguments + body
  }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    // Programs: bytes from a fixed generator decode to varied methods.
    var random = FuzzRandom(seed: 0x6163_7069)
    for index in 0..<24 {
      var bytes: [UInt8] = [0, UInt8(index & 1)]
      for _ in 0..<(120 + 20 * index) { bytes.append(UInt8(truncatingIfNeeded: random.next() >> 24)) }
      out.append(bytes)
      if index < 6 { out.append([2, 0, 2, 40, 0, 0x10, 90, 0, 0x01] + bytes.dropFirst()) }
    }
    out.append([0])

    let one: [UInt8] = [0x01]
    let local0: [UInt8] = [0x60]
    let n = Aml.name
    // A method that never ends, and one that calls itself.
    out.append(raw(Aml.method("SPIN", Aml.whileLoop(one, [0xa3]))))
    out.append(raw(Aml.method("SELF", n("SELF") + [0xa4] + one)))
    // Two methods calling each other with an argument.
    out.append(
      raw(
        Aml.method("PING", arguments: 1, [0xa4] + n("PONG") + [0x68])
          + Aml.method("PONG", arguments: 1, [0xa4] + n("PING") + [0x68])))
    // An expression nested far past any depth limit.
    var nested: [UInt8] = one
    for _ in 0..<400 { nested = [0x72] + nested + one + [0x00] }
    out.append(raw(Aml.method("DEEP", [0xa4] + nested)))
    // Conditionals nested the same way.
    var blocks: [UInt8] = [0xa4] + one
    for _ in 0..<300 { blocks = Aml.ifThen(one, blocks) }
    out.append(raw(Aml.method("NEST", blocks)))
    // A Buffer and a Package that claim far more than they hold.
    out.append(
      raw(
        Aml.method(
          "HUGE", [0x70] + Aml.buffer([1, 2], size: [0x0c, 0xff, 0xff, 0xff, 0x7f]) + local0 + [0xa4] + local0)))
    out.append(raw(Aml.nameObject("PKGX", [0x12] + Aml.package([0xff, 0x01, 0x01]))))
    out.append(
      raw(
        Aml.method(
          "VPKG", [0xa4, 0x13] + Aml.package([0x0c, 0xff, 0xff, 0xff, 0xff, 0x01]))))
    // A buffer doubled in a loop, and a string likewise.
    out.append(
      raw(
        Aml.method(
          "GROW",
          [0x70] + Aml.buffer([1, 2, 3, 4]) + local0
            + Aml.whileLoop(one, [0x73] + local0 + local0 + local0) + [0xa4] + local0)))
    // Names created in a loop until the namespace is full.
    out.append(
      raw(
        Aml.method(
          "FILL", arguments: 1,
          Aml.nameObject("TMP0", one) + [0xa4] + n("FILL") + [0x68])))
    // A name declared twice; a scope that does not exist; an alias pair.
    out.append(raw(Aml.nameObject("DUP0", one) + Aml.nameObject("DUP0", one)))
    out.append(raw(Aml.scope(n("NONE"), Aml.nameObject("X000", one))))
    out.append(raw([0x06] + n("AAA0") + n("BBB0") + [0x06] + n("BBB0") + n("AAA0")))
    // A region at the top of the address space with a field past its end.
    let region = Aml.region(
      "TOP0", space: 0, base: [0x0e] + [UInt8](repeating: 0xff, count: 8), length: [0x0a, 0x10])
    out.append(
      raw(
        region + [0x5b, 0x81] + Aml.package(n("TOP0") + [0x03, 0x00] + Aml.number(120) + n("FLD0") + [0x20])
          + Aml.method("RDTP", [0xa4] + n("FLD0"))
          + Aml.method("WRTP", [0x70] + one + n("FLD0"))))
    // A field far larger than an integer, read through each access width.
    for access in [UInt8(0x01), 0x02, 0x03, 0x04, 0x45] {
      out.append(
        raw(
          Aml.region("BIG0", space: 1, base: [0x0b, 0x00, 0x10], length: [0x0c, 0, 0, 0, 0x10])
            + [0x5b, 0x81] + Aml.package(n("BIG0") + [access] + n("WIDE") + Aml.number(0xfff_ffff))
            + Aml.method("RDBG", [0xa4] + n("WIDE"))))
    }
    // An index field whose data register is itself, and a bank field.
    out.append(
      raw(
        Aml.region("IOX0", space: 1, base: [0x0a, 0x70], length: [0x0a, 0x02])
          + [0x5b, 0x81] + Aml.package(n("IOX0") + [0x01] + n("IDX0") + [0x08] + n("DAT0") + [0x08])
          + [0x5b, 0x86] + Aml.package(n("IDX0") + n("IDX0") + [0x01] + n("SELF") + [0x10])
          + [0x5b, 0x87] + Aml.package(n("IOX0") + n("IDX0") + [0x0a, 0x03, 0x01] + n("BNK0") + [0x08])
          + Aml.method("RDIX", [0x72] + n("SELF") + n("BNK0") + local0 + [0xa4] + local0)))
    // Buffer fields at and past the end, with an index near 2^64.
    out.append(
      raw(
        Aml.nameObject("BUFX", Aml.buffer([1, 2, 3, 4]))
          + Aml.method(
            "EDGE",
            [0x8a] + n("BUFX") + [0x01] + n("OVER")
              + [0x5b, 0x13] + n("BUFX") + [0x0e] + [UInt8](repeating: 0xff, count: 8) + [0x0a, 0x09] + n("WRAP")
              + [0x70] + one + n("OVER") + [0xa4] + n("WRAP"))))
    // Index past a Buffer, a String and a Package; DerefOf of an integer.
    out.append(
      raw(
        Aml.nameObject("BUFY", Aml.buffer([9, 8, 7]))
          + Aml.method("IDXB", arguments: 1, [0xa4, 0x83, 0x88] + n("BUFY") + [0x68, 0x00])
          + Aml.method("IDXS", arguments: 1, [0xa4, 0x83, 0x88, 0x0d, 0x41, 0x42, 0x00, 0x68, 0x00])
          + Aml.method("DRF0", [0xa4, 0x83] + one)))
    // References that outlive the frame they point into.
    out.append(
      raw(
        Aml.nameObject("KEEP", [0x00])
          + Aml.method("MKRF", [0x70] + one + local0 + [0x70, 0x71] + local0 + n("KEEP"))
          + Aml.method("USRF", [0xa4, 0x83] + n("KEEP"))))
    // Sleep, Stall, Fatal, Notify, Load and an unbalanced Release.
    out.append(
      raw(
        Aml.device("DEV0", Aml.nameObject("_HID", [0x0c, 0x41, 0xd0, 0x0a, 0x03]) + Aml.method("_STA", [0xa4, 0x0a, 0x0f]))
          + [0x5b, 0x01] + n("MTX0") + [0x00]
          + Aml.method("SLP0", [0x5b, 0x22, 0x0c, 0xff, 0xff, 0xff, 0xff, 0x5b, 0x21, 0xff])
          + Aml.method("FTL0", [0x5b, 0x32, 0x01, 0x02, 0x00, 0x00, 0x00, 0x03])
          + Aml.method("NTF0", [0x86] + n("DEV0") + [0x0a, 0x80])
          + Aml.method("REL0", [0x5b, 0x27] + n("MTX0"))
          + Aml.method("ACQ0", [0x5b, 0x23] + n("MTX0") + [0xff, 0xff, 0x5b, 0x23] + n("MTX0") + [0xff, 0xff])
          + Aml.method("LOD0", [0x5b, 0x20] + n("MTX0") + local0)))
    // Conversions and string operators at their limits.
    out.append(
      raw(
        Aml.method(
          "CONV", arguments: 2,
          [0x70, 0x9e, 0x68, 0x69, 0xff, 0x00] + local0 + [0x70, 0x9c, 0x68, 0xff, 0x00] + [0x61]
            + [0x70, 0x98, 0x68, 0x00] + [0x62] + [0x70, 0x99, 0x69, 0x00] + [0x63]
            + [0x70, 0x5b, 0x29, 0x68, 0x00] + [0x64] + [0xa4, 0x73] + local0 + [0x62, 0x00]),
        arguments: [2, 3, 1, 0, 6, 7, 10, 11]))
    // A device whose _CRS, _STA and _INI misbehave.
    out.append(
      raw(
        Aml.device(
          "DEV1",
          Aml.nameObject("_HID", [0x0d, 0x54, 0x57, 0x30, 0x30, 0x30, 0x31, 0x00])
            + Aml.method("_STA", [0xa4, 0xff])
            + Aml.method("_INI", Aml.whileLoop(one, [0xa3]))
            + Aml.nameObject(
              "_CRS",
              Aml.buffer(
                [0x86, 0x09, 0x00, 0x01, 0x00, 0x00, 0xff, 0xff, 0x00, 0x10, 0x00, 0x00, 0x79, 0x00])))))
    // Tables refused before any byte code runs.
    out.append(raw(Aml.nameObject("OK00", one), flags: 0x40))
    out.append(raw(Aml.nameObject("OK00", one), flags: 0x80))
    out.append(raw(Aml.nameObject("OK00", one), flags: 0xc0))
    // The same table with a host that refuses every third access.
    out.append(raw(region + Aml.method("NOOP", [0xa3]), flags: 0x08))
    // A package length that runs past the table, and one that is too short.
    out.append(raw([0x14, 0xff, 0xff, 0xff, 0x0f] + n("LONG") + [0x00, 0xa3]))
    out.append(raw([0x14, 0x02] + n("SHRT") + [0x00, 0xa3]))

    // Resource templates: fixed memory, a QWord window, extended interrupts.
    func large(_ type: UInt8, _ body: [UInt8]) -> [UInt8] {
      [0x80 | type, UInt8(body.count & 0xff), UInt8(body.count >> 8)] + body
    }
    let end: [UInt8] = [0x79, 0x00]
    let fixed = large(0x06, [0x01, 0x00, 0x00, 0xd0, 0xfe, 0x00, 0x10, 0x00, 0x00])
    var window = FuzzWriter()
    window.append([0x00, 0x00, 0x00])
    for value in [UInt64(0), 0x8_0000_0000, 0x8_ffff_ffff, 0, 0x1_0000_0000] { window.u64(value) }
    let interrupts = large(0x09, [0x0d, 0x02, 0x21, 0, 0, 0, 0x22, 0, 0, 0])
    out.append([3] + fixed + large(0x0a, window.bytes) + interrupts + end)
    out.append([3] + fixed)
    out.append([3] + [0x22, 0x20, 0x00, 0x47, 0x01, 0xf8, 0x03, 0xf8, 0x03, 0x01, 0x08] + end)
    var wrapping = FuzzWriter()
    wrapping.append([0x00, 0x01, 0x00])
    for value in [UInt64(0), 0xffff_ffff_ffff_f000, UInt64.max, 0, 0x2000] { wrapping.u64(value) }
    out.append([3] + large(0x0a, wrapping.bytes) + end)
    out.append([3] + large(0x09, [0x00, 0xff, 1, 0, 0, 0]) + end)
    out.append([3] + [0x86, 0xff, 0xff, 0x01] + end)
    return out
  }
}
