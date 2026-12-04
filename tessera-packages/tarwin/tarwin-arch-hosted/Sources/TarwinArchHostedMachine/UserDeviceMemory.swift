import KCore

/// One `mapDevice`: the mapping's write-combining state and how many of
/// its pages are still mapped.
final class HostedUserDeviceRange: @unchecked Sendable {
  let window: HostedDeviceWindow
  /// Under the address space's monitor.
  var live: Int

  init(window: HostedDeviceWindow, live: Int) {
    self.window = window
    self.live = live
  }
}

/// A user page that reaches a device's registers.
struct HostedUserDevicePage {
  let range: HostedUserDeviceRange
  let access: HostedUserAccess
  /// The device offset of the page's first byte.
  let offset: UInt64
}

/// The machine's side of user device mappings.
final class HostedUserDeviceState: @unchecked Sendable {
  /// 1 while the translation hardware can map a page for stores only.
  let writeOnly = KernelAtomicUInt32(1)
  /// User device pages mapped in every address space of the machine.
  let mappedPages = KernelAtomicUInt64(0)
  /// Loads that went through a mapping made for stores only.
  let writeOnlyLoads = KernelAtomicUInt64(0)
}

extension HostedAddressSpace {
  /// Maps `pageCount` user pages at `address` onto a device's registers
  /// from `deviceOffset` on, with device memory attributes (section 19.3):
  /// what `MmioRange.map` gives a driver, and with `.write` alone the
  /// doorbell page of section 22.3. The pages are data for user
  /// instructions only (`HostedMachine.userDeviceLoad`, `userDeviceStore`):
  /// nothing is fetched from them, the kernel's user copies refuse them
  /// like an unmapped address, and no shadow stack, tag or memory error
  /// applies to them. Whether a `.write` mapping really refuses loads is
  /// the machine's `offersWriteOnlyUserMappings`.
  ///
  /// False, changing nothing, for an unaligned or out-of-range request, an
  /// access that is empty or holds anything but `.read` and `.write`, a
  /// device offset that is not a multiple of the page size or runs past
  /// the end of the offsets there are, or when any page is already
  /// mapped.
  public func mapDevice(
    _ address: UInt, registers: any HostedDeviceRegisters, deviceOffset: UInt64 = 0,
    pageCount: Int, access: HostedUserAccess,
    attribute: HostedDeviceMemoryAttribute = .device
  ) -> Bool {
    guard let range = range(address, pageCount), !access.isEmpty,
      access.isSubset(of: [.read, .write]), deviceOffset & UInt64(pageBytes - 1) == 0
    else { return false }
    let bytes = UInt64(pageCount) << UInt64(pageShift)
    guard deviceOffset <= UInt64.max - bytes else { return false }
    monitor.lock()
    defer { monitor.unlock() }
    guard isUnmapped(range) else { return false }
    let mapping = HostedUserDeviceRange(
      window: HostedDeviceWindow(
        registers: registers, byteCount: bytes, attribute: attribute, generation: 0),
      live: pageCount)
    var offset = deviceOffset
    for page in range {
      devicePages[page] = HostedUserDevicePage(range: mapping, access: access, offset: offset)
      offset += UInt64(pageBytes)
    }
    _ = machine.userDevices.mappedPages.wrappingAddRelease(UInt64(pageCount))
    return true
  }

  /// How many of the space's pages reach a device.
  public var deviceMappedPageCount: Int {
    monitor.lock()
    defer { monitor.unlock() }
    return devicePages.count
  }

  /// The access a device page at `address` was mapped with; nil when the
  /// address is no device page of the space.
  public func deviceAccess(at address: UInt) -> HostedUserAccess? {
    guard address < Self.userLimit else { return nil }
    return devicePage(address >> UInt(pageShift))?.access
  }

  func devicePage(_ page: UInt) -> HostedUserDevicePage? {
    monitor.lock()
    defer { monitor.unlock() }
    return devicePages[page]
  }

  /// The end of device pages an unmap took out, outside the monitor: the
  /// device model is never called with the space locked. A mapping that
  /// lost its last page takes no store again; one that keeps pages has
  /// delivered what it held, the removed pages' stores among it.
  func closeDevicePages(_ removed: [(window: HostedDeviceWindow, last: Bool)]) {
    _ = machine.userDevices.mappedPages.wrappingSubAcqRel(UInt64(removed.count))
    var previous: HostedDeviceWindow?
    for page in removed {
      if page.last {
        page.window.close()
      } else if page.window !== previous {
        page.window.flush()
      }
      previous = page.window
    }
  }
}

