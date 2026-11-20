// §23.4 x64 message decode and APICv/AVIC posted-interrupt descriptor state.
// Interrupt-remapping hardware translates a device message before this point;
// this decoder accepts only architecturally coherent edge-triggered fixed or
// lowest-priority messages. Unsupported delivery modes, level deassertions and
// malformed reserved fields are refused rather than reinterpreted.
public struct X64InterruptMessage {
  public let destination: UInt64
  public let vector: UInt64
  public let logicalDestination: Bool
  public let redirectionHint: Bool
  public let lowestPriority: Bool

  public init?(address: UInt64, data: UInt64) {
    // 00FEEh in bits 31:20, destination in 19:12, RH in bit 3 and DM in
    // bit 2. Bits 11:4 and 1:0 are reserved. The upper address half is not
    // part of the xAPIC message format used before remapping.
    guard address >> 32 == 0, (address >> 20) & 0xfff == 0xfee,
      address & 0xff3 == 0
    else { return nil }
    let vector = data & 0xff
    let delivery = (data >> 8) & 7
    // Bit 11 and bits 12/13 are reserved; bit 14/15 encode level/trigger.
    // MSI and MSI-X device messages are edge-triggered. SMI, NMI, INIT,
    // startup and ExtINT delivery are not ordinary device interrupts.
    guard vector >= 16, data >> 16 == 0, data & (1 << 11) == 0,
      data & (3 << 12) == 0, data & (3 << 14) == 0,
      delivery == 0 || delivery == 1
    else { return nil }
    destination = (address >> 12) & 0xff
    self.vector = vector
    logicalDestination = address & 4 != 0
    redirectionHint = address & 8 != 0
    lowestPriority = delivery == 1
  }
}

/// The first 64 bytes of an x64 posted-interrupt descriptor: a 256-bit
/// posted-vector map followed by the outstanding-notification bit at bit 256.
/// The caller owns pinned, coherent, non-guest memory and supplies the actual
/// atomic RMW. This type imposes only layout and vector validation; hardware
/// synchronization and the atomicity of the two publication steps are the
/// composition's responsibility.
public struct X64PostedInterruptDescriptor {
  public let notificationVector: UInt64
  private let words: UnsafeMutableBufferPointer<UInt64>

  @unsafe public init?(
    storage: UnsafeMutableBufferPointer<UInt64>, notificationVector: UInt64
  ) {
    guard storage.baseAddress != nil, storage.count >= 8,
      notificationVector >= 16 && notificationVector <= 255
    else { return nil }
    self.notificationVector = notificationVector
    words = storage
    for index in 0..<8 { words[index] = 0 }
  }

  private func bit(_ vector: UInt64) -> (word: Int, mask: UInt64)? {
    guard vector >= 16 && vector <= 255 else { return nil }
    return (Int(vector / 64), UInt64(1) << (vector % 64))
  }

  /// Post a vector and then set outstanding-notification. `atomicOr` receives
  /// a word index in the 64-byte descriptor and a mask, and must be an atomic
  /// read-modify-write ordered as a release operation by the caller. It is
  /// infallible because the descriptor is private pinned memory; a composition
  /// that can lose the second step must stop the vCPU instead of retrying in a
  /// way that could duplicate or drop the interrupt.
  public func post(_ vector: UInt64, atomicOr: (Int, UInt64) -> Void) -> Bool {
    guard let bit = bit(vector) else { return false }
    atomicOr(bit.word, bit.mask)
    atomicOr(4, 1)
    return true
  }

  public func pending(_ vector: UInt64) -> Bool {
    guard let bit = bit(vector) else { return false }
    return words[bit.word] & bit.mask != 0
  }

  public var outstandingNotification: Bool {
    words[4] & 1 != 0
  }
}
