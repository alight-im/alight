// The on-target case `device.restart-under-load` (Tarwin.md §19.6, the §34.1
// Devices suite: driver restart under load with fault injection).
//
// A client keeps a virtio block device at full queue depth while the driver
// instance serving it is made to fail, again and again, at chosen points of a
// request's life. Nothing here models the device, the translation unit or the
// kernel: the function is QEMU's virtio-blk behind a PCI Express root port and
// an SMMUv3, the requests are accepted, published, kept and replayed by the
// block layer's `PortBlockQueue`, the failed instance is torn down by
// `HardwareRegistry.revoke` through the restart composition
// (`KernelDeviceRestarts`, `RestartTeardown`, `DeviceDataPaths`), its DMA
// domain is retired in the unit, the function is reset by `PciFunctionReset`
// (a real function-level reset), and the replacement instance is the virtio
// block driver library started from nothing. What the case owns is the
// machine glue a board port owns, the client, and a driver process's main
// loop, which dies by being dropped with everything it knew.
//
// The image also does what firmware does on a real machine: it gives the
// root port its bus numbers and memory window and places the function's
// BARs (conformance/check-device-restart-guest.sh starts the machine).

#if arch(arm64)

  import GuestPlatform
  import GuestSuite
  import TarwinBlock
  import TarwinBlockWire
  import TarwinDevice
  import TarwinDeviceKernel
  import TarwinDeviceRestartPaths
  import TarwinIPC
  import TarwinIoCompletion
  import TarwinNet
  import TarwinNetWire
  import VirtioBlockService
  import VirtioGuest

  // MARK: - Layout

  /// Bus addresses of the device's domain. Below the machine's memory, so a
  /// transfer the unit failed to translate would not land in the image.
  let restartIova: UInt64 = 0x1000_0000
  let restartSlots = 16
  let restartRingEntries = 32
  let restartChunks = 64
  let restartChunkSectors: UInt64 = 8
  private let restartGroup: UInt64 = 1
  private let restartPathName: UInt64 = 40
  let restartPortKoid: UInt64 = 7

  /// The memory the device may reach: the virtqueue, the driver's request
  /// headers, the vector lists and the client's data pages, one run of
  /// frames mapped at `restartIova`.
  struct RestartArena {
    static let descriptors = 0, available = 1, used = 2, headers = 3, lists = 4, data = 5
    static let pageCount = 5 + restartSlots
    let physical: UInt64

    init() {
      let bytes = Self.pageCount &* 4096
      let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 4096)
      pointer.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
      physical = UInt64(UInt(bitPattern: pointer))
    }
    func iova(page: Int, _ offset: UInt64 = 0) -> UInt64 {
      restartIova &+ UInt64(page) &* 4096 &+ offset
    }
    func inside(_ address: UInt64, _ bytes: UInt64) -> Bool {
      let length = UInt64(Self.pageCount) &* 4096
      return address >= restartIova && bytes <= length && address &- restartIova <= length &- bytes
    }
    /// Where the image finds what the device sees at `address`.
    func memory(_ address: UInt64) -> UInt64 { physical &+ (address &- restartIova) }
    func clear(page: Int) {
      UnsafeMutableRawPointer(bitPattern: UInt(physical) &+ UInt(page) &* 4096)!
        .initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
    }
  }

  func restartFill(_ address: UInt64, seed: UInt64) {
    let target = UnsafeMutablePointer<UInt8>(bitPattern: UInt(address))!
    guard seed != 0 else {
      for index in 0..<4096 { target[index] = 0 }
      return
    }
    var state = seed
    for index in 0..<4096 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      target[index] = UInt8(truncatingIfNeeded: state >> 24)
    }
  }
  /// Whether the page holds what `restartFill` writes for `seed` (zeros for
  /// a chunk never written).
  func restartHolds(_ address: UInt64, seed: UInt64) -> Bool {
    let source = UnsafeMutablePointer<UInt8>(bitPattern: UInt(address))!
    var state = seed
    for index in 0..<4096 {
      var expected: UInt8 = 0
      if seed != 0 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        expected = UInt8(truncatingIfNeeded: state >> 24)
      }
      if source[index] != expected { return false }
    }
    return true
  }
  func restartSlab<T: ~Copyable>(_ count: Int, _ make: () -> T)
    -> UnsafeMutableBufferPointer<T>
  {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    for index in 0..<count { (buffer.baseAddress! + index).initialize(to: make()) }
    return buffer
  }

  // MARK: - The function and what is above it

  /// Configuration access for the reset sequences.
  struct RestartResetBus: PciResetBus {
    let function: UInt64, bridge: UInt64
    func now() -> UInt64 { guestBootNanoseconds() }
    private func address(_ target: PciResetTarget) -> UInt64 {
      target == .function ? function : bridge
    }
    mutating func read32(_ target: PciResetTarget, _ offset: UInt32) -> UInt32? {
      // A function that does not answer reads as all ones on this host
      // bridge; no register a sequence reads holds that when it does.
      let value = guestRegisterRead32(address(target) &+ UInt64(offset))
      return value == .max && offset == 0 ? nil : value
    }
    mutating func write32(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt32) {
      guestRegisterWrite32(address(target) &+ UInt64(offset), value)
    }
    mutating func write16(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt16) {
      guestRegisterWrite16(address(target) &+ UInt64(offset), value)
    }
  }

  /// The disk function as the kernel holds it: its place on the bus, its
  /// isolation in the translation unit and its reset.
  final class RestartDisk {
    let function: UInt64, bridge: UInt64
    let requester: UInt32
    let translation: Translation
    let arena: RestartArena
    var windows: TransportWindows
    var bases: [UInt64]
    var isolation: Isolation?
    var reset: PciFunctionReset<RestartResetBus>
    var resetting = false
    var resets = 0
    var resetFailed = false
    /// False once the failed instance's register mappings are gone.
    var registersMapped = false

    init(
      function: UInt64, bridge: UInt64, requester: UInt32, translation: Translation,
      arena: RestartArena, windows: TransportWindows, bases: [UInt64], routes: PciResetRoutes
    ) {
      self.function = function
      self.bridge = bridge
      self.requester = requester
      self.translation = translation
      self.arena = arena
      self.windows = windows
      self.bases = bases
      reset = PciFunctionReset(
        bus: RestartResetBus(function: function, bridge: bridge), routes: routes)
    }

    func register(_ window: PciWindow, _ offset: UInt64) -> UInt64 {
      bases[Int(window.bar)] &+ window.offset &+ offset
    }
    var command: UInt32 { guestRegisterRead32(function &+ 4) & 0xffff }
    func setCommand(_ value: UInt16) { guestRegisterWrite16(function &+ 4, value) }
    /// The virtio device status, read through the kernel's own mapping.
    var status: UInt8 { guestRegisterRead8(register(windows.common, 20)) }

    /// A fresh domain for the next driver instance, holding the arena.
    func isolate(asid: UInt16) -> Bool {
      guard isolation == nil, let fresh = translation.isolate(stream: requester, asid: asid)
      else { return false }
      for page in 0..<RestartArena.pageCount {
        let offset = UInt64(page) &* 4096
        guard
          translation.map(
            fresh, iova: restartIova &+ offset, frame: arena.physical &+ offset, access: .both,
            readable: true)
        else { return false }
      }
      isolation = fresh
      registersMapped = true
      return true
    }
    func mask() -> Bool {
      // The pin is silenced; message interrupts were never enabled.
      setCommand(UInt16(truncatingIfNeeded: command) | 0x400)
      return true
    }
    func unmap() -> Bool {
      registersMapped = false
      return true
    }
    func retire() -> Bool {
      guard let old = isolation else { return true }
      // The requester is stopped before its translations go.
      setCommand(UInt16(truncatingIfNeeded: command) & ~0x4)
      for page in 0..<RestartArena.pageCount {
        let offset = UInt64(page) &* 4096
        guard translation.detach(old, iova: restartIova &+ offset, frame: arena.physical &+ offset)
        else { return false }
      }
      for page in 0..<RestartArena.pageCount {
        let offset = UInt64(page) &* 4096
        guard translation.drain(old, iova: restartIova &+ offset, frame: arena.physical &+ offset)
        else { return false }
      }
      guard translation.release(old) else { return false }
      isolation = nil
      return true
    }
    /// One step of the function-level reset; true once the function is back.
    func resetStep() -> Bool {
      let result: DeviceControlCompletion
      if resetting {
        result = reset.pollReset(.function)
      } else {
        result = reset.startReset(.function)
        resetting = true
      }
      switch result {
      case .complete:
        resetting = false
        resets &+= 1
        return true
      case .uncertain, .busy:
        return false
      case .unsupported, .fault:
        resetting = false
        resetFailed = true
        return false
      }
    }
  }

  /// The composition's group teardown for the disk.
  private struct RestartFence: GroupTeardown {
    let disk: RestartDisk
    mutating func maskInterrupts(group: UInt64) -> Bool { disk.mask() }
    mutating func revokeMaps(group: UInt64) -> Bool { disk.unmap() }
    mutating func retireDma(group: UInt64) -> Bool { disk.retire() }
    mutating func reset(group: UInt64) -> Bool { disk.resetStep() }
  }
  struct RestartNoTeardown: GroupTeardown {
    mutating func maskInterrupts(group: UInt64) -> Bool { true }
    mutating func revokeMaps(group: UInt64) -> Bool { true }
    mutating func retireDma(group: UInt64) -> Bool { true }
    mutating func reset(group: UInt64) -> Bool { true }
  }

  /// Does what firmware does: finds the root port and the virtio block
  /// function below it, numbers the port's bus, opens its memory window and
  /// places the function's BARs.
  private func restartEnumerate(
    _ context: inout CaseContext, machine: GuestDeviceMachine, translation: Translation,
    arena: RestartArena
  ) -> RestartDisk? {
    guard let port = restartOpenPort(&context, machine: machine) else { return nil }
    let function = machine.configuration &+ 1 << 20
    guard guestRegisterRead32(function) == 0x1042_1af4 else {
      context.fail("no modern virtio block function is below the root port")
      return nil
    }
    guestRegisterWrite16(function &+ 4, 0x400)
    var sizes = [UInt64](repeating: 0, count: 6)
    var bases = [UInt64](repeating: 0, count: 6)
    var cursor = port.window
    var index = 0
    while index < 6 {
      let register = function &+ 0x10 &+ UInt64(index) &* 4
      guestRegisterWrite32(register, .max)
      let low = guestRegisterRead32(register)
      let wide = low & 0x7 == 0x4
      var mask = UInt64(low & ~0xf)
      if wide {
        guestRegisterWrite32(register &+ 4, .max)
        mask |= UInt64(guestRegisterRead32(register &+ 4)) << 32
      } else {
        mask |= 0xffff_ffff_0000_0000
      }
      if low & 1 == 0, low & ~0xf != 0 {
        let size = ~mask &+ 1
        let place = (cursor &+ size &- 1) & ~(size &- 1)
        guard size <= port.windowBytes, place &+ size <= port.window &+ port.windowBytes else {
          context.fail("a BAR does not fit the port's window")
          return nil
        }
        guestRegisterWrite32(register, UInt32(truncatingIfNeeded: place))
        if wide { guestRegisterWrite32(register &+ 4, 0) }
        sizes[index] = size
        bases[index] = place
        cursor = place &+ size
      } else {
        guestRegisterWrite32(register, 0)
        if wide { guestRegisterWrite32(register &+ 4, 0) }
      }
      index &+= wide ? 2 : 1
    }
    return restartDisk(
      &context, function: function, bridge: port.address, requester: 0x100, sizes: sizes,
      bases: bases, translation: translation, arena: arena)
  }

  /// Does firmware's part for the root port: finds it, numbers the bus below
  /// it and opens its memory window. Returns the port's configuration
  /// address and the window it was given.
  func restartOpenPort(_ context: inout CaseContext, machine: GuestDeviceMachine)
    -> (address: UInt64, window: UInt64, windowBytes: UInt64)?
  {
    guard machine.firstBus == 0, machine.lastBus >= 1 else {
      context.fail("the host bridge has no second bus number")
      return nil
    }
    var port: UInt64 = 0
    for device in 0..<32 as Range<UInt64> {
      let address = machine.configuration &+ device << 15
      let identity = guestRegisterRead32(address)
      if identity != .max, guestRegisterRead32(address &+ 8) >> 16 == 0x0604 {
        port = address
        break
      }
    }
    guard port != 0 else {
      context.fail("the machine has no PCI Express root port")
      return nil
    }
    let window = (machine.windowBase &+ 0x80_0000 &+ 0xf_ffff) & ~0xf_ffff
    let windowBytes: UInt64 = 0x20_0000
    guard window &+ windowBytes <= machine.windowBase &+ machine.windowLength,
      (window &+ windowBytes) >> 32 == 0
    else {
      context.fail("the host bridge's memory window has no room for the port")
      return nil
    }
    guestRegisterWrite16(port &+ 4, 0)
    guestRegisterWrite32(port &+ 0x18, 0x0001_0100)  // primary 0, secondary 1, subordinate 1
    let base = UInt32(window >> 16) & 0xfff0
    let limit = UInt32((window &+ windowBytes &- 1) >> 16) & 0xfff0
    guestRegisterWrite32(port &+ 0x20, limit << 16 | base)
    guestRegisterWrite32(port &+ 0x24, 0x0000_fff0)  // no prefetchable window
    guestRegisterWrite16(port &+ 4, 0x6)
    return (port, window, windowBytes)
  }

  /// The disk function once its BARs hold addresses: memory decode on, its
  /// virtio windows and its reset routes read.
  func restartDisk(
    _ context: inout CaseContext, function: UInt64, bridge: UInt64, requester: UInt32,
    sizes: [UInt64], bases: [UInt64], translation: Translation, arena: RestartArena
  ) -> RestartDisk? {
    guestRegisterWrite16(function &+ 4, 0x402)

    var bytes = [UInt8](repeating: 0, count: 256)
    for offset in stride(from: 0, to: 256, by: 4) {
      let word = guestRegisterRead32(function &+ UInt64(offset))
      for byte in 0..<4 { bytes[offset &+ byte] = UInt8(truncatingIfNeeded: word >> UInt32(byte &* 8)) }
    }
    guard case .found(let windows) = discoverVirtioPci(bytes, sizes, 2) else {
      context.fail("the function's virtio capabilities were refused")
      return nil
    }
    // Every function on the port's secondary bus is this one.
    guard
      let routes = PciResetRoutes.discover(
        exclusiveBus: true, read: { guestRegisterRead32(function &+ UInt64($0)) }),
      context.expect(routes.functionLevel, "the function advertises function-level reset")
    else {
      context.fail("the function's reset routes could not be read")
      return nil
    }
    return RestartDisk(
      function: function, bridge: bridge, requester: requester, translation: translation,
      arena: arena, windows: windows, bases: bases, routes: routes)
  }

  // MARK: - A driver instance

  /// One process of the virtio block driver: what it negotiated, its
  /// virtqueue and its ends of the rings the kernel gave it. Dropping the
  /// object is the process dying.
  final class RestartDriver {
    let disk: RestartDisk
    let arena: RestartArena
    let notify: UInt64
    let capacity: UInt64, features: UInt64
    var epoch: UInt64 = 0
    var virtqueue: VirtioBlockReplayQueue
    var requests: RingEndpoint
    var completions: RingEndpoint
    /// Which request each header slot serves; 0 when free.
    var headerOwner = [UInt64](repeating: 0, count: restartSlots)
    /// Completions the device made that the kernel has not been told of.
    var held: [BlockCompletion] = []
    var taken = 0
    var refused = 0
    var lastHead = -1

    private init(
      disk: RestartDisk, notify: UInt64, capacity: UInt64, features: UInt64,
      virtqueue: consuming VirtioBlockReplayQueue, requests: consuming RingEndpoint,
      completions: consuming RingEndpoint
    ) {
      self.disk = disk
      arena = disk.arena
      self.notify = notify
      self.capacity = capacity
      self.features = features
      self.virtqueue = virtqueue
      self.requests = requests
      self.completions = completions
    }

    /// Start from nothing: negotiate, give the device a fresh virtqueue and
    /// declare the driver ready.
    static func start(disk: RestartDisk, rings: IoRingMapping) -> RestartDriver? {
      guard disk.registersMapped, disk.isolation != nil,
        let requests = rings.endpoint(completion: false, producer: false),
        let completions = rings.endpoint(completion: true, producer: true)
      else { return nil }
      let arena = disk.arena
      for page in [RestartArena.descriptors, RestartArena.available, RestartArena.used,
        RestartArena.headers]
      { arena.clear(page: page) }
      let common = disk.register(disk.windows.common, 0)
      let read: (UInt32, UInt32) -> UInt32 = { offset, width in
        let address = common &+ UInt64(offset)
        switch width {
        case 1: return UInt32(guestRegisterRead8(address))
        case 2: return UInt32(guestRegisterRead16(address))
        default: return guestRegisterRead32(address)
        }
      }
      let write: (UInt32, UInt32, UInt32) -> Void = { offset, width, value in
        let address = common &+ UInt64(offset)
        switch width {
        case 1: guestRegisterWrite8(address, UInt8(truncatingIfNeeded: value))
        case 2: guestRegisterWrite16(address, UInt16(truncatingIfNeeded: value))
        default: guestRegisterWrite32(address, value)
        }
      }
      disk.setCommand(0x406)
      let deadline = guestBootNanoseconds() &+ 2_000_000_000
      guard
        case .negotiated(let features) = negotiatePci(
          512, read, write, { guestBootNanoseconds() > deadline }),
        let virtqueue = VirtioBlockReplayQueue(count: restartRingEntries)
      else { return nil }
      let memory = QueueMemory(
        count: UInt32(restartRingEntries), descriptors: arena.iova(page: RestartArena.descriptors),
        available: arena.iova(page: RestartArena.available),
        used: arena.iova(page: RestartArena.used))
      guard case .offset(let doorbell) = setupPciQueue(0, memory, disk.windows, read, write) else {
        return nil
      }
      write(20, 1, 15)
      guard read(20, 1) == 15 else { return nil }
      let config = disk.register(disk.windows.config, 0)
      let capacity =
        UInt64(guestRegisterRead32(config)) | UInt64(guestRegisterRead32(config &+ 4)) << 32
      return RestartDriver(
        disk: disk, notify: disk.bases[Int(disk.windows.notify.bar)] &+ doorbell,
        capacity: capacity, features: features, virtqueue: virtqueue, requests: requests,
        completions: completions)
    }

    private func word16(_ page: Int, _ offset: UInt64) -> UInt64 {
      arena.physical &+ UInt64(page) &* 4096 &+ offset
    }

    /// Take up to `limit` requests off the kernel's ring and give them to
    /// the device. Returns how many it took.
    func pump(limit: Int) -> Int {
      var count = 0
      var record = RingRecord()
      let arena = self.arena
      while count < limit {
        guard let slot = headerOwner.firstIndex(of: 0) else { break }
        guard case .transferred = requests.pop(into: &record) else { break }
        let header = arena.iova(page: RestartArena.headers, UInt64(slot) &* 32)
        let prepared = prepareBlockIo(
          record, epoch: epoch, queue: 0, capacitySectors: capacity, features: features,
          header: header, status: header &+ 16,
          allows: { address, bytes, _ in arena.inside(address, bytes) },
          readVector: { address in
            guard arena.inside(address, 16) else { return nil }
            let entry = arena.memory(address)
            return BlockDmaVector(
              address: guestRegisterRead64(entry), bytes: guestRegisterRead32(entry &+ 8))
          })
        guard case .ready(let request) = prepared else {
          refused &+= 1
          continue
        }
        var first = -1
        let accepted = virtqueue.submit(
          request,
          storeHeader: { address, kind, sector in
            let target = arena.memory(address)
            guestRegisterWrite32(target, kind)
            guestRegisterWrite32(target &+ 4, 0)
            guestRegisterWrite64(target &+ 8, sector)
          },
          storeRange: { _, _, _, _ in },
          setStatus: { address, value in guestRegisterWrite8(arena.memory(address), value) },
          descriptor: { index, address, length, flags, next in
            if first < 0 { first = index }
            let entry = arena.physical &+ UInt64(index) &* 16
            guestRegisterWrite64(entry, address)
            guestRegisterWrite32(entry &+ 8, length)
            guestRegisterWrite16(entry &+ 12, flags)
            guestRegisterWrite16(entry &+ 14, next)
          },
          putAvailable: { position, head in
            guestRegisterWrite16(
              arena.physical &+ 4096 &+ 4 &+ UInt64(position) &* 2, head)
          },
          releaseAvailable: { index in guestRegisterWrite16(arena.physical &+ 4096 &+ 2, index) })
        guard accepted else {
          refused &+= 1
          continue
        }
        lastHead = first
        headerOwner[slot] = request.id
        count &+= 1
        taken &+= 1
      }
      return count
    }
    func kick() { guestRegisterWrite16(notify, 0) }
    /// Point the newest request's first descriptor outside the domain: the
    /// driver error that makes the device reach for memory it was not given.
    func corruptNewest() -> Bool {
      guard lastHead >= 0 else { return false }
      guestRegisterWrite64(arena.physical &+ UInt64(lastHead) &* 16, 0x7000_0000)
      return true
    }

    /// Collect what the device finished.
    func reap() -> Int {
      var count = 0
      let arena = self.arena
      let usedPage = arena.physical &+ 2 &* 4096
      while let completion = virtqueue.poll(
        acquire: { guestRegisterRead16(usedPage &+ 2) },
        head: { guestRegisterRead32(usedPage &+ 4 &+ UInt64($0) &* 8) },
        written: { guestRegisterRead32(usedPage &+ 8 &+ UInt64($0) &* 8) },
        readStatus: { guestRegisterRead8(arena.memory($0)) })
      {
        if let slot = headerOwner.firstIndex(of: completion.id) { headerOwner[slot] = 0 }
        held.append(completion)
        count &+= 1
      }
      return count
    }
    /// Tell the kernel of what was collected.
    func acknowledge() -> Int {
      var count = 0
      while !held.isEmpty {
        guard case .transferred = completions.push(held[0].record()) else { break }
        held.removeFirst()
        count &+= 1
      }
      return count
    }
  }

  // MARK: - The kernel side

  /// The kernel's ends of one instance's ring pair.
  final class RestartKernelRings {
    var requests: RingEndpoint
    var completions: RingEndpoint
    init?(_ rings: IoRingMapping) {
      guard let requests = rings.endpoint(completion: false, producer: true),
        let completions = rings.endpoint(completion: true, producer: false)
      else { return nil }
      self.requests = requests
      self.completions = completions
    }
  }

  struct RestartPorts: IoPorts, ~Copyable {
    var port: CompletionPort
    var references = 0
    mutating func retainPort(_ name: UInt64) -> Bool {
      guard name == restartPortKoid else { return false }
      references &+= 1
      return true
    }
    mutating func withLockedPort(_ name: UInt64, _ visit: (inout CompletionPort) -> Void) {
      if name == restartPortKoid { visit(&port) }
    }
    mutating func wakePort(_ name: UInt64, count: Int) {}
    mutating func releasePort(_ name: UInt64) { references &-= 1 }
  }

  /// The block layer of the machine as the restart composition reaches it.
  final class RestartMachine: DeviceDataPathMachine {
    let queue: UnsafeMutablePointer<PortBlockQueue>
    let path: UInt64
    var attached = false
    var resumes = 0, ends = 0, gaps = 0, diagnostics = 0, foreign = 0
    var reports: [DeviceRestartReport] = []
    var lastEpoch: UInt64 = 0

    init(queue: UnsafeMutablePointer<PortBlockQueue>, path: UInt64) {
      self.queue = queue
      self.path = path
    }
    func now() -> UInt64 { guestBootNanoseconds() / 1_000_000 }
    func withBlockQueue(_ name: UInt64, _ body: (inout PortBlockQueue) -> Bool) -> Bool {
      guard name == path else {
        foreign &+= 1
        return false
      }
      return body(&queue.pointee)
    }
    func blockAttached(_ name: UInt64) -> Bool { name == path && attached }
    func blockResumed(_ name: UInt64) { resumes &+= 1 }
    func blockEnded(_ name: UInt64) { ends &+= 1 }
    func withInterface(_ name: UInt64, _ body: (inout InterfaceRegistration) -> Bool) -> Bool {
      foreign &+= 1
      return false
    }
    func withTransmitQueue(
      _ name: UInt64,
      _ body: (inout InterfaceTxQueue, (UInt64, UInt64, TxDisposition) -> Void) -> Bool
    ) -> Bool {
      foreign &+= 1
      return false
    }
    func withReceiveQueue(
      _ name: UInt64, queue: UInt32, _ body: (inout InterfaceRxQueue, (UInt64) -> Void) -> Bool
    ) -> Bool {
      foreign &+= 1
      return false
    }
    func networkAttached(_ name: UInt64) -> Bool { false }
    func networkResumed(_ name: UInt64) { foreign &+= 1 }
    func networkEnded(_ name: UInt64) { foreign &+= 1 }
    func signalStreamGap(group: UInt64) -> Bool {
      gaps &+= 1
      return true
    }
    func report(_ diagnostic: DeviceDiagnostic) { diagnostics &+= 1 }
    func resumed(group: UInt64, epoch: UInt64, report: DeviceRestartReport) {
      lastEpoch = epoch
      reports.append(report)
    }
  }

  /// The client of the block device and its model of what the disk holds.
  private final class RestartClient {
    struct Operation {
      var id: UInt64 = 0
      var serial: UInt64 = 0
      var chunk = 0
      var write = false
      /// What the chunk held when the operation was accepted (for a read)
      /// or holds once it completes (for a write).
      var seed: UInt64 = 0
    }
    let arena: RestartArena
    var operations = [Operation](repeating: Operation(), count: restartSlots)
    var chunkSeed = [UInt64](repeating: 0, count: restartChunks)
    var chunkBusy = [Bool](repeating: false, count: restartChunks)
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    var serial: UInt64 = 0
    var outstanding = 0
    var completed = 0
    var errors = 0, wrongData = 0, unknown = 0, shortResults = 0
    /// Acceptance order as the driver's ring shows it.
    var publishedEpoch: UInt64 = 0
    var publishedSerial: UInt64 = 0
    var outOfOrder = 0
    var unknownPublished = 0
    var replayed = 0

    init(arena: RestartArena) { self.arena = arena }
    func random() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
    func data(_ slot: Int) -> UInt64 {
      arena.physical &+ UInt64(RestartArena.data &+ slot) &* 4096
    }
    func slot(of id: UInt64) -> Int? {
      guard id != 0 else { return nil }
      for index in 0..<restartSlots where operations[index].id == id { return index }
      return nil
    }
    /// The vector list of `id`, as the block layer publishes it, noting the
    /// order requests reach the driver in.
    func payload(_ id: UInt64, _ epoch: UInt64) -> BlockPayload? {
      guard let slot = slot(of: id) else {
        unknownPublished &+= 1
        return nil
      }
      let serial = operations[slot].serial
      if epoch != publishedEpoch {
        publishedEpoch = epoch
        publishedSerial = 0
      }
      if serial <= publishedSerial { outOfOrder &+= 1 }
      publishedSerial = serial
      return BlockPayload(list: arena.iova(page: RestartArena.lists, UInt64(slot) &* 16), vectors: 1)
    }
  }

  // MARK: - device.restart-under-load

  private enum RestartFault: Int {
    /// Requests the kernel published that the driver never took.
    case unread = 0
    /// Requests the device holds.
    case inFlight
    /// Requests the device finished and the driver did not report.
    case unacknowledged
    /// A driver that stopped serving.
    case hung
    /// A driver whose device reached outside its domain.
    case dmaFault
  }

  private func restartUnderLoad(_ context: inout CaseContext) {
    guard guestLowPowerPrepare() else { return context.fail("the machine has no boot clock") }
    guard let machine = guestDeviceMachine(unit: "arm,smmu-v3") else {
      return context.fail("the machine has no SMMUv3 in front of its PCI host bridge")
    }
    guard let translation = Translation(machine: machine, allRequestersBlocked: true) else {
      return context.fail("the translation unit did not start")
    }
    let arena = RestartArena()
    guard let disk = restartEnumerate(&context, machine: machine, translation: translation, arena: arena)
    else { return }

    // The kernel's registry, restart table, path table and block queue.
    guard let registryBytes = HardwareRegistry.storageBytes(limit: 1) else {
      return context.fail("the hardware registry could not be sized")
    }
    let registryStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: registryBytes, alignment: 16)
    guard var registry = HardwareRegistry(limit: 1, storage: registryStorage) else {
      return context.fail("the hardware registry could not be built")
    }
    let devices = UnsafeMutableBufferPointer<HardwareDevice>.allocate(capacity: 1)
    var apertures = MmioApertureList()
    let registerBar = Int(disk.windows.common.bar)
    apertures.append(
      MmioAperture(
        range: DeviceRange(base: disk.bases[registerBar], length: 0x4000), frameBuffer: false))
    devices.baseAddress!.initialize(
      to: HardwareDevice(
        location: .pci(segment: 0, requester: UInt16(disk.requester)), parent: nil,
        stable: StableDeviceID(high: 0x7465_7373, low: UInt64(disk.requester)),
        identity: 0x1042_1af4, deviceClass: 0x010000, group: restartGroup, mmio: apertures,
        wiredInterrupts: 0, powerStates: 1, wakeCapable: false))
    var noTeardown = RestartNoTeardown()
    guard
      registry.stage(
        UnsafeBufferPointer(devices), replaced: UnsafeBufferPointer(start: nil, count: 0),
        reason: .orderly), registry.commit(&noTeardown),
      let node = registry.snapshotNode(at: 0)
    else { return context.fail("the registry did not take the device") }

    let restartStorage = UnsafeMutablePointer<KernelDeviceRestarts>.allocate(capacity: 1)
    let pathStorage = UnsafeMutablePointer<DeviceDataPaths>.allocate(capacity: 1)
    let queue = UnsafeMutablePointer<PortBlockQueue>.allocate(capacity: 1)
    guard
      let restartTable = KernelDeviceRestarts(
        records: restartSlab(4) { DeviceRestartRecord() },
        groupIndex: UnsafeMutableBufferPointer<Int>.allocate(capacity: 8),
        nodeIndex: UnsafeMutableBufferPointer<Int>.allocate(capacity: 8)),
      let pathTable = DeviceDataPaths(
        records: restartSlab(4) { DeviceDataPathRecord() },
        groupIndex: UnsafeMutableBufferPointer<Int>.allocate(capacity: 8))
    else { return context.fail("the restart tables could not be built") }
    restartStorage.initialize(to: restartTable)
    pathStorage.initialize(to: pathTable)
    let restarts = UnsafePointer(restartStorage)
    let paths = UnsafePointer(pathStorage)

    // The first driver instance: its lease, its domain, its rings.
    var owner: UInt64 = 0x100
    var asid: UInt16 = 1
    guard
      var lease = registry.assign(
        deviceRoot: true, node: node.id, process: owner, isolate: { _, _ in disk.isolate(asid: asid) })
    else { return context.fail("the slot could not be assigned") }

    func rings() -> IoRingMapping? {
      let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
      return IoRingMapping(initializing: memory, count: 64, stride: 64)
    }
    guard let firstRings = rings(), var kernel = RestartKernelRings(firstRings) else {
      return context.fail("the device rings could not be built")
    }
    guard
      var driver = RestartDriver.start(
        disk: disk, rings: firstRings) as RestartDriver?
    else { return context.fail("the driver could not start the device") }
    let sectors = driver.capacity
    guard
      context.expect(
        sectors >= UInt64(restartChunks) &* restartChunkSectors,
        "the disk holds the case's blocks"),
      let limits = BlockLimits(
        capacity: sectors, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
        discard: false, zero: false, readOnly: false),
      let blockQueue = PortBlockQueue(
        limits: limits, queueCount: 1, depth: 8,
        slots: restartSlab(restartSlots) { BlockPortSlot() }),
      let port = CompletionPort(storage: restartSlab(64) { PortSlot() })
    else { return context.fail("the block queue could not be built") }
    queue.initialize(to: blockQueue)
    var ports = RestartPorts(port: port)
    let blockMachine = RestartMachine(queue: queue, path: restartPathName)
    var hardware = DeviceDataPathHardware(paths: paths, machine: blockMachine)
    guard let path = paths.pointee.attachBlock(group: restartGroup, name: restartPathName) else {
      return context.fail("the block path could not be attached")
    }
    let budget = paths.pointee.budget(of: restartGroup) ?? .other(100)
    guard
      context.expect(
        restarts.pointee.admit(lease, koid: owner, budget: budget, hardware: &hardware) == .tracked,
        "the first driver instance is tracked")
    else { return }
    driver.epoch = queue.pointee.epoch

    let client = RestartClient(arena: arena)
    let randomOperations = 320
    let totalOperations = randomOperations &+ restartChunks
    var refusedSubmits = 0
    var staleAccepted = 0, releaseFailures = 0

    /// The client asks for one more operation, when it has a free buffer
    /// and a chunk nothing else is using.
    func submit() -> Bool {
      guard Int(client.serial) < totalOperations,
        let slot = client.operations.firstIndex(where: { $0.id == 0 })
      else { return false }
      var chunk = -1
      var write = false
      if Int(client.serial) < randomOperations {
        for _ in 0..<8 {
          let candidate = Int(client.random() >> 8) % restartChunks
          if !client.chunkBusy[candidate] {
            chunk = candidate
            break
          }
        }
        write = client.random() >> 8 & 3 != 0
      } else {
        // The closing pass reads every chunk back.
        chunk = Int(client.serial) &- randomOperations
        if client.chunkBusy[chunk] { chunk = -1 }
      }
      guard chunk >= 0 else { return false }
      var operation = RestartClient.Operation()
      operation.serial = client.serial &+ 1
      operation.chunk = chunk
      operation.write = write
      if write {
        operation.seed = client.random() | 1
        restartFill(client.data(slot), seed: operation.seed)
      } else {
        operation.seed = client.chunkSeed[chunk]
        let target = UnsafeMutablePointer<UInt8>(bitPattern: UInt(client.data(slot)))!
        for index in 0..<4096 { target[index] = 0xee }
      }
      let list = arena.physical &+ UInt64(RestartArena.lists) &* 4096 &+ UInt64(slot) &* 16
      guestRegisterWrite64(list, arena.iova(page: RestartArena.data &+ slot))
      guestRegisterWrite32(list &+ 8, 4096)
      guestRegisterWrite32(list &+ 12, 0)
      let id = queue.pointee.submit(
        BlockCommand(
          op: write ? .write : .read, lba: UInt64(chunk) &* restartChunkSectors,
          blocks: restartChunkSectors, qos: .standard, queue: 0),
        object: 9, key: operation.serial, port: restartPortKoid, ports: &ports)
      guard id != 0 else {
        refusedSubmits &+= 1
        return false
      }
      operation.id = id
      client.operations[slot] = operation
      client.chunkBusy[chunk] = true
      if write { client.chunkSeed[chunk] = operation.seed }
      client.serial &+= 1
      client.outstanding &+= 1
      return true
    }
    /// The block layer hands the driver what it may.
    func publish() -> Int {
      var count = 0
      while case .ring(.transferred) = queue.pointee.publish(
        queue: 0, payload: { client.payload($0, $1) }, ring: &kernel.requests)
      { count &+= 1 }
      return count
    }
    /// The block layer takes the driver's answers and completes the
    /// client's operations on its port.
    func complete() {
      var record = RingRecord()
      while case .transferred = kernel.completions.pop(into: &record) {
        guard let id = queue.pointee.receive(queue: 0, record: record) else {
          staleAccepted &+= 1
          continue
        }
        if !queue.pointee.release(
          id: id, at: guestBootNanoseconds(), ports: &ports, retireBuffers: { _ in true })
        {
          releaseFailures &+= 1
        }
      }
      while let packet = ports.port.take() {
        var found = -1
        for index in 0..<restartSlots
        where client.operations[index].id != 0 && client.operations[index].serial == packet.key {
          found = index
        }
        guard found >= 0 else {
          client.unknown &+= 1
          continue
        }
        let operation = client.operations[found]
        if packet.error != 0 { client.errors &+= 1 }
        if packet.result0 != 4096 { client.shortResults &+= 1 }
        if !operation.write, !restartHolds(client.data(found), seed: operation.seed) {
          client.wrongData &+= 1
        }
        client.operations[found] = RestartClient.Operation()
        client.chunkBusy[operation.chunk] = false
        client.outstanding &-= 1
        client.completed &+= 1
      }
    }
    /// Events the unit recorded: how many, and whether each one named the
    /// disk reaching outside its domain.
    func events() -> (count: Int, exact: Bool) {
      var count = 0
      var exact = true
      while count < 1024 {
        switch translation.event() {
        case .empty: return (count, exact)
        case .event(let event, let lost):
          count &+= 1
          if lost || event.stream != disk.requester || event.kind != .outsideDomain {
            exact = false
          }
        default: return (count &+ 1, false)
        }
      }
      return (count, false)
    }

    // What every restart has to show.
    var restartsDone = 0
    var loadAtFailure = Int.max
    var teardownHeld = true, deviceQuiet = true, nothingLeaked = true, acceptedMeanwhile = true
    var resumedInOrder = true, reported = true, withinBudget = true, staleRefused = true
    var faultSeen = true, epochsAdvance = true, leasesAdvance = true
    var slowest: UInt64 = 0
    var live = true

    /// The instance fails as `fault` says, the kernel tears it down and a
    /// replacement takes over. False when the machine did not get there.
    func restart(_ fault: RestartFault) -> Bool {
      // Bring the load to the point the fault is injected at.
      let deadline = guestBootNanoseconds() &+ 5_000_000_000
      while client.outstanding < 8, submit() {}
      _ = publish()
      switch fault {
      case .unread:
        break
      case .inFlight, .hung:
        _ = driver.pump(limit: 8)
        driver.kick()
      case .unacknowledged:
        _ = driver.pump(limit: 8)
        driver.kick()
        while driver.reap() == 0, driver.held.isEmpty {
          if guestBootNanoseconds() > deadline { return false }
          guestRelax()
        }
      case .dmaFault:
        guard driver.pump(limit: 8) > 0, driver.corruptNewest() else { return false }
        driver.kick()
        var seen = events()
        while seen.count == 0 {
          if guestBootNanoseconds() > deadline { break }
          guestRelax()
          seen = events()
        }
        if seen.count == 0 || !seen.exact { faultSeen = false }
      }
      loadAtFailure = min(loadAtFailure, client.outstanding)
      let outstanding = client.outstanding
      let completedBefore = client.completed
      let oldEpoch = queue.pointee.epoch
      let oldLease = lease
      let expected: DriverFailure
      switch fault {
      case .hung:
        expected = .hung
        _ = restarts.pointee.fail(group: restartGroup, failure: .hung)
      case .dmaFault:
        expected = .dmaFault
        _ = restarts.pointee.fail(group: restartGroup, failure: .dmaFault)
      default:
        expected = .terminated
      }
      // The process is gone, with its virtqueue and everything it had taken.
      var stale: UInt64 = 0
      for index in 0..<restartSlots where driver.headerOwner[index] != 0 {
        stale = driver.headerOwner[index]
      }
      blockMachine.attached = false

      var teardown = RestartTeardown(
        restarts: restarts, inner: RestartFence(disk: disk), hardware: hardware)
      while !registry.revoke(oldLease, deviceRoot: true, provider: &teardown) {
        if disk.resetFailed || guestBootNanoseconds() > deadline { return false }
        guestRelax()
      }
      // Fenced: requests kept, device reset and silent, nothing completed.
      if restarts.pointee.phase(of: restartGroup) != .awaitingReplacement
        || paths.pointee.phase(of: path) != .kept || registry.holds(oldLease)
      {
        teardownHeld = false
      }
      if disk.status != 0 || disk.command & 0x4 != 0 || disk.isolation != nil
        || disk.registersMapped
      {
        deviceQuiet = false
      }
      complete()
      if client.completed != completedBefore || client.outstanding != outstanding
        || publish() != 0
      {
        nothingLeaked = false
      }
      // The client goes on asking; its requests wait behind the kept ones.
      if client.outstanding < restartSlots, Int(client.serial) < randomOperations, !submit() {
        acceptedMeanwhile = false
      }
      // Whatever the dead instance's device did before the reset is over;
      // the unit holds nothing against the stream but the injected fault.
      _ = events()

      // The replacement: a new process, lease, domain and rings.
      owner &+= 1
      asid &+= 1
      guard
        let next = registry.assign(
          deviceRoot: true, node: node.id, process: owner,
          isolate: { _, _ in disk.isolate(asid: asid) }),
        let fresh = rings(), let freshKernel = RestartKernelRings(fresh)
      else { return false }
      if next.epoch == oldLease.epoch { leasesAdvance = false }
      lease = next
      let admission = restarts.pointee.admit(next, koid: owner, budget: budget, hardware: &hardware)
      kernel = freshKernel
      guard admission == .resuming,
        let replacement = RestartDriver.start(
          disk: disk, rings: fresh)
      else { return false }
      driver = replacement
      // Nothing is published until the instance has attached its rings.
      if publish() != 0 { nothingLeaked = false }
      let reportsBefore = blockMachine.reports.count
      blockMachine.attached = true
      _ = restarts.pointee.poll(limit: 8, hardware: &hardware)
      if restarts.pointee.phase(of: restartGroup) != .running
        || paths.pointee.phase(of: path) != .running
      {
        resumedInOrder = false
      }
      if queue.pointee.epoch <= oldEpoch { epochsAdvance = false }
      driver.epoch = queue.pointee.epoch
      if blockMachine.reports.count != reportsBefore &+ 1 {
        reported = false
      } else {
        let report = blockMachine.reports[reportsBefore]
        if report.failure != expected { reported = false }
        if report.missedBudget { withinBudget = false }
        slowest = max(slowest, report.elapsedMilliseconds)
      }
      // An answer the dead instance might still have sent is not one.
      if stale != 0,
        queue.pointee.receive(
          queue: 0,
          record: BlockCompletion(id: stale, epoch: oldEpoch, queue: 0, status: .ok).record())
          != nil
      {
        staleRefused = false
      }
      client.replayed &+= outstanding
      restartsDone &+= 1
      return true
    }

    // The run: the client keeps the queue full, the driver serves, and at
    // points a fixed generator picks the instance fails in the next way.
    let faults: [RestartFault] = [.inFlight, .unread, .unacknowledged, .hung, .dmaFault]
    let plannedRestarts = 10
    var nextFailure = 24
    let deadline = guestBootNanoseconds() &+ 120_000_000_000
    let started = guestBootNanoseconds()
    while client.completed < totalOperations {
      if guestBootNanoseconds() > deadline {
        live = false
        break
      }
      while submit() {}
      _ = publish()
      if restartsDone < plannedRestarts, client.completed >= nextFailure,
        Int(client.serial) < randomOperations
      {
        guard restart(faults[restartsDone % faults.count]) else {
          live = false
          break
        }
        nextFailure = client.completed &+ 16 &+ Int(client.random() >> 8) % 16
        continue
      }
      if driver.pump(limit: 8) > 0 { driver.kick() }
      _ = driver.reap()
      _ = driver.acknowledge()
      complete()
      guestRelax()
    }
    let elapsed = guestBootNanoseconds() &- started

    guard context.expect(live, "the load ran to its end through every restart") else {
      context.capture.row("completed", UInt64(client.completed))
      context.capture.row("restarts", UInt64(restartsDone))
      context.capture.row("resets", UInt64(disk.resets))
      context.capture.row("reset-failed", disk.resetFailed ? 1 : 0)
      return
    }
    context.expect(restartsDone == plannedRestarts, "every planned failure was injected")
    context.expect(
      loadAtFailure >= 4, "each failure struck with requests outstanding at the device's depth")
    context.expect(
      teardownHeld, "a failed instance's requests are kept and its lease is gone before reuse")
    context.expect(
      deviceQuiet,
      "the device is reset with bus mastering off, its domain retired and its registers unmapped")
    context.expect(disk.resets == plannedRestarts, "each teardown ended in a function-level reset")
    context.expect(
      nothingLeaked, "nothing completes and nothing is published while no instance serves")
    context.expect(acceptedMeanwhile, "new requests are accepted while the device restarts")
    context.expect(resumedInOrder, "the replacement resumes the device's data path")
    context.expect(epochsAdvance && leasesAdvance, "each replacement runs under a new epoch")
    context.expect(client.outOfOrder == 0, "kept requests reach the replacement in acceptance order")
    context.expect(staleRefused && staleAccepted == 0, "an answer under a dead epoch is refused")
    context.expect(faultSeen, "the unit reported the device reaching outside its domain")
    context.expect(reported, "each restart is reported with its cause")
    context.expect(withinBudget, "every restart finished inside the storage budget")
    context.expect(
      client.errors == 0 && client.shortResults == 0 && client.unknown == 0,
      "no operation failed: the client saw no error")
    context.expect(
      client.completed == totalOperations && client.outstanding == 0,
      "every operation completed exactly once")
    context.expect(
      client.wrongData == 0, "every read returned what the last acknowledged write stored")
    context.expect(
      releaseFailures == 0 && refusedSubmits == 0 && client.unknownPublished == 0
        && blockMachine.foreign == 0 && blockMachine.ends == 0,
      "the block layer lost track of nothing")
    let leftover = events()
    context.expect(leftover.count == 0, "the unit recorded no other fault")
    context.expect(blockMachine.diagnostics >= plannedRestarts, "each restart raised its diagnostic")
    context.capture.row("operations", UInt64(client.completed))
    context.capture.row("restarts", UInt64(restartsDone))
    context.capture.note("replayed-requests", UInt64(client.replayed))
    context.capture.note("slowest-restart-milliseconds", slowest)
    context.capture.note("run-nanoseconds", elapsed)
    context.capture.note("operation-nanoseconds", elapsed / UInt64(totalOperations))
  context.completeBehavior()
  }

  func deviceRestartCases() -> [GuestCase] {
    [GuestCase("device.restart-under-load") { context in
      measuredCaseBehavior(
        &context, rowKind: "device-behavior", health: "tarwin-device-health",
        behavior: "restart-under-load-with-fault-injection", restartUnderLoad)
    }]
  }

#else

  import GuestSuite

  func deviceRestartCases() -> [GuestCase] { [] }

#endif
