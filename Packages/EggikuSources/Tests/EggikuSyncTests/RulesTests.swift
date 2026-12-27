import EggikuBackup
import Foundation
import Testing
@testable import EggikuSync

private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_760_000_000 + seconds) }
private func phone(_ page: Int, _ finished: Bool = false, _ time: Double) -> SyncMark { SyncMark(place: SyncPlace(page: page, finished: finished), at: at(time)) }
private func shared(_ page: Int, _ read: Bool = false, _ time: Double, version: Int64 = 4) -> AndroidChapter {
    AndroidChapter(url: "/chapter/x", name: "", read: read, lastPageRead: page, changedAt: at(time), version: version)
}
private let now = at(10_000)

struct RulesTests {
    @Test func whoeverMovedWins() {
        let agreed = SyncPlace(page: 3, finished: false)
        // Only the phone moved, though Android touched the chapter later for another reason.
        #expect(SyncRules.step(phone: phone(8, 100), shared: shared(3, 500), agreed: agreed, now: now) == .send(phone(8, 100), version: 5))
        // Only Android moved, even backwards on purpose.
        #expect(SyncRules.step(phone: phone(3, 100), shared: shared(1, 500), agreed: agreed, now: now) == .take(phone(1, 500)))
    }

    @Test func whenBothMovedTheNewerWins() {
        let agreed = SyncPlace(page: 3, finished: false)
        #expect(SyncRules.step(phone: phone(8, 100), shared: shared(5, 500), agreed: agreed, now: now) == .take(phone(5, 500)))
        #expect(SyncRules.step(phone: phone(8, 600), shared: shared(5, 500), agreed: agreed, now: now) == .send(phone(8, 600), version: 5))
        #expect(SyncRules.step(phone: phone(8, 500), shared: shared(5, 500), agreed: nil, now: now) == .send(phone(8, 500), version: 5))
    }

    @Test func theFirstSyncNeverErasesProgress() {
        #expect(SyncRules.step(phone: phone(8, 100), shared: shared(0, 500), agreed: nil, now: now) == .send(phone(8, 100), version: 5))
        #expect(SyncRules.step(phone: nil, shared: shared(0, true, 500), agreed: nil, now: now) == .take(phone(0, true, 500)))
        #expect(SyncRules.step(phone: nil, shared: shared(0, 500), agreed: nil, now: now) == .none)
    }

    @Test func settledAndMissingChaptersSendNothing() {
        #expect(SyncRules.step(phone: phone(11, true, 1), shared: shared(0, true, 9), agreed: nil, now: now) == .same(SyncPlace(page: 0, finished: true)))
        #expect(SyncRules.step(phone: phone(2, 1), shared: nil, agreed: nil, now: now) == .wait)
    }

    @Test func aClockRunningAheadIsHeldToNow() {
        guard case .take(let mark) = SyncRules.step(phone: nil, shared: shared(4, 99_999), agreed: nil, now: now) else { Issue.record("not taken"); return }
        #expect(mark.at == now)
    }

    @Test func partsMatchTheServersOwnExamples() {
        var crc = SyncYomiClient.part(of: "2499283573021220255|/manga/one-piece")
        #expect(crc == 125_998_435 % 1024)
        crc = SyncYomiClient.part(of: "1|/m")
        #expect(crc == 354_940_004 % 1024)
    }
}

private extension SyncRules { }
private func phone(_ page: Int, _ time: Double) -> SyncMark { phone(page, false, time) }
private func shared(_ page: Int, _ time: Double) -> AndroidChapter { shared(page, false, time) }
