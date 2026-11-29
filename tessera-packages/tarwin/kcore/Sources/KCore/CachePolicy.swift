/// §13.3 memory-object cache policy. The enum lives in the shared core so the
/// memory manager, which owns the policy, and the architecture packages, which
/// own the translation attribute encoding, name the same type without a
/// dependency in either direction between them.
public enum MemoryCachePolicy: UInt8, Equatable, Sendable {
  case writeBack = 0
  case writeCombining = 1
  case uncached = 2
  case device = 3
}
