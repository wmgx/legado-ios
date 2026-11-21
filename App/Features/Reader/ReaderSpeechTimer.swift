import Foundation

struct ReaderSpeechTimer: Equatable {
    enum Selection: Equatable {
        case minutes(Int)
        case customMinutes(Int)
        case chapters(Int)
    }

    let selection: Selection
    private var deadline: Date?
    private var frozenSeconds: TimeInterval = 0
    private(set) var secondsLeft = 0
    private(set) var chaptersLeft: Int?
    private(set) var stopsAfterChapter = false

    init(_ selection: Selection, now: Date, running: Bool) {
        self.selection = selection
        switch selection {
        case .minutes(let minutes), .customMinutes(let minutes):
            secondsLeft = minutes * 60
            frozenSeconds = TimeInterval(secondsLeft)
            if running { deadline = now.addingTimeInterval(frozenSeconds) }
        case .chapters(let count):
            chaptersLeft = count
        }
    }

    mutating func update(now: Date, running: Bool, finishChapter: Bool) -> Bool {
        guard chaptersLeft == nil, !stopsAfterChapter else { return false }
        if let deadline {
            let seconds = max(0, deadline.timeIntervalSince(now))
            secondsLeft = Int(seconds.rounded(.up))
            if !running {
                frozenSeconds = seconds
                self.deadline = nil
            }
        } else if running {
            deadline = now.addingTimeInterval(frozenSeconds)
        }
        guard secondsLeft == 0 else { return false }
        stopsAfterChapter = finishChapter
        return !finishChapter
    }

    mutating func chapterFinished(now: Date, finishChapter: Bool) -> Bool {
        if let chaptersLeft {
            self.chaptersLeft = chaptersLeft - 1
            return chaptersLeft == 1
        }
        return update(now: now, running: true, finishChapter: finishChapter) || stopsAfterChapter
    }
}
