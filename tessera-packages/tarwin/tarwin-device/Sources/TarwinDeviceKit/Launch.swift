// Driver launch composition (DeviceKit.md section 8.1). Pure decision logic:
// the manager shell owns the Launcher, bootstrap channel, kernel handle
// grants and process execution; this boundary decides the exact job, process
// and authority inventory before any of those effects occur.

/// The job policy one driver launch receives from the policies of the
/// families it offers (section 8.1.1). Family definitions own the values;
/// this type is the manager's already combined launch-time decision input.
public struct DriverJobPolicy: Equatable, Sendable {
  public let memoryLimitBytes: UInt64
  public let threadLimit: UInt32
  /// Whether the job is killed when its last manager-granted channel closes.
  /// The shell enforces this through the job object; it is not a sandbox
  /// access the driver can alter.
  public let killOnClose: Bool

  public init(memoryLimitBytes: UInt64, threadLimit: UInt32, killOnClose: Bool) {
    self.memoryLimitBytes = memoryLimitBytes
    self.threadLimit = threadLimit
    self.killOnClose = killOnClose
  }
}

/// A complete first-process launch. The process identity is the nonzero
/// Launcher/job identity already reserved by the shell for this exact launch;
/// the bootstrap channel and executable start happen only after this plan is
/// accepted.
public struct DriverProcessLaunch: Equatable, Sendable {
  public let package: String
  public let driver: String
  public let node: UInt64
  public let processKey: DriverProcessKey
  public let executable: String
  public let sandbox: DriverSandbox
  public let jobPolicy: DriverJobPolicy
  public let qosCeiling: DriverQoSCeiling
  public let mayUseDeadlineClass: Bool
}

/// The per-node grant inventory added to an already running shared-model
/// process. There is deliberately no second restart-state region, job policy
/// or executable here: those belong to the process created by its first
/// launch, while slots and consumed family endpoints remain per node
/// (section 8.6).
public struct DriverNodeAttachment: Equatable, Sendable {
  public let package: String
  public let driver: String
  public let node: UInt64
  public let processKey: DriverProcessKey
  public let slot: DriverSlotGrant?
  public let familyEndpoints: [DriverFamilyEndpointGrant]
}

public enum DriverLaunchPlan: Equatable, Sendable {
  case launch(DriverProcessLaunch)
  case attach(DriverNodeAttachment)
}

public enum DriverLaunchRejection: Equatable, Sendable {
  case invalidDriverPackage([DriverPackageRejection])
  case driverAPIOutsideWindow
  case driverNotInPackage
  case emptyPackageIdentity
  case zeroNode
  case nodeAlreadyBound
  case missingRequiredSlot
  case unexpectedSlot
  case slotNodeMismatch
  case endpointFamilyNotDeclared
  case endpointNodeMismatch
  case missingUsedFamilyEndpoint
  case invalidSlotGrant
  case invalidFamilyEndpointGrant
  case duplicateFamilyEndpointGrant
  case invalidSandbox([DriverSandboxRejection])
  case processBindingFailed
}

public enum DriverLaunchPlanning: Equatable, Sendable {
  case planned(DriverLaunchPlan)
  case rejected([DriverLaunchRejection])
}

private func launchInventoryRejections(
  slot: DriverSlotGrant?, endpoints: [DriverFamilyEndpointGrant]
) -> [DriverLaunchRejection] {
  var rejections: [DriverLaunchRejection] = []
  if let slot, !slot.valid { rejections.append(.invalidSlotGrant) }
  var seen = Set<DriverFamilyEndpointGrant>()
  for endpoint in endpoints {
    if !endpoint.valid { rejections.append(.invalidFamilyEndpointGrant) }
    if !seen.insert(endpoint).inserted { rejections.append(.duplicateFamilyEndpointGrant) }
  }
  return rejections
}

