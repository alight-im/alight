import TarwinArchHostedMachine
import TarwinArchHostedNVMe
import TarwinDebugImage

#if os(macOS)
  import Darwin
#elseif os(Linux)
  import Glibc
#endif

// Tarwin.md sections 28.4 and 28.5 at the hosted machine boundary. A debug
// image cannot use the running system's drivers: it takes a controller or
// serial line over and polls it with every processor stopped. These adapters
// therefore expose the hosted devices' real register state to
// tarwin-trace's polled production writers rather than imitating a completed
// transfer in the port. The machine's manual counter is the bounded wait;
// the hosted controller's command engine decides when completion exists.

extension HostedSerialPort: @retroactive DebugSerialRegisters {
  /// Reads one byte-wide 16550 register. The debug driver names registers
  /// numerically, so this is the same device access as the early-console
  /// port without a second register file or shadow FIFO.
  public func load(_ register: UInt8) -> UInt8 {
    UInt8(truncatingIfNeeded: load(offset: UInt64(register), width: 1))
  }

  /// Writes one byte-wide 16550 register. Ordering is exactly the caller's:
  /// the adapter adds neither buffering nor a second transmitter ahead of
  /// the hosted UART.
  public func store(_ register: UInt8, _ value: UInt8) {
    store(offset: UInt64(register), width: 1, value: UInt64(value))
  }
}

/// `PolledDeviceAccess` over one hosted MMIO mapping.
///
/// The debug-image storage writers pass controller register addresses as
/// opaque bus addresses. Here `base` is the hosted machine's real device
/// mapping base and each access is routed back through `mmioLoad` or
/// `mmioStore`, so write-combining, removal-as-all-ones, register width
/// validation and device side effects remain the machine's behavior. An
/// address outside the mapping reads as all ones and drops stores rather
/// than reaching another device.
///
/// `stall(microseconds:)` converts the debug driver's bounded microsecond
/// quantum into machine counter nanoseconds. On a manual-counter machine it
/// advances time, allowing clocked device work such as an NVMe completion to
/// become due; on a host-counter machine it yields to the host scheduler.
/// The adapter never spins a host thread as a substitute for device time.
public struct HostedPolledDeviceAccess: PolledDeviceAccess, Sendable {
  public let machine: HostedMachine
  public let mapping: HostedDeviceMapping

  /// The base address a composition passes to the polled writer. Keeping it
  /// as a property prevents the writer's opaque arithmetic from being
  /// confused with an offset or a host pointer.
  public var registerBase: UInt64 { mapping.base }

  public init(machine: HostedMachine, mapping: HostedDeviceMapping) {
    self.machine = machine
    self.mapping = mapping
  }

  /// Reads `width` bytes at `address`, little-endian. Widths other than 1,
  /// 2 or 4, unaligned addresses and addresses outside the mapping are the
  /// absent-device answer because no valid polled-device access produced
  /// them.
  public func load(_ address: UInt64, width: UInt8) -> UInt32 {
    guard width == 1 || width == 2 || width == 4,
      address >= mapping.base,
      address - mapping.base <= mapping.byteCount,
      UInt64(width) <= mapping.byteCount - (address - mapping.base),
      let value = machine.mmioLoad(address, width: Int(width))
    else { return UInt32.max }
    return UInt32(truncatingIfNeeded: value)
  }

  /// Writes `width` bytes at `address`, little-endian. Invalid addresses go
  /// nowhere, exactly as a store outside a device window does on the hosted
  /// machine.
  public func store(_ address: UInt64, width: UInt8, _ value: UInt32) {
    guard width == 1 || width == 2 || width == 4,
      address >= mapping.base,
      address - mapping.base <= mapping.byteCount,
      UInt64(width) <= mapping.byteCount - (address - mapping.base)
    else { return }
    _ = machine.mmioStore(UInt64(value), to: address, width: Int(width))
  }

