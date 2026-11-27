import Testing

@testable import Kten

@Suite("Kten keyed store")
struct KeyedStoreTests {
  @Test func storedContentReadsBackAndNilContentIsNotRemoval() {
    var store = KtenKeyedStore<String, Int>()
    store.store(1, forKey: "one")
    store.store(nil, forKey: "empty")
    #expect(store["one"]! == 1)
    #expect(store["empty"]! == nil)
    #expect(store.contains("empty"), "an entry stored without content is still an entry")
    #expect(store.count == 2)
  }

  @Test func absentKeysAndStoredNothingReadDifferently() {
    var store = KtenKeyedStore<String, Int>()
    store.store(nil, forKey: "empty")
    #expect(store["missing"] == nil, "outer nil: no entry")
    #expect(store["empty"] != nil, "outer some: an entry exists")
    #expect(store["empty"]! == nil, "inner nil: the entry holds nothing")
  }

  @Test func removeDeletesTheEntryNotJustItsContent() {
    var store = KtenKeyedStore<String, Int>()
    store.store(nil, forKey: "empty")
    store.remove("empty")
    #expect(store["empty"] == nil)
    #expect(!store.contains("empty"))
    #expect(store.isEmpty)
  }

  @Test func iterationVisitsEveryEntryWithItsContent() {
    var store = KtenKeyedStore<String, Int>()
    store.store(2, forKey: "two")
    store.store(nil, forKey: "empty")
    let entries = store.sorted { $0.key < $1.key }
    #expect(entries.map(\.key) == ["empty", "two"])
    #expect(entries[0].content == nil)
    #expect(entries[1].content == 2)
  }

  @Test func equalityComparesContentAndEmptiness() {
    var first = KtenKeyedStore<String, Int>()
    var second = KtenKeyedStore<String, Int>()
    first.store(nil, forKey: "empty")
    second.store(nil, forKey: "empty")
    #expect(first == second)
    second.remove("empty")
    #expect(first != second, "an empty entry and no entry are not equal")
  }
}