/// Compose the launch or shared-process attachment for one bound node.
///
/// The package must already be the exact signed manifest selected by
/// matching; validation is repeated here because launch is the point at which
/// manifest facts become authority. Endpoint grants are restricted to the
/// manifest's declared `uses`, and every declared used family has at least
/// one endpoint in the initial grant inventory (section 8.1.3). Later
/// `DriverContext.connect` operations remain subject to the family authority
/// checks; they are not a way to widen this launch inventory.
///
/// A hardware node must supply its exact slot lease and a driver-published
/// software node must not supply one. Package resources in the sandbox are
/// exactly the package's declared firmware resources: section 18.1 names the
/// package's firmware as the driver's file-like authority, so no separate
/// ambient resource list is accepted at this boundary.
public func planDriverLaunch(
  registry: inout DriverProcessRegistry,
  package: String,
  manifest: DriverPackageManifest,
  driverName: String,
  node: UInt64,
  requiresSlot: Bool,
  slot: DriverSlotGrant?,
  familyEndpoints: [DriverFamilyEndpointGrant],
  restartStateBytes: UInt64,
  jobPolicy: DriverJobPolicy,
  processIdentity: UInt64,
  windowEnd: DriverAPIVersion,
  cpuHasMTE: Bool,
  synchronousMTEEnabled: Bool
) -> DriverLaunchPlanning {
  var rejections: [DriverLaunchRejection] = []
  let packageRejections = validateDriverPackage(manifest)
  if !packageRejections.isEmpty { rejections.append(.invalidDriverPackage(packageRejections)) }
  if admitDriverAPI(manifest.deviceKit, windowEnd: windowEnd) != .admit {
    rejections.append(.driverAPIOutsideWindow)
  }
  // Package validation above has already detected duplicate driver names;
  // finding the first exact entry is sufficient and avoids copying the whole
  // driver list merely to look one up.
  guard let driver = manifest.drivers.first(where: { $0.name == driverName }) else {
    rejections.append(.driverNotInPackage)
    return .rejected(rejections)
  }

  if package.isEmpty { rejections.append(.emptyPackageIdentity) }
  if node == 0 { rejections.append(.zeroNode) }
  if registry.process(for: node) != nil { rejections.append(.nodeAlreadyBound) }
  if requiresSlot {
    if slot == nil { rejections.append(.missingRequiredSlot) }
  } else if slot != nil {
    rejections.append(.unexpectedSlot)
  }
  if let slot, slot.node != node { rejections.append(.slotNodeMismatch) }

  let declaredUses = Set(driver.familiesUsed)
  if familyEndpoints.contains(where: { !declaredUses.contains($0.family) }) {
    rejections.append(.endpointFamilyNotDeclared)
  }
  // Section 8.6 keeps endpoints per bound node even in the shared process
  // model. The grant's node is therefore the consumer node whose binding is
  // allowed to use it, not merely the provider node the endpoint connects to.
  if familyEndpoints.contains(where: { $0.node != node }) {
    rejections.append(.endpointNodeMismatch)
  }
  // Endpoint coverage is a set comparison, not a nested manifest/inventory
  // scan: a driver package with many declared families must not make launch
  // quadratic in its own metadata.
  let endpointFamilies = Set(familyEndpoints.map(\.family))
  if !declaredUses.isSubset(of: endpointFamilies) {
    rejections.append(.missingUsedFamilyEndpoint)
  }

  let identity = DriverIdentity(package: package, driver: driverName)
  let processKey: DriverProcessKey =
    switch driver.processModel {
    case .perDevice: .perDevice(identity, node: node)
    case .shared: .shared(identity)
    }
  let isFirstProcessLaunch =
    switch processKey {
    case .perDevice: true
    case .shared(let key): registry.members(of: .shared(key)).isEmpty
    }

  if isFirstProcessLaunch {
    let slots = slot.map { [$0] } ?? []
    let sandboxRejections = DriverSandbox.validate(
      process: processIdentity,
      slots: slots,
      familyEndpoints: familyEndpoints,
      restartStateCount: 1,
      restartStateBytes: restartStateBytes,
      packageResources: manifest.firmware.map(\.path),
      memoryLimitBytes: jobPolicy.memoryLimitBytes,
      threadLimit: jobPolicy.threadLimit,
      cpuHasMTE: cpuHasMTE,
      synchronousMTEEnabled: synchronousMTEEnabled)
    if !sandboxRejections.isEmpty { rejections.append(.invalidSandbox(sandboxRejections)) }
  } else {
    rejections.append(contentsOf: launchInventoryRejections(slot: slot, endpoints: familyEndpoints))
  }

  guard rejections.isEmpty else { return .rejected(rejections) }
  guard let binding = registry.bind(identity, node: node, model: driver.processModel) else {
    return .rejected([.processBindingFailed])
  }
  guard binding.key == processKey,
    binding.node == node,
    binding.launchNewProcess == isFirstProcessLaunch
  else {
    _ = registry.unbind(node: node)
    return .rejected([.processBindingFailed])
  }

  if isFirstProcessLaunch {
    let sandbox = DriverSandbox(
      process: processIdentity,
      slots: slot.map { [$0] } ?? [],
      familyEndpoints: familyEndpoints,
      restartStateCount: 1,
      restartStateBytes: restartStateBytes,
      packageResources: manifest.firmware.map(\.path),
      memoryLimitBytes: jobPolicy.memoryLimitBytes,
      threadLimit: jobPolicy.threadLimit,
      cpuHasMTE: cpuHasMTE,
      synchronousMTEEnabled: synchronousMTEEnabled)
    guard let sandbox else {
      _ = registry.unbind(node: node)
      return .rejected([.processBindingFailed])
    }
    return .planned(
      .launch(
        DriverProcessLaunch(
          package: package, driver: driverName, node: node, processKey: binding.key,
          executable: driver.executable, sandbox: sandbox, jobPolicy: jobPolicy,
          qosCeiling: FamilyPolicy.ceiling(families: driver.familiesOffered),
          mayUseDeadlineClass: FamilyPolicy.mayUseDeadlineClass(families: driver.familiesOffered))))
  }

  return .planned(
    .attach(
      DriverNodeAttachment(
        package: package, driver: driverName, node: node, processKey: binding.key,
        slot: slot, familyEndpoints: familyEndpoints)))
}
