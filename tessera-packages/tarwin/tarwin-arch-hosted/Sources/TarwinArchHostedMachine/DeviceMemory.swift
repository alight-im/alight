import KCore

/// A device's registers as the hosted machine reaches them: the device
/// model behind a range of device memory (section 19.3). Each call is one
/// access of exactly `width` bytes (1, 2, 4 or 8) at a naturally aligned
/// `offset` inside the range; the machine has checked both. Calls arrive
/// on whichever host thread made the access, several at once when several
/// CPUs touch the device: serializing them is the device's or its
/// driver's business, as it is on hardware.
public protocol HostedDeviceRegisters: AnyObject, Sendable {
  func load(offset: UInt64, width: Int) -> UInt64
  func store(offset: UInt64, width: Int, value: UInt64)
}

/// A device whose model has work that becomes due on the machine counter:
/// a command completing, a link finishing training or a power controller
/// actuating. The machine reads `hostedClockDeadline` after each register
/// access and invokes `advanceHostedClock` at a delivery point once that
/// deadline has passed. The device never needs a host thread of its own,
/// so device time remains exactly the machine counter, including a manual
/// one.
public protocol HostedClockedDeviceRegisters: HostedDeviceRegisters {
  /// The earliest counter tick at which the device has work, or nil when
  /// nothing is pending. Reading it may not change the device.
  var hostedClockDeadline: UInt64? { get }
  /// Runs the work due at `now` and raises whatever interrupts it causes.
  func advanceHostedClock(now: UInt64)
}

/// The earliest deadlines of the clocked devices a machine has met. Each
/// device carries one current heap entry; updates replace it logically by
/// generation rather than paying to remove the old node, so registering,
/// disarming and firing are logarithmic in the number of clocked devices
/// and a delivery point with nothing due is one atomic load.
final class HostedClockedDeviceSet: @unchecked Sendable {
  private struct Entry {
    var deadline: UInt64
    var generation: UInt64
    var identity: ObjectIdentifier
  }

  private struct WeakDevice {
    weak var device: (any HostedClockedDeviceRegisters)?
  }

  private let lock = HostMonitor()
  private var heap: [Entry] = []
  private var generations: [ObjectIdentifier: UInt64] = [:]
  private var deadlines: [ObjectIdentifier: UInt64] = [:]
  private var devices: [ObjectIdentifier: WeakDevice] = [:]
  private let nextDeadline = KernelAtomicUInt64(.max)

  var earliestDeadline: UInt64 { nextDeadline.loadAcquire() }

  private func less(_ first: Entry, _ second: Entry) -> Bool {
    first.deadline < second.deadline
  }

  private func siftUp(_ index0: Int) {
    var index = index0
    while index > 0 {
      let parent = (index - 1) / 2
      guard less(heap[index], heap[parent]) else { return }
      heap.swapAt(index, parent)
      index = parent
    }
  }

  private func siftDown(_ index0: Int) {
    var index = index0
    while true {
      let left = index * 2 + 1
      let right = left + 1
      var smallest = index
      if left < heap.count, less(heap[left], heap[smallest]) { smallest = left }
      if right < heap.count, less(heap[right], heap[smallest]) { smallest = right }
      guard smallest != index else { return }
      heap.swapAt(index, smallest)
      index = smallest
    }
  }

  private func popTop() {
    let last = heap.removeLast()
    guard !heap.isEmpty else { return }
    heap[0] = last
    siftDown(0)
  }

  private func current(_ entry: Entry) -> Bool {
    generations[entry.identity] == entry.generation
      && deadlines[entry.identity] == entry.deadline
      && devices[entry.identity]?.device != nil
  }

  /// Rebuilds when replacement entries have accumulated. At most one
  /// entry a device is current; because replacements amortize the rebuild,
  /// updates remain constant-time amortized plus their heap insertion.
  private func compact() {
    var compacted: [Entry] = []
    compacted.reserveCapacity(heap.count)
    for entry in heap {
      if current(entry) {
        compacted.append(entry)
      } else if devices[entry.identity]?.device == nil {
        generations.removeValue(forKey: entry.identity)
        deadlines.removeValue(forKey: entry.identity)
        devices.removeValue(forKey: entry.identity)
      }
    }
    heap = compacted
    guard heap.count > 1 else { return }
    for index in stride(from: heap.count / 2 - 1, through: 0, by: -1) {
      siftDown(index)
    }
  }

  /// Removes stale and dead entries at the heap head. Entries deeper in
  /// the heap cost nothing until they reach it.
  private func cleanHead() {
    while let first = heap.first {
      guard !current(first) else { return }
      if devices[first.identity]?.device == nil {
        generations.removeValue(forKey: first.identity)
        deadlines.removeValue(forKey: first.identity)
        devices.removeValue(forKey: first.identity)
      }
      popTop()
    }
  }

