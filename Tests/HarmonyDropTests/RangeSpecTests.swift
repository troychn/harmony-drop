import Testing
@testable import HarmonyDrop

@Suite("Range 头解析")
struct RangeSpecTests {
    @Test("没有 Range 头时返回 none")
    func noHeader() {
        #expect(RangeSpec.parse(nil, size: 100) == .none)
        #expect(RangeSpec.parse("", size: 100) == .none)
    }

    @Test("合法闭区间")
    func closedRange() {
        #expect(RangeSpec.parse("bytes=0-49", size: 100) == .satisfiable(start: 0, end: 49))
        #expect(RangeSpec.parse("bytes=10-10", size: 100) == .satisfiable(start: 10, end: 10))
    }

    @Test("开区间与尾部截断")
    func openRange() {
        #expect(RangeSpec.parse("bytes=50-", size: 100) == .satisfiable(start: 50, end: 99))
        #expect(RangeSpec.parse("bytes=50-999", size: 100) == .satisfiable(start: 50, end: 99))
    }

    @Test("后缀区间")
    func suffixRange() {
        #expect(RangeSpec.parse("bytes=-20", size: 100) == .satisfiable(start: 80, end: 99))
        #expect(RangeSpec.parse("bytes=-200", size: 100) == .satisfiable(start: 0, end: 99))
    }

    @Test("越界、空文件、后缀 0 返回 unsatisfiable")
    func unsatisfiable() {
        #expect(RangeSpec.parse("bytes=100-200", size: 100) == .unsatisfiable)
        #expect(RangeSpec.parse("bytes=0-0", size: 0) == .unsatisfiable)
        #expect(RangeSpec.parse("bytes=-0", size: 100) == .unsatisfiable)
    }

    @Test("非法与多区间按 RFC 忽略 Range")
    func invalid() {
        #expect(RangeSpec.parse("items=0-1", size: 100) == .full)
        #expect(RangeSpec.parse("bytes=abc", size: 100) == .full)
        #expect(RangeSpec.parse("bytes=0-1,5-6", size: 100) == .full)
        #expect(RangeSpec.parse("bytes=5-3", size: 100) == .full)
        #expect(RangeSpec.parse("bytes=", size: 100) == .full)
    }
}
