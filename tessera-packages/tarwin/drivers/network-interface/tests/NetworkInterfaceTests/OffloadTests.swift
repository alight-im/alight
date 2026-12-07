import NetworkInterface
import XCTest

final class OffloadTests: XCTestCase {
  func testNoOffloadHasNoMetadataNoise() {
    XCTAssertTrue(NetworkInterfaceOffloads().validFrameMetadata(segmentSize: 0, vlanTag: 0))
    XCTAssertFalse(NetworkInterfaceOffloads().validFrameMetadata(segmentSize: 1200, vlanTag: 0))
    XCTAssertFalse(NetworkInterfaceOffloads().validFrameMetadata(segmentSize: 0, vlanTag: 100))
  }

  func testSegmentationAndSegmentSizeAreOneFact() {
    let tcp: NetworkInterfaceOffloads = [.checksum, .tcpSegmentation]
    XCTAssertTrue(tcp.validFrameMetadata(segmentSize: 1200, vlanTag: 0))
    XCTAssertFalse(tcp.validFrameMetadata(segmentSize: 0, vlanTag: 0))
    let udp: NetworkInterfaceOffloads = [.udpSegmentation]
    XCTAssertTrue(udp.validFrameMetadata(segmentSize: 1200, vlanTag: 0))
    XCTAssertFalse(udp.validFrameMetadata(segmentSize: 0, vlanTag: 0))
  }

  func testVlanMetadataIsPresentOnlyWithTheVlanBit() {
    XCTAssertTrue(NetworkInterfaceOffloads.vlan.validFrameMetadata(segmentSize: 0, vlanTag: 0x0064))
    XCTAssertFalse(NetworkInterfaceOffloads.checksum.validFrameMetadata(segmentSize: 0, vlanTag: 0x0064))
  }

  func testReceiveCoalescingNamesItsProtocolInACompletion() {
    let bare = NetworkInterfaceOffloads.receiveCoalescing
    XCTAssertFalse(bare.validCompletionMetadata(segmentSize: 0, vlanTag: 0))
    let tcp: NetworkInterfaceOffloads = [.receiveCoalescing, .tcpSegmentation, .checksum]
    XCTAssertTrue(tcp.validCompletionMetadata(segmentSize: 1200, vlanTag: 0))
  }

  func testUnknownBitsRefuseBothKindsOfMetadata() {
    let future = NetworkInterfaceOffloads(rawValue: 0x20)
    XCTAssertFalse(future.validFrameMetadata(segmentSize: 0, vlanTag: 0))
    XCTAssertFalse(future.validCompletionMetadata(segmentSize: 0, vlanTag: 0))
  }

}
