import Testing
import TarwinArchRv64

@Test func guestRunRefusesAStateThatWouldNotEnterAGuest() {
  let spv = RvGuestRunWord.previousVirtualization
  #expect(RvGuestRunWord.admits(wordCount: RvGuestRunWord.count, hstatus: spv))
  #expect(RvGuestRunWord.admits(wordCount: RvGuestRunWord.count, hstatus: ~0))
  // Without SPV the entry would continue in the host.
  #expect(!RvGuestRunWord.admits(wordCount: RvGuestRunWord.count, hstatus: 0))
  #expect(!RvGuestRunWord.admits(wordCount: RvGuestRunWord.count, hstatus: ~spv))
  // A block the assembly would read or write past.
  #expect(!RvGuestRunWord.admits(wordCount: RvGuestRunWord.count - 1, hstatus: spv))
  #expect(!RvGuestRunWord.admits(wordCount: RvGuestRunWord.count + 1, hstatus: spv))
  #expect(!RvGuestRunWord.admits(wordCount: 0, hstatus: spv))
}
