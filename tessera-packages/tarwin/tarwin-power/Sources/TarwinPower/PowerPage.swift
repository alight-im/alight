import Synchronization

public struct PowerSample: Equatable {
  public let percent: UInt32, state: UInt32, external: UInt32, thermal: ThermalBand, lowPower: Bool
  public let timeToEmpty: UInt64, timeToFull: UInt64, drawMilliwatts: UInt32, cpuThrottle: UInt32,
    gpuThrottle: UInt32, updated: UInt64
  public init?(
    percent: UInt32, state: UInt32, external: UInt32, thermal: ThermalBand, lowPower: Bool,
    timeToEmpty: UInt64, timeToFull: UInt64, drawMilliwatts: UInt32, cpuThrottle: UInt32,
    gpuThrottle: UInt32, updated: UInt64
  ) {
    guard percent <= 100 || percent == .max, state <= 4, external <= 4, cpuThrottle <= 100,
      gpuThrottle <= 100
    else { return nil }
    self.percent = percent
    self.state = state
    self.external = external
    self.thermal = thermal
    self.lowPower = lowPower
    self.timeToEmpty = timeToEmpty
    self.timeToFull = timeToFull
    self.drawMilliwatts = drawMilliwatts
    self.cpuThrottle = cpuThrottle
    self.gpuThrottle = gpuThrottle
    self.updated = updated
  }
}
private func pair(_ lo: UInt32, _ hi: UInt32) -> UInt64 { UInt64(lo) | UInt64(hi) << 32 }

private func powerSample(words: InlineArray<8, UInt64>) -> PowerSample? {
  let a = words[0]
  let b = words[1]
  let mode = words[2]
  let rates = words[5]
  let gpu = words[6]
  let percent = UInt32(truncatingIfNeeded: a)
  let state = UInt32(a >> 32)
  let external = UInt32(truncatingIfNeeded: b)
  let cpuThrottle = UInt32(rates >> 32)
  guard mode <= 1, percent <= 100 || percent == .max, state <= 4, external <= 4,
    cpuThrottle <= 100, gpu <= 100
  else { return nil }
  let band: ThermalBand
  switch b >> 32 {
  case 0: band = .nominal
  case 1: band = .fair
  case 2: band = .serious
  case 3: band = .critical
  default: return nil
  }
  return PowerSample(
    percent: percent, state: state,
    external: external, thermal: band, lowPower: mode == 1,
    timeToEmpty: words[3], timeToFull: words[4],
    drawMilliwatts: UInt32(truncatingIfNeeded: rates),
    cpuThrottle: cpuThrottle, gpuThrottle: UInt32(gpu), updated: words[7])
}

/// One serialized writer for a fresh, pinned, coherent 4096-byte ABI page.
/// Initialize before giving clients read-only (never writable) mappings.
/// All words are atomic; a slow reader cannot hold up the producer.
public struct PowerPageWriter: ~Copyable {
  private let words: UnsafeMutablePointer<Atomic<UInt64>>
  public init?(initializing memory: UnsafeMutableRawBufferPointer) {
    guard memory.count == 4096, let base = memory.baseAddress, UInt(bitPattern: base) & 4095 == 0,
      MemoryLayout<Atomic<UInt64>>.stride == 8
    else { return nil }
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    words = base.bindMemory(to: Atomic<UInt64>.self, capacity: 9)
    for i in 0..<9 { words.advanced(by: i).initialize(to: Atomic(0)) }
  }
  public mutating func publish(_ s: PowerSample, notify: () -> Void) -> Bool {
    let seq = words[8].load(ordering: .sequentiallyConsistent)
    guard seq & 1 == 0, seq <= UInt64.max - 2,
      s.updated >= words[7].load(ordering: .sequentiallyConsistent)
    else { return false }
    let level: UInt32
    switch s.thermal {
    case .nominal: level = 0
    case .fair: level = 1
    case .serious: level = 2
    case .critical: level = 3
    }
    words[8].store(seq + 1, ordering: .sequentiallyConsistent)
    words[0].store(pair(s.percent, s.state), ordering: .sequentiallyConsistent)
    words[1].store(pair(s.external, level), ordering: .sequentiallyConsistent)
    words[2].store(s.lowPower ? 1 : 0, ordering: .sequentiallyConsistent)
    words[3].store(s.timeToEmpty, ordering: .sequentiallyConsistent)
    words[4].store(s.timeToFull, ordering: .sequentiallyConsistent)
    words[5].store(pair(s.drawMilliwatts, s.cpuThrottle), ordering: .sequentiallyConsistent)
    words[6].store(UInt64(s.gpuThrottle), ordering: .sequentiallyConsistent)
    words[7].store(s.updated, ordering: .sequentiallyConsistent)
    words[8].store(seq + 2, ordering: .sequentiallyConsistent)
    notify()
    return true
  }

