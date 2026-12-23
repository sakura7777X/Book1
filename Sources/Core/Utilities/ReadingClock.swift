import Foundation

/// 阅读计时。连续几分钟没有任何操作就停表，避免把“睡着了”也算进去。
struct ReadingClock {
    static let idleLimit: TimeInterval = 5 * 60

    private var lastActivity: TimeInterval?
    private var lastTick: TimeInterval?
    private var accumulated: TimeInterval = 0

    /// 开始或恢复计时，以及每次翻页时调用。
    mutating func activity(at now: TimeInterval) {
        tick(at: now)
        lastActivity = now
        lastTick = now
    }

    /// 结算到 `now`。
    mutating func tick(at now: TimeInterval) {
        guard let lastTick, let lastActivity else { return }
        let end = min(now, lastActivity + Self.idleLimit)
        if end > lastTick {
            accumulated += end - lastTick
            self.lastTick = end
        }
    }

    mutating func pause(at now: TimeInterval) {
        tick(at: now)
        lastTick = nil
        lastActivity = nil
    }

    /// 取走已累计的整秒数，剩下的零头留到下次。
    mutating func takeSeconds() -> Int {
        let seconds = Int(accumulated)
        accumulated -= TimeInterval(seconds)
        return seconds
    }
}
