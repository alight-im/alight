import TarwinArchHosted
import TarwinMM

public typealias HostedMemoryPressure = HostPressureLevel

public struct HostedPressureProcess: Sendable {
  public let id: UInt64
  public let band: UInt8
  public let footprint: UInt64
  public let limit: UInt64

  public init(id: UInt64, band: UInt8, footprint: UInt64, limit: UInt64) {
    self.id = id
    self.band = band
    self.footprint = footprint
    self.limit = limit
  }
}

public struct HostedJetsamEvent: Equatable, Sendable {
  public enum Reason: Equatable, Sendable { case pressure, footprintLimit }

  public let process: UInt64
  public let footprint: UInt64
  public let reason: Reason
}

public enum HostedJetsamResult: Equatable {
  case noAction
  case terminated(HostedJetsamEvent)
  case noEligibleProcess
}

public struct HostedPressureAddressSpace {
  public let id: UInt64
  public let band: UInt8
  /// Kernel memory charged to the process beyond what its address space
  /// holds (page tables, handles, objects, IPC buffers — §13.13). It is
  /// part of the footprint jetsam limits and the victim order compares,
  /// and of nothing reclamation can release.
  public let additionalFootprint: UInt64
  public let limit: UInt64
  public let space: HostedAddressSpace

  public init(
    id: UInt64, band: UInt8, additionalFootprint: UInt64, limit: UInt64,
    space: HostedAddressSpace
  ) {
    self.id = id
    self.band = band
    self.additionalFootprint = additionalFootprint
    self.limit = limit
    self.space = space
  }

  public init(id: UInt64, band: UInt8, limit: UInt64, space: HostedAddressSpace) {
    self.init(id: id, band: band, additionalFootprint: 0, limit: limit, space: space)
  }

  /// §13.13: the memory the space holds plus the kernel memory charged to
  /// the process.
  public var footprint: UInt64 {
    let sum = space.footprint.addingReportingOverflow(additionalFootprint)
    return sum.overflow ? UInt64.max : sum.partialValue
  }

  public var process: HostedPressureProcess {
    HostedPressureProcess(id: id, band: band, footprint: footprint, limit: limit)
  }
}

struct HostedReclaimCandidate {
  let since: UInt64
  let reclaim: () throws -> Bool
}

public enum HostedJetsam {
  public static func enforceLimit(
    of process: HostedPressureProcess, terminate: (HostedJetsamEvent) throws -> Void
  ) rethrows -> HostedJetsamResult {
    guard process.id != 0,
      exceedsFootprint(process.band, bytes: process.footprint, limit: process.limit)
    else { return .noAction }
    let event = HostedJetsamEvent(
      process: process.id, footprint: process.footprint, reason: .footprintLimit)
    try terminate(event)
    return .terminated(event)
  }

  public static func handle(
    _ level: HostedMemoryPressure, processes: [HostedPressureProcess],
    signal: (UInt64, HostedMemoryPressure) -> Void,
    reclaimed: () throws -> Bool, terminate: (HostedJetsamEvent) throws -> Void
  ) rethrows -> HostedJetsamResult {
    guard level != .normal else { return .noAction }
    let ordered = processes.filter { $0.id != 0 && $0.band < 6 }.sorted {
      $0.band != $1.band ? $0.band < $1.band : $0.id < $1.id
    }
    for process in ordered { signal(process.id, level) }
    let enough = try reclaimed()
    guard level == .critical, !enough else { return .noAction }
    return try terminateVictim(ordered, terminate: terminate)
  }

  public static func handle(
    _ level: HostedMemoryPressure, addressSpaces: [HostedPressureAddressSpace],
    signal: (UInt64, HostedMemoryPressure) -> Void,
    reclaimed: () throws -> Bool, terminate: (HostedJetsamEvent) throws -> Void
  ) throws -> HostedJetsamResult {
    guard level != .normal else { return .noAction }
    let spaces = addressSpaces.filter { $0.id != 0 }
    let eligible = spaces.filter { $0.band < 6 }.sorted {
      $0.band != $1.band ? $0.band < $1.band : $0.id < $1.id
    }
    for space in eligible { signal(space.id, level) }
    if try reclaimed() { return .noAction }
    let candidates = try spaces.flatMap { try $0.space.reclaimCandidates() }
      .sorted { $0.since < $1.since }
    for candidate in candidates {
      if try candidate.reclaim(), try reclaimed() { return .noAction }
    }
    guard level == .critical else { return .noAction }
    return try terminateVictim(eligible.map(\.process), terminate: terminate)
  }

  private static func terminateVictim(
    _ ordered: [HostedPressureProcess], terminate: (HostedJetsamEvent) throws -> Void
  ) rethrows -> HostedJetsamResult {
    let victim = ordered.reduce(noCandidate()) {
      selectVictim($0, next: PressureCandidate(koid: $1.id, band: $1.band, bytes: $1.footprint))
    }
    guard victim.koid != 0 else { return .noEligibleProcess }
    let event = HostedJetsamEvent(process: victim.koid, footprint: victim.bytes, reason: .pressure)
    try terminate(event)
    return .terminated(event)
  }
}
