// Tarwin §29.3 step 3, "DeviceKit quiesces every device": the soft-reboot
// sequence's device step over the kernel's device registry (§19.1), the
// power plane and restart transition of §26.3 and the kernel's link to the
// DeviceKit manager (UP-041). Embedded-Swift compatible: nothing allocates,
// every table is in memory the caller pins.

import TarwinDevice
import TarwinPower
import TarwinPowerDevices
import TarwinUpdate

/// The tables a quiesce of up to `devices` devices works in, carved from
/// one range of memory the kernel keeps for soft reboot.
public struct SoftRebootQuiesceStorage {
  /// The most devices the registry may hold for a quiesce to be possible.
  public let devices: Int
  /// The most power dependencies beside the device tree's own.
  public let dependencies: Int
  let ids: UnsafeMutableBufferPointer<UInt64>
  let edges: UnsafeMutableBufferPointer<PowerEdge>
  let scratch: UnsafeMutableBufferPointer<Int>
  let order: UnsafeMutableBufferPointer<Int>
  let slots: UnsafeMutableBufferPointer<DeviceSleepSlot>
  let index: UnsafeMutableBufferPointer<Int32>

  private static func sizes(_ devices: Int, _ dependencies: Int) -> (
    edges: Int, scratch: Int, index: Int, bytes: Int
  )? {
    guard devices >= 0, dependencies >= 0, devices <= HardwareRegistry.maximumLimit,
      dependencies <= 1 << 20, let index = DevicePowerPlane.indexSlots(nodes: devices)
    else { return nil }
    let edges = devices + dependencies
    guard let scratch = suspendScratchCount(nodes: devices, edges: edges) else { return nil }
    var bytes = devices * MemoryLayout<UInt64>.stride
    bytes += edges * MemoryLayout<PowerEdge>.stride
    bytes += (scratch + devices) * MemoryLayout<Int>.stride
    bytes += devices * MemoryLayout<DeviceSleepSlot>.stride
    bytes += index * MemoryLayout<Int32>.stride
    return (edges, scratch, index, bytes)
  }

  /// Bytes of memory the tables need; nil when the counts are not ones a
  /// registry can have.
  public static func bytes(devices: Int, dependencies: Int) -> Int? {
    sizes(devices, dependencies)?.bytes
  }

  /// Nil when `memory` is too small or not aligned for a 64-bit word.
  public init?(devices: Int, dependencies: Int, memory: UnsafeMutableRawBufferPointer) {
    guard let sizes = Self.sizes(devices, dependencies), memory.count >= sizes.bytes,
      let base = memory.baseAddress, UInt(bitPattern: base) & 7 == 0
    else { return nil }
    self.devices = devices
    self.dependencies = dependencies
    var at = base
    func take<T>(_ count: Int, _ zero: T) -> UnsafeMutableBufferPointer<T> {
      let typed = at.bindMemory(to: T.self, capacity: count)
      typed.initialize(repeating: zero, count: count)
      at += count * MemoryLayout<T>.stride
      return UnsafeMutableBufferPointer(start: typed, count: count)
    }
    // Widest alignment first, so every table starts aligned.
    ids = take(devices, 0)
    edges = take(sizes.edges, PowerEdge(dependent: 0, provider: 0))
    scratch = take(sizes.scratch, 0)
    order = take(devices, 0)
    slots = take(devices, DeviceSleepSlot())
    index = take(sizes.index, -1)
  }
}

/// How the last quiesce ended.
public enum SoftRebootQuiesceEnd: Equatable, Sendable {
  /// Every device the registry holds answered that it is stopped, and the
  /// registry held the same devices from before the first was asked until
  /// after the last answered.
  case quiesced
  /// No plane of the registry's devices could be made: a hot-plug is being
  /// reconciled, the registry holds more devices than the storage is for,
  /// a supplied dependency names a device it does not hold, or the
  /// dependencies form a cycle. No device was asked anything.
  case noPlane
  /// The device with this registry identifier refused, did not answer in
  /// time, or could not be asked.
  case refused(device: UInt64)
  /// A device arrived or left while the others were being stopped.
  case registryChanged
  /// Every device was stopped and, the soft reboot having failed after
  /// that, every one was asked to run again and answered that it does.
  case resumed
}

/// What is kept of a quiesce that ended with devices still stopped.
struct QuiesceTransition: ~Copyable {
  var plane: DevicePowerPlane
  var shutdown: SystemShutdown
  var driver: DeviceSleepDriver
  /// After a quiesce that stopped every device: how many of the order's
  /// devices, from its start, have not been run again.
  var stopped = 0
}

