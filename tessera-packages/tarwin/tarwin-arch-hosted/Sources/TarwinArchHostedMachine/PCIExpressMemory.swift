import KCore

// Memory decoding and interrupts of the PCI Express hierarchy
// (`PCIExpress.swift`): what the base address registers, the port windows
// and the message capabilities the kernel programmed make the hardware do.

extension HostedPCIHostBridge {
  // MARK: Memory decoding

  /// Brings what the function decodes in line with its registers. A base
  /// address register always holds a multiple of its size, so a register
  /// is found by its size and base without a search. Under the lock.
  func refreshDecoding(_ function: HostedPCIFunction) {
    for key in function.decoded {
      guard var entries = decodes[key],
        let index = entries.firstIndex(where: { $0.function === function })
      else { continue }
      entries.remove(at: index)
      decodes[key] = entries.isEmpty ? nil : entries
      decodeOrders[Int(key.order)] -= 1
      if decodeOrders[Int(key.order)] == 0 { decodeOrderSet &= ~(1 << UInt64(key.order)) }
    }
    function.decoded.removeAll(keepingCapacity: true)
    guard function.present, !function.kind.isPort, function.memoryEnabled,
      function.powerState == 0
    else { return }
    for index in 0..<6 {
      guard let bar = function.bars[index] else { continue }
      let key = PCIDecodeKey(
        base: function.barBase(index), order: UInt8(bar.byteCount.trailingZeroBitCount))
      decodes[key, default: []].append((function, index))
      function.decoded.append(key)
      decodeOrders[Int(key.order)] += 1
      decodeOrderSet |= 1 << UInt64(key.order)
    }
  }

  /// The base address register that decodes `address` and how many do:
  /// one for each size a register has anywhere, never a search. Under
  /// the lock.
  func claimant(
    of address: UInt64
  ) -> (hit: (function: HostedPCIFunction, bar: Int, base: UInt64)?, hits: Int) {
    var hits = 0
    var hit: (function: HostedPCIFunction, bar: Int, base: UInt64)?
    var orders = decodeOrderSet
    while orders != 0 {
      let order = UInt64(orders.trailingZeroBitCount)
      orders &= orders - 1
      let base = address & ~((1 << order) - 1)
      if let entries = decodes[PCIDecodeKey(base: base, order: UInt8(order))] {
        hits += entries.count
        hit = (entries[0].function, entries[0].bar, base)
      }
    }
    return (hit, hits)
  }

  /// One access of the memory aperture at a bus address. `store` is the
  /// value of a store, nil for a load.
  func memoryAccess(address: UInt64, width: Int, store: UInt64?) -> UInt64 {
    let ones: UInt64 = width >= 8 ? .max : (1 << (8 * UInt64(width))) - 1
    let now = now()
    lock.lock()
    let (hit, hits) = claimant(of: address)
    guard let hit, hits == 1 else {
      if hits > 1 { conflicting &+= 1 } else { unclaimed &+= 1 }
      lock.unlock()
      return ones
    }
    let function = hit.function
    var passes = reachable(function, now: now)
    var port = function.parent
    while passes, let above = port {
      passes = above.forwardsMemory(address)
      port = above.parent
    }
    guard passes else {
      unclaimed &+= 1
      lock.unlock()
      return ones
    }
    guard now >= function.readyAt else {
      premature &+= 1
      lock.unlock()
      return ones
    }
    let offset = address - hit.base
    guard let registers = function.bars[hit.bar]?.registers else {
      let value = tableAccess(function, offset: offset, width: width, store: store, now: now)
      lock.unlock()
      return value ?? ones
    }
    lock.unlock()
    if let store {
      registers.store(offset: offset, width: width, value: store)
      return 0
    }
    return registers.load(offset: offset, width: width)
  }

  /// An access of a function's MSI-X table or pending bits, which take
  /// accesses of four or eight bytes. Nil for any other. Under the lock.
  func tableAccess(
    _ function: HostedPCIFunction, offset: UInt64, width: Int, store: UInt64?, now: UInt64
  ) -> UInt64? {
    guard width == 4 || width == 8 else {
      unclaimed &+= 1
      return nil
    }
    let words = width / 4
    let tableBytes = UInt64(function.messageTableVectors) * 16
    if offset < tableBytes {
      let first = Int(offset / 4)
      if let store {
        for word in 0..<words {
          var value = UInt32(truncatingIfNeeded: store >> (32 * UInt64(word)))
          // The address is word-aligned; the control word has the mask.
          switch (first + word) % 4 {
          case 0: value &= ~3
          case 3: value &= 1
          default: break
          }
          function.table[first + word] = value
        }
        deliverPending(function, now: now)
        return 0
      }
      var value: UInt64 = 0
      for word in 0..<words { value |= UInt64(function.table[first + word]) << (32 * UInt64(word)) }
      return value
    }
    let pendingBytes = UInt64(function.tablePending.count) * 8
    guard store == nil, offset >= function.pendingOffset,
      offset < function.pendingOffset + pendingBytes
    else { return 0 }
    let bits = function.tablePending[Int((offset - function.pendingOffset) / 8)]
    if width == 8 { return bits }
    return offset & 4 == 0 ? bits & 0xFFFF_FFFF : bits >> 32
  }

