// Driver sandbox authority and job-limit decisions (DeviceKit.md section
// 18.1). Pure decision logic: the manager shell, Launcher and kernel object
// tables own handles and enforcement; this type decides the exact inventory
// a driver process may reach and when its job must be restarted.

/// A hardware slot grant exactly as the kernel leases it. The epoch is part
/// of the authority: a replacement driver never inherits the old instance's
/// slot access after transparent restart.
public struct DriverSlotGrant: Equatable, Hashable, Sendable {
  public let node: UInt64
  public let group: UInt64
  public let epoch: UInt64

  public init(node: UInt64, group: UInt64, epoch: UInt64) {
    self.node = node
    self.group = group
    self.epoch = epoch
  }

  public var valid: Bool { node != 0 && group != 0 && epoch != 0 }
}

/// A family endpoint grant. Driver-consumed endpoints are part of the launch
/// inventory; endpoints the driver offers are not ambient authority and are
/// published through `DriverContext.register` instead. The grant's `node` is
/// the consumer node whose binding is allowed to use the endpoint, not the
/// provider endpoint's target node. Section 8.6 keeps endpoint authority per
/// bound node even when one shared driver process serves several nodes, which
/// is also what makes `revokingNode` exact.
public struct DriverFamilyEndpointGrant: Equatable, Hashable, Sendable {
  public let node: UInt64
  public let family: String

  public init(node: UInt64, family: String) {
    self.node = node
    self.family = family
  }

  public var valid: Bool { node != 0 && !family.isEmpty }
}

/// Runtime access whose authority the sandbox can decide. Package resources
/// are exact archive-member paths. A bare file-system path is not a package
/// resource even when its text happens to resemble one.
public enum DriverSandboxAccess: Equatable, Sendable {
  case slot(DriverSlotGrant)
  case familyEndpoint(DriverFamilyEndpointGrant)
  case restartState
  case packageResource(String)
  case fileSystem(String)
  case networkEndpoint
  case presence
  case process(UInt64)
}

public enum DriverSandboxDenial: Equatable, Sendable {
  case slotNotGranted
  case familyEndpointNotGranted
  case packageResourceNotGranted
  case fileSystemOutsidePackage
  case networkEndpoint
  case presence
  case otherProcess
}

public enum DriverSandboxVerdict: Equatable, Sendable {
  case permit
  case deny(DriverSandboxDenial)
}

public enum DriverSandboxRejection: Equatable, Sendable {
  case zeroProcessIdentity
  case missingRestartState
  case duplicateRestartState
  case restartStateTooLarge
  case zeroMemoryLimit
  case zeroThreadLimit
  case synchronousMemoryTaggingRequired
  case invalidSlotGrant
  case duplicateSlotGrant
  case invalidFamilyEndpointGrant
  case duplicateFamilyEndpointGrant
  case emptyPackageResourcePath
  case packageResourcePathTooLong
  case duplicatePackageResourcePath
}

/// The exact authority inventory of one driver process. There is no wildcard
/// resource and no representation for network, presence or broad file-system
/// authority, so a launch plan cannot accidentally carry them.
public struct DriverSandbox: Equatable, Sendable {
  /// Package-member paths are opaque byte strings at this boundary. The cap
  /// keeps validation cost independent of hostile package metadata (DV-032).
  public static let packageResourcePathLimit = 1024

  /// Section 8.5.2 caps the manager-held restart-state Memory object at
  /// 1 MiB. A launch inventory carrying a larger region is invalid even if
  /// the kernel object itself already exists: creation or transfer of that
  /// object was outside the driver contract and must not be laundered by the
  /// sandbox check.
  public static let restartStateMaximumBytes: UInt64 = 1024 * 1024

  /// Bounded UTF-8 length check: stop at the first byte past the cap rather
  /// than scanning attacker-controlled text merely to reject it.
  private static func pathExceedsLimit(_ path: String) -> Bool {
    var count = 0
    for _ in path.utf8 {
      count += 1
      if count > packageResourcePathLimit { return true }
    }
    return false
  }

  public let process: UInt64
  public let slots: Set<DriverSlotGrant>
  public let familyEndpoints: Set<DriverFamilyEndpointGrant>
  public let packageResources: Set<String>
  public let hasRestartState: Bool
  public let restartStateBytes: UInt64
  public let memoryLimitBytes: UInt64
  public let threadLimit: UInt32