/// DeviceKit as soft reboot uses it, for a kernel: `quiesceDevices` stops
/// every device of the registry through the DeviceKit manager, dependents
/// before the devices they depend on, with the reason `restart`.
///
/// A quiesce that does not end `quiesced` asks every device it had stopped
/// to run again, in the reverse order, before it returns; `devicesDown`
/// says how many did not, and `resumeDevices` asks those again. After a
/// quiesce that stopped every device, `resumeDevices` runs them all again,
/// for a soft reboot that failed later (UP-048).
public struct SoftRebootDeviceKit<Link: DeviceManagerLink & ~Copyable>: ~Copyable,
  SoftRebootDevices
{
  /// The kernel's registry, which outlives this value. It is read, never
  /// changed, and only on the thread that runs the soft reboot.
  let registry: UnsafePointer<HardwareRegistry>
  let extra: UnsafeBufferPointer<DevicePowerDependency>
  let storage: SoftRebootQuiesceStorage
  public let budget: DeviceSleepBudget
  public var link: Link
  private var held: QuiesceTransition?
  /// Nil until `quiesceDevices` has run.
  public private(set) var end: SoftRebootQuiesceEnd?
  /// Devices of the last quiesce that are not known to be running.
  public private(set) var devicesDown = 0
  /// How many devices the last quiesce covered.
  public private(set) var devicesAsked = 0
  /// How long the manager took in the last quiesce, on the link's clock;
  /// nil when no device was asked.
  public private(set) var times: DeviceSleepTimes?

  /// `extra` are the power dependencies DeviceKit's platform services know
  /// beside the device tree's (at most `storage.dependencies`); the memory
  /// behind it, `registry` and `storage` stay as they are while this value
  /// lives. `budget` bounds the wait for all devices to stop and for one
  /// to run again.
  public init?(
    registry: UnsafePointer<HardwareRegistry>,
    extra: UnsafeBufferPointer<DevicePowerDependency>, storage: SoftRebootQuiesceStorage,
    budget: DeviceSleepBudget, link: consuming Link
  ) {
    guard extra.count <= storage.dependencies else { return nil }
    self.registry = registry
    self.extra = extra
    self.storage = storage
    self.budget = budget
    self.link = link
  }

  public mutating func quiesceDevices() -> Bool {
    // Once devices are stopped for the jump nothing asks them again, and a
    // quiesce whose devices are not all back is finished first.
    guard end != .quiesced, held == nil else { return false }
    devicesDown = 0
    devicesAsked = 0
    times = nil
    guard
      case .snapshot(_, let count) = registry.pointee.change(deviceRoot: true, after: nil),
      count <= storage.devices, let indexSlots = DevicePowerPlane.indexSlots(nodes: count),
      indexSlots <= storage.index.count,
      let plane = DevicePowerPlane(
        registry: registry.pointee, extra: extra, devices: storage.ids, edges: storage.edges,
        index: UnsafeMutableBufferPointer(rebasing: storage.index[0..<indexSlots])),
      var shutdown = SystemShutdown(
        nodes: plane.nodes, dependencies: plane.dependencies, scratch: storage.scratch,
        order: storage.order),
      let requests = DeviceSleepRequests(plane: plane, slots: storage.slots)
    else {
      end = .noPlane
      return false
    }
    devicesAsked = plane.nodes
    var driver = DeviceSleepDriver(requests: requests, budget: budget)
    var failed = -1
    let registry = self.registry
    // The two device steps both drive the one driver and the one link.
    let result = withUnsafeMutablePointer(to: &driver) { driver in
      withUnsafeMutablePointer(to: &link) { link in
        shutdown.shutdown(
          .restart,
          sleep: { node in
            if driver.pointee.suspend(node: node, reason: .restart, link: &link.pointee) {
              return true
            }
            failed = node
            return false
          },
          // Every device answered. The devices are every device only if
          // none came or went meanwhile; otherwise the stopped ones are
          // brought back.
          platform: { _ in plane.isCurrent(registry.pointee) },
          resume: { node in
            driver.pointee.resume(node: node, reason: .restart, link: &link.pointee)
          })
      }
    }
    times = driver.times
    devicesDown = driver.requests.down
    switch result {
    case .finished(.accepted):
      end = .quiesced
      // Kept so that the devices can be run again if the jump is not made.
      let stopped = plane.nodes
      held = QuiesceTransition(
        plane: plane, shutdown: shutdown, driver: driver, stopped: stopped)
      return true
    case .finished(.platformRefused):
      end = .registryChanged
    case .finished(.deviceRefused):
      end = .refused(device: plane.device(at: failed) ?? 0)
    case .recovering, .busy:
      end = failed >= 0 ? .refused(device: plane.device(at: failed) ?? 0) : .registryChanged
      held = QuiesceTransition(plane: plane, shutdown: shutdown, driver: driver)
    }
    return false
  }

  /// Ask the devices the last quiesce left stopped to run again: after one
  /// that stopped them all, every device, the devices others depend on
  /// before their dependents; after one that failed, from the first that
  /// did not come back. True when none is left stopped by it: `devicesDown`
  /// then counts only devices that answered nothing at all, which the
  /// manager's supervisor restarts (DeviceKit.md section 8). False leaves
  /// the rest to be asked by the next call.
  public mutating func resumeDevices() -> Bool {
    guard var transition = held.take() else { return end != .quiesced }
    var finished = false
    if end == .quiesced {
      let order = storage.order
      finished = true
      while transition.stopped > 0 {
        guard
          transition.driver.resume(
            node: order[transition.stopped - 1], reason: .restart, link: &link)
        else {
          finished = false
          break
        }
        transition.stopped -= 1
      }
      if finished { end = .resumed }
    } else {
      let result = withUnsafeMutablePointer(to: &link) { link in
        withUnsafeMutablePointer(to: &transition.driver) { driver in
          transition.shutdown.recover(resume: { node in
            driver.pointee.resume(node: node, reason: .restart, link: &link.pointee)
          })
        }
      }
      if case .finished = result { finished = true }
    }
    times = transition.driver.times
    devicesDown = transition.driver.requests.down
    if finished { return true }
    held = consume transition
    return false
  }
}
