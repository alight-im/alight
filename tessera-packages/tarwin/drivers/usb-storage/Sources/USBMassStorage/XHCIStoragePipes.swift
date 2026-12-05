import TarwinDeviceKit
import UsbHost

/// Bulk-Only transport over an enumerated xHCI device (USB Mass Storage
/// Bulk-Only Transport 1.0). This is the boot and early-storage form of the
/// transport: every operation is the USB core's waited-for transfer on one
/// serialized caller, not the asynchronous ring a user-space class driver
/// uses. The caller keeps ownership of ordering and cancellation.
public final class XHCIStoragePipes: USBStoragePipes {
  private let controller: XHCIController
  private let slot: UInt8
  private let timeoutMicroseconds: UInt64

  public init(
    controller: XHCIController, slot: UInt8,
    timeoutMicroseconds: UInt64 = UInt64(UsbHostLimits.timeoutMicroseconds)
  ) {
    self.controller = controller
    self.slot = slot
    self.timeoutMicroseconds = timeoutMicroseconds
  }

  public convenience init(controller: XHCIController, device: UsbDeviceInfo) {
    self.init(controller: controller, slot: device.slot)
  }

  private func completion(_ result: Result<UsbCompletion, DriverError>) throws -> UsbCompletion {
    let completion: UsbCompletion
    switch result {
    case .success(let value): completion = value
    case .failure(let error): throw error == .deviceRemoved ? StorageError.detached : .transport
    }
    switch completion.status {
    case .completed, .stalled: return completion
    case .deviceRemoved: throw StorageError.detached
    default: throw StorageError.transport
    }
  }

  private func control(_ setup: UsbSetup, _ data: UsbTransferData) throws -> UsbCompletion {
    try completion(
      controller.control(
        slot: slot, setup, data, timeoutMicroseconds: timeoutMicroseconds))
  }

  public func getMaxLUN(interface: UInt8) throws -> UInt8? {
    let answer = try control(
      UsbSetup(requestType: 0xa1, request: 0xfe, value: 0, index: UInt16(interface)),
      .input(length: 1))
    if answer.status == .stalled { return nil }
    guard answer.data.count == 1 else { throw StorageError.transport }
    return answer.data[0]
  }

  public func massStorageReset(interface: UInt8) throws {
    let answer = try control(
      UsbSetup(requestType: 0x21, request: 0xff, value: 0, index: UInt16(interface)),
      .output([]))
    guard answer.status == .completed else { throw StorageError.transport }
  }

  public func bulkIn(_ endpoint: UInt8, count: Int) throws -> (bytes: [UInt8], stalled: Bool) {
    let answer = try completion(
      controller.transfer(
        slot: slot, endpoint: endpoint, .input(length: count),
        timeoutMicroseconds: timeoutMicroseconds))
    guard answer.data.count <= count else { throw StorageError.transport }
    return (answer.data, answer.status == .stalled)
  }

  public func bulkOut(_ endpoint: UInt8, bytes: [UInt8]) throws -> (sent: Int, stalled: Bool) {
    let answer = try completion(
      controller.transfer(
        slot: slot, endpoint: endpoint, .output(bytes),
        timeoutMicroseconds: timeoutMicroseconds))
    guard answer.transferred <= bytes.count else { throw StorageError.transport }
    return (answer.transferred, answer.status == .stalled)
  }

  public func clearHalt(_ endpoint: UInt8) throws {
    switch controller.clearHalt(slot: slot, endpoint: endpoint) {
    case .success: return
    case .failure(let error): throw error == .deviceRemoved ? StorageError.detached : .transport
    }
  }
}
