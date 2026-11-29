import LibTesseraNative
import Testing

// The variable DeviceInfo records of Device.list use the section 10.3 wire
// format without a channel-message header: the output buffer is the vector.
// These encoders are the test's independent construction of that contract.

private struct DeviceRecordFields {
  var deviceId: UInt64
  var classRaw: UInt32
  var subKind: UInt32
  var name: [UInt8]
  var vendor: [UInt8]
  var capabilities: [UInt8]
  var flags: UInt32

  init(
    deviceId: UInt64, deviceClass: DeviceClass, subKind: UInt32, name: String,
    vendor: String, capabilities: [UInt8], flags: DeviceInfoFlags
  ) {
    self.deviceId = deviceId
    classRaw = deviceClass.rawValue
    self.subKind = subKind
    self.name = Array(name.utf8)
    self.vendor = Array(vendor.utf8)
    self.capabilities = capabilities
    self.flags = flags.rawValue
  }
}

private struct DeviceInfoWireWriter {
  private(set) var bytes: [UInt8] = []

  mutating func align() {
    while bytes.count % 8 != 0 { bytes.append(0) }
  }

  mutating func put(_ value: UInt64) {
    for shift in stride(from: 0, through: 56, by: 8) {
      bytes.append(UInt8((value >> UInt64(shift)) & 0xff))
    }
  }

  mutating func put(_ value: UInt32) {
    for shift in stride(from: 0, through: 24, by: 8) {
      bytes.append(UInt8((value >> UInt32(shift)) & 0xff))
    }
  }

  mutating func field(_ value: [UInt8]) {
    put(UInt64(value.count))
    bytes.append(contentsOf: value)
    align()
  }

  mutating func record(_ record: DeviceRecordFields) {
    put(record.deviceId)
    put(record.classRaw)
    put(record.subKind)
    field(record.name)
    field(record.vendor)
    field(record.capabilities)
    put(record.flags)
    align()
  }
}

private func deviceInfoVector(_ records: [DeviceRecordFields]) -> [UInt8] {
  var writer = DeviceInfoWireWriter()
  writer.put(UInt64(records.count))
  for record in records { writer.record(record) }
  return writer.bytes
}

private func containsBytes(_ outer: UnsafeRawBufferPointer, _ inner: UnsafeRawBufferPointer) -> Bool {
  guard let outerBase = outer.baseAddress, let innerBase = inner.baseAddress else { return false }
  let start = UInt(bitPattern: outerBase)
  let field = UInt(bitPattern: innerBase)
  return field >= start && field + UInt(inner.count) <= start + UInt(outer.count)
}

@Test func deviceListingsDecodeEveryRecordFieldWithoutCopying() throws {
  let records = [
    DeviceRecordFields(
      deviceId: 0x1122_3344_5566_7788, deviceClass: .sensor,
      subKind: SensorKind.accelerometer.rawValue, name: "imu-µ", vendor: "Tessera",
      capabilities: [1, 2, 3, 250], flags: [.default, .removable]),
    DeviceRecordFields(
      deviceId: 9, deviceClass: .camera, subKind: 2, name: "rear", vendor: "",
      capabilities: [], flags: .wakeCapable),
  ]
  let wire = deviceInfoVector(records)
  try wire.withUnsafeBytes { bytes in
    var list = try DeviceInfoList(wire: bytes)
    #expect(list.count == 2)

    let sensorValue = try list.next()
    let sensor = try #require(sensorValue)
    #expect(sensor.deviceId == records[0].deviceId)
    #expect(sensor.deviceClass == .sensor)
    #expect(SensorKind(rawValue: sensor.subKind) == .accelerometer)
    #expect(Array(sensor.name) == records[0].name)
    #expect(Array(sensor.vendor) == records[0].vendor)
    #expect(Array(sensor.capabilities) == records[0].capabilities)
    #expect(containsBytes(bytes, sensor.name))
    #expect(containsBytes(bytes, sensor.vendor))
    #expect(containsBytes(bytes, sensor.capabilities))
    #expect(sensor.flags.contains(.default))
    #expect(sensor.flags.contains(.removable))
    #expect(!sensor.flags.contains(.wakeCapable))

    let cameraValue = try list.next()
    let camera = try #require(cameraValue)
    #expect(camera.deviceId == records[1].deviceId)
    #expect(camera.deviceClass == .camera)
    #expect(camera.subKind == records[1].subKind)
    #expect(Array(camera.name) == records[1].name)
    #expect(Array(camera.vendor).isEmpty)
    #expect(Array(camera.capabilities).isEmpty)
    #expect(camera.flags.contains(.wakeCapable))
    let end = try list.next()
    #expect(end == nil)
  }
}

