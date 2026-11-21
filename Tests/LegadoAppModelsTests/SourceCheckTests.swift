import Foundation
import Testing
import LegadoCore
@testable import LegadoAppModels

struct SourceCheckTests {
    @Test func numbersFollowSortedOrderForTrimmedCaseInsensitiveNames() {
        let first = BookSource(bookSourceUrl: "https://one.example", bookSourceName: " Reader ")
        let second = BookSource(bookSourceUrl: "https://two.example", bookSourceName: "reader")
        let unique = BookSource(bookSourceUrl: "https://three.example", bookSourceName: "另一个")
        #expect(duplicateSourceNumbers([second, unique, first]) == [second.id: 1, first.id: 2])
    }

    @Test func checkResultsRoundTrip() throws {
        let time = Date(timeIntervalSinceReferenceDate: 820)
        let results = [
            "https://one.example": SourceCheckResult(reason: nil, milliseconds: 820, checkedAt: time),
            "https://two.example": SourceCheckResult(reason: "检测超时", milliseconds: 15_000, checkedAt: time)
        ]
        let decoded = try JSONDecoder().decode([String: SourceCheckResult].self, from: JSONEncoder().encode(results))
        #expect(decoded == results)
        #expect(decoded["https://one.example"]?.available == true)
        #expect(decoded["https://two.example"]?.available == false)
    }

    @Test @MainActor func deletesOnlyFailedSourcesFromTheCheck() async {
        let failed = BookSource(bookSourceUrl: "https://failed.example", bookSourceName: "失效源")
        let available = BookSource(bookSourceUrl: "https://available.example", bookSourceName: "可用源")
        let unchecked = BookSource(bookSourceUrl: "https://unchecked.example", bookSourceName: "未检测")
        let model = SourceLibraryModel.demo(sources: [failed, available, unchecked])
        await model.load()
        model.checkResults = [
            failed.id: .init(reason: "没有搜索结果", milliseconds: 20, checkedAt: Date()),
            available.id: .init(reason: nil, milliseconds: 32, checkedAt: Date())
        ]
        model.checkedIDs = [failed.id, available.id]
        await model.remove(sourceIDs: model.failedCheckIDs)
        #expect(Set(model.sources.map(\.id)) == [available.id, unchecked.id])
        #expect(model.checkResults[failed.id] == nil)
        #expect(model.checkResults[available.id]?.available == true)
    }
}