  /// One bounded wait quantum. A manual machine counter moves by the exact
  /// nanosecond conversion of `microseconds`; overflow saturates rather than
  /// wrapping time backwards. If that machine is host-clocked and refuses
  /// manual advancement, the thread yields and the caller's own bound still
  /// terminates the wait.
  public func stall(microseconds: UInt64) {
    let (converted, overflow) = microseconds.multipliedReportingOverflow(by: 1_000)
    let remaining = UInt64.max - machine.counter()
    let nanoseconds = overflow ? remaining : min(converted, remaining)
    if !machine.advanceCounter(by: nanoseconds) {
      #if os(macOS) || os(Linux)
        sched_yield()
      #endif
    }
  }
}

/// The whole DMA window as the polled writer's reserved work area.
///
/// The window is both contiguous host memory and contiguous device-visible
/// memory, so the work area's `base`/`bus` pair is exact rather than a
/// translation table maintained beside the controller. Nil when the window's
/// dense controller-page extent fails the production work-area contract.
public func hostedPolledWorkArea(_ window: HostedNVMeDmaWindow) -> PolledWorkArea? {
  PolledWorkArea(
    base: window.memory, bus: window.iovaBase, bytes: UInt64(window.exposedByteCount))
}

/// A standalone hosted NVM Express controller arranged for the debug
/// image's polled storage writer.
///
/// The composition reuses the same real controller, IOMMU domain, register
/// mapping and coherent window as the production-driver validation port.
/// What changes is the driver: constructing a writer resets the controller
/// and brings it up on the debug image's work-area queues, exactly as the
/// panic-time storage path does on hardware. The production NVMe driver's
/// access object remains available through `nvme` for tests that prove the
/// two epochs are distinct; nothing here aliases their queue memory.
public final class HostedDebugNVMeComposition: @unchecked Sendable {
  public let nvme: HostedNVMeDriverComposition
  public let access: HostedPolledDeviceAccess
  public let workArea: PolledWorkArea

  /// Builds a controller with `nvmePageCount` dense 4 KiB pages of coherent
  /// work memory. Nil unwinds the partial composition and publishes no
  /// writer. The small default execution and ready delays are machine-time
  /// delays, so validation remains deterministic on a manual counter.
  public init?(
    machine: HostedMachine,
    namespaces: [HostedNVMeNamespaceDescription],
    nvmePageCount: Int,
    device: UInt64 = 0x20,
    queueCapacity: Int = 4,
    iovaBase: UInt64 = 0x4000_0000,
    executionTicks: UInt64 = 100,
    readyTicks: UInt64 = 50
  ) {
    guard let nvme = HostedNVMeDriverComposition(
      machine: machine,
      namespaces: namespaces,
      nvmePageCount: nvmePageCount,
      device: device,
      queueCapacity: queueCapacity,
      iovaBase: iovaBase,
      executionTicks: executionTicks,
      readyTicks: readyTicks)
    else { return nil }
    let access = HostedPolledDeviceAccess(machine: machine, mapping: nvme.registers)
    guard let workArea = hostedPolledWorkArea(nvme.window) else {
      _ = nvme.teardown()
      return nil
    }
    self.nvme = nvme
    self.access = access
    self.workArea = workArea
  }

  /// Constructs the production polled NVMe writer over this composition.
  /// The writer itself performs controller reset, Identify validation,
  /// queue creation and partition admission; a nil result means the hosted
  /// device did not satisfy those production rules, not that the port hid a
  /// construction precondition.
  public func makeWriter(
    namespace: UInt32 = 1, partition: DumpPartition,
    limits: PolledLimits = PolledLimits()
  ) -> PolledNvme<HostedPolledDeviceAccess>? {
    PolledNvme(
      access: access, registers: access.registerBase, work: workArea,
      namespace: namespace, partition: partition, limits: limits)
  }

  /// Explicit end-of-validation teardown. As with the production-driver
  /// composition this blocks the requester before removing registers; the
  /// coherent window's destruction invalidates translation before memory is
  /// released.
  @discardableResult
  public func teardown() -> Bool {
    nvme.teardown()
  }
}
