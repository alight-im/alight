import TarwinFirmware

// Cross-processor membership indexing for `_CSD` dependency evidence
// (ACPI 6.5 §8.4.1.2). The decoder's flat rows preserve exactly what every
// processor declared, but idle coordination needs the inverse relation: for
// one C-state/domain pair, which kernel CPUs are members. This index is built
// once with cold-boot storage and then answers that relation from pinned
// memory without allocating or scanning unrelated CPUs. It still does not
// decide how `softwareAll`, `softwareAny` or `hardwareAll` constrain entry;
// it supplies the exact membership those coordination meanings require.

/// One normalized cross-processor `_CSD` dependency domain.
///
/// `processorCount` is firmware's domain width, including processors the
/// kernel does not run. `kernelCPUStart` and `kernelCPUCount` select the
/// domain's ascending kernel-CPU slice in the index's flat membership table.
/// Kernel CPU numbers are positions in the same `processorUIDs` order whose
/// rows were decoded; they are not ACPI `_UID` values.
public struct AcpiIdleDependencyDomain: Equatable, Sendable {
  public let cStateIndex: UInt32
  public let domain: UInt32
  public let coordination: AcpiPerformanceCoordination
  public let processorCount: UInt32
  public let kernelCPUStart: Int
  public let kernelCPUCount: Int

  public init(
    cStateIndex: UInt32, domain: UInt32,
    coordination: AcpiPerformanceCoordination, processorCount: UInt32,
    kernelCPUStart: Int, kernelCPUCount: Int
  ) {
    self.cStateIndex = cStateIndex
    self.domain = domain
    self.coordination = coordination
    self.processorCount = processorCount
    self.kernelCPUStart = kernelCPUStart
    self.kernelCPUCount = kernelCPUCount
  }
}

/// Why normalized `_CSD` domain membership could not be built.
public enum AcpiIdleDependencyDomainIndexFailure: UInt8, Equatable, Sendable, Error {
  /// CPU slices are outside the flat dependency table, overlap, leave rows
  /// unreferenced or carry a zero firmware processor count.
  case malformedInput = 1
  /// Two processors naming one C-state/domain pair disagree about its
  /// coordination or width, or more distinct kernel CPUs are members than
  /// firmware says the domain holds.
  case inconsistentDomain = 2
  /// The caller-pinned domain or membership output is too small.
  case capacity = 3
}

private struct PendingAcpiIdleDependencyDomain {
  let key: UInt64
  let coordination: AcpiPerformanceCoordination
  let processorCount: UInt32
  var kernelCPUs: [Int]
  var kernelCPUSet: Set<Int>
}

/// Combine a C-state index and domain number in the ordering ACPI gives the
/// pair: the domain number is scoped to the C-state, so the C-state sorts
/// first and reuse of the number under another C-state is another key.
private func acpiIdleDependencyDomainKey(_ cStateIndex: UInt32, _ domain: UInt32) -> UInt64 {
  UInt64(cStateIndex) << 32 | UInt64(domain)
}

/// Return row positions ordered by their unique 64-bit keys. Construction is
/// cold-boot work and uses transient storage; stable byte-wise radix passes
/// avoid depending on a general sorting runtime in the embedded object
// profile while remaining linear in the number of domains.
private func acpiIdleDependencyDomainOrder(keys: [UInt64]) -> [Int] {
  var current = [Int](repeating: 0, count: keys.count)
  for index in 0..<keys.count { current[index] = index }
  guard keys.count > 1 else { return current }

  var scratch = [Int](repeating: 0, count: keys.count)
  var positions = [Int](repeating: 0, count: 256)
  for byte in 0..<8 {
    for digit in 0..<256 { positions[digit] = 0 }
    for row in current {
      let digit = Int((keys[row] >> UInt64(byte * 8)) & 0xff)
      positions[digit] += 1
    }
    var sum = 0
    for digit in 0..<256 {
      let count = positions[digit]
      positions[digit] = sum
      sum += count
    }
    for row in current {
      let digit = Int((keys[row] >> UInt64(byte * 8)) & 0xff)
      scratch[positions[digit]] = row
      positions[digit] += 1
    }
    swap(&current, &scratch)
  }
  return current
}

