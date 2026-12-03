// §28.3 "statistical profiling extensions ... are used where present", on
// x64: Intel's Processor Event Based Sampling (PEBS, SDM volume 3, 20.3.1.1,
// 20.9 and the debug store area of 18.4.9) and AMD's Instruction Based
// Sampling of operations (IBS, APM volume 2, 13.3).
//
// PEBS belongs to a counter: when that counter overflows, the CPU itself
// writes a record of the next occurrence of its event, with the address of
// the instruction that caused it, into the debug store area, and reloads
// the counter. IBS has an interval counter of its own, of clock cycles, and
// tags the operation in flight when it expires. Either samples for one
// session at a time, beside the session's own counter, which keeps the
// count exact.

struct X64ProfilingState {
  /// Intel: the debug store area, zero when there is none.
  var area: UInt64 = 0
  var areaEnd: UInt64 = 0
  /// Intel: IA32_PERF_CAPABILITIES.PEBS_FMT.
  var format: UInt8 = 0
  /// Intel: every general counter records, for every event.
  var baseline = false
  /// Intel: how many general counters can record.
  var counters: UInt8 = 0
  /// Intel: the general counter that records, 0xff when none does.
  var counter: UInt8 = 0xff
  /// Intel: where the next record to read starts.
  var cursor: UInt64 = 0
  /// AMD: operation sampling is there and its interrupt is routed.
  var operations = false
  /// AMD: bits of the interval the CPU has (MaxCnt, in cycles).
  var intervalLimit: UInt64 = 0
  /// AMD: IBS_OP_CTL while it samples.
  var control: UInt64 = 0
  /// AMD: the CPU says when the sampled address is not to be trusted.
  var addressCheck = false
  /// AMD: a sample is waiting in the registers.
  var waiting = false
  /// The slot sampled for, 0xff when free.
  var slot: UInt8 = 0xff
  var user = false
  var kernel = false
  /// The selection asked for a model-specific event: what it touched in
  /// memory is recorded too.
  var memory = false
  var lost: UInt64 = 0
}

/// Offsets in the 64-bit debug store management area (SDM 18.4.9.1).
enum X64DebugStore {
  static let pebsBase: UInt64 = 0x20
  static let pebsIndex: UInt64 = 0x28
  static let pebsMaximum: UInt64 = 0x30
  static let pebsThreshold: UInt64 = 0x38
  static let pebsReset: UInt64 = 0x40
  /// Where this unit puts the records, past the management area with a
  /// reset value for every counter.
  static let records: UInt64 = 0x200
}

extension X64Pmu {
  /// Samples the extension took and this unit could not deliver: one with
  /// an address the CPU calls invalid, one outside the privilege levels
  /// the session samples, a record that does not parse, and those not yet
  /// taken when the session left the CPU.
  public var lostSamples: UInt64 { profiling.lost }
  /// Whether this CPU samples through PEBS or IBS.
  public var hasProfiling: Bool { profiling.area != 0 || profiling.operations }

