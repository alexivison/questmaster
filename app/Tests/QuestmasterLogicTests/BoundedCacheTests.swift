import Foundation
import QuestmasterCore

struct BoundedCacheTests {
    static func run() {
        holdsAValueAndComputesItOnce()
        dropsEverythingOnReachingTheLimit()
        print("BoundedCacheTests: all tests passed")
    }

    private static func holdsAValueAndComputesItOnce() {
        let cache = BoundedCache<String, Int>(limit: 3)
        var computed = 0
        for _ in 0..<5 {
            let value = cache.value(for: "a") {
                computed += 1
                return 7
            }
            expect(value == 7, "a held value comes back as stored")
        }
        expect(computed == 1, "a key is computed once while it is held")
        expect(cache.value(for: "b") { 8 } == 8 && cache.count == 2, "another key is held beside it")
    }

    private static func dropsEverythingOnReachingTheLimit() {
        let cache = BoundedCache<Int, Int>(limit: 3)
        for key in 0..<3 {
            _ = cache.value(for: key) { key * 10 }
        }
        expect(cache.count == 3, "the cache fills to its limit")
        var computed = 0
        _ = cache.value(for: 99) {
            computed += 1
            return 990
        }
        expect(cache.count == 1, "a new key at the limit starts the table over with only itself")
        _ = cache.value(for: 0) {
            computed += 1
            return 0
        }
        expect(computed == 2, "a dropped key is computed again")
        for key in 0..<1000 {
            _ = cache.value(for: key) { key }
        }
        expect(cache.count <= 3, "the cache never holds more than its limit")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("BoundedCacheTests failed: \(message)\n", stderr)
            Foundation.exit(1)
        }
    }
}
