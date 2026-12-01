public enum SigningRole {
  case release
  case device
  case developer
  case enrolledPlatform
}

public enum ImagePurpose {
  case bootSet
  case system
  case framework
  case application
  case driver
  case finalized
  case probe
  case dynamicCode
}

// Policy after certificate and signature verification. This does not
// authenticate a key, inspect a certificate, or mark a page as executable.
public func signerPermitted(
  _ role: SigningRole, _ purpose: ImagePurpose,
  _ certified: Bool, _ developerMode: Bool, _ localDevice: Bool,
  _ certificateDays: UInt32, _ revoked: Bool
) -> Bool {
  if revoked { return false }
  return switch role {
  case .release:
    purpose == .bootSet || purpose == .system || purpose == .framework || purpose == .application
      || purpose == .driver
  case .device:
    localDevice && (purpose == .finalized || purpose == .probe || purpose == .dynamicCode)
  case .developer:
    developerMode && certificateDays > 0 && certificateDays <= 182
      && (purpose == .application || purpose == .driver || purpose == .framework)
  case .enrolledPlatform: !certified && (purpose == .bootSet || purpose == .system)
  }
}

public func processEntitlements(_ signedMask: UInt64, _ jobCeiling: UInt64) -> UInt64 {
  return signedMask & jobCeiling
}

/// Kernel admission of a memory object carrying dynamic CPU code. Section
/// 25.3 permits executable memory only when the object was sealed through the
/// process holding the compile-service role; the device-key trust table makes
/// that signed code valid on this device only. Section 25.4 separately
/// requires the target process's effective signed entitlements to include
/// `tessera.tir.dynamic`. Cryptographic verification and the memory object's
/// immutable sealed state are established by their owners before this policy
/// decision; this function is the single kernel authorization boundary.
public func sealedDynamicCodeExecutionPermitted(
  sealedByCompileServiceRole: Bool,
  deviceSignatureValid: Bool,
  localDevice: Bool,
  targetSignedMask: UInt64,
  targetJobCeiling: UInt64
) -> Bool {
  guard sealedByCompileServiceRole, deviceSignatureValid,
    signerPermitted(.device, .dynamicCode, true, false, localDevice, 0, false)
  else { return false }
  return entitlementGranted(
    .dynamicTIR, signedMask: targetSignedMask, jobCeiling: targetJobCeiling)
}
