import CoreFoundation
import Darwin
import Foundation
import IOKit.hid

/// Mapping between the five-bit boot-keyboard LED report and the HID LED
/// page usages exposed by physical keyboards. Bits 5...7 of the wire byte are
/// reserved and have no host representation.
public enum HIDKeyboardLEDs {
  public static let validMask: UInt8 = 0x1f

  /// HID LED usage for one zero-based report bit.
  public static func usage(forReportBit bit: UInt8) -> UInt32? {
    guard bit < 5 else { return nil }
    return UInt32(bit + 1)
  }

  /// The integer an output or feature element must carry for one LED usage,
  /// or zero when the usage is not one of the five boot-keyboard indicators.
  public static func outputValue(for usage: UInt32, in state: UInt8) -> CFIndex {
    guard (1...5).contains(usage) else { return 0 }
    return state & (1 << UInt8(usage - 1)) != 0 ? 1 : 0
  }

  /// Whether an element is a writable representation of one boot-keyboard
  /// indicator. Output is the usual LED report type; feature is accepted for
  /// keyboards that expose indicator control as a feature report instead.
  static func isWritableLED(type: IOHIDElementType, usagePage: UInt32, usage: UInt32) -> Bool {
    (type == .output || type == .feature) && usagePage == 0x08 && (1...5).contains(usage)
  }
}

/// Applies guest keyboard LED state to every matching physical keyboard.
/// macOS has no global keyboard-LED API: LEDs are output or feature elements
/// of each HID keyboard device, so the controller follows keyboard arrival and
/// removal and replays the latest guest state to newly attached devices.
///
/// Construct, apply and release it on the main actor. Writes are rare,
/// synchronous HID output-report operations. A device that refuses one write
/// is counted and retried on the next explicit state or when it is rediscovered;
/// absence of writable LED elements is ordinary hardware variation, not an
/// error.
@MainActor
public final class MacKeyboardLEDController {
  public private(set) var state: UInt8 = 0
  public private(set) var deviceCount = 0
  public private(set) var writeFailureCount = 0

  private let manager: IOHIDManager
  private var devices: [IOHIDDevice] = []
  private var scheduled = false
  private var closed = false

  public convenience init?() {
    let manager = IOHIDManagerCreate(nil, 0)
    self.init(manager: manager)
    IOHIDManagerSetDeviceMatching(manager, [
      kIOHIDDeviceUsagePageKey: NSNumber(value: 0x01),
      kIOHIDDeviceUsageKey: NSNumber(value: 0x06),
    ] as CFDictionary)
    let context = Unmanaged.passUnretained(self).toOpaque()
    IOHIDManagerRegisterDeviceMatchingCallback(manager, keyboardLEDDeviceMatched, context)
    IOHIDManagerRegisterDeviceRemovalCallback(manager, keyboardLEDDeviceRemoved, context)
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    scheduled = true
    guard IOHIDManagerOpen(manager, 0) == kIOReturnSuccess else {
      cleanup()
      return nil
    }
    enumerateDevices()
  }

  private init(manager: IOHIDManager) {
    self.manager = manager
  }

  deinit {
    cleanup()
  }

  /// Publish one complete boot-keyboard LED bitmap. Reserved bits are ignored;
  /// every currently attached keyboard receives all five supported indicators
  /// it exposes, so partial hardware support cannot leave a stale opposite
  /// state in an indicator that is present.
  public func apply(_ state: UInt8) {
    self.state = state & HIDKeyboardLEDs.validMask
    for device in devices { writeState(to: device) }
  }

  public func stop() {
    cleanup()
  }

  private func enumerateDevices() {
    guard let copied = IOHIDManagerCopyDevices(manager) else { return }
    for object in (copied as NSSet).allObjects {
      guard let device = object as? IOHIDDevice else { continue }
      addDevice(device)
    }
  }

  fileprivate func matched(_ device: IOHIDDevice) {
    addDevice(device)
  }

  fileprivate func removed(_ device: IOHIDDevice) {
    devices.removeAll { $0 === device }
    deviceCount = devices.count
  }

  private func addDevice(_ device: IOHIDDevice) {
    guard !devices.contains(where: { $0 === device }) else { return }
    devices.append(device)
    deviceCount = devices.count
    writeState(to: device)
  }

  private func writeState(to device: IOHIDDevice) {
    guard let copied = IOHIDDeviceCopyMatchingElements(device, nil, 0) else { return }
    for object in copied as NSArray {
      guard let element = object as? IOHIDElement else { continue }
      let type = IOHIDElementGetType(element)
      let usage = IOHIDElementGetUsage(element)
      guard HIDKeyboardLEDs.isWritableLED(
        type: type, usagePage: IOHIDElementGetUsagePage(element), usage: usage)
      else { continue }
      let value = IOHIDValueCreateWithIntegerValue(
        nil, element, mach_absolute_time(), HIDKeyboardLEDs.outputValue(for: usage, in: state))
      if IOHIDDeviceSetValue(device, element, value) != kIOReturnSuccess {
        writeFailureCount += 1
      }
    }
  }

  private func cleanup() {
    devices.removeAll()
    deviceCount = 0
    guard !closed else { return }
    closed = true
    if scheduled {
      IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
      scheduled = false
    }
    IOHIDManagerClose(manager, 0)
  }
}


/// IOHID invokes matching callbacks on the run loop the manager is scheduled
/// with. This controller schedules only the main run loop, so the device can
/// cross into the already-correct actor without copying or shared mutation.
private struct MainRunLoopHIDDevice: @unchecked Sendable {
  let device: IOHIDDevice
}

private let keyboardLEDDeviceMatched: IOHIDDeviceCallback = { context, _, _, device in
  guard let context else { return }
  let owner = Unmanaged<MacKeyboardLEDController>.fromOpaque(context).takeUnretainedValue()
  let device = MainRunLoopHIDDevice(device: device)
  MainActor.assumeIsolated { owner.matched(device.device) }
}

private let keyboardLEDDeviceRemoved: IOHIDDeviceCallback = { context, _, _, device in
  guard let context else { return }
  let owner = Unmanaged<MacKeyboardLEDController>.fromOpaque(context).takeUnretainedValue()
  let device = MainRunLoopHIDDevice(device: device)
  MainActor.assumeIsolated { owner.removed(device.device) }
}