  public static func validate(
    process: UInt64,
    slots: [DriverSlotGrant],
    familyEndpoints: [DriverFamilyEndpointGrant],
    restartStateCount: Int,
    restartStateBytes: UInt64,
    packageResources: [String],
    memoryLimitBytes: UInt64,
    threadLimit: UInt32,
    cpuHasMTE: Bool,
    synchronousMTEEnabled: Bool
  ) -> [DriverSandboxRejection] {
    var rejections: [DriverSandboxRejection] = []
    if process == 0 { rejections.append(.zeroProcessIdentity) }
    if restartStateCount < 1 { rejections.append(.missingRestartState) }
    if restartStateCount > 1 { rejections.append(.duplicateRestartState) }
    if restartStateCount == 1 && restartStateBytes > restartStateMaximumBytes {
      rejections.append(.restartStateTooLarge)
    }
    if memoryLimitBytes == 0 { rejections.append(.zeroMemoryLimit) }
    if threadLimit == 0 { rejections.append(.zeroThreadLimit) }
    if cpuHasMTE && !synchronousMTEEnabled {
      rejections.append(.synchronousMemoryTaggingRequired)
    }

    var slotSet = Set<DriverSlotGrant>()
    for slot in slots {
      if !slot.valid { rejections.append(.invalidSlotGrant) }
      if !slotSet.insert(slot).inserted { rejections.append(.duplicateSlotGrant) }
    }
    var endpointSet = Set<DriverFamilyEndpointGrant>()
    for endpoint in familyEndpoints {
      if !endpoint.valid { rejections.append(.invalidFamilyEndpointGrant) }
      if !endpointSet.insert(endpoint).inserted {
        rejections.append(.duplicateFamilyEndpointGrant)
      }
    }
    var resourceSet = Set<String>()
    for path in packageResources {
      if path.isEmpty { rejections.append(.emptyPackageResourcePath) }
      let tooLong = pathExceedsLimit(path)
      if tooLong { rejections.append(.packageResourcePathTooLong) }
      // Do not hash or store an overlong hostile path merely to report its
      // duplication; length rejection alone decides that entry.
      if !tooLong, !resourceSet.insert(path).inserted {
        rejections.append(.duplicatePackageResourcePath)
      }
    }
    return rejections
  }

  /// Construct a validated inventory. Every slot and family endpoint is an
  /// exact grant; replacement epochs are different values rather than a
  /// mutation of existing authority.
  public init?(
    process: UInt64,
    slots: [DriverSlotGrant],
    familyEndpoints: [DriverFamilyEndpointGrant],
    restartStateCount: Int,
    restartStateBytes: UInt64,
    packageResources: [String],
    memoryLimitBytes: UInt64,
    threadLimit: UInt32,
    cpuHasMTE: Bool,
    synchronousMTEEnabled: Bool
  ) {
    guard Self.validate(
      process: process, slots: slots, familyEndpoints: familyEndpoints,
      restartStateCount: restartStateCount, restartStateBytes: restartStateBytes,
      packageResources: packageResources,
      memoryLimitBytes: memoryLimitBytes, threadLimit: threadLimit,
      cpuHasMTE: cpuHasMTE, synchronousMTEEnabled: synchronousMTEEnabled
    ).isEmpty else { return nil }
    self.process = process
    self.slots = Set(slots)
    self.familyEndpoints = Set(familyEndpoints)
    self.packageResources = Set(packageResources)
    self.hasRestartState = true
    self.restartStateBytes = restartStateBytes
    self.memoryLimitBytes = memoryLimitBytes
    self.threadLimit = threadLimit
  }

  /// Decide one runtime access. Exact package resources are permitted;
  /// every other file-system path is outside the package boundary. Access to
  /// the process's own identity is process-local work (thread creation and
  /// accounting); access to any other process is denied by section 18.1.
  public func evaluate(_ access: DriverSandboxAccess) -> DriverSandboxVerdict {
    switch access {
    case .slot(let slot):
      return slots.contains(slot) ? .permit : .deny(.slotNotGranted)
    case .familyEndpoint(let endpoint):
      return familyEndpoints.contains(endpoint) ? .permit : .deny(.familyEndpointNotGranted)
    case .restartState:
      // A valid sandbox invariantly includes exactly one restart-state region.
      return .permit
    case .packageResource(let path):
      guard !Self.pathExceedsLimit(path) else { return .deny(.packageResourceNotGranted) }
      return packageResources.contains(path) ? .permit : .deny(.packageResourceNotGranted)
    case .fileSystem:
      return .deny(.fileSystemOutsidePackage)
    case .networkEndpoint:
      return .deny(.networkEndpoint)
    case .presence:
      return .deny(.presence)
    case .process(let process):
      return process == self.process ? .permit : .deny(.otherProcess)
    }
  }

