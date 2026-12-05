import TarwinObject

/// Atomic composition of route reservation and object-operation publication.
///
/// The two fixed registries are deliberately separate: the router is shared
/// edge machinery while the operation set belongs to one object. Admission is
/// still one logical transaction. This helper reserves the exact-handle route
/// first, publishes the operation second, and reverses the reservation when
/// publication refuses. The caller holds the object operation lock and the
/// selected router shard's lock for the whole call, so there is no interleaving
/// between the two halves.
public enum ObjectRevocationAdmissionCoordinator {
  /// Admit one operation or admit nothing. Router invalid and object-mismatch
  /// outcomes fold into the operation registry's invalid edge; route capacity
  /// is operation capacity because an unroutable operation may never be armed.
  @_semantics("tarwin.context.any")
  public static func begin(
    router: borrowing ObjectRevocationRouter,
    objectKoid: UInt64,
    operations: borrowing ObjectRightsRevocationSet,
    operation: UInt64, handleOwner: UInt64, handle: UInt64, key: UInt64,
    argument: UInt64, portToken: UInt64, requiredRights: UInt64,
    admissionValid: () -> Bool
  ) -> ObjectRightsOperationArm {
    switch router.begin(owner: handleOwner, handle: handle, objectKoid: objectKoid) {
    case .admitted:
      break
    case .capacity:
      return .capacity
    case .invalid, .objectMismatch:
      return .invalid
    }
    let result = operations.begin(
      operation: operation, handleOwner: handleOwner, handle: handle, key: key,
      argument: argument, portToken: portToken, requiredRights: requiredRights,
      admissionValid: admissionValid)
    if case .armed = result {
      return result
    }
    _ = router.abandonAdmission(owner: handleOwner, handle: handle, objectKoid: objectKoid)
    return result
  }
}
