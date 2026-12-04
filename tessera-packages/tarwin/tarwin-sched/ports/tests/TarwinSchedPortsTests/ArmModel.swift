import TarwinArchAarch64
import TarwinSchedPorts

/// One aarch64 CPU's scalable registers and the rules the port depends on:
/// an instruction of a unit whose access is off traps; the ordinary vector
/// registers are the low sixteen bytes of the scalable ones; a change of
/// streaming mode clears the registers and resets FPSR; turning ZA on
/// clears it; the copies refuse the wrong mode and the wrong length.
final class ArmCPU: ArmLazyVectorHardware {
  static let statusAfterModeChange: UInt64 = 0x0800_009f

  let sveBytes: Int
  let streamingBytes: Int
  var access = ArmUserVectorAccessMask.ordinaryFloatingPoint
  var svcr: UInt64 = 0
  var fpsr: UInt64 = 0
  var z: [[UInt8]]
  var p: [[UInt8]]
  var ffr: [UInt8]
  var za: [UInt8]
  var zt0 = [UInt8](repeating: 0, count: 64)
  /// Kernel instructions that would have trapped: always a port error.
  var kernelTraps = 0
  var accessWrites = 0
  var failRestoreSVE = false
  var failSetStatusControl = false

  init(sveBytes: Int, streamingBytes: Int) {
    self.sveBytes = sveBytes
    self.streamingBytes = streamingBytes
    let widest = max(sveBytes, streamingBytes, 16)
    z = .init(repeating: .init(repeating: 0, count: widest), count: 32)
    p = .init(repeating: .init(repeating: 0, count: widest / 8), count: 16)
    ffr = .init(repeating: 0, count: widest / 8)
    za = .init(repeating: 0, count: streamingBytes * streamingBytes)
  }

  var streaming: Bool { svcr & 1 != 0 }
  var matrixOn: Bool { svcr & 2 != 0 }
  /// The length the registers have in the current mode.
  var liveBytes: Int { streaming ? streamingBytes : sveBytes }

  // What user code does. Each answers whether the instruction executed
  // (false is the trap the kernel would take).

  func userSetVector(_ register: Int, _ value: UInt8) -> Bool {
    guard access.contains(.ordinaryFloatingPoint) else { return false }
    // Writing an ordinary register clears the rest of the scalable one.
    for i in z[register].indices { z[register][i] = i < 16 ? value : 0 }
    return true
  }

  func userVector(_ register: Int) -> [UInt8] { Array(z[register][..<16]) }

  func userFillScalable(_ value: UInt8) -> Bool {
    guard streaming ? access.contains(.sme) : access.contains(.sve) else { return false }
    for r in 0..<32 { for i in 0..<liveBytes { z[r][i] = value &+ UInt8(r) } }
    for r in 0..<16 { for i in 0..<liveBytes / 8 { p[r][i] = value ^ UInt8(r) } }
    if !streaming { for i in 0..<liveBytes / 8 { ffr[i] = ~value } }
    return true
  }

  /// The scalable registers as user code reads them, or nil for a trap.
  func userScalable() -> [[UInt8]]? {
    guard streaming ? access.contains(.sme) : access.contains(.sve) else { return nil }
    var all = z.map { Array($0[..<liveBytes]) } + p.map { Array($0[..<(liveBytes / 8)]) }
    if !streaming { all.append(Array(ffr[..<(liveBytes / 8)])) }
    return all
  }

  func userSetStatus(_ value: UInt64) -> Bool {
    guard access.contains(.sme) else { return false }
    changeStatus(value)
    return true
  }

  func userFillMatrix(_ value: UInt8) -> Bool {
    guard access.contains(.sme), matrixOn else { return false }
    for i in za.indices { za[i] = value &+ UInt8(truncatingIfNeeded: i) }
    for i in zt0.indices { zt0[i] = value ^ UInt8(i) }
    return true
  }

  private func changeStatus(_ value: UInt64) {
    if (value ^ svcr) & 1 != 0 {
      for r in 0..<32 { for i in z[r].indices { z[r][i] = 0 } }
      for r in 0..<16 { for i in p[r].indices { p[r][i] = 0 } }
      for i in ffr.indices { ffr[i] = 0 }
      fpsr = Self.statusAfterModeChange
    }
    if value & 2 != 0, !matrixOn {
      for i in za.indices { za[i] = 0 }
      for i in zt0.indices { zt0[i] = 0 }
    }
    svcr = value
  }

  // The port's side.

  private func kernelCan(_ unit: ArmUserVectorAccessMask) -> Bool {
    if access.contains(unit) { return true }
    kernelTraps += 1
    return false
  }

  func publishUserAccess(_ access: ArmUserVectorAccessMask) {
    accessWrites += 1
    self.access = access
  }

