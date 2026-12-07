import NetworkInterface
import Synchronization
import TarwinIPC
import TarwinNetWire
import XCTest

@testable import WiFiDriver

/// Behavioral evidence of the Ethernet/802.11 network boundary: exact
/// translation, ring ownership, filter semantics, loss counters and bounded
/// receive holding.
final class WiFiNetworkTests: XCTestCase {
  final class RingMemory {
    let raw: UnsafeMutableRawPointer
    let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
    var view: UnsafeBufferPointer<Atomic<UInt32>> { UnsafeBufferPointer(cells) }
    init(count: UInt32 = 64) {
      let bytes = Int(RingFormat.records) + 2 * Int(count) * 64
      raw = .allocate(byteCount: bytes, alignment: 4096)
      cells = .init(start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
      for index in cells.indices { cells.initializeElement(at: index, to: Atomic(0)) }
      cells[0].store(RingFormat.magic, ordering: .relaxed)
      cells[1].store(UInt32(RingFormat.version), ordering: .relaxed)
      cells[2].store(count, ordering: .relaxed)
      cells[3].store(64, ordering: .relaxed)
    }
    deinit { cells.deinitialize(); raw.deallocate() }
  }

  final class Memory: WiFiNetworkFrameMemory {
    let base: UInt64 = 0x4000_0000
    var bytes: [UInt8]
    init(count: Int = 512 * 2048) { bytes = [UInt8](repeating: 0, count: count) }
    private func range(_ address: UInt64, _ count: Int) -> Range<Int>? {
      guard address >= base, count >= 0, address - base <= UInt64(bytes.count),
        count <= bytes.count - Int(address - base)
      else { return nil }
      return Int(address - base)..<Int(address - base) + count
    }
    func read(_ address: UInt64, count: Int) -> [UInt8]? {
      range(address, count).map { Array(bytes[$0]) }
    }
    func write(_ address: UInt64, _ data: ArraySlice<UInt8>) -> Bool {
      guard let range = range(address, data.count) else { return false }
      bytes.replaceSubrange(range, with: data)
      return true
    }
  }

  final class Hardware: WiFiHardware {
    var frames: [[UInt8]] = []
    var refuse = false
    struct Refusal: Error {}
    func tune(channel: WiFiChannel, maximumTransmitPowerdBm: Int?, scanAddress: [UInt8]?) throws {}
    func transmit(_ frame: [UInt8]) throws {
      if refuse { throw Refusal() }
      frames.append(frame)
    }
    func installKeys(pairwise: [UInt8], group: [UInt8], groupIdentifier: UInt8, integrity: WiFiKeys.IntegrityKey?) throws {}
    func installGroupKey(key: [UInt8], identifier: UInt8, integrity: WiFiKeys.IntegrityKey?) throws {}
    func clearKeys() throws {}
  }

