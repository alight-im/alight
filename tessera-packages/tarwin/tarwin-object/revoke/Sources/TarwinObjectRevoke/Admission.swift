import TarwinObject

/// Admission-time revalidation glue for `ObjectRightsRevocationSet.begin`.
/// A system call first resolves type and rights through the handle read view;
/// when the object owner is ready to publish the in-flight operation it calls
/// this helper as `admissionValid` while holding that object's operation lock.
/// Asking for kind zero and no rights intentionally revalidates only the exact
/// published name: a replace or close increments/erases publication, while the
/// authority check was already made when the operation was resolved.
public enum ObjectHandleAdmission {
  // Invariant: `view` belongs to the admitting process's pinned table, the
  // caller holds that table's read epoch for the whole call, and object
  // headers it publishes remain mapped until the epoch drains. The returned
  // grant is dropped before this function returns; `retire` is the
  // composition's non-allocating epoch retirement lane.
  @_semantics("tarwin.context.any")
  public static func exactNameStillPublished(
    in view: HandleReadView, name: UInt64,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard case .found(let grant) = view.pinWithinEpoch(name, kind: 0, need: 0) else {
      return false
    }
    unsafe grant.drop(retire: retire)
    return true
  }

  /// The exact rights currently published under `name`, or nil when the name
  /// is no longer published. This is the mutation lane's exact pre-edge
  /// snapshot; the independent pin is dropped before the caller mutates the
  /// table, so no reference or closeable-handle count leaks into the edge.
  // Invariant: the same pinned-table/read-epoch retirement contract as
  // `exactNameStillPublished`.
  @_semantics("tarwin.context.any")
  public static func exactPublishedRights(
    in view: HandleReadView, name: UInt64,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> UInt64? {
    guard case .found(let grant) = view.pinWithinEpoch(name, kind: 0, need: 0) else {
      return nil
    }
    let rights = grant.rights
    unsafe grant.drop(retire: retire)
    return rights
  }
}
