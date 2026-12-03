import TarwinNet
import TarwinObserve
import TarwinProbe

// The network worker owns the packet-filter and endpoint-filter sites
// (sections 21.3 and 27.3) and takes a handler per attachment; the probe
// machinery owns the hook points, verdict checking and native execution.
// These are what a kernel composition puts behind the worker's sites once a
// probe is armed at a packet or endpoint hook point: each packet the worker
// offers becomes one hit of that point, and the probe reads the packet only
// through the worker's bounded accessor.

/// The packet helper's read of a packet-filter context.
private let readPacketContext: ProbePacket.Reader = { owner, index, width, value in
  guard
    let found = owner.assumingMemoryBound(to: PacketFilterContext.self).pointee
      .read(at: index, width: width)
  else { return false }
  value.pointee = found
  return true
}

/// The packet helper's read of an endpoint-filter context.
private let readEndpointContext: ProbePacket.Reader = { owner, index, width, value in
  guard
    let found = owner.assumingMemoryBound(to: EndpointFilterContext.self).pointee
      .read(at: index, width: width)
  else { return false }
  value.pointee = found
  return true
}

extension NetWorker {
  /// Put the probe armed at packet hook point `identifier` behind this
  /// interface's ingress or egress. The point's identifier is the worker's
  /// hook token, so the same point cannot be attached twice and
  /// `detachPacketFilter(hookToken:)` with the identifier removes it.
  ///
  /// The composition attaches after the probe is armed and detaches, on the
  /// network task, before it unpublishes and drains the point; an interface
  /// with no armed filter therefore has no handler and pays nothing per
  /// packet. `observer` is the kernel's observer in its pinned storage and
  /// `cpu` names the CPU the network task is running on.
  ///
  /// False, changing nothing, when `identifier` names no registered point or
  /// one that is not a packet hook, or when the worker refuses the token.
  @discardableResult
  public func attachPacketProbe<Platform: KernelObserverPlatform>(
    point identifier: UInt64, direction: PacketFilterDirection,
    observer: UnsafePointer<KernelObserver<Platform>>, cpu: @escaping () -> UInt64
  ) -> Bool {
    guard let point = observer.pointee.point(identifier), point.pointee.hook == .packet
    else { return false }
    let probeDirection: ProbePacketDirection = direction == .ingress ? .ingress : .egress
    return attachPacketFilter(hookToken: identifier, direction: direction) {
      [unowned self] context in
      let decision = withUnsafePointer(to: context) { owner in
        observer.pointee.filterPacket(
          point, cpu: cpu(), interface: UInt64(context.interface), direction: probeDirection,
          byteCount: context.byteCount, transportProtocol: UInt64(context.transportProtocol),
          flow: context.flow,
          packet: ProbePacket(owner: UnsafeRawPointer(owner), reader: readPacketContext),
          redirectEndpointLive: { self.packetFilterRedirectEndpointValid($0) })
      }
      switch decision {
      case .pass: return .pass
      case .drop: return .drop
      case .redirect(let endpoint): return .redirect(endpoint)
      case .mark(let mark): return .mark(mark)
      }
    }
  }

  /// Put the probe armed at endpoint hook point `identifier` in front of
  /// `endpoint`: a packet demultiplexed to it is delivered only when the
  /// probe passes it. Attach and detach order is as for `attachPacketProbe`;
  /// `detachEndpointFilter(hookToken:)` with the identifier removes it, and
  /// the worker removes it when the endpoint object ends.
  ///
  /// False, changing nothing, when `identifier` names no registered point or
  /// one that is not an endpoint hook, or when the worker refuses the token
  /// or does not hold the endpoint.
  @discardableResult
  public func attachEndpointProbe<Platform: KernelObserverPlatform>(
    point identifier: UInt64, endpoint: UInt64,
    observer: UnsafePointer<KernelObserver<Platform>>, cpu: @escaping () -> UInt64
  ) -> Bool {
    guard let point = observer.pointee.point(identifier), point.pointee.hook == .endpoint
    else { return false }
    return attachEndpointFilter(hookToken: identifier, endpoint: endpoint) { context in
      let delivered = withUnsafePointer(to: context) { owner in
        observer.pointee.filterEndpoint(
          point, cpu: cpu(), endpoint: context.endpoint, byteCount: context.byteCount,
          transportProtocol: UInt64(context.transportProtocol), flow: context.flow,
          packet: ProbePacket(owner: UnsafeRawPointer(owner), reader: readEndpointContext))
      }
      return delivered ? .pass : .drop
    }
  }
}
