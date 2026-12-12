import TarwinDevice
import TarwinMM

/// The device consumer named by one shared-virtual publication. The cases and
/// fields correspond exactly to the memory translation owner's device
/// consumers, but the type is GPU-memory's layer-one contract so this package
/// does not import the memory virtual-translation implementation upward.
public enum GpuSharedVirtualConsumerKind: UInt8, Equatable, Sendable {
  case devicePageRequest = 2
  case deviceTranslatedAccess = 3
}

public struct GpuSharedVirtualConsumer: Equatable, Sendable {
  public let kind: GpuSharedVirtualConsumerKind
  public let addressSpace: UInt64
  public let device: UInt64
  public let pasid: UInt32

  public init(
    kind: GpuSharedVirtualConsumerKind, addressSpace: UInt64,
    device: UInt64, pasid: UInt32
  ) {
    self.kind = kind
    self.addressSpace = addressSpace
    self.device = device
    self.pasid = pasid
  }

  public static func devicePageRequest(device: UInt64, pasid: UInt32, addressSpace: UInt64)
    -> GpuSharedVirtualConsumer
  {
    GpuSharedVirtualConsumer(
      kind: .devicePageRequest, addressSpace: addressSpace, device: device, pasid: pasid)
  }

  public static func deviceTranslatedAccess(device: UInt64, pasid: UInt32, addressSpace: UInt64)
    -> GpuSharedVirtualConsumer
  {
    GpuSharedVirtualConsumer(
      kind: .deviceTranslatedAccess, addressSpace: addressSpace, device: device, pasid: pasid)
  }

  public var valid: Bool { addressSpace != 0 && device != 0 && pasid != 0 }
}

/// The permission vocabulary of one device/shared-table publication. It
/// corresponds exactly to the memory translation owner's publication
/// permission while remaining a GPU-memory boundary type.
public enum GpuSharedVirtualPublicationPermission: UInt8, Equatable, Sendable {
  case readOnly = 1
  case writable = 2
  case executable = 3
}

/// Facts the SVA device/IOMMU owner needs for one joint device publication.
/// This is gpu-memory's layer-one spelling of the same facts the memory
/// kernel's directed publication bridge carries: this package remains below
/// `tarwin-mm/memory-kernel` and must not import it, while a production
/// machine adapts the fields one-for-one at that higher boundary.
public struct GpuSharedVirtualDevicePublication: Equatable, Sendable {
  public let consumer: GpuSharedVirtualConsumer
  public let pageBase: UInt64
  public let object: MemoryObjectHandle
  public let objectPage: Int
  public let permission: GpuSharedVirtualPublicationPermission
  public let cachePolicy: MemoryCachePolicy
  public let largePage: LargePagePromotionProof?

  public init(
    consumer: GpuSharedVirtualConsumer, pageBase: UInt64, object: MemoryObjectHandle,
    objectPage: Int, permission: GpuSharedVirtualPublicationPermission,
    cachePolicy: MemoryCachePolicy, largePage: LargePagePromotionProof?
  ) {
    self.consumer = consumer
    self.pageBase = pageBase
    self.object = object
    self.objectPage = objectPage
    self.permission = permission
    self.cachePolicy = cachePolicy
    self.largePage = largePage
  }
}

/// Exact completion evidence returned after one joint device publication.
public struct GpuSharedVirtualDevicePublicationProof: Equatable, Sendable {
  public let consumer: GpuSharedVirtualConsumer
  public let pageBase: UInt64
  public let permission: GpuSharedVirtualPublicationPermission

  public init(
    consumer: GpuSharedVirtualConsumer, pageBase: UInt64,
    permission: GpuSharedVirtualPublicationPermission
  ) {
    self.consumer = consumer
    self.pageBase = pageBase
    self.permission = permission
  }
}

