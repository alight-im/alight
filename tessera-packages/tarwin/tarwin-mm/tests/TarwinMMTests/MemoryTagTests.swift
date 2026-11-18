import TarwinMM
import Testing

@Test func userTagModesAndCopyGranuleValidation() {
  #expect(userTagCheckMode(mte: false, systemProcess: true, driver: false, developmentBuild: false) == nil)
  #expect(userTagCheckMode(mte: true, systemProcess: true, driver: false, developmentBuild: false) == .synchronous)
  #expect(userTagCheckMode(mte: true, systemProcess: false, driver: true, developmentBuild: false) == .synchronous)
  #expect(userTagCheckMode(mte: true, systemProcess: false, driver: false, developmentBuild: true) == .synchronous)
  #expect(userTagCheckMode(mte: true, systemProcess: false, driver: false, developmentBuild: false) == .asymmetric)

  let base: UInt = 0x1003
  let tagged = HeapTags.tag(base, tag: 9, mode: .synchronousMTE)
  let tags: [UInt64: UInt8] = [0x1000: 9, 0x1010: 8, 0x1020: 9]
  #expect(userCopyTagsValid(pointer: tagged, length: 13, memoryTagAt: { tags[$0] }))
  #expect(!userCopyTagsValid(pointer: tagged, length: 14, memoryTagAt: { tags[$0] }))
  #expect(userCopyTagsValid(pointer: tagged, length: 0, memoryTagAt: { (_: UInt64) -> UInt8? in nil }))
  #expect(!userCopyTagsValid(pointer: tagged, length: -1, memoryTagAt: { tags[$0] }))
  let untaggedWrong = HeapTags.tag(base, tag: 8, mode: .synchronousMTE)
  #expect(!userCopyTagsValid(pointer: untaggedWrong, length: 1, memoryTagAt: { tags[$0] }))
}