  /// Return the inventory a shared-model process has after binding one more
  /// node. Adding a different epoch for a node already present is refused:
  /// replacement is a new driver instance, not mutation of the old one's
  /// authority. The caller performs the kernel handle grant only after this
  /// validation succeeds.
  public func granting(
    slot: DriverSlotGrant?, familyEndpoints newEndpoints: [DriverFamilyEndpointGrant]
  ) -> DriverSandbox? {
    var nextSlots = slots
    if let slot {
      guard slot.valid, !nextSlots.contains(slot),
        !nextSlots.contains(where: { $0.node == slot.node })
      else { return nil }
      nextSlots.insert(slot)
    }
    var nextEndpoints = familyEndpoints
    for endpoint in newEndpoints {
      guard endpoint.valid, !nextEndpoints.contains(endpoint) else { return nil }
      nextEndpoints.insert(endpoint)
    }
    return DriverSandbox(
      existingProcess: process, slots: nextSlots, familyEndpoints: nextEndpoints,
      packageResources: packageResources, restartStateBytes: restartStateBytes,
      memoryLimitBytes: memoryLimitBytes, threadLimit: threadLimit)
  }

  /// Return the inventory after one node leaves a shared-model process. The
  /// exact slot epoch and every endpoint of that node disappear together;
  /// resources of other nodes are untouched. Unknown removals are refused so
  /// the shell cannot believe authority was revoked when it was not present.
  public func revokingNode(_ node: UInt64, epoch: UInt64) -> DriverSandbox? {
    guard node != 0, epoch != 0,
      let slot = slots.first(where: { $0.node == node }), slot.epoch == epoch
    else { return nil }
    var nextSlots = slots
    nextSlots.remove(slot)
    let nextEndpoints = familyEndpoints.filter { $0.node != node }
    return DriverSandbox(
      existingProcess: process, slots: nextSlots, familyEndpoints: nextEndpoints,
      packageResources: packageResources, restartStateBytes: restartStateBytes,
      memoryLimitBytes: memoryLimitBytes, threadLimit: threadLimit)
  }

  private init(
    existingProcess process: UInt64,
    slots: Set<DriverSlotGrant>,
    familyEndpoints: Set<DriverFamilyEndpointGrant>,
    packageResources: Set<String>,
    restartStateBytes: UInt64,
    memoryLimitBytes: UInt64,
    threadLimit: UInt32
  ) {
    self.process = process
    self.slots = slots
    self.familyEndpoints = familyEndpoints
    self.packageResources = packageResources
    self.hasRestartState = true
    self.restartStateBytes = restartStateBytes
    self.memoryLimitBytes = memoryLimitBytes
    self.threadLimit = threadLimit
  }
}

public enum DriverJobLimitVerdict: Equatable, Sendable {
  case withinLimits
  case restartMemory
  case restartThreads
  case restartMemoryAndThreads
}

/// Section 18.1.4: exceeding a job memory or thread limit restarts the
/// driver. Equality is not exceeding; when both limits are exceeded the
/// verdict records both causes rather than dropping one diagnostic fact.
public func evaluateDriverJobLimits(
  memoryBytes: UInt64, memoryLimitBytes: UInt64,
  threads: UInt32, threadLimit: UInt32
) -> DriverJobLimitVerdict {
  // A zero limit is not a valid driver job policy. If one reaches this
  // enforcement point anyway, fail closed as an immediate restart instead of
  // accidentally treating it as unlimited authority.
  let memoryExceeded = memoryLimitBytes == 0 || memoryBytes > memoryLimitBytes
  let threadsExceeded = threadLimit == 0 || threads > threadLimit
  switch (memoryExceeded, threadsExceeded) {
  case (false, false): return .withinLimits
  case (true, false): return .restartMemory
  case (false, true): return .restartThreads
  case (true, true): return .restartMemoryAndThreads
  }
}
