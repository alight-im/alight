import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinTaskCore

/// Machine edge that can receive the complete canonical task-owned
/// Object.info request after the object owner has pinned its object.
///
/// The object pointer proves identity, lifetime and type for the duration of
/// the call; the request proves the original handle word, width-exact topic
/// and version, validated output geometry and required record size. A machine
/// implementing this edge never has to reconstruct either half from narrowed
/// scalars. It remains responsible for resolving the object to the task
/// execution evidence it owns and may use
/// `LifecycleObjectInformationPublication` for fixed-scratch production.
public protocol LifecycleTaskObjectInformationMachine: CallMachine {
  /// Produce the already validated task-owned record request for one pinned
  /// object. The object owner has checked Inspect rights and that the
  /// request topic is the object's kind before this entry point is used.
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>,
    request: TaskObjectInformationRequest
  ) -> ObjectInfoOutcome
}

/// The standard kernel object context carries lifecycle's canonical
/// task-information request without losing scalar evidence.
///
/// Handle lookup, Inspect rights, object lifetime and the object-kind check
/// remain the production `KernelCallContext` operations. Only a machine that
/// accepts the complete classified request can conform to lifecycle's
/// refined information context; forwarding through the older narrowed machine
/// entry point would erase exactly the evidence this boundary exists to
/// preserve.
extension KernelCallContext: LifecycleObjectInformationContext
  where M: LifecycleTaskObjectInformationMachine
{
  // Invariant: `request` came from `TaskObjectInformationScalarContract`; its
  // scalar object word is still the caller-visible handle, never an object
  // pointer, koid or already narrowed machine identity. The header handed to
  // the machine is the pinned object that handle named for this lookup.
  public mutating func taskObjectInfo(
    request: TaskObjectInformationRequest
  ) -> ObjectLookup<ObjectInfoOutcome> {
    let machine = self.machine
    return unsafe withObject(named: request.scalar.object, need: TarwinRights.inspect) { object in
      guard unsafe request.scalar.topic == object.pointee.kind else { return .unsupported }
      return unsafe machine.objectInfo(object, request: request)
    }
  }
}
