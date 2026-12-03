import FuzzCore

/// Starting inputs for `tvmm-migration`: whole migrations over every
/// transport, and each way a peer or a source can depart from one.
enum MigrationSeeds {
  typealias Flag = TvmmMigrationFuzz.Flag

  struct Script {
    var writer = FuzzWriter()

    /// `pages` indexes `TvmmMigrationFuzz.pageChoices`, `cpus` and `devices`
    /// their tables.
    init(large: Bool = false, pages: UInt8 = 2, cpus: UInt8 = 1, devices: UInt8 = 2) {
      writer.u8((large ? 1 : 0) | pages << 1)
      writer.u8(cpus)
      writer.u8(devices)
      writer.u8(9)
    }

    @discardableResult
    mutating func op(
      _ kind: UInt8, _ transport: TvmmMigrationFuzz.Transport = .values, a: UInt16 = 0,
      b: UInt16 = 0, at position: Int8 = 0, flags: UInt8 = 0, tamper: UInt8 = 0,
      place: UInt16 = 0, bytes: [UInt8] = []
    ) -> Script {
      writer.u8(kind | transport.rawValue << 4)
      writer.u16(bytes.isEmpty ? a : UInt16(bytes.count))
      writer.u16(b)
      writer.u8(UInt8(bitPattern: position))
      writer.u8(flags)
      writer.u8(tamper)
      writer.u16(place)
      writer.append(bytes)
      return self
    }

    /// Three pages, two CPUs, devices 0 and 2, everything sound.
    mutating func whole(_ transport: TvmmMigrationFuzz.Transport, tamper: UInt8 = 0) {
      op(0, transport, a: 0, b: 2, tamper: tamper)
      op(0, transport, a: 2, b: 1, tamper: tamper)
      op(0, transport, a: 1, b: 1, tamper: tamper)
      op(1, transport, tamper: tamper)
      op(2, transport, a: 0, b: 3, tamper: tamper)
      op(2, transport, a: 1, b: 2, tamper: tamper)
      op(3, transport, a: 2, b: 0, tamper: tamper)
      op(3, transport, a: 0, b: 4, tamper: tamper)
      op(4, transport, tamper: tamper)
    }
  }

  static func script(
    large: Bool = false, pages: UInt8 = 2, cpus: UInt8 = 1, devices: UInt8 = 2,
    _ body: (inout Script) -> Void
  ) -> [UInt8] {
    var script = Script(large: large, pages: pages, cpus: cpus, devices: devices)
    body(&script)
    return script.writer.bytes
  }