/// The device/IOMMU owner's half of one joint shared-virtual publication.
///
/// The memory owner deliberately does not know how a PRI response or ATS
/// grant becomes visible. The device owner supplying this function does. It
/// must treat the publication as one atomic operation: prepare the exact
/// device answer, invoke the shared-table closure exactly once, complete the
/// response/grant only after that table edit succeeded, and return proof
/// naming the same consumer, page and permission. Returning nil before
/// invoking the closure publishes nothing. Once the closure has succeeded the
/// operation is committed: the owner must not silently drop the answer and
/// leave the device fault outstanding.
///
/// The function is deliberately supplied already formed. This package does
/// not capture a mutable device object into an escaping closure in the
/// kernel: in a freestanding composition the production value is a
/// noncapturing machine-specific function or the composition's fixed
/// publication dispatch edge, never closure-boxed driver state.
public typealias GpuSharedVirtualDevicePublish = (
  GpuSharedVirtualDevicePublication, () -> Bool
) -> GpuSharedVirtualDevicePublicationProof?

/// The memory-owner result of one nonwaiting directed device-fault attempt.
public struct GpuSharedVirtualFaultAttempt: Equatable, Sendable {
  public let resolution: ObjectFaultResolution
  public let waitForMemory: Bool

  public init(resolution: ObjectFaultResolution, waitForMemory: Bool) {
    self.resolution = resolution
    self.waitForMemory = waitForMemory
  }
}

