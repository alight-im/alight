public struct Measurement256: Equatable {
  public let w0: UInt64, w1: UInt64, w2: UInt64, w3: UInt64

  public init(w0: UInt64, w1: UInt64, w2: UInt64, w3: UInt64) {
    self.w0 = w0
    self.w1 = w1
    self.w2 = w2
    self.w3 = w3
  }
}

public enum KernelKeyKind {
  case hardwareRoot
  case sealedBoot
  case user
  case filesystem
}

public enum KernelKeyState: Equatable {
  case ready
  case sealed
  case locked
  case retired
}

/// A kernel key object. `reference` is an opaque hardware or kernel keyring
/// reference, never clear key bytes. Operations are supplied by the crypto or
/// secure-element backend and receive only that reference; their result may
/// leave the object, the key material may not.
public struct KernelKey {
  public let id: UInt64
  public let kind: KernelKeyKind
  public private(set) var state: KernelKeyState
  private let measurement: Measurement256?
  private var reference: UInt64

  public init?(
    id: UInt64, kind: KernelKeyKind, reference: UInt64, measurement: Measurement256? = nil
  ) {
    guard id != 0, reference != 0 else { return nil }
    self.id = id
    self.kind = kind
    self.reference = reference
    self.measurement = measurement
    switch kind {
    case .hardwareRoot, .filesystem: state = .ready
    case .sealedBoot: state = measurement == nil ? .retired : .sealed
    case .user: state = .locked
    }
  }

  public mutating func unseal(boot measurement: Measurement256) -> Bool {
    guard kind == .sealedBoot, state == .sealed, self.measurement == measurement else { return false }
    state = .ready
    return true
  }

  public mutating func unlockUser(credentialProofValid: Bool) -> Bool {
    guard kind == .user, state == .locked, credentialProofValid else { return false }
    state = .ready
    return true
  }

  public mutating func lockUser() -> Bool {
    guard kind == .user, state != .retired else { return false }
    state = .locked
    return true
  }

  /// The operation closure is trusted kernel or secure-element code. It must
  /// not copy the reference into user-visible storage; only its result returns.
  public func operate<Result>(_ operation: (UInt64) -> Result?) -> Result? {
    guard state == .ready else { return nil }
    return operation(reference)
  }

  public mutating func retire(zeroizeReference: (UInt64) -> Bool) -> Bool {
    guard state != .retired, zeroizeReference(reference) else { return false }
    reference = 0
    state = .retired
    return true
  }
}