  /// The last published sample as this serialized writer holds it. A page
  /// whose sequence has never published, or whose contents do not validate,
  /// has no baseline to revise.
  private func current() -> PowerSample? {
    for _ in 0..<8 {
      let seq = words[8].load(ordering: .sequentiallyConsistent)
      guard seq != 0, seq & 1 == 0 else { continue }
      var record = InlineArray<8, UInt64>(repeating: 0)
      for index in 0..<8 { record[index] = words[index].load(ordering: .sequentiallyConsistent) }
      guard words[8].load(ordering: .sequentiallyConsistent) == seq else { continue }
      return powerSample(words: record)
    }
    return nil
  }

  /// Publish the kernel thermal policy's contribution while preserving the
  /// power supply, low-power mode, rate, GPU and time fields already on the
  /// page. The thermal policy and the power service are different producers
  /// of one process-visible record; revising the record through the one
  /// serialized writer is what keeps either producer from erasing the other's
  /// facts. False, changing nothing and not notifying, before a valid baseline
  /// publication, when `cpuThrottle` is outside 0...100, or when `updated`
  /// regresses the page's clock.
  @discardableResult
  public mutating func publishThermalState(
    _ thermal: ThermalBand, cpuThrottle: UInt32, updated: UInt64, notify: () -> Void
  ) -> Bool {
    guard cpuThrottle <= 100, let current = current() else { return false }
    guard
      let revised = PowerSample(
        percent: current.percent, state: current.state, external: current.external,
        thermal: thermal, lowPower: current.lowPower,
        timeToEmpty: current.timeToEmpty, timeToFull: current.timeToFull,
        drawMilliwatts: current.drawMilliwatts, cpuThrottle: cpuThrottle,
        gpuThrottle: current.gpuThrottle, updated: updated)
    else { return false }
    return publish(revised, notify: notify)
  }

  /// Publish the power service's contribution — the battery or supply
  /// percentage, power state, external supply, low-power mode, time and
  /// rate fields and the GPU throttle — while preserving the kernel's
  /// thermal band and CPU throttle already on the page. The service and
  /// the thermal policy are different producers of one process-visible
  /// record; revising the record through the one serialized writer is what
  /// keeps either producer from erasing the other's facts. Before the first
  /// valid publication there is nothing to preserve: the baseline's thermal
  /// band is `thermal` (the state in force the kernel answers with, never a
  /// fact the service invents) and its CPU throttle zero, which the thermal
  /// policy's first revision replaces. False, changing nothing and not
  /// notifying, when a field is outside the ABI's range (a percentage above
  /// 100 that is not the unknown value, a state or external supply above 4,
  /// a GPU throttle above 100) or `updated` regresses the page's clock.
  @discardableResult
  public mutating func publishServiceState(
    percent: UInt32, state: UInt32, external: UInt32, lowPower: Bool,
    timeToEmpty: UInt64, timeToFull: UInt64, drawMilliwatts: UInt32, gpuThrottle: UInt32,
    thermal: ThermalBand, updated: UInt64, notify: () -> Void
  ) -> Bool {
    guard percent <= 100 || percent == .max, state <= 4, external <= 4, gpuThrottle <= 100
    else { return false }
    let existing = current()
    let band = existing?.thermal ?? thermal
    let cpuThrottle = existing?.cpuThrottle ?? 0
    guard
      let revised = PowerSample(
        percent: percent, state: state, external: external, thermal: band,
        lowPower: lowPower, timeToEmpty: timeToEmpty, timeToFull: timeToFull,
        drawMilliwatts: drawMilliwatts, cpuThrottle: cpuThrottle, gpuThrottle: gpuThrottle,
        updated: updated)
    else { return false }
    return publish(revised, notify: notify)
  }
}
/// One consistent read of the nine page words (the record's eight and the
/// sequence) under the sequence word. Matches the ABI reader's eight retries
/// rather than spinning forever if a refresh is interrupted.
func readPowerPageWords(
  _ page: UnsafeRawBufferPointer, _ body: (InlineArray<8, UInt64>) -> Void
) -> Bool {
  guard page.count == 4096, let base = page.baseAddress, UInt(bitPattern: base) & 4095 == 0,
    MemoryLayout<Atomic<UInt64>>.stride == 8
  else { return false }
  let w = base.assumingMemoryBound(to: Atomic<UInt64>.self)
  for _ in 0..<8 {
    let seq = w[8].load(ordering: .sequentiallyConsistent)
    guard seq != 0, seq & 1 == 0 else { continue }
    var words = InlineArray<8, UInt64>(repeating: 0)
    for i in 0..<8 { words[i] = w[i].load(ordering: .sequentiallyConsistent) }
    guard w[8].load(ordering: .sequentiallyConsistent) == seq else { continue }
    body(words)
    return true
  }
  return false
}

/// The owner pins the mapping throughout this read.
public func readPowerPage(_ page: UnsafeRawBufferPointer) -> PowerSample? {
  var sample: PowerSample?
  _ = readPowerPageWords(page) { words in
    sample = powerSample(words: words)
  }
  return sample
}