/// An immutable binary-search index from `(C-state index, domain)` to the
/// kernel CPUs declaring membership in that `_CSD` domain.
///
/// `make` borrows pinned decoder rows and writes normalized rows plus flat
/// ascending memberships into separate pinned output. Every input and output
/// buffer must remain pinned and immutable outside construction for the
/// index's lifetime. Duplicate firmware statements remain in the decoder rows
/// but count one CPU once here; no firmware evidence is needed twice to know
/// membership. Construction may allocate transient cold-boot storage. Every
/// operation of the constructed index is allocation-free.
public struct AcpiIdleDependencyDomainIndex {
  /// The number of normalized domains in the pinned rows.
  public let domainCount: Int
  /// The number of unique kernel-CPU memberships in the flat pinned rows.
  public let membershipCount: Int

  private let domains: UnsafeBufferPointer<AcpiIdleDependencyDomain>
  private let kernelCPUs: UnsafeBufferPointer<Int32>

  private init(
    domains: UnsafeBufferPointer<AcpiIdleDependencyDomain>,
    kernelCPUs: UnsafeBufferPointer<Int32>
  ) {
    self.domains = domains
    self.kernelCPUs = kernelCPUs
    domainCount = domains.count
    membershipCount = kernelCPUs.count
  }

  /// Build the membership index over the initialized outputs of
  /// `acpiIdleDependencyDomains`.
  ///
  /// Every flat dependency row must be referenced exactly once by the CPU
  /// rows. The same complete consistency rules as the decoder are validated
  /// again because this index's binary search and membership slices rely on
  /// them: one key has one coordination kind and width, no width is zero and
  /// distinct kernel members never exceed it. Validation finishes before the
  /// first output element is initialized, so failure cannot publish half an
  /// index.
  public static func make(
    cpus: UnsafeBufferPointer<AcpiIdleDependency>,
    dependencies: UnsafeBufferPointer<AcpiIdleDependencyEntry>,
    domains: UnsafeMutableBufferPointer<AcpiIdleDependencyDomain>,
    kernelCPUs: UnsafeMutableBufferPointer<Int32>
  ) -> Result<Self, AcpiIdleDependencyDomainIndexFailure> {
    guard !cpus.isEmpty, cpus.count <= Int(Int32.max) else { return .failure(.malformedInput) }

    var referenced = [Bool](repeating: false, count: dependencies.count)
    var positions: [UInt64: Int] = [:]
    var pending: [PendingAcpiIdleDependencyDomain] = []
    var uniqueMemberships = 0

    for cpu in 0..<cpus.count {
      let row = cpus[cpu]
      guard row.dependencyStart >= 0, row.dependencyCount >= 0,
        row.dependencyStart <= dependencies.count,
        row.dependencyCount <= dependencies.count - row.dependencyStart
      else { return .failure(.malformedInput) }
      for offset in 0..<row.dependencyCount {
        let position = row.dependencyStart + offset
        guard !referenced[position] else { return .failure(.malformedInput) }
        referenced[position] = true
        let entry = dependencies[position]
        guard entry.processorCount != 0 else { return .failure(.malformedInput) }
        let key = acpiIdleDependencyDomainKey(entry.cStateIndex, entry.domain)
        if let pendingIndex = positions[key] {
          guard pending[pendingIndex].coordination == entry.coordination,
            pending[pendingIndex].processorCount == entry.processorCount
          else { return .failure(.inconsistentDomain) }
          if pending[pendingIndex].kernelCPUSet.insert(cpu).inserted {
            pending[pendingIndex].kernelCPUs.append(cpu)
            uniqueMemberships += 1
          }
        } else {
          positions[key] = pending.count
          pending.append(
            PendingAcpiIdleDependencyDomain(
              key: key, coordination: entry.coordination, processorCount: entry.processorCount,
              kernelCPUs: [cpu], kernelCPUSet: [cpu]))
          uniqueMemberships += 1
        }
      }
    }
    for position in 0..<dependencies.count where !referenced[position] {
      return .failure(.malformedInput)
    }
    for domain in pending {
      guard domain.kernelCPUs.count <= Int(domain.processorCount) else {
        return .failure(.inconsistentDomain)
      }
    }
    guard pending.count <= domains.count, uniqueMemberships <= kernelCPUs.count else {
      return .failure(.capacity)
    }

    var keys: [UInt64] = []
    keys.reserveCapacity(pending.count)
    for domain in pending { keys.append(domain.key) }
    let orderedDomains = acpiIdleDependencyDomainOrder(keys: keys)
    var domainOutput = 0
    var membershipOutput = 0
    for pendingIndex in orderedDomains {
      let domain = pending[pendingIndex]
      let cStateIndex = UInt32(truncatingIfNeeded: domain.key >> 32)
      let domainNumber = UInt32(truncatingIfNeeded: domain.key)
      let start = membershipOutput
      for cpu in domain.kernelCPUs {
        kernelCPUs.initializeElement(at: membershipOutput, to: Int32(cpu))
        membershipOutput += 1
      }
      domains.initializeElement(
        at: domainOutput,
        to: AcpiIdleDependencyDomain(
          cStateIndex: cStateIndex, domain: domainNumber,
          coordination: domain.coordination, processorCount: domain.processorCount,
          kernelCPUStart: start, kernelCPUCount: domain.kernelCPUs.count))
      domainOutput += 1
    }

    return .success(
      Self(
        domains: UnsafeBufferPointer(start: domains.baseAddress, count: pending.count),
        kernelCPUs: UnsafeBufferPointer(start: kernelCPUs.baseAddress, count: uniqueMemberships)))
  }