  private func publish() {
    cleanHead()
    nextDeadline.storeRelease(heap.first?.deadline ?? .max)
  }

  /// Installs the device's current deadline. True when the machine's
  /// earliest deadline moved sooner, in which case sleeping CPUs may have
  /// to recompute their waits. An unchanged deadline costs no heap work.
  func upsert(_ device: any HostedClockedDeviceRegisters, deadline: UInt64?) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let identity = ObjectIdentifier(device)
    if deadlines[identity] == deadline {
      publish()
      return false
    }
    cleanHead()
    let before = heap.first?.deadline ?? .max
    let generation = (generations[identity] ?? 0) &+ 1
    generations[identity] = generation
    if let deadline {
      deadlines[identity] = deadline
      devices[identity] = WeakDevice(device: device)
      heap.append(Entry(deadline: deadline, generation: generation, identity: identity))
      siftUp(heap.count - 1)
      // Two entries a device is already one too many; twice the mapping
      // bound gives replacements enough room to amortize their rebuild.
      if heap.count > 2 * HostedMachine.maximumDeviceMappings { compact() }
    } else {
      deadlines.removeValue(forKey: identity)
      devices.removeValue(forKey: identity)
    }
    publish()
    guard let deadline else { return false }
    return deadline < before
  }

  /// Takes the device at the head when its deadline has passed. The
  /// device is re-registered from the deadline it reports after it runs.
  func takeDue(now: UInt64) -> (any HostedClockedDeviceRegisters)? {
    lock.lock()
    defer { lock.unlock() }
    cleanHead()
    guard let first = heap.first, first.deadline <= now,
      let device = devices[first.identity]?.device
    else {
      publish()
      return nil
    }
    popTop()
    // This generation is consumed. Other nodes of the device are stale;
    // the post-advance upsert starts a fresh generation.
    generations.removeValue(forKey: first.identity)
    deadlines.removeValue(forKey: first.identity)
    publish()
    return device
  }
}

/// The memory attributes of a device mapping (section 19.3).
public enum HostedDeviceMemoryAttribute: Sendable {
  /// Device memory: every access reaches the device at once, in order.
  case device
  /// Write-combining, for frame-buffer-like apertures: stores may be held
  /// back and reach the device, in the order they were made, only when
  /// the buffer fills, at `mmioOrder`, at a load from the mapping, or
  /// when it is unmapped.
  case writeCombining
}

/// A range of kernel address space that reaches a device's registers.
public struct HostedDeviceMapping: Equatable, Sendable {
  public let base: UInt64
  public let byteCount: UInt64
  public let attribute: HostedDeviceMemoryAttribute
  let slot: Int
  let generation: UInt64
}

/// One mapping's state. Shared by the slot and by accesses in flight.
final class HostedDeviceWindow: @unchecked Sendable {
  static let combiningCapacity = 64
  let registers: any HostedDeviceRegisters
  let byteCount: UInt64
  let attribute: HostedDeviceMemoryAttribute
  let generation: UInt64
  private let lock = HostMonitor()
  private var held: [(offset: UInt64, width: Int, value: UInt64)] = []
  private var closed = false

  init(
    registers: any HostedDeviceRegisters, byteCount: UInt64,
    attribute: HostedDeviceMemoryAttribute, generation: UInt64
  ) {
    self.registers = registers
    self.byteCount = byteCount
    self.attribute = attribute
    self.generation = generation
    if attribute == .writeCombining { held.reserveCapacity(Self.combiningCapacity) }
  }

  /// Holds a write-combined store back. The lock is kept across a flush so
  /// stores reach the device in the order they were made.
  /// False, with nothing held, once the mapping has been closed.
  func combine(offset: UInt64, width: Int, value: UInt64) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if closed { return false }
    held.append((offset, width, value))
    if held.count == Self.combiningCapacity { drain() }
    return true
  }

  func flush() {
    lock.lock()
    drain()
    lock.unlock()
  }

  /// The unmap: what is held reaches the device and nothing is held again,
  /// so a store that found the mapping just before it went is refused
  /// rather than delivered at some later barrier.
  func close() {
    lock.lock()
    drain()
    closed = true
    lock.unlock()
  }

  private func drain() {
    for store in held { registers.store(offset: store.offset, width: store.width, value: store.value) }
    held.removeAll(keepingCapacity: true)
  }
}

