// §28.3 "statistical profiling extensions ... are used where present", on
// aarch64: the Statistical Profiling Extension (SPE, Arm ARM D14 and D15).
// The extension samples one operation every interval and writes a record
// of it (the instruction's address, the data address of a load or store,
// its latency) into a buffer in memory; it interrupts when the buffer is
// full. It samples for one session at a time, beside the session's own
// counter, which keeps the count.

struct ArmProfilingState {
  /// The page the extension writes, zero when there is none.
  var base: UInt64 = 0
  var limit: UInt64 = 0
  /// The largest record the extension writes (PMSIDR_EL1.MaxSize).
  var record: UInt64 = 0
  /// The shortest interval it accepts (PMSIDR_EL1.Interval).
  var minimumInterval: UInt64 = 0
  /// The slot sampled for, 0xff when free.
  var slot: UInt8 = 0xff
  /// PMSCR_EL1 while it samples.
  var control: UInt64 = 0
  /// Where the next record to decode starts.
  var cursor: UInt64 = 0
  var lost: UInt64 = 0
}

extension ArmPmu {
  /// Samples the extension took and this unit could not deliver: a record
  /// cut at the end of the buffer, one without an address, one the
  /// extension reports lost, and those still in the buffer when the
  /// session left the CPU.
  public var lostSamples: UInt64 { profiling.lost }
  /// Whether this CPU samples through the extension.
  public var hasProfiling: Bool { profiling.base != 0 }

  /// Give this CPU's extension its buffer: `page`, one translation granule
  /// of kernel memory of this CPU alone, aligned to the granule, mapped
  /// writable for as long as the unit exists. The extension's interrupt
  /// (PMBIRQ) must reach `CpuCounters.overflow`. False, and nothing is
  /// programmed, when the CPU has no extension, when a higher exception
  /// level owns its buffer, or when the page does not suit it.
  public mutating func useProfiling(page: UnsafeMutableRawBufferPointer) -> Bool {
    guard profiling.base == 0, let start = page.baseAddress,
      (registers.read(.debugFeatures) >> 32) & 0xf != 0
    else { return false }
    let features = registers.read(.bufferFeatures)
    // P: the buffer is owned by a higher exception level.
    guard features & (1 << 4) == 0 else { return false }
    let identification = registers.read(.profilingFeatures)
    let record: UInt64 = 1 << ((identification >> 12) & 0xf)
    let alignment: UInt64 = 1 << (features & 0xf)
    let base = UInt64(UInt(bitPattern: start))
    let bytes = UInt64(page.count)
    guard bytes >= 4096, bytes & (bytes - 1) == 0, base & (bytes - 1) == 0, record >= 16,
      record <= bytes, alignment <= record
    else { return false }
    registers.write(.profilingControl, 0)
    registers.synchronizeProfiling()
    registers.write(.bufferLimit, 0)
    registers.write(.bufferStatus, 0)
    profiling.base = base
    profiling.limit = base + bytes
    profiling.record = record
    switch (identification >> 8) & 0xf {
    case 0: profiling.minimumInterval = 256
    case 2: profiling.minimumInterval = 512
    case 3: profiling.minimumInterval = 768
    case 4: profiling.minimumInterval = 1024
    case 5: profiling.minimumInterval = 1536
    case 6: profiling.minimumInterval = 2048
    case 7: profiling.minimumInterval = 3072
    default: profiling.minimumInterval = 4096
    }
    return true
  }

  // The buffer is given room for one record of the largest size, so that
  // a CPU whose records all have that size interrupts at every sample,
  // while the interrupted context is still the sampled one's.
  func rewindProfiling() -> UInt64 {
    let start = profiling.limit - profiling.record
    registers.write(.bufferPointer, start)
    registers.write(.bufferStatus, 0)
    return start
  }

  public mutating func detachSampling(
    _ slot: UInt8, _ selection: CounterSelection, remaining: UInt64
  ) -> Bool {
    // The extension counts operations, which is what an instruction
    // session counts; no other event has an interval of its own.
    let interval = selection.period & 0xffff_ff00
    guard profiling.base != 0, profiling.slot == 0xff, selection.event == .instructions,
      interval >= profiling.minimumInterval, interval != 0
    else { return false }
    profiling.slot = slot
    // E0SPE (0) and E1SPE (1); under the host regime the same bits of
    // PMSCR_EL2, which this name then reaches. No timestamp, context or
    // physical address packets.
    profiling.control = (selection.user ? 1 : 0) | (selection.kernel ? 2 : 0)
    registers.write(.profilingFilter, 0)
    registers.write(.profilingInterval, interval)
    registers.write(.profilingCount, remaining == 0 || remaining > interval ? interval : remaining)
    profiling.cursor = rewindProfiling()
    // E (0), fill mode: stop and interrupt when full.
    registers.write(.bufferLimit, profiling.limit | 1)
    registers.write(.profilingControl, profiling.control)
    return true
  }

