import Foundation

/// Detects a plan or window-set change between successful reads. The first read is only the baseline.
public struct ChangeTracker: Sendable {
    private var plan: String?
    private var ids: Set<String>?

    public init() {}

    /// Returns the one-time notice text when something changed, e.g. `Ultra 요금제로 변경됨 · 한도 2개`.
    public mutating func observe(_ snapshot: UsageSnapshot) -> String? {
        let newIds = Set(snapshot.windows.map(\.id))
        defer {
            ids = newIds
            if snapshot.plan != nil { plan = snapshot.plan }
        }
        guard let oldIds = ids else { return nil }
        let count = newIds.count
        if let newPlan = snapshot.plan, let oldPlan = plan, newPlan != oldPlan {
            return newPlan + " 요금제로 변경됨" + (count > 0 ? " · 한도 \(count)개" : "")
        }
        if newIds != oldIds {
            return count == 0 ? "표시할 한도가 0개로 변경됨" : "한도 \(count)개로 변경됨"
        }
        return nil
    }
}