/// The machine's device address space: a fixed number of equal slots above
/// `deviceMemoryBase`, so an address names its slot without a search.
final class HostedDeviceMemoryState: @unchecked Sendable {
  private let lock = HostMonitor()
  /// The slot table once allocated; zero before the first mapping.
  private let table = KernelAtomicUInt64(0)
  /// Free slots, oldest first, so an unmapped range is the last reused.
  private var free: [Int] = []
  private var freeHead = 0
  private var freeCount = 0
  private var generations: UInt64 = 0

  private var slots: UnsafeMutablePointer<HostedDeviceWindow?>? {
    UnsafeMutablePointer(bitPattern: UInt(table.loadAcquire()))
  }

  func allocate(_ make: (UInt64) -> HostedDeviceWindow) -> (slot: Int, window: HostedDeviceWindow)? {
    let capacity = HostedMachine.maximumDeviceMappings
    lock.lock()
    defer { lock.unlock() }
    if slots == nil {
      let storage = UnsafeMutablePointer<HostedDeviceWindow?>.allocate(capacity: capacity)
      storage.initialize(repeating: nil, count: capacity)
      free = Array(0..<capacity)
      freeCount = capacity
      table.storeRelease(UInt64(UInt(bitPattern: storage)))
    }
    guard freeCount > 0 else { return nil }
    let slot = free[freeHead]
    freeHead = (freeHead + 1) % capacity
    freeCount -= 1
    generations += 1
    return (slot, make(generations))
  }

  func release(_ slot: Int) {
    let capacity = HostedMachine.maximumDeviceMappings
    lock.lock()
    free[(freeHead + freeCount) % capacity] = slot
    freeCount += 1
    lock.unlock()
  }

  /// The slot's storage; the caller holds the slot's stripe.
  func entry(_ slot: Int) -> UnsafeMutablePointer<HostedDeviceWindow?>? {
    slots.map { $0 + slot }
  }

  deinit {
    if let slots {
      slots.deinitialize(count: HostedMachine.maximumDeviceMappings)
      slots.deallocate()
    }
  }
}

extension HostedMachine {
  /// Where device memory starts in the kernel half of the address space.
  public static let deviceMemoryBase: UInt64 = 0xFFFF_C000_0000_0000
  /// The address space each mapping is given; a range may not be larger.
  public static let maximumDeviceMappingBytes: UInt64 = 1 << 32
  public static let maximumDeviceMappings = 1024
  static let combiningMappingsPerThread = 16

  /// Publishes a clocked device's deadline after the device may have
  /// changed it. When it moved sooner than everything pending, wake the
  /// online CPUs so host-counter waits recompute their timeout. Arming or
  /// changing a device's time source is rare compared with the delivery
  /// points that consult the heap.
  func noteClockedDevice(_ device: any HostedClockedDeviceRegisters) {
    guard clockedDevices.upsert(device, deadline: device.hostedClockDeadline) else { return }
    interruptWaitCPUSet.forEach { index in
      let cpu = cpus[index]
      cpu.monitor.lock()
      cpu.monitor.broadcast()
      cpu.monitor.unlock()
    }
  }

  /// Runs every device whose deadline the counter has passed. With no
  /// deadline due this is one atomic load; each firing device costs its
  /// own model work plus bounded heap insertion for its next deadline.
  func advanceClockedDevices() {
    let now = counter()
    guard clockedDevices.earliestDeadline <= now else { return }
    while let device = clockedDevices.takeDue(now: now) {
      device.advanceHostedClock(now: now)
      // Re-register directly rather than waking here: a deadline produced
      // by firing the current earliest one cannot already have shortened
      // a wait that has not yet been entered.
      _ = clockedDevices.upsert(device, deadline: device.hostedClockDeadline)
    }
  }

  /// Notes the deadline after an access if this window's device has one.
  private func noteClockedDevice(afterAccessOf window: HostedDeviceWindow) {
    if let clocked = window.registers as? any HostedClockedDeviceRegisters {
      noteClockedDevice(clocked)
    }
  }

  /// Maps `byteCount` bytes of a device's registers into kernel address
  /// space with the given attributes. Device memory is data only: nothing
  /// executes from it. A user address space reaches a device through
  /// `HostedAddressSpace.mapDevice`, never through this mapping. Nil when the
  /// size is zero or larger than a mapping may be, or when every mapping
  /// is in use.
  public func mapDeviceMemory(
    _ registers: any HostedDeviceRegisters, byteCount: UInt64,
    attribute: HostedDeviceMemoryAttribute = .device
  ) -> HostedDeviceMapping? {
    guard byteCount > 0, byteCount <= Self.maximumDeviceMappingBytes,
      let (slot, window) = deviceMemory.allocate({
        HostedDeviceWindow(
          registers: registers, byteCount: byteCount, attribute: attribute, generation: $0)
      })
    else { return nil }
    let stripe = stripes[slot % stripes.count]
    stripe.lock()
    deviceMemory.entry(slot)?.pointee = window
    stripe.unlock()
    noteClockedDevice(afterAccessOf: window)
    return HostedDeviceMapping(
      base: Self.deviceMemoryBase + UInt64(slot) * Self.maximumDeviceMappingBytes,
      byteCount: byteCount, attribute: attribute, slot: slot, generation: window.generation)
  }