  final class Rig {
    static let station: [UInt8] = [2, 0, 0, 0, 0, 1]
    static let bssid: [UInt8] = [2, 0, 0, 0, 0, 9]
    static let epoch: UInt64 = 17
    static let slot = 2048
    let ring = RingMemory()
    let memory = Memory()
    let hardware = Hardware()
    let dataPath: WiFiNetworkDataPath
    var toDriver: RingEndpoint
    var fromDriver: RingEndpoint
    var nextID: UInt64 = 1
    var completions: [NetFrameDone] = []
    init(backlog: Int = 256, sequenceNumbers: WiFiSequenceNumbers? = nil) {
      toDriver = RingEndpoint(fresh: ring.view, completion: false, producer: true)!
      fromDriver = RingEndpoint(fresh: ring.view, completion: true, producer: false)!
      dataPath = WiFiNetworkDataPath(
        station: Self.station, bssid: Self.bssid, hardware: hardware, frames: ring.view,
        memory: memory, epoch: Self.epoch, frameBacklog: backlog,
        sequenceNumbers: sequenceNumbers)!
    }
    func address(_ slot: Int) -> UInt64 { memory.base + UInt64(slot * Self.slot) }
    func collect() {
      var record = RingRecord()
      while case .transferred = fromDriver.pop(into: &record) {
        completions.append(NetFrameDone(record: record)!)
      }
    }
    @discardableResult func send(_ ethernet: [UInt8], slot: Int = 0) -> UInt64 {
      XCTAssertTrue(memory.write(address(slot), ethernet[...]))
      let id = nextID; nextID += 1
      let frame = NetFrame(direction: .transmit, queue: 0, id: id, epoch: Self.epoch, iova: address(slot), bytes: UInt32(ethernet.count))!
      if case .transferred = toDriver.push(frame.record()) {} else { XCTFail("the ring fixture is full") }
      return id
    }
    @discardableResult func post(slot: Int) -> UInt64 {
      let id = nextID; nextID += 1
      let frame = NetFrame(direction: .receive, queue: 0, id: id, epoch: Self.epoch, iova: address(slot), bytes: 1514)!
      if case .transferred = toDriver.push(frame.record()) {} else { XCTFail("the ring fixture is full") }
      return id
    }
    func service() { _ = dataPath.service(); collect() }
    func ethernet(payload: [UInt8] = [1, 2, 3], type: UInt16 = 0x0800, source: [UInt8] = Rig.station, destination: [UInt8] = [2, 0, 0, 0, 0, 8]) -> [UInt8] {
      destination + source + [UInt8(type >> 8), UInt8(type & 0xff)] + payload
    }
    func radioFrame(destination: [UInt8] = Rig.station, source: [UInt8] = [2, 0, 0, 0, 0, 8], etherType: UInt16 = 0x0800, payload: [UInt8] = [4, 5, 6]) -> [UInt8] {
      var body = WiFiEthernetTranslation.snapPrefix
      body += [UInt8(etherType >> 8), UInt8(etherType & 0xff)]
      body += payload
      return WiFiFrames.encode(
        kind: .data, receiver: destination, transmitter: Rig.bssid, bssid: source,
        sequence: 0, fromDS: true, protected: true, body: body)!
    }
  }

  func testTransmitIsCopiedTranslatedAndCompleted() {
    let rig = Rig()
    rig.dataPath.connected()
    let ethernet = rig.ethernet(payload: Array(0..<100))
    let id = rig.send(ethernet)
    rig.service()
    XCTAssertEqual(rig.hardware.frames.count, 1)
    guard let radio = rig.hardware.frames.first,
      let decoded = try? WiFiFrames.decode(radio)
    else { return XCTFail("no radio transmission") }
    XCTAssertTrue(decoded.toDS)
    XCTAssertTrue(decoded.protectedFrame)
    XCTAssertFalse(decoded.fromDS)
    XCTAssertEqual(decoded.receiver, Rig.bssid)
    XCTAssertEqual(decoded.transmitter, Rig.station)
    XCTAssertEqual(decoded.bssid, Array(ethernet[0..<6]))
    XCTAssertEqual(Array(decoded.body[6...]), Array(ethernet[12...]))
    XCTAssertEqual(rig.completions, [NetFrameDone(direction: .transmit, queue: 0, id: id, epoch: Rig.epoch, bytes: UInt32(ethernet.count))!])
  }

  func testPowerSaveStateIsCarriedInEverySubsequentDataFrame() throws {
    let rig = Rig()
    rig.dataPath.connected()
    rig.dataPath.setPowerSave(true)
    _ = rig.send(rig.ethernet(payload: [1]), slot: 0)
    rig.service()
    guard let sleeping = rig.hardware.frames.first,
      let decodedSleeping = try? WiFiFrames.decode(sleeping)
    else { return XCTFail("no sleeping transmission") }
    XCTAssertTrue(decodedSleeping.powerManagement)
    rig.dataPath.setPowerSave(false)
    _ = rig.send(rig.ethernet(payload: [2]), slot: 1)
    rig.service()
    guard rig.hardware.frames.count == 2,
      let decodedAwake = try? WiFiFrames.decode(rig.hardware.frames[1])
    else { return XCTFail("no awake transmission") }
    XCTAssertFalse(decodedAwake.powerManagement)
  }