  /// Give this CPU its statistical profiling extension. On Intel, `area`
  /// is one page or more of kernel memory of this CPU alone, page-aligned,
  /// mapped writable at this address in every address space the CPU runs
  /// for as long as the unit exists: it becomes the debug store area, and
  /// PEBS's interrupt is the counters' own. On AMD no memory is needed;
  /// the IBS interrupt (the extended local vector IBSCTL names) must reach
  /// `CpuCounters.overflow`. False, and nothing is programmed, when the
  /// CPU has no extension this unit can sample with.
  public mutating func useProfiling(area: UnsafeMutableRawBufferPointer?) -> Bool {
    guard !hasProfiling else { return false }
    if vendor == .amd {
      guard access.cpuid(0x8000_0000, 0).0 >= 0x8000_001b,
        access.cpuid(0x8000_0001, 0).2 & (1 << 10) != 0
      else { return false }
      let features = access.cpuid(0x8000_001b, 0).0
      // FFV (0), OpSam (2), and RdWrOpCnt (3): the interval's current count
      // can be written, which carries a period across context switches.
      guard features & 0b1101 == 0b1101 else { return false }
      access.writeMSR(X64PmuMSR.ibsOpControl, 0)
      profiling.operations = true
      // MaxCnt holds the interval's bits from 4 up: 16 of them, 23 with
      // OpCntExt (6).
      profiling.intervalLimit = features & (1 << 6) != 0 ? 1 << 27 : 1 << 20
      profiling.addressCheck = features & (1 << 7) != 0
      return true
    }
    guard let area, let start = area.baseAddress else { return false }
    let base = UInt64(UInt(bitPattern: start))
    let (_, _, c, d) = access.cpuid(1, 0)
    // DS (EDX 21), DTES64 (ECX 2), PDCM (ECX 15).
    guard d & (1 << 21) != 0, c & (1 << 2) != 0, c & (1 << 15) != 0, base & 0xfff == 0,
      area.count >= 4096,
      // PEBS unavailable.
      access.readMSR(X64PmuMSR.miscEnable) & (1 << 12) == 0
    else { return false }
    let capabilities = access.readMSR(X64PmuMSR.capabilities)
    let format = UInt8((capabilities >> 8) & 0xf)
    // Formats 2 and 3 give the address of the instruction itself at a
    // fixed place; from 4 the record says its own layout. Earlier ones
    // give only the address after it.
    guard format >= 2 else { return false }
    profiling.format = format
    profiling.baseline = format >= 4 && capabilities & (1 << 14) != 0
    profiling.counters = profiling.baseline ? general : (general < 4 ? general : 4)
    access.writeMSR(X64PmuMSR.pebsEnable, 0)
    var offset: UInt64 = 0
    while offset < X64DebugStore.records {
      store(base + offset, 0)
      offset += 8
    }
    let records = base + X64DebugStore.records
    store(base + X64DebugStore.pebsBase, records)
    store(base + X64DebugStore.pebsIndex, records)
    // Room for whole records of the largest size this unit asks for.
    let size = recordBytes(memory: true)
    let room = (UInt64(area.count) - X64DebugStore.records) / size * size
    store(base + X64DebugStore.pebsMaximum, records + room)
    store(base + X64DebugStore.pebsThreshold, records + size)
    access.writeMSR(X64PmuMSR.debugStoreArea, base)
    profiling.area = base
    profiling.areaEnd = records + room
    profiling.cursor = records
    return true
  }

  func load(_ address: UInt64) -> UInt64 {
    // Inside the area given to `useProfiling`; callers bound the address.
    UnsafeRawPointer(bitPattern: UInt(address)).map { $0.loadUnaligned(as: UInt64.self) } ?? 0
  }
  func store(_ address: UInt64, _ value: UInt64) {
    UnsafeMutableRawPointer(bitPattern: UInt(address))?.storeBytes(of: value, as: UInt64.self)
  }

  /// The size of the records the CPU writes: fixed for formats 2 and 3;
  /// from 4, the basic group and, when asked for, the memory group.
  func recordBytes(memory: Bool) -> UInt64 {
    switch profiling.format {
    case 2: return 192
    case 3: return 200
    default: return memory ? 64 : 32
    }
  }

