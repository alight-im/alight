import TarwinFirmware
import TarwinPower

/// The processor whose idle states an ACPI namespace describes: what a
/// Functional Fixed Hardware register means is its architecture's.
public enum AcpiIdleProcessor: Equatable, Sendable {
  /// Arm: the register's address is a PSCI `CPU_SUSPEND` power state, and
  /// `0xFFFFFFFF` is the architectural wait (Arm FFH specification).
  case arm
  /// RISC-V: the address is an SBI `hart_suspend` type under type code 1 in
  /// its top four bits (RISC-V FFH specification).
  case riscv
  /// x64: an Intel native C-state register is a MONITOR/MWAIT hint, and a
  /// system I/O register a port to read. `monitorWaitSubstates` is
  /// CPUID.05H:EDX when the processor has MWAIT with its extensions and
  /// interrupts as break events, nil when it does not.
  case x64(monitorWaitSubstates: UInt32?)
}

/// What the board knows that the namespace does not say.
public struct AcpiIdlePlatform: Equatable, Sendable {
  public let processor: AcpiIdleProcessor
  /// The processor's own timer keeps running in every idle state.
  public let timerAlwaysRuns: Bool
  /// `_CST` states no residency: it is the latency times this factor.
  public let cStateResidencyFactor: UInt32

  public init?(processor: AcpiIdleProcessor, timerAlwaysRuns: Bool, cStateResidencyFactor: UInt32)
  {
    guard cStateResidencyFactor != 0 else { return nil }
    self.processor = processor
    self.timerAlwaysRuns = timerAlwaysRuns
    self.cStateResidencyFactor = cStateResidencyFactor
  }
}

/// Why an ACPI namespace gave no idle-state tables.
public enum AcpiIdleFailure: UInt8, Equatable, Sendable, Error {
  /// A CPU the kernel runs has no processor object with its `_UID`, or two
  /// objects have it.
  case processors = 1
  /// The firmware's `_LPI` or `_CST` could not be evaluated.
  case evaluation = 2
  /// `_LPI` or `_CST` is not the package the specification defines.
  case malformedState = 3
  /// The caller's storage is too small for the states or CPUs.
  case capacity = 4
  /// A CPU's states do not form a table `CPUIdleStateSet` accepts.
  case invalidTable = 5
}

/// How much of the caller's storage `acpiIdleStates` filled.
public struct AcpiIdleTables: Equatable, Sendable {
  /// Initialized leading elements of `states`.
  public let stateCount: Int
  /// Initialized leading elements of `ranges`: one per kernel CPU.
  public let cpuCount: Int
}

/// One entry of an `_LPI` package.
private struct LowPowerIdleEntry {
  enum Method {
    case register(AcpiRegister)
    case integer(UInt64)
  }
  let minResidency: UInt32
  let wakeLatency: UInt32
  let enabled: Bool
  let contextLost: UInt32
  /// The deepest state, by one-based position, of the enclosing container
  /// that this state may be entered together with; zero for none.
  let enabledParentState: UInt32
  let method: Method
}

/// A processor's state together with the container states entered with it.
private struct CompositeIdleState {
  var register: AcpiRegister
  var address: UInt64
  var minResidency: UInt32
  var wakeLatency: UInt32
  var contextLost: UInt32
  var enabledParentState: UInt32
}

private let processorDevice = acpiName("ACPI0007")
private let processorContainer = acpiName("ACPI0010")

