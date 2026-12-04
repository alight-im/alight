import TarwinObject

extension KernelTaskContext {
  /// Whether the calling process's job, or a job above it, forbids
  /// launching processes (`DENY_LAUNCH`, Tarwin §11.1). One policy read
  /// under the caller's lock and the tree lock.
  @_semantics("tarwin.context.any")
  public func callerJobDeniesLaunch() -> Bool {
    withCallerLocked { execution, tree in
      guard let policy = tree.policy(execution.job) else { return true }
      return policy.denials & 1 != 0
    }
  }
}