  public mutating func detachSampling(
    _ slot: UInt8, _ selection: CounterSelection, remaining: UInt64
  ) -> Bool {
    guard profiling.slot == 0xff else { return false }
    if vendor == .amd {
      // The interval counts clock cycles (IbsOpCntCtl clear); counting
      // dispatched operations instead would not be any event's period.
      let interval = selection.period & ~0xf
      guard profiling.operations, selection.event == .cycles, interval >= 0x90 << 4,
        interval < profiling.intervalLimit
      else { return false }
      // MaxCnt: bits 19:4 of the interval in 15:0, bits 26:20 in place.
      // IbsOpEn (17).
      let control = (interval >> 4) & 0xffff | interval & (0x7f << 20) | 1 << 17
      let left = remaining == 0 || remaining > interval ? interval : remaining
      profiling.slot = slot
      profiling.control = control
      profiling.user = selection.user
      profiling.kernel = selection.kernel
      profiling.waiting = false
      // IbsOpCurCnt (58:32): as far into the interval as the session is
      // into its period.
      access.writeMSR(X64PmuMSR.ibsOpControl, control | (interval - left) << 32)
      return true
    }
    guard profiling.area != 0, let event = eventSelect(selection) else { return false }
    // Before the baseline, only some events are precise, and which is the
    // model's business except for the retired branches.
    guard profiling.baseline || selection.event == .branches || selection.event == .branchMisses
    else { return false }
    var counter: UInt8 = 0
    while counter < profiling.counters && claimed & (1 << UInt64(counter)) != 0 { counter += 1 }
    guard counter < profiling.counters else { return false }
    profiling.slot = slot
    profiling.counter = counter
    profiling.memory = selection.event == .raw
    let bit: UInt64 = 1 << UInt64(counter)
    let base = profiling.area
    let records = base + X64DebugStore.records
    store(base + X64DebugStore.pebsIndex, records)
    store(base + X64DebugStore.pebsThreshold, records + recordBytes(memory: profiling.memory))
    // The counter starts again a period below its wrap after each record.
    store(base + X64DebugStore.pebsReset + 8 * UInt64(counter), 0 &- selection.period)
    profiling.cursor = records
    if profiling.format >= 4 {
      // Memory info (0): the data address and the latency.
      access.writeMSR(X64PmuMSR.pebsDataConfiguration, profiling.memory ? 1 : 0)
    }
    // USR (16), OS (17), EN (22), no interrupt of its own; from format 4,
    // Adaptive_Record (34) makes the record follow the configuration.
    let control =
      event | (selection.user ? 1 << 16 : 0) | (selection.kernel ? 1 << 17 : 0) | 1 << 22
      | (profiling.format >= 4 && profiling.memory ? 1 << 34 : 0)
    access.writeMSR(X64PmuMSR.eventSelect + UInt32(counter), control)
    let left = remaining == 0 || remaining > selection.period ? selection.period : remaining
    let start = (0 &- left) & ((1 << UInt64(generalWidth)) - 1)
    if fullWidthWrites {
      access.writeMSR(X64PmuMSR.fullWidthPmc + UInt32(counter), start)
    } else {
      access.writeMSR(X64PmuMSR.pmc + UInt32(counter), start & 0xffff_ffff)
    }
    // The counter's own overflow flag and the buffer's (62).
    access.writeMSR(X64PmuMSR.globalOverflowControl, bit | 1 << 62)
    access.writeMSR(X64PmuMSR.pebsEnable, bit)
    access.writeMSR(X64PmuMSR.globalControl, access.readMSR(X64PmuMSR.globalControl) | bit)
    return true
  }

  public mutating func endSampling(_ slot: UInt8) {
    guard slot == profiling.slot else { return }
    profiling.slot = 0xff
    if vendor == .amd {
      // The enable bit first, then the rest (the valid bit with it).
      access.writeMSR(X64PmuMSR.ibsOpControl, profiling.control & ~(1 << 17))
      if profiling.waiting || access.readMSR(X64PmuMSR.ibsOpControl) & (1 << 18) != 0 {
        profiling.lost += 1
      }
      access.writeMSR(X64PmuMSR.ibsOpControl, 0)
      profiling.waiting = false
      return
    }
    let counter = profiling.counter
    let bit: UInt64 = 1 << UInt64(counter)
    access.writeMSR(X64PmuMSR.globalControl, access.readMSR(X64PmuMSR.globalControl) & ~bit)
    access.writeMSR(X64PmuMSR.pebsEnable, 0)
    access.writeMSR(X64PmuMSR.eventSelect + UInt32(counter), 0)
    while nextRecord() != nil { profiling.lost += 1 }
    access.writeMSR(X64PmuMSR.globalOverflowControl, bit | 1 << 62)
    profiling.counter = 0xff
  }

