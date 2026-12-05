import FuzzCore

enum NvmeSeeds {
  struct Step {
    var kind: UInt8
    var place: UInt8 = 0
    var form: UInt8 = 0
    var raw: UInt16 = 0x0123
  }
  static let poll = Step(kind: 5)
  static let drain = Step(kind: 7)

  /// The bytes of one input; every field at zero is an honest controller of
  /// 4,096 blocks of 512 bytes with two list pages and a queue of eight.
  static func input(
    flags: UInt8 = 0, stride: UInt8 = 0, queueLimit: UInt8 = 0, version: UInt8 = 0,
    depth: UInt8 = 0, epoch: UInt8 = 0, lists: UInt8 = 0, transferShift: UInt8 = 0,
    submissionEntry: UInt8 = 0, completionEntry: UInt8 = 0, count: UInt8 = 0,
    optional: UInt8 = 0, rangeLimit: UInt8 = 0, totalLimit: UInt8 = 0, zeroShift: UInt8 = 0,
    layout: UInt8 = 0,
    choice: UInt8 = 0, size: UInt8 = 0, capacity: UInt8 = 0, format: UInt8 = 0,
    writeProtected: UInt8 = 0, lies: [(UInt8, NvmeDevice.Lie, UInt16)] = [], _ steps: [Step] = []
  ) -> [UInt8] {
    var writer = FuzzWriter()
    for byte in [
      flags, stride, queueLimit, version, depth, epoch, lists, transferShift, submissionEntry,
      completionEntry, count, optional, rangeLimit, totalLimit, zeroShift, layout, choice, size,
      capacity, format, writeProtected, UInt8(lies.count),
    ] { writer.u8(byte) }
    for (ordinal, lie, argument) in lies {
      writer.u8(ordinal)
      writer.u8(lie.rawValue)
      writer.u16(argument)
    }
    for step in steps {
      writer.u8(step.kind)
      if step.kind % 8 != 5, step.kind % 8 != 7 {
        writer.u8(step.place)
        writer.u8(step.form)
        writer.u16(step.raw)
      }
    }
    return writer.bytes
  }