  func testQoSAssociationTransmitsAndReceivesQoSData() {
    let rig = Rig()
    rig.dataPath.connected(usesQoS: true)
    let ethernet = rig.ethernet(payload: [8, 8, 8])
    _ = rig.send(ethernet)
    rig.service()
    guard let radio = rig.hardware.frames.first,
      let decoded = try? WiFiFrames.decode(radio)
    else { return XCTFail("no QoS radio transmission") }
    XCTAssertEqual(.qosData, decoded.kind)
    XCTAssertEqual(0, decoded.qosControl)
    XCTAssertNotNil(WiFiEthernetTranslation.body(ethernet: ethernet))
    var body = WiFiEthernetTranslation.snapPrefix
    body += [0x08, 0x00, 8, 8, 8]
    let inbound = WiFiFrames.encode(
      kind: .qosData, receiver: Rig.station, transmitter: Rig.bssid,
      bssid: [2, 0, 0, 0, 0, 8], sequence: 0, fromDS: true, protected: true,
      body: body)!
    let post = rig.post(slot: 6)
    rig.service()
    XCTAssertTrue(rig.dataPath.received(frame: inbound))
    rig.service()
    XCTAssertTrue(rig.completions.contains { $0.id == post })
  }

  func testReceiveIsTranslatedIntoPostedBuffer() {
    let rig = Rig()
    rig.dataPath.connected()
    let post = rig.post(slot: 3)
    rig.service()
    XCTAssertTrue(rig.dataPath.received(frame: rig.radioFrame(payload: [9, 8, 7])))
    rig.service()
    guard let completion = rig.completions.first(where: { $0.id == post }) else {
      return XCTFail("no receive completion")
    }
    let bytes = rig.memory.read(rig.address(3), count: Int(completion.bytes))
    XCTAssertEqual(bytes, rig.ethernet(payload: [9, 8, 7], source: [2, 0, 0, 0, 0, 8], destination: Rig.station))
  }

  func testEAPOLNeverReachesNetworkInput() {
    let rig = Rig()
    rig.dataPath.connected()
    _ = rig.post(slot: 4)
    rig.service()
    XCTAssertFalse(rig.dataPath.received(frame: rig.radioFrame(etherType: 0x888e, payload: [1, 2])))
    rig.service()
    XCTAssertTrue(rig.completions.isEmpty)
    XCTAssertEqual(rig.dataPath.statistics.framesReceived, 0)
  }

  func testNetworkCannotTransmitEAPOLOverrideTraffic() {
    let rig = Rig()
    rig.dataPath.connected()
    let id = rig.send(rig.ethernet(type: 0x888e), slot: 16)
    rig.service()
    XCTAssertTrue(rig.hardware.frames.isEmpty)
    XCTAssertEqual(rig.completions.first?.id, id)
    XCTAssertEqual(rig.dataPath.statistics.transmitErrors, 1)
  }

  func testDisconnectedTransmissionReleasesMemoryAndCountsError() {
    let rig = Rig()
    let id = rig.send(rig.ethernet(), slot: 5)
    rig.service()
    XCTAssertTrue(rig.hardware.frames.isEmpty)
    XCTAssertEqual(rig.completions.first?.id, id)
    XCTAssertEqual(rig.dataPath.statistics.transmitErrors, 1)
  }

  func testHardwareRefusalReleasesMemoryAndCountsError() {
    let rig = Rig()
    rig.dataPath.connected()
    rig.hardware.refuse = true
    let id = rig.send(rig.ethernet(), slot: 6)
    rig.service()
    XCTAssertEqual(rig.completions.first?.id, id)
    XCTAssertEqual(rig.dataPath.statistics.transmitErrors, 1)
    XCTAssertEqual(rig.dataPath.statistics.framesSent, 0)
  }

