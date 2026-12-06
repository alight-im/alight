import Testing
import TarwinArchX64

private func initializedBitmap() -> [UInt8] {
  var bitmap = [UInt8](repeating: 0, count: X64IOPermissionLayout.totalBitmapBytes)
  let initialized = bitmap.withUnsafeMutableBytes { storage in
    x64InitializeIOPermissionBitmap(into: storage)
  }
  #expect(initialized)
  return bitmap
}

private func withBitmap<R>(
  _ body: (UnsafeMutableRawBufferPointer) throws -> R
) rethrows -> R {
  var bitmap = initializedBitmap()
  return try bitmap.withUnsafeMutableBytes { storage in
    try body(storage)
  }
}

@Test func initializedIOPermissionBitmapRefusesEveryPort() {
  withBitmap { storage in
    #expect(X64IOPermissionLayout.ioMapBase == UInt16(X64IOPermissionLayout.tssBytes))
    #expect(X64IOPermissionLayout.descriptorLimit(ioPermissions: false) == 103)
    #expect(X64IOPermissionLayout.descriptorLimit(ioPermissions: true) == 8_296)
    #expect(storage[X64IOPermissionLayout.bitmapBytes] == 0xff)
    #expect(x64IOPortAllowed(in: UnsafeRawBufferPointer(storage), port: 0) == false)
    #expect(x64IOPortAllowed(in: UnsafeRawBufferPointer(storage), port: 0x3f8) == false)
    #expect(x64IOPortAllowed(in: UnsafeRawBufferPointer(storage), port: .max) == false)
  }
}

@Test func permissionRangesCrossByteBoundariesExactly() {
  withBitmap { storage in
    #expect(x64SetIOPortRangePermission(in: storage, start: 5, count: 17, allowed: true))
    for rawPort in 0..<32 {
      let port = UInt16(rawPort)
      let allowed = x64IOPortAllowed(in: UnsafeRawBufferPointer(storage), port: port)
      #expect(allowed == (port >= 5 && port < 22))
    }

    // Refusing a trailing subrange restores only its own bits; leading bits
    // in the same byte and trailing bits in the final partial byte survive.
    #expect(x64SetIOPortRangePermission(in: storage, start: 13, count: 4, allowed: false))
    for rawPort in 5..<22 {
      let port = UInt16(rawPort)
      let allowed = x64IOPortAllowed(in: UnsafeRawBufferPointer(storage), port: port)
      #expect(allowed == !(port >= 13 && port < 17))
    }
  }
}

@Test func malformedPermissionRangeMutatesNoBitmapBits() {
  withBitmap { storage in
    #expect(x64SetIOPortPermission(in: storage, port: 0x3f8, allowed: true))
    let before = Array(storage)
    #expect(!x64SetIOPortRangePermission(in: storage, start: 0xfffe, count: 3, allowed: true))
    #expect(!x64SetIOPortRangePermission(in: storage, start: 0, count: 65_537, allowed: true))
    #expect(Array(storage) == before)
    #expect(x64SetIOPortRangePermission(in: storage, start: .max, count: 0, allowed: true))
    #expect(Array(storage) == before)
  }
}

@Test func corruptedIOPermissionTerminatorFailsClosedBeforeMutation() {
  withBitmap { storage in
    #expect(x64SetIOPortPermission(in: storage, port: 0x3f8, allowed: true))
    storage[X64IOPermissionLayout.bitmapBytes] = 0
    let before = Array(storage)
    #expect(x64IOPortAllowed(in: UnsafeRawBufferPointer(storage), port: 0x3f8) == nil)
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: 0x3f8, width: 1) == nil)
    #expect(!x64SetIOPortPermission(in: storage, port: 0x3f8, allowed: false))
    #expect(Array(storage) == before)
  }
}

@Test func widePortAccessRequiresEveryArchitecturalPortByte() {
  withBitmap { storage in
    #expect(x64SetIOPortRangePermission(in: storage, start: 0x3f8, count: 4, allowed: true))
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: 0x3f8, width: 1) == true)
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: 0x3f8, width: 2) == true)
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: 0x3f8, width: 4) == true)
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: 0x3f7, width: 2) == false)
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: 0x3f8, width: 3) == nil)

    #expect(x64SetIOPortPermission(in: storage, port: 0x3fb, allowed: false))
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: 0x3f8, width: 4) == false)
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: 0x3f8, width: 2) == true)
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: .max, width: 1) == false)
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: .max, width: 2) == nil)
  }
}