extension HostedMachine {
  /// Whether the translation hardware can map a user page for stores
  /// only. Where it cannot, a mapping made with `.write` alone is one the
  /// user can also load from, which is the fact section 22.3 has the
  /// kernel read before it grants a doorbell.
  public var offersWriteOnlyUserMappings: Bool {
    userDevices.writeOnly.loadAcquire() != 0
  }

  /// Says, as the hardware, whether a user page can be mapped for stores
  /// only. False, changing nothing, once any address space of the machine
  /// maps a device page: translation hardware does not change under the
  /// mappings made for it.
  @discardableResult
  public func setWriteOnlyUserMappings(_ offered: Bool) -> Bool {
    guard userDevices.mappedPages.loadAcquire() == 0 else { return false }
    userDevices.writeOnly.storeRelease(offered ? 1 : 0)
    return true
  }

  /// Loads that reached a device through a user mapping made for stores
  /// only, on a machine that cannot refuse them.
  public var writeOnlyDeviceLoadCount: UInt64 { userDevices.writeOnlyLoads.loadAcquire() }

  /// User device pages mapped in all of the machine's address spaces.
  public var userDeviceMappedPageCount: UInt64 { userDevices.mappedPages.loadAcquire() }

  /// The device page behind one user access, when the access is one the
  /// hardware would perform: a width of 1, 2, 4 or 8 bytes, naturally
  /// aligned, to a device page of the calling CPU's active space.
  private func userDevice(
    _ address: UInt64, width: Int
  ) -> (page: HostedUserDevicePage, offset: UInt64)? {
    guard let cpu = current(), let space = cpu.space,
      width == 1 || width == 2 || width == 4 || width == 8, address & UInt64(width - 1) == 0
    else { return nil }
    var untagged = address
    if address >> HostedMemoryTag.shift != 0 {
      // The top byte is a tag only while the CPU checks user tags.
      guard cpu.tagging.userMode != .disabled else { return nil }
      untagged = HostedMemoryTag.address(of: address)
    }
    guard untagged < UInt64(HostedAddressSpace.userLimit) else { return nil }
    let user = UInt(untagged)
    guard let page = space.devicePage(user >> UInt(space.pageShift)) else { return nil }
    return (page, page.offset + UInt64(user & UInt(space.pageBytes - 1)))
  }

  /// A user instruction's load of `width` bytes from device memory on the
  /// calling CPU, zero-extended: one access of the device at that width.
  /// A fault, with the device untouched, unless the address is a device
  /// page of the active space mapped `.read` and the access is 1, 2, 4 or
  /// 8 bytes, naturally aligned. A page mapped `.write` alone faults on a
  /// machine that offers such mappings; on one that does not, the load
  /// reaches the device and is counted (`writeOnlyDeviceLoadCount`).
  public func userDeviceLoad(
    from address: UInt64, width: Int
  ) -> Result<UInt64, HostedExecutionFault> {
    guard let (page, offset) = userDevice(address, width: width) else {
      return .failure(.access(address: address, access: .read))
    }
    if !page.access.contains(.read) {
      guard !offersWriteOnlyUserMappings else {
        return .failure(.access(address: address, access: .read))
      }
      _ = userDevices.writeOnlyLoads.wrappingAddRelease(1)
    }
    return .success(deviceLoad(page.range.window, offset: offset, width: width))
  }

  /// A user instruction's store of the low `width` bytes of `value` to
  /// device memory on the calling CPU. A fault, with the device
  /// untouched, unless the address is a device page of the active space
  /// mapped `.write` and the access is 1, 2, 4 or 8 bytes, naturally
  /// aligned. A store to a write-combining mapping may be held back until
  /// the mapping's buffer fills, a load from it, `mmioOrder` on the
  /// calling thread, or its unmap.
  public func userDeviceStore(
    _ value: UInt64, to address: UInt64, width: Int
  ) -> HostedExecutionFault? {
    guard let (page, offset) = userDevice(address, width: width), page.access.contains(.write),
      deviceStore(value, page.range.window, offset: offset, width: width)
    else { return .access(address: address, access: .write) }
    return nil
  }
}