  /// Removes a mapping. Stores it still held back reach the device first;
  /// afterwards no access through its addresses reaches the device. An
  /// access of a `.device` mapping already inside the device model on
  /// another CPU may still be finishing when this returns. False when the mapping is not current.
  public func unmapDeviceMemory(_ mapping: HostedDeviceMapping) -> Bool {
    guard mapping.slot >= 0, mapping.slot < Self.maximumDeviceMappings,
      let entry = deviceMemory.entry(mapping.slot)
    else { return false }
    let stripe = stripes[mapping.slot % stripes.count]
    stripe.lock()
    guard let window = entry.pointee, window.generation == mapping.generation else {
      stripe.unlock()
      return false
    }
    entry.pointee = nil
    stripe.unlock()
    window.close()
    deviceMemory.release(mapping.slot)
    return true
  }

  /// The mapping behind one access, when the access is one the hardware
  /// would perform: a width of 1, 2, 4 or 8 bytes, naturally aligned,
  /// wholly inside a current mapping.
  private func deviceWindow(_ address: UInt64, width: Int) -> (HostedDeviceWindow, UInt64)? {
    guard width == 1 || width == 2 || width == 4 || width == 8,
      address & UInt64(width - 1) == 0, address >= Self.deviceMemoryBase
    else { return nil }
    let relative = address - Self.deviceMemoryBase
    let index = relative / Self.maximumDeviceMappingBytes
    guard index < UInt64(Self.maximumDeviceMappings), let entry = deviceMemory.entry(Int(index))
    else { return nil }
    let stripe = stripes[Int(index) % stripes.count]
    stripe.lock()
    let window = entry.pointee
    stripe.unlock()
    let offset = relative % Self.maximumDeviceMappingBytes
    guard let window, window.byteCount >= UInt64(width), offset <= window.byteCount - UInt64(width)
    else { return nil }
    return (window, offset)
  }

  /// One load of `width` bytes from device memory, zero-extended. Nil,
  /// with the device untouched, when the access is not valid.
  public func mmioLoad(_ address: UInt64, width: Int) -> UInt64? {
    guard let (window, offset) = deviceWindow(address, width: width) else { return nil }
    return deviceLoad(window, offset: offset, width: width)
  }

  /// One load through a mapping: what the mapping held back reaches the
  /// device first.
  func deviceLoad(_ window: HostedDeviceWindow, offset: UInt64, width: Int) -> UInt64 {
    if window.attribute == .writeCombining { window.flush() }
    let value = window.registers.load(offset: offset, width: width)
    noteClockedDevice(afterAccessOf: window)
    return width == 8 ? value : value & ((1 << UInt64(8 * width)) - 1)
  }

  /// One store of the low `width` bytes of `value` to device memory.
  /// False, with the device untouched, when the access is not valid.
  public func mmioStore(_ value: UInt64, to address: UInt64, width: Int) -> Bool {
    guard let (window, offset) = deviceWindow(address, width: width) else { return false }
    return deviceStore(value, window, offset: offset, width: width)
  }

  /// One store through a mapping. False once the mapping has been closed.
  func deviceStore(
    _ value: UInt64, _ window: HostedDeviceWindow, offset: UInt64, width: Int
  ) -> Bool {
    let truncated = width == 8 ? value : value & ((1 << UInt64(8 * width)) - 1)
    if window.attribute == .writeCombining {
      guard window.combine(offset: offset, width: width, value: truncated) else { return false }
      let record = hostedThreadRecord()
      if !record.combining.contains(where: { $0 === window }) {
        // A bounded list: a write-combining buffer may drain at any time,
        // so draining the ones remembered is always allowed.
        if record.combining.count == Self.combiningMappingsPerThread { mmioOrder() }
        record.combining.append(window)
      }
    } else {
      window.registers.store(offset: offset, width: width, value: truncated)
    }
    noteClockedDevice(afterAccessOf: window)
    return true
  }

  /// The ordering barrier: every write-combined store the calling thread
  /// made, through a kernel mapping or a user one, has reached its device
  /// when this returns.
  public func mmioOrder() {
    let record = hostedThreadRecord()
    guard !record.combining.isEmpty else { return }
    for window in record.combining {
      window.flush()
      noteClockedDevice(afterAccessOf: window)
    }
    record.combining.removeAll(keepingCapacity: true)
  }
}