@Test func bitmapCopyRejectsOverlapAndMalformedSource() {
  var source = initializedBitmap()
  var destination = initializedBitmap()
  source.withUnsafeMutableBytes { sourceStorage in
    #expect(x64SetIOPortPermission(in: sourceStorage, port: 0x2f8, allowed: true))
    destination.withUnsafeMutableBytes { destinationStorage in
      #expect(
        x64CopyIOPermissionBitmap(
          from: UnsafeRawBufferPointer(sourceStorage), into: destinationStorage))
      #expect(x64IOPortAllowed(in: UnsafeRawBufferPointer(destinationStorage), port: 0x2f8) == true)
      #expect(x64IOPortAllowed(in: UnsafeRawBufferPointer(destinationStorage), port: 0x2f9) == false)

      // A bitmap cannot be copied over itself or an overlapping range. The
      // copy primitive does not invent memmove ordering semantics.
      #expect(
        !x64CopyIOPermissionBitmap(
          from: UnsafeRawBufferPointer(sourceStorage), into: sourceStorage))
    }
  }

  source[X64IOPermissionLayout.bitmapBytes] = 0
  source.withUnsafeBytes { sourceStorage in
    destination.withUnsafeMutableBytes { destinationStorage in
      let before = Array(destinationStorage)
      #expect(!x64CopyIOPermissionBitmap(from: sourceStorage, into: destinationStorage))
      #expect(Array(destinationStorage) == before)
    }
  }
}

@Test func completeTSSSerializationPlacesFailClosedBitmapAfterBaseTSS() {
  var storage = [UInt8](repeating: 0xaa, count: X64IOPermissionLayout.tssBytesWithBitmap)
  let kernelBase = x64KernelHalfBase(la57: false)
  let ist = (
    kernelBase + 0x1000, kernelBase + 0x2000, kernelBase + 0x3000,
    kernelBase + 0x4000, kernelBase + 0x5000, kernelBase + 0x6000,
    kernelBase + 0x7000)
  let written = storage.withUnsafeMutableBytes { bytes in
    x64WriteTSSWithIOPermissions(
      into: bytes, rsp0: kernelBase + 0x8000, ist: ist, la57: false)
  }
  #expect(written)
  #expect(storage[102] == 104)
  #expect(storage[103] == 0)
  #expect(storage[104] == 0xff)
  #expect(storage[X64IOPermissionLayout.tssBytesWithBitmap - 1] == 0xff)

  storage.withUnsafeMutableBytes { bytes in
    let bitmap = UnsafeMutableRawBufferPointer(
      start: bytes.baseAddress?.advanced(by: X64IOPermissionLayout.tssBytes),
      count: X64IOPermissionLayout.totalBitmapBytes)
    #expect(x64SetIOPortPermission(in: bitmap, port: 0x3f8, allowed: true))
    #expect(x64IOPortAllowed(in: UnsafeRawBufferPointer(bitmap), port: 0x3f8) == true)
  }
}

@Test func completeTSSSerializationValidatesBeforeTouchingStorage() {
  var storage = [UInt8](repeating: 0xaa, count: X64IOPermissionLayout.tssBytesWithBitmap)
  let before = storage
  let ist = (UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0))
  let written = storage.withUnsafeMutableBytes { bytes in
    x64WriteTSSWithIOPermissions(into: bytes, rsp0: 0, ist: ist, la57: false)
  }
  #expect(!written)
  #expect(storage == before)
}

@Test func ioPermissionOperationsStayExactAcrossWholePortSpace() {
  withBitmap { storage in
    // Exercise every byte and port-edge shape without asserting tuning
    // constants: after this operation exactly the two boundary spans are open.
    #expect(x64SetIOPortRangePermission(in: storage, start: 0, count: 8, allowed: true))
    #expect(x64SetIOPortRangePermission(in: storage, start: 65_528, count: 8, allowed: true))
    var open = 0
    var port: UInt32 = 0
    while port < X64IOPermissionLayout.portCount {
      if x64IOPortAllowed(in: UnsafeRawBufferPointer(storage), port: UInt16(truncatingIfNeeded: port)) == true {
        open += 1
      }
      port += 1
    }
    #expect(open == 16)
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: 65_532, width: 4) == true)
    #expect(x64IOPortAccessAllowed(in: UnsafeRawBufferPointer(storage), port: 65_533, width: 4) == nil)
  }
}