  static func all() -> [[UInt8]] {
    var seeds: [[UInt8]] = []
    let transports: [TvmmMigrationFuzz.Transport] = [.values, .exact, .stream, .envelope]

    // A whole migration over each transport; over a stream with the next
    // frame's bytes behind each one.
    for transport in transports {
      seeds.append(script { $0.whole(transport) })
    }
    seeds.append(script { $0.whole(.stream, tamper: 3 | 5 << 2) })
    // A source that emits its memory, then what was dirtied since, then its
    // stopped state, plain and sealed.
    for transport in [TvmmMigrationFuzz.Transport.exact, .envelope] {
      seeds.append(
        script {
          $0.op(6, transport)
          $0.op(5, transport, a: 2)
          $0.op(5, transport, a: 1)
          $0.op(1, transport)
          $0.op(7, transport)
        })
    }

    // The memory stream out of order, from another migration, of another
    // page size, at the end of the sequence space; and after a refusal the
    // same frame again.
    for transport in transports {
      seeds.append(
        script {
          $0.op(0, transport, a: 0, b: 1, at: 1)
          $0.op(0, transport, a: 0, b: 1, at: -1)
          $0.op(0, transport, a: 0, b: 1, at: -128)
          $0.op(0, transport, a: 0, b: 1, flags: Flag.otherEpoch)
          $0.op(0, transport, a: 0, b: 1, flags: Flag.otherShift)
          $0.op(0, transport, a: 0, b: 1, flags: Flag.refuse)
          $0.op(0, transport, a: 0, b: 1)
          $0.op(0, transport, a: 0, b: 1, at: -1)
          $0.op(0, transport, a: 0, b: 1)
        })
      // An end before every page arrived, runs outside the memory, a run of
      // no pages, a page again in a later frame, frames after the end.
      seeds.append(
        script {
          $0.op(1, transport)
          $0.op(0, transport, a: 3, b: 1)
          $0.op(0, transport, a: 2, b: 2)
          $0.op(0, transport, a: 0xffff, b: 1)
          $0.op(0, transport, a: 0xffff, b: 2)
          $0.op(0, transport, a: 0, b: 0)
          $0.op(0, transport, a: 0, b: 3)
          $0.op(0, transport, a: 1, b: 1)
          $0.op(1, transport, flags: Flag.otherEpoch)
          $0.op(1, transport, flags: Flag.otherShift)
          $0.op(1, transport)
          $0.op(1, transport)
          $0.op(0, transport, a: 0, b: 1)
        })
      // The state stream: an object twice, one the machine has not, the end
      // before every object, a CPU of no bytes, a device of none, an object
      // refused and sent again, records after the end.
      seeds.append(
        script {
          $0.op(4, transport)
          $0.op(2, transport, a: 0, b: 2)
          $0.op(2, transport, a: 0, b: 2)
          $0.op(2, transport, a: 2, b: 2)
          $0.op(2, transport, a: 512, b: 2)
          $0.op(2, transport, a: 1, b: 0)
          $0.op(2, transport, a: 1, b: 2, at: 1)
          $0.op(2, transport, a: 1, b: 2, flags: Flag.otherEpoch)
          $0.op(2, transport, a: 1, b: 2, flags: Flag.refuse)
          $0.op(2, transport, a: 1, b: 2)
          $0.op(3, transport, a: 1, b: 2)
          $0.op(3, transport, a: 64, b: 2)
          $0.op(3, transport, a: 2, b: 0)
          $0.op(3, transport, a: 2, b: 1)
          $0.op(4, transport)
          $0.op(3, transport, a: 0, b: 5)
          $0.op(4, transport, flags: Flag.refuse)
          $0.op(4, transport, at: -128)
          $0.op(4, transport)
          $0.op(4, transport)
          $0.op(2, transport, a: 0, b: 2)
        })
    }

    // Frames that state what the wire cannot: a payload that is not the
    // run, shorter, longer and absent; a state payload at and over the
    // limit.
    seeds.append(
      script {
        $0.op(0, a: 0, b: 2, tamper: 1)
        $0.op(0, a: 0, b: 2, tamper: 2)
        $0.op(0, a: 0, b: 2, tamper: 3)
        $0.op(0, a: 0, b: 2)
        $0.op(2, a: 0, b: 7)
        $0.op(3, a: 0, b: 7)
        $0.op(3, a: 0, b: 6)
      })
    seeds.append(
      script {
        $0.op(2, .exact, a: 0, b: 6)
        $0.op(3, .exact, a: 2, b: 7)
        $0.op(3, .envelope, a: 0, b: 6)
      })
    // A finish that carries a page number, a run or bytes; reserved bytes
    // of a state frame that are not zero.
    seeds.append(
      script {
        $0.op(1, .exact, tamper: 1, place: 24)
        $0.op(1, .exact, tamper: 1, place: 32)
        $0.op(1, .stream, tamper: 1, place: 40)
        $0.op(4, .exact, tamper: 1, place: 24)
        $0.op(4, .stream, tamper: 1, place: 32)
        $0.op(4, .exact, tamper: 1, place: 28)
        $0.op(2, .exact, a: 0, b: 2, tamper: 1 | 32 << 2, place: 31)
        $0.op(2, .exact, a: 0, b: 2, tamper: 1, place: 4)
      })

    // Bytes changed, cut and added at each part of a frame and an envelope:
    // magic, revision, kind, position, run, page shift, reserved bytes,
    // length, payload, tag.
    for place: UInt16 in [0, 4, 6, 8, 16, 24, 32, 36, 37, 38, 40, 43, 44, 50] {
      seeds.append(
        script {
          $0.op(0, .exact, a: 0, b: 1, tamper: 1, place: place)
          $0.op(0, .stream, a: 0, b: 1, tamper: 2, place: place)
          $0.op(2, .exact, a: 0, b: 2, tamper: 1 | 1 << 2, place: place)
          $0.op(2, .stream, a: 0, b: 2, tamper: 2, place: place)
          $0.op(4, .exact, tamper: 3)
          $0.op(1, .exact, tamper: 3)
        })
    }
    for place: UInt16 in [0, 4, 6, 8, 10, 12, 20, 28, 31, 32, 40, 76, 80, 4140, 4171] {
      seeds.append(
        script {
          $0.op(0, .envelope, a: 0, b: 1, tamper: 1, place: place)
          $0.op(0, .envelope, a: 0, b: 1, tamper: 2, place: place)
          $0.op(2, .envelope, a: 0, b: 2, tamper: 1 | 16 << 2, place: place)
          $0.op(4, .envelope, tamper: 3)
        })
    }
    // Envelopes sealed under another key, for the other stream, from the
    // other side, and at another position than the frame inside.
    for flag in [Flag.otherKey, Flag.otherStream, Flag.otherDirection, Flag.transplant] {
      seeds.append(
        script {
          $0.op(0, .envelope, a: 0, b: 3, flags: flag)
          $0.op(0, .envelope, a: 0, b: 3, flags: flag, place: 1)
          $0.op(2, .envelope, a: 0, b: 2, flags: flag)
          $0.op(2, .envelope, a: 0, b: 2, flags: flag, place: 1)
          $0.op(0, .envelope, a: 0, b: 3)
          $0.op(1, .envelope, flags: flag)
          $0.op(1, .envelope)
        })
    }

    // Runs at and over what one frame holds: 256 pages of 4 KiB, 64 of
    // 16 KiB; the largest frame sealed.
    seeds.append(
      script(pages: 6) {
        $0.op(0, .exact, a: 0, b: 257)
        $0.op(0, .values, a: 0, b: 257)
        $0.op(0, .stream, a: 0, b: 256)
        $0.op(0, .exact, a: 256, b: 1)
        $0.op(1, .exact)
      })
    seeds.append(
      script(large: true, pages: 5) {
        $0.op(0, .envelope, a: 0, b: 64)
        $0.op(0, .exact, a: 0, b: 65)
        $0.op(0, .values, a: 64, b: 1)
        $0.op(1, .envelope)
      })

    // Dirty bitmaps of every pattern, sound and not, over memories that
    // need one frame and several.
    for pages: UInt8 in [2, 3, 4, 5, 6, 7] {
      seeds.append(
        script(pages: pages) {
          for pattern: UInt16 in 0..<8 { $0.op(5, .exact, a: pattern | 0x155 << 3) }
          $0.op(1, .exact)
        })
    }
    seeds.append(
      script(large: true, pages: 5) {
        $0.op(5, .exact, a: 0)
        $0.op(5, .envelope, a: 5 | 64 << 3)
        $0.op(1, .exact)
      })
    // A source whose reads fail or give a page of the wrong size, whose
    // transport refuses a frame, which starts at another position than the
    // receiver's or runs into the end of the sequence space.
    seeds.append(
      script(pages: 3) {
        $0.op(5, .exact, a: 2, b: 1)
        $0.op(5, .exact, a: 2, b: 3, flags: Flag.wrongSize)
        $0.op(5, .exact, a: 2, b: 2 << 8)
        $0.op(5, .envelope, a: 2, b: 1 << 8)
        $0.op(5, .exact, a: 2, at: 1)
        $0.op(5, .exact, a: 2, at: -128)
        $0.op(5, .exact, a: 2, at: -2)
        $0.op(5, .exact, a: 2, flags: Flag.refuse)
        $0.op(5, .exact, a: 2, tamper: 1, place: 16)
        $0.op(5, .envelope, a: 2, tamper: 1, place: 70)
        $0.op(5, .exact, a: 2)
        $0.op(5, .envelope, a: 3 | 0x1aa << 3)
        $0.op(1)
      })
    seeds.append(
      script(pages: 3) {
        $0.op(6, .exact, b: 1)
        $0.op(6, .exact, b: 7, flags: Flag.wrongSize)
        $0.op(6, .envelope, b: 1 << 8)
        $0.op(6, .exact, at: 1)
        $0.op(6, .exact, at: -128)
        $0.op(6, .exact, flags: Flag.refuse)
        $0.op(6, .envelope)
        $0.op(1)
      })
    // A memory of two frames whose second the transport refuses, then whose
    // last page cannot be read.
    seeds.append(
      script(large: true, pages: 5) {
        $0.op(6, .exact, b: 2 << 8)
        $0.op(6, .exact, b: 65)
        $0.op(6, .exact)
        $0.op(6, .exact)
      })
    // The state of machines of one and of 512 CPUs, with a CPU or a device
    // whose state cannot be had, an empty CPU state, a refusing transport.
    for cpus: UInt8 in [0, 2, 7] {
      seeds.append(
        script(cpus: cpus, devices: 3) {
          $0.op(7, .exact, b: 1)
          $0.op(7, .exact, b: 1, flags: Flag.wrongSize)
          $0.op(7, .exact, b: 2 << 8)
          $0.op(7, .exact, a: 2)
          $0.op(7, .envelope, a: 1)
          $0.op(7, .exact, at: 3)
          $0.op(7, .exact, at: -2)
          $0.op(7, .exact, flags: Flag.refuse)
          $0.op(7, cpus == 7 ? .exact : .envelope)
          $0.op(7, .exact)
        })
    }

    // Bytes of the peer's own choosing as a frame, an envelope and a bitmap.
    var finish = MemoryFields()
    finish.kind = 2
    finish.epoch = 9
    var cpu = StateFields()
    cpu.epoch = 9
    cpu.payload = [1, 2, 3]
    let sealed = MigrationReference.seal(
      MigrationReference.Envelope(
        stream: 2, direction: 1, epoch: 9, sequence: 0, payload: MigrationReference.write(cpu)),
      key: TvmmMigrationFuzz.key)
    var other = finish
    other.kind = 1
    other.pageCount = 1
    seeds.append(
      script(pages: 0) {
        $0.op(8, .stream, bytes: MigrationReference.write(other))
        $0.op(8, .exact, bytes: MigrationReference.write(finish) + [0])
        $0.op(8, .stream, bytes: Array(MigrationReference.write(finish).dropLast()))
        $0.op(8, .stream, bytes: [])
        $0.op(8, .stream, bytes: MigrationReference.write(finish))
      })
    seeds.append(
      script(pages: 0) {
        $0.op(9, .stream, bytes: MigrationReference.write(cpu) + [0x54, 0x56])
        $0.op(9, .exact, bytes: Array(MigrationReference.write(cpu).dropLast()))
        $0.op(10, b: 1, bytes: sealed)
        $0.op(10, b: 0, bytes: sealed)
        $0.op(10, b: 3, at: -128, bytes: [7])
        $0.op(10, b: 3, at: 5, bytes: [7, 8])
        $0.op(10, b: 2, bytes: Array(sealed.prefix(70)))
      })
    func words(_ values: [UInt64]) -> [UInt8] {
      var writer = FuzzWriter()
      for value in values { writer.u64(value) }
      return writer.bytes
    }
    seeds.append(
      script {
        $0.op(11, b: 64, bytes: words([0xff00_ff00_0000_00f1]))
        $0.op(11, b: 100, bytes: words([UInt64.max, 0xf_ffff_ffff]))
        $0.op(11, b: 100, bytes: words([UInt64.max, 0x1f_ffff_ffff]))
        $0.op(11, b: 100, bytes: words([UInt64.max]))
        $0.op(11, b: 0, bytes: words([]))
        $0.op(11, b: 64, flags: Flag.otherEpoch, place: 63, bytes: words([1 << 63 | 1]))
        $0.op(11, b: 64, flags: Flag.otherEpoch, place: 62, bytes: words([1]))
        $0.op(11, b: 600, flags: Flag.otherShift, bytes: words([UInt64](repeating: .max, count: 10)))
        $0.op(11, b: 600, bytes: words([UInt64](repeating: .max, count: 9) + [0xff_ffff]))
      })
    return seeds
  }
}
