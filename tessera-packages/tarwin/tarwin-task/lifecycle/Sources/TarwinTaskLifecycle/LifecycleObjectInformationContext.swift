import TarwinObjectCalls
import TarwinTaskCore

/// Object-property context with lifecycle's task-owned Object.info edge.
///
/// The generic object-property surface intentionally receives only narrowed
/// scalar fields. That is sufficient for foreign topics, whose owner needs no
/// task interpretation, but it is not sufficient for a task-owned version-one
/// record: the canonical scalar assessment has already classified the topic,
/// proved output geometry and preserved the original handle word. This
/// refinement carries that complete request to the same task context rather
/// than asking a machine owner to reconstruct task evidence from fields whose
/// meaning has already been erased.
///
/// Implementations remain responsible for object-handle validity, object type,
/// Inspect rights and lifetime exactly as they are for `objectInfo`. The
/// request's object word is the original caller-visible handle, not an object
/// pointer or koid substitute.
public protocol LifecycleObjectInformationContext: ObjectPropertyContext {
  /// Produce one task-owned version-one Object.info answer after canonical
  /// scalar assessment. Sizing, object lookup, semantic record production and
  /// the fault-recoverable user copy keep the ordering of the task object
  /// information owner; this protocol carries evidence but does not itself
  /// reorder those operations.
  mutating func taskObjectInfo(
    request: TaskObjectInformationRequest
  ) -> ObjectLookup<ObjectInfoOutcome>
}