  // MARK: Messages

  /// The function sends message `vector`, by MSI-X when the kernel
  /// enabled that, by MSI otherwise. Under the lock.
  func send(_ function: HostedPCIFunction, vector: Int, now: UInt64) -> HostedPCISignal {
    guard vector >= 0, mayMaster(function, now: now) else { return .dropped }
    if function.tableEnabled {
      guard vector < function.messageTableVectors else { return .dropped }
      if function.tableMasked || function.table[4 * vector + 3] & 1 != 0 {
        function.tablePending[vector / 64] |= 1 << UInt64(vector % 64)
        return .pending
      }
      emit(
        function,
        address: UInt64(function.table[4 * vector]) | UInt64(function.table[4 * vector + 1]) << 32,
        data: function.table[4 * vector + 2])
      return .sent
    }
    guard function.messagesEnabled else { return .dropped }
    let asked = 1 << Int(function.config[PCIOffset.messageControl] >> 4 & 7)
    let enabled = min(asked, function.messageVectors)
    guard vector < enabled else { return .dropped }
    if function.dword(PCIOffset.messageMask) & 1 << UInt32(vector) != 0 {
      function.config[PCIOffset.messagePending + vector / 8] |= 1 << UInt8(vector % 8)
      return .pending
    }
    // The vector's number replaces the low bits of the data.
    let data = UInt32(function.word(PCIOffset.messageData)) & ~UInt32(enabled - 1) | UInt32(vector)
    emit(
      function,
      address: UInt64(function.dword(PCIOffset.messageAddress))
        | UInt64(function.dword(PCIOffset.messageAddress + 4)) << 32,
      data: data)
    return .sent
  }

  /// A message is a store to the interrupt controller, which takes the
  /// vector from its data and the sender from the requester identifier.
  private func emit(_ function: HostedPCIFunction, address: UInt64, data: UInt32) {
    guard address == Self.messageAddress else {
      stray &+= 1
      return
    }
    let requester = UInt16(function.bus) << 8 | UInt16(function.deviceNumber) << 3
      | UInt16(function.functionNumber)
    machine?.signalMessage(from: messageSlot(requester: requester), vector: Int(data))
  }

  /// Sends what was held back by a mask the kernel has since lifted.
  /// Under the lock.
  func deliverPending(_ function: HostedPCIFunction, now: UInt64) {
    if function.tableEnabled {
      guard !function.tableMasked else { return }
      for index in function.tablePending.indices {
        var bits = function.tablePending[index]
        while bits != 0 {
          let vector = index * 64 + bits.trailingZeroBitCount
          bits &= bits - 1
          guard function.table[4 * vector + 3] & 1 == 0, mayMaster(function, now: now) else {
            continue
          }
          function.tablePending[index] &= ~(1 << UInt64(vector % 64))
          _ = send(function, vector: vector, now: now)
        }
      }
      return
    }
    guard function.messagesEnabled else { return }
    var bits = function.dword(PCIOffset.messagePending) & ~function.dword(PCIOffset.messageMask)
    while bits != 0 {
      let vector = bits.trailingZeroBitCount
      bits &= bits - 1
      guard mayMaster(function, now: now) else { return }
      function.config[PCIOffset.messagePending + vector / 8] &= ~(1 << UInt8(vector % 8))
      _ = send(function, vector: vector, now: now)
    }
  }

  /// Drives the wired line behind the function's interrupt pin: asserted
  /// while the function wants it, the kernel has not disabled the pin and
  /// has not moved the function to messages. Under the lock.
  func driveLine(_ function: HostedPCIFunction) {
    guard function.wiredLine >= 0 else { return }
    if function.pinAsserted {
      function.config[PCIOffset.status] |= 0x08
    } else {
      function.config[PCIOffset.status] &= ~0x08
    }
    let level = function.present && function.pinAsserted
      && function.config[PCIOffset.command + 1] & 0x04 == 0 && function.powerState == 0
      && !function.messagesEnabled && !function.tableEnabled
    guard level != function.lineDriven else { return }
    function.lineDriven = level
    machine?.setLineLevel(function.wiredLine, asserted: level)
  }

  // MARK: The kernel's two ways in

  /// Bytes of ECAM the bridge's buses take.
  public var configurationBytes: UInt64 { (UInt64(lastBus - firstBus) + 1) << 20 }