/// The higher kernel composition's directed memory-owner boundary for one
/// shared-virtual fault.
///
/// This protocol is how gpu-memory uses the section 13.5/13.12 memory owner
/// without importing `tarwin-mm/memory-kernel` upward into the GPU package.
/// A production machine implements the two operations by forwarding to its
/// pinned `KernelMemorySpace`, raw translation owner, fault director and (for
/// the second operation) pressure wait, converting consumer kind, address
/// space, device and PASID exactly, carrying object, object page, cache
/// policy and large-page evidence unchanged, and mapping read-only, writable
/// and executable publication permissions one-for-one. It must not weaken
/// the contract while adapting:
/// stale table epochs fail, write-and-execute is never serviced, publication
/// is the joint operation above, and a wait attempt publishes nothing.
///
/// `invalidateDevice` is supplied anew for each invocation and is not
/// escaping. Implementations forward it as the memory owner's device
/// invalidation hook; they must not store it or replace it with a second
/// driver-specific path.
public protocol GpuSharedVirtualDirectedMemoryOwner: ~Copyable {
  @_semantics("tarwin.context.sleepable")
  func serviceSharedVirtualDeviceFault(
    _ request: DevicePageRequest,
    publishDevice: @escaping GpuSharedVirtualDevicePublish,
    fileReadAhead: FileReadAheadContext?,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> GpuSharedVirtualFaultAttempt?

  @_semantics("tarwin.context.sleepable")
  func serviceSharedVirtualDeviceFaultWaitingForMemory(
    _ request: DevicePageRequest,
    publishDevice: @escaping GpuSharedVirtualDevicePublish,
    fileReadAhead: FileReadAheadContext?,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> ObjectFaultResolution?
}

/// Construction of the exact memory-manager request of one domain verdict.
///
/// This is deliberately a value-level rule separate from the machine borrow:
/// hardware services, tests and composition probes can compare the derived
/// `(device, PASID, memory-space, epoch)` tuple without fabricating memory
/// manager state. Nil is fail-closed evidence. In particular write and
/// execute are never both accepted: Tarwin mappings do not carry that
/// combination, and answering it as either access alone would give the device
/// authority the request did not prove.
public enum GpuSharedVirtualFaultRequest {
  @_semantics("tarwin.context.any")
  public static func make(
    domain: borrowing SvaDomain,
    objectProcess: UInt64,
    memorySpace: UInt64,
    pageTableEpoch: UInt64?,
    address: UInt64,
    access: SvaPagePermissions,
    kind: DevicePageRequestKind
  ) -> DevicePageRequest? {
    guard objectProcess != 0, memorySpace != 0, !access.isEmpty,
      access.rawValue & ~0x7 == 0, !(access.contains(.write) && access.contains(.execute)),
      let binding = domain.binding(forProcess: objectProcess), binding.phase == .bound,
      let epoch = pageTableEpoch, epoch != 0
    else { return nil }
    return DevicePageRequest(
      kind: kind, device: domain.group, pasid: binding.pasid, process: memorySpace,
      address: address, write: access.contains(.write), execute: access.contains(.execute),
      pageTableEpoch: epoch)
  }
}

/// The process-registry edge a GPU shared-virtual fault service needs.
///
/// `SvaDomain` bindings and consent records name the object-process identity
/// of the client. Memory bindings, translations and faults name the memory
/// manager's boot-local, generation-checked address-space identity (the
/// process's initial map). They are deliberately different identities: the
/// fault service may never treat a driver- or manager-restated process
/// number as an address-space name. A kernel composition implements this
/// lookup from its live process registry, answering nil when the object
/// process is dead, has no user address space, or is not the process the
/// registry still names.
public protocol GpuSharedVirtualMemorySpaceLookup: ~Copyable {
  @_semantics("tarwin.context.any")
  func gpuSharedMemorySpace(ofObjectProcess process: UInt64) -> UInt64?
}

/// Machine services needed to turn a device page request into the memory
/// manager's directed PRI/ATS fault.
///
/// The machine supplies the exact memory-space epoch for a binding through
/// `gpuSharedVirtualDeviceEpoch`, supplies the directed memory-owner
/// operation through `GpuSharedVirtualDirectedMemoryOwner`, and inherits the
/// fixed GPU invalidation table through `GpuSharedVirtualServiceMachine`.
/// Device translation invalidation used for copy-on-write, unmap, protect
/// and teardown is therefore the same registered IOMMU adapter surface as
/// process-memory revocation.
public protocol GpuSharedVirtualFaultServiceMachine: GpuSharedVirtualServiceMachine,
  GpuSharedVirtualDirectedMemoryOwner, GpuSharedVirtualMemorySpaceLookup
{
  /// The nonzero live page-table epoch of exactly `(device, pasid, process)`
  /// in the memory owner, or nil when that tuple has no live binding. This
  /// is a serialized memory-owner fact; implementations forward to the
  /// memory space rather than trusting device-domain state.
  @_semantics("tarwin.context.any")
  func gpuSharedVirtualDeviceEpoch(device: UInt64, pasid: UInt32, process: UInt64) -> UInt64?
}

extension GpuSharedVirtualFaultServiceMachine {
  /// Derive the exact authenticated memory-manager request for one device
  /// page record whose domain verdict already yielded an object process.
  ///
  /// Nil is fail-closed evidence, not a retryable memory fault: there is no
  /// live bound binding for the object process, the access is empty or uses
  /// bits outside PRI's read/write/execute vocabulary, the request asks for
  /// the architecturally forbidden write-and-execute combination, the object
  /// process has no live memory-space identity, or the memory manager has no
  /// nonzero epoch for the exact `(device, PASID, memory-space)` binding.
  ///
  /// The epoch is copied immediately before the directed attempt. The memory
  /// owner authenticates it again inside the attempt, so a request delayed
  /// across unbind and a later rebind of the same tuple is stale even when
  /// the copy raced the device-layer retirement.
  @_semantics("tarwin.context.any")
  public func gpuSharedVirtualDeviceRequest(
    domain: borrowing SvaDomain,
    objectProcess: UInt64,
    address: UInt64,
    access: SvaPagePermissions,
    kind: DevicePageRequestKind
  ) -> DevicePageRequest? {
    guard objectProcess != 0,
      let memorySpace = gpuSharedMemorySpace(ofObjectProcess: objectProcess), memorySpace != 0,
      let binding = domain.binding(forProcess: objectProcess)
    else { return nil }
    return GpuSharedVirtualFaultRequest.make(
      domain: domain, objectProcess: objectProcess, memorySpace: memorySpace,
      pageTableEpoch: gpuSharedVirtualDeviceEpoch(
        device: domain.group, pasid: binding.pasid, process: memorySpace),
      address: address, access: access, kind: kind)
  }

  private func gpuSharedVirtualResolution(
    _ resolution: ObjectFaultResolution, satisfies access: SvaPagePermissions
  ) -> Bool {
    if access.contains(.write) { return resolution.permission == .mapWritable }
    if access.contains(.execute) { return resolution.permission == .mapExecutable }
    return resolution.permission != .exception
  }

  /// Service one valid domain verdict through the production directed fault
  /// owner without entering a reclamation wait.
  ///
  /// True means the exact requested access is now published through the joint
  /// device/shared-table operation and may be reported as serviced to the
  /// hardware queue owner. False means the request must be failed: malformed
  /// or stale binding evidence, a memory-mapping refusal, backing failure,
  /// memory pressure that this nonwaiting entry cannot resolve, or a device
  /// publisher that did not complete exact publication evidence. There is no
  /// partial-success result because hardware service interfaces have only a
  /// service/fail answer; the directed memory owner has already unwound or
  /// refused any incomplete publication before false returns.
  ///
  /// `publishDevice` is the already formed device-owner operation. This
  /// package forwards the same function value; it does not copy mutable
  /// driver state into another closure context.
  @_semantics("tarwin.context.sleepable")
  public func serviceSharedVirtualDevicePage(
    domain: borrowing SvaDomain,
    objectProcess: UInt64,
    address: UInt64,
    access: SvaPagePermissions,
    kind: DevicePageRequestKind = .pageRequestInterface,
    publishDevice: @escaping GpuSharedVirtualDevicePublish,
    fileReadAhead: FileReadAheadContext? = nil
  ) -> Bool {
    guard
      let request = gpuSharedVirtualDeviceRequest(
        domain: domain, objectProcess: objectProcess, address: address,
        access: access, kind: kind),
      let attempt = serviceSharedVirtualDeviceFault(
        request, publishDevice: publishDevice, fileReadAhead: fileReadAhead,
        invalidateDevice: { device, pasid, base, size in
          invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
        }),
      !attempt.waitForMemory
    else { return false }
    return gpuSharedVirtualResolution(attempt.resolution, satisfies: access)
  }

  /// Service one valid domain verdict through the production directed fault
  /// owner, waiting for reclamation exactly as a processor fault does when
  /// backing restoration needs a frame and none is free.
  ///
  /// The memory lock is never held across the sleep. Each wake retries the
  /// still-unanswered device request as a fresh directed fault, so backing
  /// identity, mapping epoch, revocation state and large-page evidence are
  /// re-proven rather than carried across reclamation. The joint publisher is
  /// not invoked by attempts that end in memory pressure; its first
  /// invocation is the request's single publication attempt.
  ///
  /// False includes an inability to sleep in the current context, reclamation
  /// exhaustion and interruption as well as ordinary refusal. Compositions
  /// whose hardware service context cannot sleep must use
  /// `serviceSharedVirtualDevicePage` instead and must not fake success here.
  @_semantics("tarwin.context.sleepable")
  public func serviceSharedVirtualDevicePageWaitingForMemory(
    domain: borrowing SvaDomain,
    objectProcess: UInt64,
    address: UInt64,
    access: SvaPagePermissions,
    kind: DevicePageRequestKind = .pageRequestInterface,
    publishDevice: @escaping GpuSharedVirtualDevicePublish,
    fileReadAhead: FileReadAheadContext? = nil
  ) -> Bool {
    guard
      let request = gpuSharedVirtualDeviceRequest(
        domain: domain, objectProcess: objectProcess, address: address,
        access: access, kind: kind),
      let resolution = serviceSharedVirtualDeviceFaultWaitingForMemory(
        request, publishDevice: publishDevice, fileReadAhead: fileReadAhead,
        invalidateDevice: { device, pasid, base, size in
          invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
        })
    else { return false }
    return gpuSharedVirtualResolution(resolution, satisfies: access)
  }
}