@Test func emptyDeviceListingsHaveNoRecords() throws {
  let wire = deviceInfoVector([])
  try wire.withUnsafeBytes { bytes in
    var list = try DeviceInfoList(wire: bytes)
    #expect(list.count == 0)
    let end = try list.next()
    #expect(end == nil)
  }
}

@Test func malformedDeviceListingsAreRejectedWhenWalked() throws {
  let base = DeviceRecordFields(
    deviceId: 1, deviceClass: .sensor, subKind: SensorKind.gyroscope.rawValue,
    name: "gyro", vendor: "Tessera", capabilities: [7], flags: [])
  let valid = deviceInfoVector([base])

  // Every proper prefix is malformed: the vector and its variable fields are
  // exact-length wire values, never a stream a caller may cut short.
  valid.withUnsafeBytes { whole in
    for length in 0..<whole.count {
      #expect(throws: TesseraError.self) {
        var list = try DeviceInfoList(wire: UnsafeRawBufferPointer(rebasing: whole[..<length]))
        while try list.next() != nil {}
      }
    }
  }

  var invalidClass = base
  invalidClass.classRaw = 99
  var trailing = valid
  trailing.append(0)
  var lyingCount = valid
  for index in 0..<8 { lyingCount[index] = 0xff }
  // The four-byte name occupies bytes 32...35 after the vector count, device
  // id, class, subtype and name-count words; byte 36 is its first payload padding byte.
  var nonzeroFieldPadding = valid
  nonzeroFieldPadding[36] = 1
  // Byte 76 follows the final flags word and is the first vector-end padding byte.
  var nonzeroVectorPadding = valid
  nonzeroVectorPadding[76] = 1

  var badWires = [
    deviceInfoVector([invalidClass]), trailing, lyingCount,
    nonzeroFieldPadding, nonzeroVectorPadding,
  ]
  let badNames: [[UInt8]] = [
    [0xFF], [0xC0, 0x80], [0xED, 0xA0, 0x80], [0xF4, 0x90, 0x80, 0x80], [0xE2, 0x82],
  ]
  for badName in badNames {
    var invalidUTF8 = base
    invalidUTF8.name = badName
    badWires.append(deviceInfoVector([invalidUTF8]))
  }

  for wire in badWires {
    _ = wire.withUnsafeBytes { bytes in
      #expect(throws: TesseraError.self) {
        var list = try DeviceInfoList(wire: bytes)
        while try list.next() != nil {}
      }
    }
  }
}

@Test func futureSensorSubKindsRemainVisibleAsRawValues() throws {
  var future = DeviceRecordFields(
    deviceId: 3, deviceClass: .sensor, subKind: 99, name: "future", vendor: "",
    capabilities: [], flags: [])
  future.classRaw = DeviceClass.sensor.rawValue
  let wire = deviceInfoVector([future])
  try wire.withUnsafeBytes { bytes in
    var list = try DeviceInfoList(wire: bytes)
    let value = try list.next()
    let info = try #require(value)
    #expect(info.deviceClass == .sensor)
    #expect(info.subKind == 99)
    #expect(SensorKind(rawValue: info.subKind) == nil)
  }
}
