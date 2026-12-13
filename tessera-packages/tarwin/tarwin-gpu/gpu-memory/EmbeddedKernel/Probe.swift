import TarwinGPUMemory
import TarwinGPUMemoryKernel
import TarwinMemoryKernel
import TarwinMM
import TarwinMMVirt

/// A thin composition operation of the kind a kernel image writes for its
/// pinned shared-virtual publication table. It captures no adapter object:
/// the fixed table lookup supplies the adapter context in production, and this
/// probe needs only the joint-operation ordering evidence.
private enum ProbePublicationOperation: GpuSharedVirtualPublicationOperation {
  @_semantics("tarwin.context.any")
  static func publish(
    _ publication: GpuSharedVirtualDevicePublication,
    publishSharedTable: () -> Bool
  ) -> GpuSharedVirtualDevicePublicationProof? {
    guard publishSharedTable() else { return nil }
    return GpuSharedVirtualDevicePublicationProof(
      consumer: publication.consumer, pageBase: publication.pageBase,
      permission: publication.permission)
  }
}

/// Exercise the same escaping publication-function shape used by the memory
/// kernel. The value named here must be a thin static bridge function: forming
/// it must not allocate a closure context in the embedded image.
@_semantics("tarwin.context.any")
private func exerciseDirectedPublisher(
  _ publish: @escaping (DirectedDevicePublication, () -> Bool)
    -> DirectedDevicePublicationProof?,
  publication: DirectedDevicePublication
) -> Bool {
  publish(publication, { true }) != nil
}

/// Form the bridge through a generic operation parameter before monomorphic
/// specialization. This is the same shape a machine-protocol witness uses when
/// its associated publisher type selects the conversion bridge.
@_semantics("tarwin.context.any")
private func exerciseOperation<Operation: GpuSharedVirtualPublicationOperation>(
  _: Operation.Type, publication: DirectedDevicePublication
) -> Bool {
  exerciseDirectedPublisher(
    GpuSharedVirtualMemoryPublicationBridge<Operation>.publish,
    publication: publication)
}

/// Monomorphic embedded witness for the static layer bridge. Returning the
/// publication result prevents the compiler from treating the probe as dead
/// code while keeping it free of heap, runtime and floating-point use.
@_semantics("tarwin.context.any")
public func tarwinGPUMemoryKernelEmbeddedProbe() -> UInt64 {
  guard let object = MemoryObjectHandle(coordinationObject: 3, generation: 5)
  else { return 1 }
  let publication = DirectedDevicePublication(
    consumer: .devicePageRequest(device: 7, pasid: 2, addressSpace: 11),
    pageBase: 4096, object: object, objectPage: 0,
    permission: .writable, cachePolicy: .writeBack, largePage: nil)
  if exerciseOperation(ProbePublicationOperation.self, publication: publication)
  {
    return 0
  }
  return 2
}