  private static func key(_ cStateIndex: UInt32, _ domain: UInt32) -> UInt64 {
    acpiIdleDependencyDomainKey(cStateIndex, domain)
  }

  private static func key(of row: AcpiIdleDependencyDomain) -> UInt64 {
    key(row.cStateIndex, row.domain)
  }

  /// The normalized domain row for one exact `(C-state index, domain)` key,
  /// or nil when no kernel CPU declared it. Lookup is binary search over the
  /// normalized rows, never a scan of the machine's CPUs.
  @_semantics("tarwin.context.any")
  public func domain(cStateIndex: UInt32, domain: UInt32) -> AcpiIdleDependencyDomain? {
    let target = Self.key(cStateIndex, domain)
    var lower = 0
    var upper = domainCount
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if Self.key(of: domains[middle]) < target {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    guard lower < domainCount, Self.key(of: domains[lower]) == target else { return nil }
    return domains[lower]
  }

  private func membershipSlice(
    cStateIndex: UInt32, domain: UInt32
  ) -> UnsafeBufferPointer<Int32>? {
    guard let row = self.domain(cStateIndex: cStateIndex, domain: domain) else { return nil }
    return UnsafeBufferPointer(
      start: kernelCPUs.baseAddress?.advanced(by: row.kernelCPUStart),
      count: row.kernelCPUCount)
  }

  /// How many distinct kernel CPUs declared one domain. This can be smaller
  /// than the row's firmware `processorCount`: processors the kernel does
  /// not run still count in firmware's width but cannot be enumerated here.
  @_semantics("tarwin.context.any")
  public func kernelCPUCount(cStateIndex: UInt32, domain: UInt32) -> Int {
    membershipSlice(cStateIndex: cStateIndex, domain: domain)?.count ?? 0
  }

  /// The kernel CPU at `position` in ascending CPU order within one domain.
  @_semantics("tarwin.context.any")
  public func kernelCPU(cStateIndex: UInt32, domain: UInt32, at position: Int) -> Int? {
    guard position >= 0,
      let slice = membershipSlice(cStateIndex: cStateIndex, domain: domain),
      position < slice.count
    else { return nil }
    return Int(slice[position])
  }

  /// Whether one kernel CPU declared membership in one exact domain.
  /// Membership is published in ascending CPU order and the test is binary,
  /// so a large domain does not turn every idle decision into a member scan.
  @_semantics("tarwin.context.any")
  public func containsKernelCPU(_ cpu: Int, cStateIndex: UInt32, domain: UInt32) -> Bool {
    guard cpu >= 0, cpu <= Int(Int32.max),
      let slice = membershipSlice(cStateIndex: cStateIndex, domain: domain)
    else { return false }
    let target = Int32(cpu)
    var lower = 0
    var upper = slice.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if slice[middle] < target {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    return lower < slice.count && slice[lower] == target
  }

  /// Call `body` with the domain's distinct kernel CPUs in ascending kernel
  /// CPU order. Duplicated `_CSD` statements are intentionally collapsed in
  /// this membership view while remaining visible in the decoder evidence.
  @_semantics("tarwin.context.any")
  public func forEachKernelCPU(
    cStateIndex: UInt32, domain: UInt32, _ body: (Int) -> Void
  ) {
    guard let slice = membershipSlice(cStateIndex: cStateIndex, domain: domain) else { return }
    for member in slice { body(Int(member)) }
  }
}
