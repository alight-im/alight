import TarwinObserve
import TarwinProbe
import TarwinProbeEntries

/// The observation platform of a kernel that enters signed native probes
/// through its one boot-time `ProbeDispatcher` (PR-046). The architecture
/// composition supplies the dispatcher, the current CPU, the Monotonic clock
/// and the retired-instruction meter; this refinement supplies the one
/// `enterProbe` forwarding rule so no kernel composition writes its own.
public protocol KernelProbeDispatcherPlatform: KernelObserverPlatform {
  /// The kernel's dispatcher, in storage that outlives every hook point.
  var probeDispatcher: UnsafePointer<ProbeDispatcher> { get }
  /// The CPU the observed path is running on. Kernel threads do not migrate
  /// inside a hook report, so the answer is the hit's CPU for the whole call.
  func probeCPU() -> UInt64
}

extension KernelProbeDispatcherPlatform {
  @inlinable @inline(__always)
  public func enterProbe(
    image: UInt64, context: borrowing ProbeContext, packet: ProbePacket
  ) -> UInt64 {
    probeDispatcher.pointee.enter(
      image: image, cpu: probeCPU(), context: context, packet: packet)
  }
}
