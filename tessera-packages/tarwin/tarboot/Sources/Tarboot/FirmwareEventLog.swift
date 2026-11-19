import TarwinBoot

#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  func disjointFirmwareStorage(
    _ base: UInt64, _ length: UInt64, _ pointer: UnsafeRawPointer?, _ count: Int
  ) -> Bool {
    guard length > 0, length <= UInt64.max - base, count >= 0 else { return false }
    if count == 0 { return true }
    guard let pointer else { return false }
    let start = UInt64(UInt(bitPattern: pointer))
    let size = UInt64(count)
    guard size <= UInt64.max - start else { return false }
    return base + length <= start || start + size <= base
  }

  func disjointFirmwareLogBuffers(
    base: UInt64, length: UInt64, map: UnsafeMutableRawBufferPointer,
    regions: UnsafeBufferPointer<FirmwareRegion>
  ) -> Bool {
    guard regions.count <= Int.max / MemoryLayout<FirmwareRegion>.stride else { return false }
    return disjointFirmwareStorage(base, length, UnsafeRawPointer(map.baseAddress), map.count)
      && disjointFirmwareStorage(base, length, UnsafeRawPointer(regions.baseAddress),
        regions.count * MemoryLayout<FirmwareRegion>.stride)
  }

  // Limit both work and physical reads to firmware storage and the reserved output.
  func logView(_ base: UInt64, map: UnsafeBufferPointer<FirmwareRegion>, maximum: UInt64)
    -> UnsafeRawBufferPointer?
  {
    guard base != 0, let ptr = UnsafeRawPointer(bitPattern: UInt(base)) else { return nil }
    for r in map where base >= r.base && base - r.base < r.length {
      guard r.type == 10 || r.type == 4 || r.type == 9, r.attributes & 0x2000 == 0 else {
        return nil
      }
      return UnsafeRawBufferPointer(
        start: ptr, count: Int(min(min(UInt64(Int.max), maximum), r.length - (base - r.base))))
    }
    return nil
  }

  public struct PendingFirmwareLog: ~Copyable {
    private let storageBase: UInt64
    private let length: Int
    private let final: UInt64
    private let baseline: UInt64
    private let format: EventLogFormat

    init?(
      base: UInt64, last: UInt64, final: UInt64,
      storage: borrowing FirmwareBootServices.LoaderPages,
      regions: UnsafeBufferPointer<FirmwareRegion>
    ) {
      guard storage.length <= UInt64.max - 16,
        let primary = logView(base, map: regions, maximum: storage.length), last >= base,
        last - base < UInt64(primary.count),
        let fmt = EventLogFormat(primary),
        let n = fmt.primaryLength(primary, last: Int(last - base)),
        n <= storage.length, let out = UnsafeMutableRawPointer(bitPattern: UInt(storage.base)),
        let table = logView(final, map: regions, maximum: storage.length + 16), table.count >= 16,
        disjointFirmwareStorage(storage.base, storage.length, primary.baseAddress, n),
        disjointFirmwareStorage(storage.base, storage.length, table.baseAddress, table.count),
        table.loadUnaligned(as: UInt64.self) == 1
      else { return nil }
      baseline = table.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
      out.copyMemory(from: primary.baseAddress!, byteCount: n)
      self.final = final
      format = fmt
      storageBase = storage.base
      length = n
    }

    /// After successful firmware exit. No live EFI method or protocol pointer
    /// survives in this value. The returned prefix alone is published in TBIB.
    @unsafe public consuming func finish(
      in storage: borrowing FirmwareBootServices.LoaderPages,
      regions: UnsafeBufferPointer<FirmwareRegion>
    ) -> Int? {
      guard storage.base == storageBase, UInt64(length) <= storage.length,
        let p = UnsafeMutableRawPointer(bitPattern: UInt(storageBase)),
        storage.length <= UInt64.max - 16,
        regions.count <= Int.max / MemoryLayout<FirmwareRegion>.stride,
        disjointFirmwareStorage(storage.base, storage.length, UnsafeRawPointer(regions.baseAddress),
          regions.count * MemoryLayout<FirmwareRegion>.stride),
        let table = logView(final, map: regions, maximum: storage.length + 16),
        disjointFirmwareStorage(storage.base, storage.length, table.baseAddress, table.count),
        let suffix = format.finalSuffix(
          table, baseline: baseline,
          primary: UnsafeRawBufferPointer(start: p, count: length)),
        UInt64(suffix.count) <= storage.length - UInt64(length)
      else { return nil }
      if !suffix.isEmpty {
        p.advanced(by: length).copyMemory(
          from: table.baseAddress!.advanced(by: suffix.lowerBound), byteCount: suffix.count)
      }
      return length + suffix.count
    }
  }
#endif