  static func controller() -> [[UInt8]] {
    // Reads and writes of one block to sixteen, a forced write, a flush, a
    // zeroing and a discard, with polls between.
    let everything = [
      Step(kind: 0), Step(kind: 1, place: 0x10), poll, Step(kind: 2, place: 0x71, form: 1),
      Step(kind: 3), Step(kind: 4, place: 0x01), Step(kind: 12, place: 0x36), drain,
      Step(kind: 0, place: 0xf0, form: 11, raw: 63), Step(kind: 1, place: 0xf0, raw: 255),
      Step(kind: 0, place: 0x30, form: 2), drain,
    ]
    let pair = [Step(kind: 0, place: 0x10), Step(kind: 1, place: 0x26), poll, Step(kind: 3)]
    let three = [
      Step(kind: 0), Step(kind: 1, place: 0x10), Step(kind: 0, place: 0x26, form: 1), drain,
      Step(kind: 3),
    ]
    var seeds = [
      input(everything), input(flags: 0x20, everything), input(lists: 1, everything),
      input(lists: 2, everything), input(writeProtected: 1, everything),
      // Small transfers only; no optional commands; 4 KiB blocks; an old
      // controller; one without the command-set limits; a wide stride.
      input(transferShift: 1, everything), input(optional: 0x0c, everything),
      input(format: 1, everything), input(version: 1, everything),
      input(flags: 0x80, everything), input(stride: 2, depth: 2, pair),
      // Write Zeroes ceilings: a nonzero WZSL beside the ONCS bit and as the
      // only support indication, an old controller that cannot be asked, and
      // zeroing requests sized under, exactly at and one beyond the ceiling.
      input(zeroShift: 4, everything), input(optional: 8, zeroShift: 4, everything),
      input(optional: 8, zeroShift: 5, everything), input(zeroShift: 6, everything),
      input(version: 1, zeroShift: 4, everything), input(flags: 0x80, zeroShift: 4, everything),
      // The command-set-specific page refused as a lie (status 1) and as the
      // controller's own answer: the conservative ceiling and, with the ONCS
      // bit clear, no Write Zeroes at all is what the driver may derive.
      input(zeroShift: 4, lies: [(1, .status, 0)], everything),
      input(optional: 8, zeroShift: 4, lies: [(1, .status, 1)], everything),
      input(flags: 0x80, optional: 8, zeroShift: 4, everything),
      input(zeroShift: 3, [
        Step(kind: 4, place: 0x01, form: 1), Step(kind: 4, place: 0x11, form: 2),
        Step(kind: 4, place: 0x21, form: 3), drain,
      ]),
      input(zeroShift: 2, format: 1, [
        Step(kind: 4, place: 0x01, form: 2), Step(kind: 4, place: 0x11, form: 3), drain,
      ]),
      input([
        Step(kind: 4, place: 0x01, form: 1), Step(kind: 4, place: 0x11, form: 2),
        Step(kind: 4, place: 0x21, form: 3), drain,
      ]),
      // A namespace large enough for the sixteen-bit ceiling: exactly
      // 65,536 blocks zeroes, one more is refused.
      input(zeroShift: 5, size: 17, [
        Step(kind: 4, place: 0x11, form: 2), Step(kind: 4, place: 0x21, form: 3), drain,
      ]),
      input(depth: 64, layout: 2, choice: 1, three), input(size: 39, capacity: 3, pair),
    ]
    // Controllers no driver can start on.
    for flags in [UInt8(1), 2, 4, 8, 16, 64] { seeds.append(input(flags: flags, pair)) }
    seeds += [
      input(queueLimit: 3, pair), input(depth: 1, pair), input(depth: 66, pair),
      input(epoch: 1, pair), input(version: 2, pair), input(submissionEntry: 0x77, pair),
      input(completionEntry: 0x33, pair), input(count: 1, pair), input(layout: 3, pair),
      input(layout: 6, choice: 1, pair), input(layout: 9, choice: 1, pair), input(choice: 2, pair),
      input(choice: 3, pair), input(capacity: 1, pair), input(capacity: 2, pair),
      input(format: 2, pair), input(format: 3, pair), input(format: 4, pair),
      input(format: 5, pair), input(format: 6, pair), input(format: 7, pair),
      input(format: 0x10, pair), input(format: 0x30, pair),
    ]
    // Requests that are wrong in one way each.
    for form in UInt8(3)...15 {
      seeds.append(input([Step(kind: 0, place: 0x30, form: form), Step(kind: 1, place: 0x30, form: form), drain]))
    }
    seeds += [
      input([Step(kind: 0, place: 0x03), Step(kind: 1, place: 0x12), Step(kind: 0, place: 0xe0), drain]),
      input([Step(kind: 0, form: 0x10), Step(kind: 0), Step(kind: 1, form: 0x20), Step(kind: 0, form: 0x80), drain]),
      input([Step(kind: 6, raw: 0x0001), Step(kind: 6, raw: 0x1c0d), Step(kind: 6, raw: 0x000f), drain]),
      input([Step(kind: 4, place: 0xf0, raw: 700), Step(kind: 12, place: 0xf0, raw: 2047), drain]),
      input(lists: 2, [
        Step(kind: 0, place: 0xf0, form: 11, raw: 30), Step(kind: 0, place: 0xf0, form: 11, raw: 30),
        Step(kind: 12, place: 0x10), drain,
      ]),
      input(depth: 3, [Step(kind: 0), Step(kind: 0), Step(kind: 0), Step(kind: 0), drain]),
    ]
    // A lie at each admin completion and at the first three I/O
    // completions (the seventh posting on).
    for lie in NvmeDevice.Lie.allCases {
      for ordinal in [UInt8(0), 3, 6] { seeds.append(input(lies: [(ordinal, lie, 5)], pair)) }
      for ordinal in [UInt8(7), 8, 9] {
        seeds.append(input(lies: [(ordinal, lie, 0x0103)], three))
        seeds.append(input(flags: 0x20, lies: [(ordinal, lie, 0x0103)], three))
      }
    }
    return seeds
  }
}