  func saveSVE(_ area: LazyVectorArea) -> Bool {
    guard kernelCan(.sve), !streaming,
      ArmSVEStateLayout.validStorage(
        address: area.address, count: area.count, vectorLengthBytes: UInt64(sveBytes))
    else { return false }
    let base = memory(area)
    for word in 0..<8 { base.storeBytes(of: word == 0 ? UInt64(sveBytes) : 0, toByteOffset: word * 8, as: UInt64.self) }
    var offset = ArmSVEStateLayout.z0Offset
    for r in 0..<32 { for i in 0..<sveBytes { base.storeBytes(of: z[r][i], toByteOffset: offset, as: UInt8.self); offset += 1 } }
    for r in 0..<16 { for i in 0..<sveBytes / 8 { base.storeBytes(of: p[r][i], toByteOffset: offset, as: UInt8.self); offset += 1 } }
    for i in 0..<sveBytes / 8 { base.storeBytes(of: ffr[i], toByteOffset: offset, as: UInt8.self); offset += 1 }
    return true
  }

  func restoreSVE(_ area: LazyVectorArea) -> Bool {
    guard !failRestoreSVE, kernelCan(.sve), !streaming,
      ArmSVEStateLayout.validStorage(
        address: area.address, count: area.count, vectorLengthBytes: UInt64(sveBytes))
    else { return false }
    let base = memory(area)
    guard base.load(as: UInt64.self) == UInt64(sveBytes),
      (1..<8).allSatisfy({ base.load(fromByteOffset: $0 * 8, as: UInt64.self) == 0 })
    else { return false }
    var offset = ArmSVEStateLayout.z0Offset
    for r in 0..<32 { for i in 0..<sveBytes { z[r][i] = base.load(fromByteOffset: offset, as: UInt8.self); offset += 1 } }
    for r in 0..<16 { for i in 0..<sveBytes / 8 { p[r][i] = base.load(fromByteOffset: offset, as: UInt8.self); offset += 1 } }
    for i in 0..<sveBytes / 8 { ffr[i] = base.load(fromByteOffset: offset, as: UInt8.self); offset += 1 }
    return true
  }

  func statusControl() -> UInt64 { kernelCan(.sme) ? svcr : 0 }

  func setStatusControl(_ value: ArmSMEStatusControl) -> Bool {
    guard !failSetStatusControl, kernelCan(.sme) else { return false }
    changeStatus(value.rawValue)
    return true
  }

  func saveStreaming(_ area: LazyVectorArea) -> Bool {
    guard kernelCan(.sme), streaming,
      ArmStreamingSVEStateLayout.validStorage(
        address: area.address, count: area.count, vectorLengthBytes: UInt64(streamingBytes))
    else { return false }
    let base = memory(area)
    for word in 0..<8 { base.storeBytes(of: word == 0 ? UInt64(streamingBytes) : 0, toByteOffset: word * 8, as: UInt64.self) }
    var offset = ArmStreamingSVEStateLayout.z0Offset
    for r in 0..<32 { for i in 0..<streamingBytes { base.storeBytes(of: z[r][i], toByteOffset: offset, as: UInt8.self); offset += 1 } }
    for r in 0..<16 { for i in 0..<streamingBytes / 8 { base.storeBytes(of: p[r][i], toByteOffset: offset, as: UInt8.self); offset += 1 } }
    return true
  }

  func restoreStreaming(_ area: LazyVectorArea) -> Bool {
    guard kernelCan(.sme), streaming,
      ArmStreamingSVEStateLayout.validStorage(
        address: area.address, count: area.count, vectorLengthBytes: UInt64(streamingBytes))
    else { return false }
    let base = memory(area)
    guard base.load(as: UInt64.self) == UInt64(streamingBytes) else { return false }
    var offset = ArmStreamingSVEStateLayout.z0Offset
    for r in 0..<32 { for i in 0..<streamingBytes { z[r][i] = base.load(fromByteOffset: offset, as: UInt8.self); offset += 1 } }
    for r in 0..<16 { for i in 0..<streamingBytes / 8 { p[r][i] = base.load(fromByteOffset: offset, as: UInt8.self); offset += 1 } }
    return true
  }

  func saveZA(_ area: LazyVectorArea) -> Bool {
    guard kernelCan(.sme), matrixOn,
      ArmSMEZAStateLayout.validStorage(
        address: area.address, count: area.count, vectorLengthBytes: UInt64(streamingBytes))
    else { return false }
    let base = memory(area)
    for word in 0..<8 { base.storeBytes(of: word == 0 ? UInt64(streamingBytes) : 0, toByteOffset: word * 8, as: UInt64.self) }
    var offset = ArmSMEZAStateLayout.zaOffset
    for byte in za + zt0 { base.storeBytes(of: byte, toByteOffset: offset, as: UInt8.self); offset += 1 }
    return true
  }

  func restoreZA(_ area: LazyVectorArea) -> Bool {
    guard kernelCan(.sme), matrixOn,
      ArmSMEZAStateLayout.validStorage(
        address: area.address, count: area.count, vectorLengthBytes: UInt64(streamingBytes))
    else { return false }
    let base = memory(area)
    guard base.load(as: UInt64.self) == UInt64(streamingBytes) else { return false }
    var offset = ArmSMEZAStateLayout.zaOffset
    for i in za.indices { za[i] = base.load(fromByteOffset: offset, as: UInt8.self); offset += 1 }
    for i in zt0.indices { zt0[i] = base.load(fromByteOffset: offset, as: UInt8.self); offset += 1 }
    return true
  }

  func floatingPointStatus() -> UInt64 { fpsr }
  func setFloatingPointStatus(_ value: UInt64) { fpsr = value }
}
