import Testing

@testable import Tarboot

#if arch(arm64) || (arch(x86_64) && TARBOOT_EFI_PE_COFF)
  private typealias Seek = @convention(c) (UnsafeRawPointer, UInt64) -> UInt
  private typealias Tell = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<UInt64>) -> UInt
  private typealias Read =
    @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer) -> UInt

  @Test func firmwarePaths() {
    func valid(_ name: String) -> Bool {
      (Array(name.utf16) + [0]).withUnsafeBufferPointer { absoluteFilePath($0) }
    }
    #expect(valid("\\EFI\\Tessera\\A.tira"))
    for bad in [
      "", "\\", "boot", "\\boot/", "\\a\\", "\\a\0x", "\\a\\.\\b", "\\..\\b", "\\\\b", "\\fs0:x",
    ] {
      #expect(!valid(bad))
    }
    #expect(![UInt16(92), 65, 66].withUnsafeBufferPointer { absoluteFilePath($0) })
    let wrapping = UnsafeBufferPointer(
      start: UnsafePointer<UInt16>(bitPattern: UInt.max - 3), count: 3)
    #expect(!absoluteFilePath(wrapping))
  }

  nonisolated(unsafe) private var sizingStatus: UInt = 0x8000_0000_0000_0005
  nonisolated(unsafe) private var sizingLength: UInt = 520 * 8
  nonisolated(unsafe) private var sizingCalls = 0

  private let sizingHandles: LocateHandles = { _, _, _, length, _ in
    sizingCalls += 1
    length.pointee = sizingLength
    return sizingStatus
  }

  private typealias ScanAllocate =
    @convention(c) (UInt32, UInt32, UInt, UnsafeMutablePointer<UInt64>) -> UInt
  private typealias ScanRelease = @convention(c) (UInt64, UInt) -> UInt
  private typealias ScanMap = @convention(c) (
    UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer, UnsafeMutablePointer<UInt>,
    UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt32>
  ) -> UInt
  private typealias ScanExit = @convention(c) (UnsafeRawPointer, UInt) -> UInt

  nonisolated(unsafe) private var scanRequiredBytes: UInt = 520 * 8
  nonisolated(unsafe) private var scanSizingStatus: UInt = 0x8000_0000_0000_0005
  nonisolated(unsafe) private var scanPageBase: UInt64 = 0
  nonisolated(unsafe) private var scanAllocateCalls = 0
  nonisolated(unsafe) private var scanReleaseCalls = 0

  private let scanHandles: LocateHandles = { _, _, _, length, buffer in
    guard length.pointee == 0, buffer == nil else { return 1 }
    length.pointee = scanRequiredBytes
    return scanSizingStatus
  }

  private let scanAllocate: ScanAllocate = { _, _, _, address in
    scanAllocateCalls += 1
    guard scanPageBase != 0, scanPageBase & 4095 == 0 else { return 1 }
    address.pointee = scanPageBase
    return 0
  }

  private let scanRelease: ScanRelease = { base, _ in
    scanReleaseCalls += 1
    return base == scanPageBase ? 0 : 1
  }

  private func scanTableHeader(_ bytes: UnsafeMutableRawBufferPointer, _ signature: UInt64) {
    bytes.storeBytes(of: signature, as: UInt64.self)
    bytes.storeBytes(of: UInt32(bytes.count), toByteOffset: 12, as: UInt32.self)
    var crc = UInt32.max
    for byte in bytes {
      crc ^= UInt32(byte)
      for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1 }
    }
    bytes.storeBytes(of: ~crc, toByteOffset: 16, as: UInt32.self)
  }

  private func withScanFirmware<R>(
    _ body: (borrowing FirmwareBootServices) throws -> R
  ) rethrows -> R? {
    let map: ScanMap = { _, _, _, _, _ in 1 }
    let exit: ScanExit = { _, _ in 1 }
    var boot = [UInt64](repeating: 0, count: 41)
    var system = [UInt64](repeating: 0, count: 15)
    var image: UInt = 0
    return try boot.withUnsafeMutableBytes { bootBytes in
      bootBytes.storeBytes(of: scanAllocate, toByteOffset: 40, as: ScanAllocate.self)
      bootBytes.storeBytes(of: scanRelease, toByteOffset: 48, as: ScanRelease.self)
      bootBytes.storeBytes(of: map, toByteOffset: 56, as: ScanMap.self)
      bootBytes.storeBytes(of: scanHandles, toByteOffset: 176, as: LocateHandles.self)
      bootBytes.storeBytes(of: exit, toByteOffset: 232, as: ScanExit.self)
      scanTableHeader(bootBytes, 0x5652_4553_544f_4f42)
      return try system.withUnsafeMutableBytes { systemBytes in
        systemBytes.storeBytes(
          of: bootBytes.baseAddress!, toByteOffset: 96, as: UnsafeMutableRawPointer.self)
        scanTableHeader(systemBytes, 0x5453_5953_2049_4249)
        return try withUnsafePointer(to: &image) { imagePointer in
          guard let firmware = FirmwareBootServices(
            image: UnsafeRawPointer(imagePointer), system: systemBytes.baseAddress!)
          else { return nil }
          return try body(firmware)
        }
      }
    }
  }

  @Test func recoveryHandleScanStorageScalesToTheCompleteInventoryAndIsReleased() {
    let backing = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
    scanPageBase = UInt64(UInt(bitPattern: backing))
    let expectedBase = scanPageBase
    scanAllocateCalls = 0
    scanReleaseCalls = 0
    defer {
      scanPageBase = 0
      backing.deallocate()
    }
    var fixed = InlineArray<8, UInt64>(repeating: 0)
    var largeCount = 0
    var largeBase: UInt64 = 0
    var smallCount = 0
    var smallBase: UInt64 = 0
    var failureBodyCalled = false
    let observed = withUnsafeMutableBytes(of: &fixed) { scratch in
      let fixedBase = UInt64(UInt(bitPattern: scratch.baseAddress!))
      let result = withScanFirmware { firmware in
        scanRequiredBytes = 520 * 8
        let large = firmware.withRecoveryHandleScanStorage(callerScratch: scratch) { storage in
          largeCount = storage.count
          if let base = storage.baseAddress { largeBase = UInt64(UInt(bitPattern: base)) }
          return true
        } != nil
        scanRequiredBytes = 8
        scanSizingStatus = 0x8000_0000_0000_0005
        let small = firmware.withRecoveryHandleScanStorage(callerScratch: scratch) { storage in
          smallCount = storage.count
          if let base = storage.baseAddress { smallBase = UInt64(UInt(bitPattern: base)) }
          return true
        } != nil
        scanSizingStatus = 1
        let rejected = firmware.withRecoveryHandleScanStorage(callerScratch: scratch) { _ in
          failureBodyCalled = true
          return true
        } == nil
        return large && small && rejected && !failureBodyCalled
      }
      return (result ?? false) && smallBase == fixedBase
    }
    #expect(
      observed && largeCount == 8192 && largeBase == expectedBase && smallCount == 64
        && scanAllocateCalls == 1 && scanReleaseCalls == 1)
  }

  @Test func recoveryHandleInventorySizingRequiresACompleteEnumeration() {
    sizingStatus = 0x8000_0000_0000_0005
    sizingLength = 520 * 8
    sizingCalls = 0
    #expect(requiredSimpleFileSystemHandleBytes(sizingHandles) == UInt?(520 * 8))
    #expect(sizingCalls == 1)

    // A machine with no matching handles has an empty complete inventory;
    // malformed or noncompliant sizing answers are not enumeration evidence.
    sizingStatus = 0
    sizingLength = 0
    #expect(requiredSimpleFileSystemHandleBytes(sizingHandles) == UInt?(0))
    for (status, length) in [(UInt(0), UInt(8)), (UInt(1), UInt(520 * 8)),
      (UInt(0x8000_0000_0000_0005), UInt(7)),
      (UInt(0x8000_0000_0000_0005), UInt(0))]
    {
      sizingStatus = status
      sizingLength = length
      #expect(requiredSimpleFileSystemHandleBytes(sizingHandles) == nil)
    }
  }

  @Test func firmwareFileSizesAndShortReads() {
    let wrapping = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(bitPattern: UInt.max - 3), count: 8)
    let invalidFile = UnsafeRawPointer(bitPattern: 1)!
    #expect(readRegular(invalidFile, into: wrapping) == nil)
    let forbidden: HandleProtocol = { _, _, _ in
      preconditionFailure("invalid output must not call firmware")
    }
    #expect([UInt16(92), 65, 0].withUnsafeBufferPointer {
      readImageFile(invalidFile, protocolFor: forbidden, path: $0, into: wrapping) == nil
    })
    // The first 8 words are the EFI file protocol prefix; the rest are test state.
    let seek: Seek = { p, position in
      let table = UnsafeMutableRawPointer(mutating: p).assumingMemoryBound(to: UInt64.self)
      table[9] = position == .max ? table[8] : position
      return table[10] == 4 ? 1 : 0
    }
    let tell: Tell = { p, out in
      out.pointee = p.assumingMemoryBound(to: UInt64.self)[9]
      return 0
    }
    let read: Read = { p, size, output in
      let table = UnsafeMutableRawPointer(mutating: p).assumingMemoryBound(to: UInt64.self)
      let position = table[9]
      let mode = table[10]
      if mode == 3 {
        size.pointee += 1
        return 0
      }
      if mode == 1 || position == table[8] && mode != 2 {
        size.pointee = 0
        return 0
      }
      precondition(size.pointee >= 1)
      output.storeBytes(of: UInt8(position), as: UInt8.self)
      size.pointee = 1
      table[9] += 1
      return 0
    }
    for (size, mode) in [(4, 0), (0, 0), (5, 0), (4, 1), (4, 2), (4, 3), (4, 4)] {
      var table = [UInt64](repeating: 0, count: 11)
      table[0] = 0x10000
      table[8] = UInt64(size)
      table[10] = UInt64(mode)
      var buffer = [UInt8](repeating: 0xff, count: 6)
      let count = table.withUnsafeMutableBytes { bytes in
        bytes.storeBytes(of: read, toByteOffset: 32, as: Read.self)
        bytes.storeBytes(of: tell, toByteOffset: 48, as: Tell.self)
        bytes.storeBytes(of: seek, toByteOffset: 56, as: Seek.self)
        return buffer.withUnsafeMutableBytes { out in
          readRegular(bytes.baseAddress!, into: UnsafeMutableRawBufferPointer(rebasing: out[1..<5]))
        }
      }
      if mode == 0 && size == 4 {
        #expect(count == 4)
        #expect(buffer == [255, 0, 1, 2, 3, 255])
      } else {
        #expect(count == nil)
      }
      #expect(buffer.first == 255 && buffer.last == 255)
    }
  }
#endif
