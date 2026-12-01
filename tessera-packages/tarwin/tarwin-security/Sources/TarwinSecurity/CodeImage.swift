public enum CodeImageState: Equatable {
  case loading
  case executable
  case invalid
}

/// Kernel pager-side code-signing state. Loader authentication and signer
/// policy happen before construction. `verifyPage` is the loader's BLAKE3
/// tree proof check for exactly the page being paged in; it is invoked on
/// every page-in, never cached away. A mismatch terminates the process once
/// and permanently closes the image.
public struct CodeImagePager {
  public let pageCount: UInt64
  public private(set) var state: CodeImageState
  private var terminationReported = false

  public init?(pageCount: UInt64, loaderAuthenticationValid: Bool, signerPolicyValid: Bool) {
    guard pageCount != 0, loaderAuthenticationValid, signerPolicyValid else { return nil }
    self.pageCount = pageCount
    state = .loading
  }

  public mutating func sealExecutable() -> Bool {
    guard state == .loading else { return false }
    state = .executable
    return true
  }

  public mutating func pageIn(
    _ index: UInt64, verifyPage: (UInt64) -> Bool, terminateProcess: () -> Void
  ) -> Bool {
    guard state == .executable, index < pageCount else { return false }
    if verifyPage(index) { return true }
    state = .invalid
    if !terminationReported {
      terminationReported = true
      terminateProcess()
    }
    return false
  }
}

public enum KernelEntitlement: UInt64, Sendable {
  case dynamicTIR = 0
  case networkClient = 1
  case networkServer = 2
  case networkLocal = 3
  case networkVPN = 4
  case hypervisor = 5
  case realtimeScheduling = 6
  case extendedMemoryLimit = 7
  case driver = 8
}

public struct KernelEntitlements: Equatable {
  public let mask: UInt64
  public init(mask: UInt64) { self.mask = mask }
  public func contains(_ entitlement: KernelEntitlement) -> Bool {
    entitlement.rawValue < 64 && mask & (UInt64(1) << entitlement.rawValue) != 0
  }
}

/// Entitlement queries use the signed image mask after the job ceiling has
/// been applied. `tessera.ember.*` remains driver-visible policy and is not
/// represented in this kernel-only mask.
public func entitlementGranted(
  _ entitlement: KernelEntitlement, signedMask: UInt64, jobCeiling: UInt64
) -> Bool {
  KernelEntitlements(mask: processEntitlements(signedMask, jobCeiling)).contains(entitlement)
}
