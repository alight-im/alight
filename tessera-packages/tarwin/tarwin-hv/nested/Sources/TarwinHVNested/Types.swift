public enum NestedArchitecture: UInt8, Sendable {
  case aarch64
  case x64VMX
  case x64SVM
  case rv64
}

public struct NestedPermissions: OptionSet, Sendable, Hashable {
  public let rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let read = Self(rawValue: 1)
  public static let write = Self(rawValue: 2)
  public static let execute = Self(rawValue: 4)
  public static let readWrite: Self = [.read, .write]
  public static let readExecute: Self = [.read, .execute]
  public static let all: Self = [.read, .write, .execute]
}

public enum NestedMemoryOperation: UInt8, Sendable {
  case read
  case write
  case execute
}

public enum NestedPrivilege: UInt8, Sendable {
  case user
  case supervisor
}

public enum NestedFault: Error, Equatable, Sendable {
  case unalignedAddress(UInt64)
  case nonCanonical(UInt64)
  case stage1Missing(UInt64)
  case stage1Reserved(UInt64)
  case stage1Permission(UInt64, NestedMemoryOperation)
  /// The leaf was valid and permits the operation, but hardware access-state
  /// management is off and the access flag or dirty state the operation needs
  /// is clear. Software can mark the leaf and retry; this is not a permission
  /// denial.
  case stage1AccessState(UInt64, NestedMemoryOperation)
  case stage1Malformed(UInt64)
  case stage2Missing(UInt64)
  case stage2Permission(UInt64, NestedMemoryOperation)
  case memoryMissing(UInt64)
  case invalidState
  case unsupported
  case limit
}

public enum NestedTranslation: Equatable, Sendable {
  case translated(hostAddress: UInt64, intermediateAddress: UInt64, permissions: NestedPermissions)
  case fault(NestedFault)

  public var hostAddress: UInt64? {
    guard case .translated(let address, _, _) = self else { return nil }
    return address
  }
}

public func nestedAligned(_ address: UInt64, to alignment: UInt64) -> Bool {
  alignment != 0 && alignment & (alignment - 1) == 0 && address & (alignment - 1) == 0
}

public func nestedRangeEnd(_ address: UInt64, _ length: UInt64) -> UInt64? {
  guard length <= UInt64.max - address else { return nil }
  return address + length
}