  public mutating func sampled() -> UInt64 {
    guard profiling.slot != 0xff else { return 0 }
    if vendor == .amd {
      // IbsOpVal (18): a sample is in the registers, and sampling stopped.
      guard access.readMSR(X64PmuMSR.ibsOpControl) & (1 << 18) != 0 else { return 0 }
      profiling.waiting = true
      return 1 << UInt64(profiling.slot)
    }
    // The debug store buffer reached its threshold (62).
    guard access.readMSR(X64PmuMSR.globalStatus) & (1 << 62) != 0 else { return 0 }
    // No record is written while those there are read.
    access.writeMSR(X64PmuMSR.pebsEnable, 0)
    access.writeMSR(X64PmuMSR.globalOverflowControl, 1 << 62)
    return 1 << UInt64(profiling.slot)
  }

  public mutating func takeSample(_ slot: UInt8) -> PreciseSample? {
    guard slot == profiling.slot else { return nil }
    if vendor == .amd {
      if profiling.waiting {
        profiling.waiting = false
        if let sample = operationSample() { return sample }
        profiling.lost += 1
      }
      // Clears the valid bit and the count: the next interval starts.
      access.writeMSR(X64PmuMSR.ibsOpControl, profiling.control)
      return nil
    }
    if let sample = nextRecord() { return sample }
    let records = profiling.area + X64DebugStore.records
    store(profiling.area + X64DebugStore.pebsIndex, records)
    profiling.cursor = records
    access.writeMSR(X64PmuMSR.pebsEnable, 1 << UInt64(profiling.counter))
    return nil
  }

  /// The operation IBS tagged, nil when it is not one the session samples.
  func operationSample() -> PreciseSample? {
    let pc = access.readMSR(X64PmuMSR.ibsOpAddress)
    // IbsRipInvalid (38).
    if profiling.addressCheck && access.readMSR(X64PmuMSR.ibsOpData) & (1 << 38) != 0 {
      return nil
    }
    // IBS has no privilege filter: every cycle counts towards the
    // interval, and an operation outside what the session samples is
    // dropped here.
    let kernel = pc >> 63 != 0
    guard kernel ? profiling.kernel : profiling.user else { return nil }
    let data = access.readMSR(X64PmuMSR.ibsOpData3)
    // IbsDcLinAddrValid (17); IbsDcMissLat (47:32), cycles of a load that
    // missed the data cache.
    let address = data & (1 << 17) != 0 ? access.readMSR(X64PmuMSR.ibsDataAddress) : 0
    let load = data & 1 != 0
    return PreciseSample(
      source: .amdIBS, pc: pc, kernel: kernel, address: address,
      latency: load ? (data >> 32) & 0xffff : 0)
  }

  /// The next record PEBS wrote, nil when none is left.
  mutating func nextRecord() -> PreciseSample? {
    var index = load(profiling.area + X64DebugStore.pebsIndex)
    if index > profiling.areaEnd { index = profiling.areaEnd }
    let at = profiling.cursor
    guard at >= profiling.area + X64DebugStore.records, at + 32 <= index else {
      profiling.cursor = index
      return nil
    }
    var pc: UInt64
    var address: UInt64 = 0
    var latency: UInt64 = 0
    if profiling.format < 4 {
      let size = recordBytes(memory: true)
      guard at + size <= index else {
        profiling.cursor = index
        return nil
      }
      profiling.cursor = at + size
      // The eventing instruction, the data linear address, the latency.
      pc = load(at + 0xb0)
      if profiling.memory {
        address = load(at + 0x98)
        latency = load(at + 0xa8)
      }
    } else {
      // Basic group: the record's size (63:48) and the groups it holds,
      // then the eventing instruction; memory info (bit 0) follows.
      let header = load(at)
      let size = header >> 48
      guard size >= 32, at + size <= index else {
        // Not a record: what follows cannot be found either.
        profiling.lost += 1
        profiling.cursor = index
        return nil
      }
      profiling.cursor = at + size
      pc = load(at + 8)
      if profiling.memory && header & 1 != 0 && size >= 64 {
        address = load(at + 32)
        latency = load(at + 48)
      }
    }
    return PreciseSample(
      source: .intelPEBS, pc: pc, kernel: pc >> 63 != 0, address: address, latency: latency)
  }
}