  /// The ECAM region, for `mapDeviceMemory`.
  public var configuration: HostedPCIConfigurationWindow { HostedPCIConfigurationWindow(self) }

  /// `byteCount` bytes of the memory aperture at bus address `address`,
  /// for `mapDeviceMemory`. Nil unless the range lies inside the aperture.
  public func memoryWindow(at address: UInt64, byteCount: UInt64) -> HostedPCIMemoryWindow? {
    guard byteCount > 0, address >= memoryBase, address - memoryBase < memoryBytes,
      byteCount <= memoryBytes - (address - memoryBase)
    else { return nil }
    return HostedPCIMemoryWindow(self, base: address)
  }
}

/// The ECAM region of a host bridge: bus, device, function and register
/// in the offset. Accesses are of one, two or four bytes.
public final class HostedPCIConfigurationWindow: HostedDeviceRegisters, Sendable {
  public let bridge: HostedPCIHostBridge

  init(_ bridge: HostedPCIHostBridge) { self.bridge = bridge }

  private func place(_ offset: UInt64) -> (bus: UInt8, device: UInt8, function: UInt8, register: Int)? {
    let bus = offset >> 20 + UInt64(bridge.firstBus)
    guard bus <= UInt64(bridge.lastBus) else { return nil }
    return (
      UInt8(bus), UInt8(offset >> 15 & 0x1F), UInt8(offset >> 12 & 7), Int(offset & 0xFFF)
    )
  }

  public func load(offset: UInt64, width: Int) -> UInt64 {
    guard let place = place(offset) else { return width >= 8 ? .max : (1 << (8 * UInt64(width))) - 1 }
    return bridge.configurationLoad(
      bus: place.bus, device: place.device, function: place.function, register: place.register,
      width: width)
  }

  /// The value of a completed configuration load, or nil when no function
  /// answered. Unlike `load`, this distinguishes no completion from a real
  /// all-ones register value, which reset sequencing needs.
  public func loadIfPresent(offset: UInt64, width: Int) -> UInt64? {
    guard let place = place(offset) else { return nil }
    return bridge.configurationLoadIfPresent(
      bus: place.bus, device: place.device, function: place.function, register: place.register,
      width: width)
  }

  public func store(offset: UInt64, width: Int, value: UInt64) {
    guard let place = place(offset) else { return }
    bridge.configurationStore(
      bus: place.bus, device: place.device, function: place.function, register: place.register,
      width: width, value: value)
  }
}

/// A piece of a host bridge's memory aperture.
public final class HostedPCIMemoryWindow: HostedDeviceRegisters, Sendable {
  public let bridge: HostedPCIHostBridge
  /// The bus address of the window's first byte.
  public let base: UInt64

  init(_ bridge: HostedPCIHostBridge, base: UInt64) {
    self.bridge = bridge
    self.base = base
  }

  public func load(offset: UInt64, width: Int) -> UInt64 {
    bridge.memoryAccess(address: base + offset, width: width, store: nil)
  }

  public func store(offset: UInt64, width: Int, value: UInt64) {
    _ = bridge.memoryAccess(address: base + offset, width: width, store: value)
  }
}

/// How a function is configured to report interrupts at one instant.
enum HostedPCIInterruptDelivery {
  case pin
  case messages
  case messageTable
}

extension HostedPCIFunction {
  /// The interrupt delivery mode the kernel's configuration writes have
  /// selected, read under the bridge's lock. Device models need the mode
  /// to apply the interrupt rules of their own specification; sending a
  /// message or driving the pin itself remains synchronized by those
  /// members.
  func interruptDelivery() -> HostedPCIInterruptDelivery {
    bridge.lock.withLock {
      if tableEnabled { return .messageTable }
      if messagesEnabled { return .messages }
      return .pin
    }
  }

  /// The device model sends message `vector`. It leaves only if the
  /// kernel enabled a message capability with that vector in it and the
  /// function may master the bus; where it arrives is what the kernel
  /// wrote for the vector.
  @discardableResult
  public func signalMessage(_ vector: Int = 0) -> HostedPCISignal {
    guard !kind.isPort else { return .dropped }
    let now = bridge.now()
    return bridge.lock.withLock { bridge.send(self, vector: vector, now: now) }
  }

  /// The device model drives the function's interrupt pin. The pin shows
  /// in the status register at once; the wired line follows it while the
  /// kernel lets it. False for a function with no pin or one that is gone.
  @discardableResult
  public func setInterruptPin(asserted: Bool) -> Bool {
    guard wiredLine >= 0, !kind.isPort else { return false }
    return bridge.lock.withLock {
      guard present else { return false }
      pinAsserted = asserted
      bridge.driveLine(self)
      return true
    }
  }
}