/// Read every CPU's idle states from an ACPI namespace (Tarwin §26.1,
/// §12.7): each processor's `_LPI`, flattened with the `_LPI` of its
/// processor containers as platform-coordinated states, or its `_CST` when
/// it has no `_LPI`. A processor with neither has the architectural wait
/// alone, and a table whose first state stops the timer or loses context has
/// the wait put before it.
///
/// `processorUIDs` is the kernel's CPU order: each CPU's ACPI processor UID
/// from the MADT. A processor is a `Processor` object or an `ACPI0007`
/// device whose `_UID` is that integer. On success the first `cpuCount`
/// elements of `ranges` and `stateCount` of `states` are initialized and make
/// a valid `CPUIdleStateSet`; CPUs with the same states share one slice. A
/// disabled `_LPI` state, and a state whose register this processor has no
/// way to enter, is no state.
///
/// The interpreter allocates, and so does this; it runs once at boot. The
/// namespace is walked once and each processor's and container's object
/// evaluated once.
public func acpiIdleStates<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, platform: AcpiIdlePlatform, processorUIDs: [UInt64],
  states: UnsafeMutableBufferPointer<CPUIdleState>,
  ranges: UnsafeMutableBufferPointer<CPUIdleRange>
) -> Result<AcpiIdleTables, AcpiIdleFailure> {
  guard !processorUIDs.isEmpty, ranges.count >= processorUIDs.count else {
    return .failure(.capacity)
  }
  var cpuOfUID: [UInt64: Int] = [:]
  cpuOfUID.reserveCapacity(processorUIDs.count)
  for (cpu, uid) in processorUIDs.enumerated() {
    guard cpuOfUID.updateValue(cpu, forKey: uid) == nil else { return .failure(.processors) }
  }

  // The namespace node of each kernel CPU.
  var nodes = [AcpiNodeID?](repeating: nil, count: processorUIDs.count)
  let candidates = acpi.namespaceObjects { $0 == .processor || $0 == .device }
  for candidate in candidates {
    guard case .value(.integer(let uid)) = acpi.ownValue(candidate, acpiName("_UID")),
      let cpu = cpuOfUID[uid]
    else { continue }
    if acpi.kind(of: candidate) == .device {
      guard acpi.hardwareIdentifier(of: candidate, is: processorDevice) else { continue }
    }
    guard nodes[cpu] == nil else { return .failure(.processors) }
    nodes[cpu] = candidate
  }

  var containers: [AcpiNodeID: [LowPowerIdleEntry]?] = [:]
  var table: [CPUIdleState] = []
  // Where each distinct table already written starts, for CPUs to share,
  // under a digest of its latencies.
  var distinct: [UInt64: [CPUIdleRange]] = [:]
  var stateCount = 0
  for cpu in 0..<processorUIDs.count {
    guard let node = nodes[cpu] else { return .failure(.processors) }
    table.removeAll(keepingCapacity: true)
    if let failure = readProcessor(
      &acpi, node, platform: platform, containers: &containers, into: &table)
    {
      return .failure(failure)
    }
    // Every CPU has the architectural wait, whatever the firmware lists: it
    // goes first when the firmware's own first state takes something away.
    if table.first.map({ $0.localTimerStops || $0.losesContext }) ?? true {
      table.insert(.architectural, at: 0)
    }

    // Tables with the same latencies are the few candidates compared.
    var key: UInt64 = UInt64(table.count)
    for state in table {
      key = (key ^ state.wakeLatency) &* 0x0000_0100_0000_01b3
      key = (key ^ state.minResidency) &* 0x0000_0100_0000_01b3
    }
    var shared: CPUIdleRange?
    for range in distinct[key] ?? [] where range.count == table.count {
      var same = true
      for index in 0..<table.count where states[range.start + index] != table[index] {
        same = false
        break
      }
      if same {
        shared = range
        break
      }
    }
    if let shared {
      ranges.initializeElement(at: cpu, to: shared)
      continue
    }
    guard table.count <= states.count - stateCount,
      let range = CPUIdleRange(start: stateCount, count: table.count)
    else { return .failure(.capacity) }
    for index in 0..<table.count {
      states.initializeElement(at: stateCount + index, to: table[index])
    }
    stateCount += table.count
    distinct[key, default: []].append(range)
    ranges.initializeElement(at: cpu, to: range)
  }

  guard
    CPUIdleStateSet(
      states: UnsafeBufferPointer(rebasing: states[0..<stateCount]),
      ranges: UnsafeBufferPointer(rebasing: ranges[0..<processorUIDs.count])) != nil
  else { return .failure(.invalidTable) }
  return .success(AcpiIdleTables(stateCount: stateCount, cpuCount: processorUIDs.count))
}

/// One processor's states, in the firmware's order, appended to `table`.
private func readProcessor<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ node: AcpiNodeID, platform: AcpiIdlePlatform,
  containers: inout [AcpiNodeID: [LowPowerIdleEntry]?], into table: inout [CPUIdleState]
) -> AcpiIdleFailure? {
  switch acpi.ownValue(node, acpiName("_LPI")) {
  case .failed: return .evaluation
  case .value(let value):
    guard let entries = lowPowerIdleEntries(&acpi, value) else { return .malformedState }
    return flatten(&acpi, node, entries, platform: platform, containers: &containers, into: &table)
  case .absent: break
  }
  switch acpi.ownValue(node, acpiName("_CST")) {
  case .failed: return .evaluation
  case .value(let value): return readCStates(&acpi, value, platform: platform, into: &table)
  case .absent: return nil
  }
}

// MARK: _LPI

