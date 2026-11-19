import TarwinMM

struct CacheProbe: FilePager {
  var pins: UInt64
  var released: UInt64
  var address: UInt64
  mutating func pinFilePage(
    _ object: UInt64, offset: UInt64, validBytes: UInt64, pageSize: UInt64, write: Bool
  ) -> FilePageLease {
    if object != 7 || offset != 4096 || validBytes != 17 || pageSize != 4096 || !write {
      preconditionFailure()
    }
    self.pins += 1
    return FilePageLease(token: 9, physical: self.address)
  }
  mutating func unpinFilePage(_ token: UInt64, dirty: Bool) {
    if token != 9 || dirty { preconditionFailure() }
    self.released += 1
  }
}

func faultTests() -> Bool {
  var cache = CacheProbe(pins: 0, released: 0, address: 8192)
  let lease = faultFilePage(
    &cache, object: 7, size: 4113, offset: 4096, pageSize: 4096, write: true)
  var ok = lease.token == 9 && lease.physical == 8192 && cache.released == 0
  cache.address += 1
  if faultFilePage(&cache, object: 7, size: 4113, offset: 4096, pageSize: 4096, write: true).token
    != 0 || cache.released != 1
  {
    ok = false
  }
  if faultFilePage(&cache, object: 7, size: 4113, offset: 4095, pageSize: 4096, write: true).token
    != 0
    || faultFilePage(&cache, object: 7, size: 4096, offset: 4096, pageSize: 4096, write: true).token
      != 0
    || cache.pins != 2
  {
    ok = false
  }

  var src = buffer(4224)
  var dst = buffer(4224)
  src.putByte(3, value: 93)
  src.putByte(4223, value: 47)
  if !privateCopy(src, frame: &dst, pageSize: 4096, tagged: true) || dst.byteAt(3) != 93
    || dst.byteAt(4223) != 47
  {
    ok = false
  }
  if demandZero(&dst, pageSize: 4096, tagged: false) || dst.byteAt(3) != 93 { ok = false }

  let twoMiB = UInt64(2 * 1024 * 1024)
  let taggedCompressed = resolveFault(
    backing: .compressed, writable: false, executable: false,
    frameTagged: true, objectTagged: true, tagCheckPassed: true,
    architecture: .x64, largePageKind: .x64Page2MiB,
    mappingBase: 0, mappingSize: 2 * twoMiB, largeBase: twoMiB,
    populatedBytes: twoMiB, uniformPermissions: true)
  if taggedCompressed != FaultResolution(action: .decompress, largePage: true) { ok = false }
  let tagMismatch = resolveFault(
    backing: .compressed, writable: false, executable: false,
    frameTagged: true, objectTagged: true, tagCheckPassed: false,
    architecture: .x64, largePageKind: .x64Page2MiB,
    mappingBase: 0, mappingSize: 2 * twoMiB, largeBase: twoMiB,
    populatedBytes: twoMiB, uniformPermissions: true)
  if tagMismatch != FaultResolution(action: .exception, largePage: false) { ok = false }
  let partialLarge = resolveFault(
    backing: .demandZero, writable: false, executable: false,
    frameTagged: false, objectTagged: false, tagCheckPassed: true,
    architecture: .x64, largePageKind: .x64Page2MiB,
    mappingBase: 0, mappingSize: 2 * twoMiB, largeBase: twoMiB,
    populatedBytes: twoMiB - 4096, uniformPermissions: true)
  if partialLarge != FaultResolution(action: .zeroFill, largePage: false) { ok = false }
  let cowRead = resolveFault(
    backing: .copyOnWrite, writable: false, executable: false,
    frameTagged: false, objectTagged: false, tagCheckPassed: true,
    architecture: .x64, largePageKind: .none,
    mappingBase: 0, mappingSize: 0, largeBase: 0,
    populatedBytes: 0, uniformPermissions: false)
  if cowRead != FaultResolution(action: .mapResident, largePage: false) { ok = false }
  if !demandZero(&dst, pageSize: 4096, tagged: true) || dst.byteAt(3) != 0 || dst.byteAt(4223) != 0
    || src.byteAt(3) != 93
  {
    ok = false
  }

  if readAheadPages(pattern: .random, qos: .userInteractive, stridePages: 0, freePages: 64, reservePages: 0) != 0
    || readAheadPages(pattern: .sequential, qos: .userInteractive, stridePages: 0, freePages: 64, reservePages: 0) != 8
    || readAheadPages(pattern: .sequential, qos: .userInitiated, stridePages: 0, freePages: 64, reservePages: 0) != 6
    || readAheadPages(pattern: .sequential, qos: .utility, stridePages: 0, freePages: 64, reservePages: 0) != 4
    || readAheadPages(pattern: .sequential, qos: .background, stridePages: 0, freePages: 64, reservePages: 0) != 2
    || readAheadPages(pattern: .strided, qos: .userInteractive, stridePages: 8, freePages: 64, reservePages: 0) != 4
    || readAheadPages(pattern: .strided, qos: .utility, stridePages: 4, freePages: 64, reservePages: 0) != 2
    || readAheadPages(pattern: .strided, qos: .background, stridePages: 1, freePages: 64, reservePages: 0) != 1
    || readAheadPages(pattern: .strided, qos: .background, stridePages: 2, freePages: 64, reservePages: 0) != 0
    || readAheadPages(pattern: .sequential, qos: .userInteractive, stridePages: 0, freePages: 5, reservePages: 4) != 1
    || readAheadPages(pattern: .sequential, qos: .userInteractive, stridePages: 0, freePages: 4, reservePages: 4) != 0
  {
    ok = false
  }
  return ok
}
