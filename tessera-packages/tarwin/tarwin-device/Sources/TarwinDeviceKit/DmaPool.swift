// DMA-visible memory pools (DeviceKit.md section 9.2). The backend is the
// owner of Memory allocation, pinning and IOMMU mapping; this layer validates
// constraints, constructs exact scatter lists and enforces the CPU/device
// cache-maintenance ownership sequence for non-coherent DMA.

import Synchronization

public enum DmaTransferDirection: Equatable, Sendable {
  /// The CPU produces bytes the device reads.
  case toDevice
  /// The device writes bytes the CPU consumes.
  case fromDevice
  case bidirectional
}

/// Hardware allocation constraints. `alignment` and nonzero `boundary` must
/// be powers of two. No scatter segment crosses the boundary; allocations
/// longer than the boundary are represented as several boundary-safe segments.
public struct DmaAllocationConstraints: Equatable, Sendable {
  public let alignment: UInt64
  public let boundary: UInt64

  public init(alignment: UInt64 = 1, boundary: UInt64 = 0) {
    self.alignment = alignment
    self.boundary = boundary
  }

  public var valid: Bool {
    func powerOfTwo(_ value: UInt64) -> Bool { value != 0 && (value & (value - 1)) == 0 }
    return powerOfTwo(alignment) && (boundary == 0 || powerOfTwo(boundary))
  }
}

/// The backend-owned resources of one live allocation. `memory` is the
/// pinned Memory object, `iova` its first I/O virtual address in the pool's
/// IOMMU domain, and `bytes` the exact mapped length. No physical address is
/// exposed to the driver.
public struct DmaBufferDescriptor: Equatable, Sendable {
  public let memory: MemoryObjectHandle
  public let iova: UInt64
  public let bytes: UInt64

  public init(memory: MemoryObjectHandle, iova: UInt64, bytes: UInt64) {
    self.memory = memory
    self.iova = iova
    self.bytes = bytes
  }
}

public struct DmaScatterSegment: Equatable, Sendable {
  public let iova: UInt64
  public let bytes: UInt64

  public init(iova: UInt64, bytes: UInt64) {
    self.iova = iova
    self.bytes = bytes
  }
}

/// Platform DMA operations. Implementations allocate/pin/map synchronously,
/// perform cache maintenance only for the exact range named, and release a
/// mapping only after the synchronous IOTLB invalidation Tarwin.md section
/// 19.4 requires. On coherent platforms prepare/complete may be hardware
/// no-ops, but they remain ownership operations of the driver protocol.
public protocol DmaPoolBackend: Sendable {
  var coherent: Bool { get }
  func allocate(
    bytes: UInt64, constraints: DmaAllocationConstraints, direction: DmaTransferDirection
  ) -> Result<DmaBufferDescriptor, DriverError>
  func prepareForDevice(_ descriptor: DmaBufferDescriptor) -> Result<Void, DriverError>
  func completeFromDevice(_ descriptor: DmaBufferDescriptor) -> Result<Void, DriverError>
  func release(_ descriptor: DmaBufferDescriptor)
}

/// Build the minimal boundary-safe scatter list for one I/O-contiguous
/// allocation. The list covers every byte exactly once in ascending IOVA
/// order. Invalid geometry produces no partial list.
public func dmaScatterSegments(
  iova: UInt64, bytes: UInt64, constraints: DmaAllocationConstraints
) -> [DmaScatterSegment]? {
  guard constraints.valid, bytes != 0, bytes - 1 <= UInt64.max - iova,
    iova % constraints.alignment == 0
  else { return nil }
  if constraints.boundary == 0 {
    return [DmaScatterSegment(iova: iova, bytes: bytes)]
  }
  var result: [DmaScatterSegment] = []
  var current = iova
  var remaining = bytes
  while remaining != 0 {
    let inBoundary = current & (constraints.boundary - 1)
    let space = constraints.boundary - inBoundary
    let chunk = min(space, remaining)
    result.append(DmaScatterSegment(iova: current, bytes: chunk))
    current += chunk
    remaining -= chunk
  }
  return result
}

private enum DmaOwnershipState: Equatable, Sendable {
  case cpuOwned
  case preparing
  case deviceOwned
  case completing
  case released
}