  public mutating func endSampling(_ slot: UInt8) {
    guard slot == profiling.slot else { return }
    registers.write(.profilingControl, 0)
    registers.synchronizeProfiling()
    while nextProfilingRecord() != nil { profiling.lost += 1 }
    registers.write(.bufferLimit, 0)
    registers.write(.bufferStatus, 0)
    profiling.slot = 0xff
  }

  public mutating func sampled() -> UInt64 {
    guard profiling.slot != 0xff else { return 0 }
    let status = registers.read(.bufferStatus)
    // S: the buffer asks for service.
    guard status & (1 << 17) != 0 else { return 0 }
    registers.write(.profilingControl, 0)
    registers.synchronizeProfiling()
    // DL: the extension lost a record of its own accord.
    if status & (1 << 19) != 0 { profiling.lost += 1 }
    // Anything but a buffer management event (EC zero) is a fault on the
    // buffer; what it holds is not read.
    if (status >> 26) & 0x3f != 0 {
      profiling.lost += 1
      profiling.cursor = profiling.limit
    }
    return 1 << UInt64(profiling.slot)
  }

  public mutating func takeSample(_ slot: UInt8) -> PreciseSample? {
    guard slot == profiling.slot else { return nil }
    if let sample = nextProfilingRecord() { return sample }
    profiling.cursor = rewindProfiling()
    registers.write(.profilingControl, profiling.control)
    return nil
  }

  func profilingByte(_ address: UInt64) -> UInt8 {
    // Inside the page given to `useProfiling`: every caller bounds the
    // address by the page's limit.
    UnsafeRawPointer(bitPattern: UInt(address)).map { $0.load(as: UInt8.self) } ?? 0
  }

  /// Decode the next whole record the extension wrote (Arm ARM D15: a
  /// sequence of packets closed by an End or a Timestamp packet). Nil when
  /// none is left.
  mutating func nextProfilingRecord() -> PreciseSample? {
    var end = registers.read(.bufferPointer)
    if end > profiling.limit { end = profiling.limit }
    var cursor = profiling.cursor
    if cursor < profiling.limit - profiling.record { cursor = profiling.limit - profiling.record }
    var pc: UInt64 = 0
    var located = false
    var kernel = false
    var address: UInt64 = 0
    var latency: UInt64 = 0
    var open = false
    let low: UInt64 = (1 << 56) - 1
    func extended(_ payload: UInt64) -> UInt64 {
      let value = payload & low
      return value & (1 << 55) != 0 ? value | ~low : value
    }
    while cursor < end {
      var header = profilingByte(cursor)
      var at = cursor + 1
      if header == 0 {  // padding
        cursor = at
        continue
      }
      var closes = header == 1  // End
      var index: UInt8 = 0
      var length: UInt64 = 0
      if !closes {
        open = true
        if header & 0xfc == 0x20 {  // extended header: two more index bits
          guard at < end else { break }
          index = (header & 3) << 3
          header = profilingByte(at)
          at += 1
        }
        length = 1 << UInt64((header >> 4) & 3)
        guard at + length <= end else { break }
        var payload: UInt64 = 0
        var byte: UInt64 = 0
        while byte < length {
          payload |= UInt64(profilingByte(at + byte)) << (8 * byte)
          byte += 1
        }
        if header == 0x71 {  // Timestamp: the last packet of its record
          closes = true
        } else if header & 0xf8 == 0xb0 {  // Address
          index |= header & 7
          if index == 0 {  // the sampled instruction, with its exception level
            pc = extended(payload)
            kernel = (payload >> 61) & 3 != 0
            located = true
          } else if index == 2 {  // data virtual address
            address = extended(payload)
          }
        } else if header & 0xf8 == 0x98 {  // Counter
          index |= header & 7
          if index == 0 { latency = payload }  // total latency
        }
      }
      cursor = at + length
      if closes {
        if located {
          profiling.cursor = cursor
          return PreciseSample(
            source: .armSPE, pc: pc, kernel: kernel, address: address, latency: latency)
        }
        // A record that does not say where it was sampled.
        if open { profiling.lost += 1 }
        open = false
        address = 0
        latency = 0
      }
    }
    // A record cut where the buffer ended.
    if open { profiling.lost += 1 }
    profiling.cursor = end
    return nil
  }
}
