/// The process-termination cause produced by native code-page verification.
/// The name is the security-package canonical form shared by the pager and
/// loader so neither side can weaken the mandated cause into a boolean.
public enum NativeCodeTerminationCause: Equatable {
  /// A verified-image code page failed its exact page proof.
  case codeSignatureInvalid
}

/// Result of one native code page-in attempt for a verified-image process.
public enum NativeCodePageResult: Equatable {
  /// The exact faulted page verified and is ready for executable publication.
  case prepared
  /// This is the first verification failure. The payload is the exact
  /// termination cause the caller must deliver once; never execute or retry
  /// any page from the image.
  case invalidated(NativeCodeTerminationCause)
  /// The image was already invalidated by an earlier page. No additional
  /// termination event is represented and no retry is permitted.
  case alreadyInvalid
}

public enum CodeImageState: Equatable {
  case loading
  case executable
  case invalid
}

/// Kernel pager-side code-signing state. Loader authentication and signer
/// policy happen before construction. `verifyPage` is the loader's BLAKE3
/// tree proof check for exactly the page being paged in; it is invoked on
/// every page-in, never cached away. A mismatch permanently closes the image
/// and reports the exact process-termination cause once.
public struct CodeImagePager {
  public let pageCount: UInt64
  public private(set) var state: CodeImageState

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

  /// Verify exactly this page and report the mandated outcome. Nil means the
  /// image is not executable yet or the index is outside the image. After the
  /// first proof failure the result is `.invalidated(.codeSignatureInvalid)`;
  /// the process owner must deliver that cause once. Later attempts are
  /// `.alreadyInvalid` and carry no second termination event.
  public mutating func pageIn(
    _ index: UInt64, verifyPage: (UInt64) -> Bool
  ) -> NativeCodePageResult? {
    guard index < pageCount else { return nil }
    switch state {
    case .loading:
      return nil
    case .invalid:
      return .alreadyInvalid
    case .executable:
      if verifyPage(index) { return .prepared }
      state = .invalid
      return .invalidated(.codeSignatureInvalid)
    }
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
  case networkRaw = 9
  case powerWake = 10
  case powerWakeLock = 11
  // KMetal operation classes occupy the upper half of the process entitlement
  // word, in the operation order Tarwin.md section 25.4 names them (GP-073).
  case kmetalRender = 32
  case kmetalCompute = 33
  case kmetalVideoDecode = 34
  case kmetalVideoEncode = 35
  case kmetalProtected = 36
  case kmetalLowLatencyPresent = 37
  case kmetalPerformance = 38
}

public struct KernelEntitlements: Equatable, Sendable {
  public let mask: UInt64
  public init(mask: UInt64) { self.mask = mask }
  public func contains(_ entitlement: KernelEntitlement) -> Bool {
    entitlement.rawValue < 64 && mask & (UInt64(1) << entitlement.rawValue) != 0
  }
}

/// Entitlement queries use the signed image mask after the job ceiling has
/// been applied. `tessera.kmetal.*` occupies the upper half of the mask for
/// the kernel entitlement query GPU drivers use.
public func entitlementGranted(
  _ entitlement: KernelEntitlement, signedMask: UInt64, jobCeiling: UInt64
) -> Bool {
  KernelEntitlements(mask: processEntitlements(signedMask, jobCeiling)).contains(entitlement)
}
