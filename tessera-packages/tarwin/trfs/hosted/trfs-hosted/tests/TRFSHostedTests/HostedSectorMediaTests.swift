import TarwinBlockHosted
import TarwinDevice
import TarwinReadOnlyFS
import XCTest

@testable import TRFSHosted

private final class NoShares: ReadOnlyShares {
  func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? { nil }
  func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool { false }
}

final class HostedSectorMediaTests: XCTestCase {
  var dir = ""
  override func setUp() { dir = tempDir() }
  override func tearDown() { removeTree(dir) }

  func testWholeSectorsRoundTripThroughAReopenedHostedImage() throws {
    let path = dir + "/sectors.img"
    let written = [UInt8](0..<16).flatMap { seed in
      [UInt8](repeating: UInt8(seed * 17), count: 256)
    }
    do {
      let device = try HostedBlockDevice.create(path: path, blocks: 4)
      var media = HostedBlockSectorMedia(device: device)
      XCTAssertEqual(media.sectorBytes, 4096)
      XCTAssertEqual(media.sectorCount, 4)
      XCTAssertTrue(media.writeSector(2, bytes: written[...]))
      XCTAssertTrue(media.flush())
      XCTAssertEqual(media.readSector(2), written)
    }

    let reopened = try HostedBlockDevice.open(path: path)
    let media = HostedBlockSectorMedia(device: reopened)
    XCTAssertEqual(media.readSector(2), written)
    XCTAssertEqual(media.readSector(3), [UInt8](repeating: 0, count: 4096))
  }

  func testByteRangeWritesMergeOnlyPartialHostedSectors() throws {
    let path = dir + "/bytes.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 4)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    var initial = [UInt8](repeating: 0, count: 8192)
    for index in initial.indices { initial[index] = UInt8(truncatingIfNeeded: index / 16) }
    XCTAssertTrue(media.write(at: 0, bytes: initial))

    let replacement = [UInt8](repeating: 0xa5, count: 3000)
    XCTAssertTrue(media.write(at: 1000, bytes: replacement))
    var expected = initial
    expected.replaceSubrange(1000..<4000, with: replacement)
    XCTAssertEqual(media.read(at: 0, count: 8192), expected)
    XCTAssertTrue(media.flush())
  }

  func testHostedPartitionWindowIsConfinedToItsByteRange() throws {
    let path = dir + "/partition.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 4)
    let sectors = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    var window = VolumeMediaWindow(medium: sectors, offset: 4096, byteCount: 4096)!
    let byte = [UInt8(0x5c)]
    XCTAssertTrue(window.write(at: 4095, bytes: byte))
    XCTAssertFalse(window.write(at: 4096, bytes: byte))
    XCTAssertEqual(window.read(at: 4095, count: 1), byte)
    XCTAssertNil(window.read(at: 4096, count: 1))
  }

  /// A minimal empty FAT12 volume, written as bytes over the hosted sector
  /// medium. Its first allocation-table entry carries the media descriptor
  /// that the independent format layout requires; every other root and data
  /// byte is the zero state of the fresh hosted image.
  private func writeEmptyFat12(
    to media: inout SectorVolumeMedia<HostedBlockSectorMedia>
  ) {
    func put(_ bytes: inout [UInt8], _ at: Int, _ value: Int, _ count: Int) {
      for index in 0..<count {
        bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
      }
    }
    var boot = [UInt8](repeating: 0, count: 512)
    boot[0] = 0xeb
    boot[1] = 0x3c
    boot[2] = 0x90
    put(&boot, 11, 512, 2)
    boot[13] = 1
    put(&boot, 14, 1, 2)
    boot[16] = 1
    put(&boot, 17, 16, 2)
    put(&boot, 19, 100, 2)
    boot[21] = 0xf8
    put(&boot, 22, 1, 2)
    boot[510] = 0x55
    boot[511] = 0xaa
    XCTAssertTrue(media.write(at: 0, bytes: boot))
    var table = [UInt8](repeating: 0, count: 512)
    table[0] = 0xf8
    table[1] = 0xff
    table[2] = 0xff
    XCTAssertTrue(media.write(at: 512, bytes: table))
  }

  func testWritableFatServerMountsAVolumeOnTheHostedBlockImage() throws {
    let path = dir + "/fat.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 16)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat12(to: &media)

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let requests = mapping.endpoint(completion: false, producer: false)!
    let replies = mapping.endpoint(completion: true, producer: true)!
    guard var server = HostedRemovableServer.fat(
      device: device, epoch: 17, requests: requests, replies: replies)
    else {
      XCTFail("a valid FAT12 volume on a hosted image did not mount")
      return
    }
    var shares = NoShares()
    XCTAssertEqual(
      server.step(shares: &shares, signalSpace: {}, signalReply: {}), .waitRequest)
  }

  func testRemovableServerRefusesABlankHostedImage() throws {
    let path = dir + "/blank.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 4)
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let fatRequests = mapping.endpoint(completion: false, producer: false)!
    let fatReplies = mapping.endpoint(completion: true, producer: true)!
    if case .some = HostedRemovableServer.fat(
      device: device, epoch: 17, requests: fatRequests, replies: fatReplies)
    {
      XCTFail("a blank image mounted as FAT")
    }

    let exFatRequests = mapping.endpoint(completion: false, producer: false)!
    let exFatReplies = mapping.endpoint(completion: true, producer: true)!
    if case .some = HostedRemovableServer.exFat(
      device: device, epoch: 17, requests: exFatRequests, replies: exFatReplies)
    {
      XCTFail("a blank image mounted as exFAT")
    }
  }
}