  func testMulticastFilterGovernsRadioInput() {
    let rig = Rig()
    rig.dataPath.connected()
    let group = NetworkHardwareAddress(1, 0, 0, 0, 0, 4)
    if case .failure = rig.dataPath.setReceiveFilter(NetworkReceiveFilter(multicast: [])) { XCTFail("an empty multicast filter was refused") }
    _ = rig.post(slot: 7)
    rig.service()
    _ = rig.dataPath.received(frame: rig.radioFrame(destination: group.bytes))
    rig.service()
    XCTAssertEqual(rig.dataPath.statistics.framesReceived, 0)
    if case .failure = rig.dataPath.setReceiveFilter(NetworkReceiveFilter(multicast: [group])) { XCTFail("a group filter was refused") }
    _ = rig.dataPath.received(frame: rig.radioFrame(destination: group.bytes))
    rig.service()
    XCTAssertEqual(rig.dataPath.statistics.framesReceived, 1)
  }

  func testHeldReceiveIsBoundedAndOldestOrderingIsPreserved() {
    let rig = Rig(backlog: 2)
    rig.dataPath.connected()
    for value: UInt8 in 1...4 {
      _ = rig.dataPath.received(frame: rig.radioFrame(payload: [value]))
    }
    XCTAssertEqual(rig.dataPath.statistics.receiveDropped, 2)
    let first = rig.post(slot: 8)
    let second = rig.post(slot: 9)
    rig.service()
    XCTAssertEqual(rig.completions.map(\.id), [first, second])
    XCTAssertEqual(rig.memory.read(rig.address(8), count: 15)?.last, 1)
    XCTAssertEqual(rig.memory.read(rig.address(9), count: 15)?.last, 2)
  }
  func testScatterTransmitIsGatheredBeforeRadioTransmission() {
    let rig = Rig()
    rig.dataPath.connected()
    let first = rig.ethernet(payload: [1, 2], destination: [2, 0, 0, 0, 0, 8])
    let second: [UInt8] = [3, 4, 5]
    XCTAssertTrue(rig.memory.write(rig.address(10), first[...]))
    XCTAssertTrue(rig.memory.write(rig.address(11), second[...]))
    var vector: [UInt8] = []
    for (address, count) in [(rig.address(10), first.count), (rig.address(11), second.count)] {
      for shift in stride(from: 0, through: 56, by: 8) { vector.append(UInt8(truncatingIfNeeded: address >> shift)) }
      vector += [UInt8(count), UInt8(count >> 8), UInt8(count >> 16), UInt8(count >> 24), 0, 0, 0, 0]
    }
    XCTAssertTrue(rig.memory.write(rig.address(12), vector[...]))
    let id = rig.nextID; rig.nextID += 1
    let frame = NetFrame(
      direction: .transmit, queue: 0, id: id, epoch: Rig.epoch, iova: 0,
      bytes: UInt32(first.count + second.count), scatterList: rig.address(12), scatterVectors: 2)!
    if case .transferred = rig.toDriver.push(frame.record()) {} else { return XCTFail("the ring fixture is full") }
    rig.service()
    XCTAssertEqual(rig.hardware.frames.count, 1)
    let decoded = try? WiFiFrames.decode(rig.hardware.frames[0])
    XCTAssertEqual(Array(decoded?.body.dropFirst(8) ?? []), Array(first[14...]) + second)
    XCTAssertEqual(rig.completions.first?.id, id)
  }