private func resultIsSuccess(_ result: Result<Void, DriverError>) -> Bool {
  if case .success = result { return true }
  return false
}

/// One live pool allocation. It is safe to share the value between driver
/// tasks: ownership transitions are serialized, and a failed backend cache or
/// release operation never loses the previous owner.
public final class DmaPoolAllocation: Sendable {
  public let descriptor: DmaBufferDescriptor
  public let direction: DmaTransferDirection
  public let scatter: [DmaScatterSegment]
  private let backend: any DmaPoolBackend
  private let state: Mutex<DmaOwnershipState>

  init(
    descriptor: DmaBufferDescriptor, direction: DmaTransferDirection,
    scatter: [DmaScatterSegment], backend: any DmaPoolBackend
  ) {
    self.descriptor = descriptor
    self.direction = direction
    self.scatter = scatter
    self.backend = backend
    state = Mutex(.cpuOwned)
  }

  /// Hand the buffer to the device. The CPU must have finished writes before
  /// this call; on non-coherent platforms the backend performs the required
  /// clean/invalidate operation before returning success.
  public func prepareForDevice() -> Result<Void, DriverError> {
    let wasCPUOwned = state.withLock { owner -> Bool in
      guard owner == .cpuOwned else { return false }
      owner = .preparing
      return true
    }
    guard wasCPUOwned else {
      return .failure(.invalidRequest("DMA buffer is not CPU-owned"))
    }
    let result = backend.prepareForDevice(descriptor)
    state.withLock { owner in
      if owner == .preparing {
        owner = resultIsSuccess(result) ? .deviceOwned : .cpuOwned
      }
    }
    return result
  }

  /// Take the buffer back after the device finished writing or reading it.
  /// For `toDevice` transfers completion does no cache invalidate because the
  /// device did not write the memory, but it is still the ownership return.
  public func completeFromDevice() -> Result<Void, DriverError> {
    let wasDeviceOwned = state.withLock { owner -> Bool in
      guard owner == .deviceOwned else { return false }
      owner = .completing
      return true
    }
    guard wasDeviceOwned else {
      return .failure(.invalidRequest("DMA buffer is not device-owned"))
    }
    let result = backend.completeFromDevice(descriptor)
    state.withLock { owner in
      if owner == .completing {
        owner = resultIsSuccess(result) ? .cpuOwned : .deviceOwned
      }
    }
    return result
  }

  /// Release exactly once and only while the CPU owns the buffer. Releasing
  /// device-owned memory would violate the IOMMU lifetime discipline even if
  /// the backend later invalidated correctly.
  public func release() -> Result<Void, DriverError> {
    let canRelease = state.withLock { owner -> Bool in
      guard owner == .cpuOwned else { return false }
      owner = .released
      return true
    }
    guard canRelease else {
      return .failure(.invalidRequest("DMA buffer is device-owned or already released"))
    }
    backend.release(descriptor)
    return .success(())
  }
}

/// A DMA pool bound to one IOMMU domain. The backend supplies the domain and
/// cache-coherence facts; the pool validates every backend answer before it is
/// exposed to driver code.
public struct DmaPool: Sendable {
  private let backend: any DmaPoolBackend
  public var coherent: Bool { backend.coherent }

  public init(backend: any DmaPoolBackend) {
    self.backend = backend
  }

  public func allocate(
    bytes: UInt64, constraints: DmaAllocationConstraints,
    direction: DmaTransferDirection
  ) -> Result<DmaPoolAllocation, DriverError> {
    guard bytes != 0, constraints.valid
    else { return .failure(.invalidRequest("invalid DMA allocation geometry")) }
    switch backend.allocate(bytes: bytes, constraints: constraints, direction: direction) {
    case .failure(let error):
      return .failure(error)
    case .success(let descriptor):
      guard descriptor.bytes == bytes,
        let segments = dmaScatterSegments(
          iova: descriptor.iova, bytes: descriptor.bytes, constraints: constraints)
      else {
        backend.release(descriptor)
        return .failure(.invalidRequest("DMA backend returned an invalid mapping"))
      }
      return .success(
        DmaPoolAllocation(
          descriptor: descriptor, direction: direction, scatter: segments, backend: backend))
    }
  }
}