/// The entries of an `_LPI` package (ACPI 6.5 §8.4.3.3): revision, level
/// identifier, count, then one package per state. Nil when it is not that.
private func lowPowerIdleEntries<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> [LowPowerIdleEntry]? {
  guard case .package(let package) = value, package.elements.count >= 3,
    let revision = acpi.plain(package.elements[0]), case .integer(0) = revision,
    let levelID = acpi.plain(package.elements[1]), case .integer = levelID,
    let counted = acpi.plain(package.elements[2]), case .integer(let count) = counted,
    count == UInt64(package.elements.count - 3)
  else { return nil }
  var entries: [LowPowerIdleEntry] = []
  entries.reserveCapacity(Int(count))
  for index in 3..<package.elements.count {
    guard let element = acpi.plain(package.elements[index]), case .package(let state) = element,
      state.elements.count >= 7
    else { return nil }
    var fields: [AcpiValue] = []
    for field in 0..<7 {
      guard let plain = acpi.plain(state.elements[field]) else { return nil }
      fields.append(plain)
    }
    guard let minResidency = acpiUInt32(fields[0]), let wakeLatency = acpiUInt32(fields[1]),
      let flags = acpiUInt32(fields[2]), let contextLost = acpiUInt32(fields[3]),
      case .integer = fields[4], let enabledParentState = acpiUInt32(fields[5])
    else { return nil }
    let method: LowPowerIdleEntry.Method
    switch fields[6] {
    case .integer(let integer): method = .integer(integer)
    case .buffer(let buffer):
      guard let register = AcpiRegister(buffer.bytes) else { return nil }
      method = .register(register)
    default: return nil
    }
    entries.append(
      LowPowerIdleEntry(
        minResidency: minResidency, wakeLatency: wakeLatency, enabled: flags & 1 == 1,
        contextLost: contextLost, enabledParentState: enabledParentState, method: method))
  }
  return entries
}

/// A processor's `_LPI` states, then for each enclosing processor container
/// with an `_LPI` the states made by entering one of its states together
/// with one already made (ACPI 6.5 §8.4.3.3.2, platform-coordinated).
private func flatten<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ processor: AcpiNodeID, _ entries: [LowPowerIdleEntry],
  platform: AcpiIdlePlatform, containers: inout [AcpiNodeID: [LowPowerIdleEntry]?],
  into table: inout [CPUIdleState]
) -> AcpiIdleFailure? {
  var level: [CompositeIdleState] = []
  for entry in entries where entry.enabled {
    // A processor's own state is entered through a register; an integer
    // only adds to one and belongs to a container.
    guard case .register(let register) = entry.method else { return .malformedState }
    level.append(
      CompositeIdleState(
        register: register, address: register.address, minResidency: entry.minResidency,
        wakeLatency: entry.wakeLatency, contextLost: entry.contextLost,
        enabledParentState: entry.enabledParentState))
  }
  append(level, platform: platform, to: &table)

  var node = processor
  while let container = acpi.parent(of: node), acpi.kind(of: container) == .device {
    let outer: [LowPowerIdleEntry]
    if let known = containers[container] {
      guard let known else { break }
      outer = known
    } else {
      guard acpi.hardwareIdentifier(of: container, is: processorContainer) else {
        containers[container] = .some(nil)
        break
      }
      switch acpi.ownValue(container, acpiName("_LPI")) {
      case .failed: return .evaluation
      case .absent:
        containers[container] = .some(nil)
      case .value(let value):
        guard let read = lowPowerIdleEntries(&acpi, value) else { return .malformedState }
        containers[container] = read
      }
      guard let stored = containers[container], let read = stored else { break }
      outer = read
    }

    var next: [CompositeIdleState] = []
    for (position, entry) in outer.enumerated() where entry.enabled {
      for inner in level where UInt64(position) + 1 <= UInt64(inner.enabledParentState) {
        var made = inner
        switch entry.method {
        case .integer(let integer):
          // Zero is a state the platform enters by itself; nothing to ask for.
          guard integer != 0 else { continue }
          let (address, overflow) = inner.address.addingReportingOverflow(integer)
          guard !overflow else { return .malformedState }
          made.address = address
        case .register(let register):
          made.register = register
          made.address = register.address
        }
        let (latency, overflow) = inner.wakeLatency.addingReportingOverflow(entry.wakeLatency)
        guard !overflow else { return .malformedState }
        made.wakeLatency = latency
        made.minResidency = max(inner.minResidency, entry.minResidency)
        made.contextLost = inner.contextLost | entry.contextLost
        made.enabledParentState = entry.enabledParentState
        next.append(made)
      }
    }
    append(next, platform: platform, to: &table)
    level = next
    node = container
  }
  return nil
}