  func testBroadcastPassesDefaultFilterAndWrongBSSIDDoesNot() {
    let rig = Rig()
    rig.dataPath.connected()
    _ = rig.post(slot: 13)
    rig.service()
    _ = rig.dataPath.received(frame: rig.radioFrame(destination: WiFiFrames.broadcast))
    rig.service()
    XCTAssertEqual(rig.dataPath.statistics.framesReceived, 1)
    var wrong = rig.radioFrame()
    wrong[10] ^= 1
    _ = rig.dataPath.received(frame: wrong)
    var unprotected = rig.radioFrame()
    unprotected[1] &= ~0x40
    _ = rig.dataPath.received(frame: unprotected)
    rig.service()
    XCTAssertEqual(rig.dataPath.statistics.framesReceived, 1)
  }

  func testForeignTransmitSourceCannotBeSpoofed() {
    let rig = Rig()
    rig.dataPath.connected()
    let id = rig.send(rig.ethernet(source: [2, 0, 0, 0, 0, 7]), slot: 14)
    rig.service()
    XCTAssertTrue(rig.hardware.frames.isEmpty)
    XCTAssertEqual(rig.completions.first?.id, id)
    XCTAssertEqual(rig.dataPath.statistics.transmitErrors, 1)
  }

  func testWrongEpochRecordIsRefusedWithoutCompletion() {
    let rig = Rig()
    rig.dataPath.connected()
    let frame = NetFrame(
      direction: .transmit, queue: 0, id: 99, epoch: Rig.epoch + 1, iova: rig.address(0), bytes: 14)!
    if case .transferred = rig.toDriver.push(frame.record()) {} else { return XCTFail("the ring fixture is full") }
    rig.service()
    XCTAssertTrue(rig.completions.isEmpty)
    XCTAssertEqual(rig.dataPath.statistics.recordsRefused, 1)
  }

  func testBadReceiveBufferIsSkippedWithoutLosingOldestFrame() {
    let rig = Rig()
    rig.dataPath.connected()
    let bad = rig.nextID; rig.nextID += 1
    let badFrame = NetFrame(
      direction: .receive, queue: 0, id: bad, epoch: Rig.epoch, iova: 0x2000, bytes: 1514)!
    if case .transferred = rig.toDriver.push(badFrame.record()) {} else { return XCTFail("the ring fixture is full") }
    let good = rig.post(slot: 15)
    rig.service()
    _ = rig.dataPath.received(frame: rig.radioFrame(payload: [6, 6, 6]))
    rig.service()
    XCTAssertEqual(rig.completions.map(\.id), [good])
    XCTAssertEqual(rig.memory.read(rig.address(15), count: 17)?.last, 6)
    XCTAssertEqual(rig.dataPath.statistics.recordsRefused, 1)
  }

  func testInterfaceLinkFollowsOnlyExactAssociationEdges() {
    let ring = RingMemory()
    guard let endpoint = WiFiNetworkInterface(
      station: Rig.station, bssid: Rig.bssid, hardware: Hardware(), frames: ring.view,
      memory: Memory(), epoch: Rig.epoch)
    else { return XCTFail("construction failed") }
    XCTAssertEqual(endpoint.link(), .success(NetworkLink(connected: false)))
    endpoint.disconnected()
    XCTAssertEqual(endpoint.link(), .success(NetworkLink(connected: false)))
    endpoint.connected()
    XCTAssertEqual(endpoint.link(), .success(NetworkLink(connected: true)))
    endpoint.connected()
    XCTAssertEqual(endpoint.link(), .success(NetworkLink(connected: true)))
    endpoint.disconnected()
    XCTAssertEqual(endpoint.link(), .success(NetworkLink(connected: false)))
  }

  func testReceiveHoldingCostIsCapacityBounded() {
    // Scale evidence: once the fixed holding queue is full every further
    // input is a constant-cost drop, never a scan or unbounded append.
    let rig = Rig(backlog: 256)
    rig.dataPath.connected()
    measure {
      for round: UInt8 in 0..<8 {
        for value: UInt8 in 0...255 {
          _ = rig.dataPath.received(frame: rig.radioFrame(payload: [value &+ round]))
        }
      }
    }
    XCTAssertEqual(rig.dataPath.statistics.framesReceived, 0)
    XCTAssertGreaterThan(rig.dataPath.statistics.receiveDropped, 0)
  }

