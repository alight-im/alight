import TarwinObject
import TarwinSync
import TarwinSyscall

/// What a handle proved about one kernel resource (Tarwin §9.4).
public enum ResourceProof {
  case invalidHandle, wrongType, accessDenied
  /// The handle names the registered resource of the kind asked for; the
  /// value is the resource object's koid.
  case proven(koid: UInt64)
}

extension KernelTaskContext {
  /// Prove that `name` is a handle of the calling process to the registered
  /// resource of `kind` (Tarwin §9.4), carrying `need`. The object's identity
  /// is the authority: another resource, or any resource before the registry
  /// is bound, is `accessDenied`. One handle lookup in the read epoch and one
  /// comparison against the sealed registry; nothing is held afterwards.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised; the lookup runs in the object space's read epoch and the
  // header is read while the grant holds its reference.
  @_semantics("tarwin.context.any")
  public func proveResource(
    _ name: UInt64, kind: TarwinResourceKind, need: UInt64 = TarwinRights.inspect
  ) -> ResourceProof {
    let machine = self.machine
    let space = unsafe tasks.pointee.space
    let reader = unsafe process.pointee.reader
    let pinned = unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      reader.pinWithinEpoch(name, kind: TarwinKind.resource, need: need)
    }
    switch consume pinned {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      var koid: UInt64 = 0
      if let resources = unsafe tasks.pointee.resources,
        unsafe resources.pointee.authorizes(grant.header.pointee, kind: kind)
      {
        koid = unsafe grant.header.pointee.koid
      }
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return koid == 0 ? .accessDenied : .proven(koid: koid)
    }
  }
}