private func append(
  _ level: [CompositeIdleState], platform: AcpiIdlePlatform, to table: inout [CPUIdleState]
) {
  for composite in level {
    guard
      let entry = idleEntry(
        composite.register, address: composite.address, processor: platform.processor)
    else { continue }
    let timerStops: Bool
    switch entry {
    case .architectural: timerStops = false
    case .firmwareCall: timerStops = composite.contextLost != 0 && !platform.timerAlwaysRuns
    case .monitorWait(let hint):
      // MWAIT C1 keeps the processor's timer; a deeper C-state may not.
      timerStops = hint >> 4 & 0xf != 0 && !platform.timerAlwaysRuns
    case .portRead: timerStops = !platform.timerAlwaysRuns
    }
    guard
      let state = CPUIdleState(
        lowPowerIdle: entry, minResidencyUS: composite.minResidency,
        worstCaseWakeLatencyUS: composite.wakeLatency, flags: 1,
        contextLostFlags: composite.contextLost, localTimerStops: timerStops)
    else { continue }
    table.append(state)
  }
}

/// How this processor enters the state a register names; nil when it has no
/// way to.
private func idleEntry(_ register: AcpiRegister, address: UInt64, processor: AcpiIdleProcessor)
  -> IdleEntry?
{
  switch processor {
  case .arm:
    guard register.space == AcpiRegister.functionalFixedHardware else { return nil }
    if address == 0xffff_ffff { return .architectural }
    guard address >> 32 == 0 else { return nil }
    return .firmwareCall(UInt32(address))
  case .riscv:
    guard register.space == AcpiRegister.functionalFixedHardware, address >> 60 == 1,
      address >> 32 & 0x0fff_ffff == 0
    else { return nil }
    return .firmwareCall(UInt32(truncatingIfNeeded: address))
  case .x64(let substates):
    if register.space == AcpiRegister.systemIO {
      guard address != 0, address <= UInt64(UInt16.max) else { return nil }
      return .portRead(UInt16(address))
    }
    // Vendor 1 is Intel, class 1 its native C-state: an MWAIT hint.
    guard register.space == AcpiRegister.functionalFixedHardware, register.bitWidth == 1,
      register.bitOffset == 1, let substates, address >> 32 == 0
    else { return nil }
    let hint = UInt32(address)
    // The processor has the C-state when it reports sub-states for it.
    let cState = hint >> 4 & 0xf
    guard cState < 7, substates >> ((cState + 1) * 4) & 0xf != 0 else { return nil }
    return .monitorWait(hint)
  }
}

// MARK: _CST

/// The states of a `_CST` package (ACPI 6.5 §8.4.1.1): a count, then one
/// package of register, type, latency and power per C-state.
private func readCStates<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue, platform: AcpiIdlePlatform,
  into table: inout [CPUIdleState]
) -> AcpiIdleFailure? {
  guard case .package(let package) = value, package.elements.count >= 2,
    let counted = acpi.plain(package.elements[0]), case .integer(let count) = counted,
    count == UInt64(package.elements.count - 1)
  else { return .malformedState }
  for index in 1..<package.elements.count {
    guard let element = acpi.plain(package.elements[index]), case .package(let state) = element,
      state.elements.count == 4,
      let registerValue = acpi.plain(state.elements[0]), case .buffer(let buffer) = registerValue,
      let register = AcpiRegister(buffer.bytes),
      let typeValue = acpi.plain(state.elements[1]), let type = acpiUInt32(typeValue),
      type >= 1, type <= 3,
      let latencyValue = acpi.plain(state.elements[2]), let latency = acpiUInt32(latencyValue),
      let power = acpi.plain(state.elements[3]), case .integer = power
    else { return .malformedState }
    var entry = idleEntry(register, address: register.address, processor: platform.processor)
    // C1 through a fixed-hardware register the processor cannot use is the
    // halt instruction (ACPI 6.5 §8.4.1.1).
    if entry == nil, type == 1, register.space == AcpiRegister.functionalFixedHardware {
      entry = .architectural
    }
    guard let entry,
      let made = CPUIdleState(
        cState: entry, type: UInt8(type), latencyUS: latency,
        residencyFactor: platform.cStateResidencyFactor, timerAlwaysRuns: platform.timerAlwaysRuns)
    else { continue }
    table.append(made)
  }
  return nil
}
