import TarwinPower

/// The validated join between ACPI idle-state provenance and `_CSD`
/// dependency evidence (ACPI 6.5 §8.4.1.2).
///
/// `_CSD` indexes entries of the original `_CST` package. Those entries are
/// not idle-table indexes: decoding can drop a C-state the processor cannot
/// enter and can insert the synthetic architectural wait before the firmware
/// states. This binding resolves that distinction once at boot and then
/// answers queries over caller-pinned tables without allocating. A dependency
/// whose raw C-state was dropped is preserved as evidence but has no effect
/// on any enterable state.
public struct AcpiIdleDependencyBinding: ~Copyable {
  private let cpus: UnsafeBufferPointer<AcpiIdleDependency>
  private let dependencies: UnsafeBufferPointer<AcpiIdleDependencyEntry>
  private let ranges: UnsafeBufferPointer<CPUIdleRange>
  private let origins: UnsafeBufferPointer<AcpiIdleStateOrigin>

  public var cpuCount: Int { cpus.count }

  /// `cpus` and `dependencies` are the initialized outputs of
  /// `acpiIdleDependencyDomains`; `ranges` and `origins` are the initialized
  /// outputs of `acpiIdleStatesWithOrigins` for the same kernel CPU order.
  /// The buffers must be pinned and immutable for the binding's lifetime.
  public init?(
    cpus: UnsafeBufferPointer<AcpiIdleDependency>,
    dependencies: UnsafeBufferPointer<AcpiIdleDependencyEntry>,
    idleRanges: UnsafeBufferPointer<CPUIdleRange>,
    stateOrigins: UnsafeBufferPointer<AcpiIdleStateOrigin>
  ) {
    guard !cpus.isEmpty, cpus.count == idleRanges.count else { return nil }
    for cpu in 0..<cpus.count {
      let row = cpus[cpu]
      guard row.dependencyStart >= 0, row.dependencyCount >= 0,
        row.dependencyStart <= dependencies.count,
        row.dependencyCount <= dependencies.count - row.dependencyStart
      else { return nil }
      let range = idleRanges[cpu]
      guard range.start >= 0, range.start <= stateOrigins.count,
        range.count <= stateOrigins.count - range.start
      else { return nil }
    }
    self.cpus = cpus
    self.dependencies = dependencies
    ranges = idleRanges
    origins = stateOrigins
  }

  /// How many enterable idle states the CPU's bound slice holds, or zero
  /// for a CPU outside the table.
  public func stateCount(cpu: Int) -> Int {
    guard cpu >= 0, cpu < cpus.count else { return 0 }
    return ranges[cpu].count
  }

  /// The idle-table index, local to `cpu`'s state slice, of the original
  /// zero-based `_CST` entry `cStateIndex`; nil when firmware did not decode
  /// that entry into an enterable state. `_LPI` and the synthetic
  /// architectural wait are never matches.
  public func stateIndex(cpu: Int, cStateIndex: UInt32) -> Int? {
    guard cpu >= 0, cpu < cpus.count else { return nil }
    let range = ranges[cpu]
    for index in 0..<range.count {
      if origins[range.start + index] == .cState(cStateIndex) { return index }
    }
    return nil
  }

  /// Call `body` with every dependency statement firmware attached to the
  /// original `_CST` entry `cStateIndex`, in the CPU's `_CSD` order and with
  /// duplicates preserved. The entry need not have survived idle-state
  /// decoding; this is the exact firmware-evidence view.
  public func forEachDependency(
    cpu: Int, cStateIndex: UInt32, _ body: (AcpiIdleDependencyEntry) -> Void
  ) {
    guard cpu >= 0, cpu < cpus.count else { return }
    let row = cpus[cpu]
    for position in 0..<row.dependencyCount {
      let entry = dependencies[row.dependencyStart + position]
      if entry.cStateIndex == cStateIndex { body(entry) }
    }
  }

  /// Call `body` with every dependency statement applying to the enterable
  /// idle-table state `stateIndex`, in firmware order. Architectural waits,
  /// `_LPI` states, states outside the CPU's table and dropped C-states have
  /// no dependent entry here and therefore enter independently.
  public func forEachDependency(
    cpu: Int, stateIndex: Int, _ body: (AcpiIdleDependencyEntry) -> Void
  ) {
    guard let cStateIndex = rawCStateIndex(cpu: cpu, stateIndex: stateIndex) else { return }
    forEachDependency(cpu: cpu, cStateIndex: cStateIndex, body)
  }

  /// The original `_CST` index of an enterable state, or nil when the state
  /// is outside the CPU's slice or is not `_CST` evidence.
  private func rawCStateIndex(cpu: Int, stateIndex: Int) -> UInt32? {
    guard cpu >= 0, cpu < cpus.count else { return nil }
    let range = ranges[cpu]
    guard stateIndex >= 0, stateIndex < range.count,
      case .cState(let cStateIndex) = origins[range.start + stateIndex]
    else { return nil }
    return cStateIndex
  }

  /// How many dependency statements apply to the enterable idle-table state.
  public func dependencyCount(cpu: Int, stateIndex: Int) -> Int {
    guard let cStateIndex = rawCStateIndex(cpu: cpu, stateIndex: stateIndex) else { return 0 }
    let row = cpus[cpu]
    var count = 0
    for position in 0..<row.dependencyCount {
      if dependencies[row.dependencyStart + position].cStateIndex == cStateIndex { count += 1 }
    }
    return count
  }

  /// The dependency statement at `position` in firmware order among those
  /// applying to the enterable idle-table state.
  public func dependency(cpu: Int, stateIndex: Int, at position: Int) -> AcpiIdleDependencyEntry? {
    guard position >= 0,
      let cStateIndex = rawCStateIndex(cpu: cpu, stateIndex: stateIndex)
    else { return nil }
    let row = cpus[cpu]
    var seen = 0
    for rowPosition in 0..<row.dependencyCount {
      let entry = dependencies[row.dependencyStart + rowPosition]
      guard entry.cStateIndex == cStateIndex else { continue }
      if seen == position { return entry }
      seen += 1
    }
    return nil
  }

  /// Whether the enterable idle-table state has any cross-processor
  /// dependency. False is exact independent-entry evidence, including for
  /// states `_CSD` cannot describe.
  public func isCoordinated(cpu: Int, stateIndex: Int) -> Bool {
    guard let cStateIndex = rawCStateIndex(cpu: cpu, stateIndex: stateIndex) else { return false }
    let row = cpus[cpu]
    for position in 0..<row.dependencyCount {
      if dependencies[row.dependencyStart + position].cStateIndex == cStateIndex { return true }
    }
    return false
  }
}
