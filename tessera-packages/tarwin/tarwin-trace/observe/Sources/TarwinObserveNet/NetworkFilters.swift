import TarwinNet
import TarwinObserve
import TarwinProbe
import TarwinTrace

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

/// The worker tokens of the two trace taps. Hook point identifiers are
/// positions in the hook directory, far below these.
@inline(__always)
private func networkTraceToken(_ direction: PacketFilterDirection) -> UInt64 {
  direction == .ingress ? UInt64.max : UInt64.max - 1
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
    let traceDirection: KernelNetworkDirection = direction == .ingress ? .ingress : .egress
    let attached = attachPacketFilter(hookToken: identifier, direction: direction) {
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
      case .mark(let mark):
        // A mark passes the packet and ends the worker's chain, so the
        // trace tap behind this filter never sees it: it is recorded here.
        observer.pointee.network(
          cpu: cpu(), interface: UInt64(context.interface), direction: traceDirection,
          transportProtocol: context.transportProtocol, byteCount: context.byteCount)
        return .mark(mark)
      }
    }
    // The trace tap stays behind every filter of its direction.
    if attached, detachPacketFilter(hookToken: networkTraceToken(direction)) {
      attachNetworkTrace(direction: direction, observer: observer, cpu: cpu)
    }
    return attached
  }

  /// Record this interface's network I/O in `direction` on the trace rings
  /// (section 28.2): one network record per packet that passed every packet
  /// filter of that direction, so an arriving packet a filter dropped and a
  /// departing packet that was dropped or redirected into a tunnel are not
  /// I/O of this interface. The trace service's composition attaches the
  /// tap on the network task when it enables the network trace kind and
  /// detaches it with `detachNetworkTrace` when it disables the kind, so an
  /// untraced interface has no handler and keeps its unfiltered paths.
  ///
  /// False, changing nothing, when the direction is already tapped or the
  /// worker's attachment bound is reached.
  @discardableResult
  public func attachNetworkTrace<Platform: KernelObserverPlatform>(
    direction: PacketFilterDirection,
    observer: UnsafePointer<KernelObserver<Platform>>, cpu: @escaping () -> UInt64
  ) -> Bool {
    let traceDirection: KernelNetworkDirection = direction == .ingress ? .ingress : .egress
    return attachPacketFilter(hookToken: networkTraceToken(direction), direction: direction) {
      context in
      observer.pointee.network(
        cpu: cpu(), interface: UInt64(context.interface), direction: traceDirection,
        transportProtocol: context.transportProtocol, byteCount: context.byteCount)
      return .pass
    }
  }

  /// Stop recording `direction`; false when it was not tapped.
  @discardableResult
  public func detachNetworkTrace(direction: PacketFilterDirection) -> Bool {
    detachPacketFilter(hookToken: networkTraceToken(direction))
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