  func testSharedSequenceNumbersServeMLMEAndNetworkDataInOrder() {
    let sequenceNumbers = WiFiSequenceNumbers()
    guard
      let mlme = WiFiMLME(
        station: Rig.station, ssid: Array("net".utf8), passphrase: Array("passphrase".utf8),
        channels: [1], entropy: { [UInt8](repeating: 1, count: 32) },
        sequenceNumbers: sequenceNumbers)
    else { return XCTFail("mlme construction failed") }
    let rig = Rig(sequenceNumbers: sequenceNumbers)
    var binding = WiFiStationBinding(mlme: mlme, hardware: rig.hardware)
    do { _ = try binding.apply(.start(atNs: 0)) } catch { return XCTFail("scan start failed") }
    rig.dataPath.connected()
    let id = rig.send(rig.ethernet(), slot: 17)
    rig.service()
    XCTAssertEqual(rig.completions.first?.id, id)
    XCTAssertEqual(rig.hardware.frames.count, 2)
    guard rig.hardware.frames.count == 2,
      let probe = try? WiFiFrames.decode(rig.hardware.frames[0]),
      let data = try? WiFiFrames.decode(rig.hardware.frames[1])
    else { return XCTFail("missing transmissions") }
    XCTAssertEqual(probe.sequence + 1, data.sequence)
  }

  func testCompositionRaisesAndLowersLinkOnlyOnRealEdges() {
    guard
      let mlme = WiFiMLME(
        station: Rig.station, ssid: Array("net".utf8), passphrase: Array("passphrase".utf8),
        channels: [1], entropy: { [UInt8](repeating: 1, count: 32) })
    else { return XCTFail("mlme construction failed") }
    let hardware = Hardware()
    let ring = RingMemory()
    guard let network = WiFiNetworkInterface(
      station: Rig.station, bssid: Rig.bssid, hardware: hardware, frames: ring.view,
      memory: Memory(), epoch: Rig.epoch)
    else { return XCTFail("interface construction failed") }
    let changes = Atomic(0)
    let composition = WiFiStationInterfaceComposition(
      binding: WiFiStationBinding(mlme: mlme, hardware: hardware), network: network,
      linkChanged: { changes.add(1, ordering: .relaxed) })
    composition.reflect([.failed(.scanEmpty)])
    XCTAssertEqual(try? network.link().get().connected, false)
    XCTAssertEqual(changes.load(ordering: .relaxed), 0)
    composition.reflect([.connected(associationID: 1)])
    composition.reflect([.connected(associationID: 1)])
    XCTAssertEqual(try? network.link().get().connected, true)
    XCTAssertEqual(changes.load(ordering: .relaxed), 1)
    composition.reflect([.clearKeys])
    composition.reflect([.failed(.tornDown(3))])
    XCTAssertEqual(try? network.link().get().connected, false)
    XCTAssertEqual(changes.load(ordering: .relaxed), 2)
  }

  func testInterfaceEndpointRemovalAndBadFilterFailClosed() {
    let ring = RingMemory()
    let memory = Memory()
    let hardware = Hardware()
    guard let owned = WiFiNetworkInterface(
      station: Rig.station, bssid: Rig.bssid, hardware: hardware, frames: ring.view,
      memory: memory, epoch: Rig.epoch)
    else { return XCTFail("construction failed") }
    if case .failure(.invalidRequest) = owned.setReceiveFilter(
      NetworkReceiveFilter(multicast: [NetworkHardwareAddress(2, 0, 0, 0, 0, 1)]))
    {} else { XCTFail("a unicast address was admitted as a multicast filter") }
    owned.remove()
    XCTAssertEqual(owned.link(), .failure(.deviceRemoved))
    guard case .failure(.deviceRemoved) = owned.framesWaiting(queue: 0) else { return XCTFail("a removed interface served frames") }
  }

}
