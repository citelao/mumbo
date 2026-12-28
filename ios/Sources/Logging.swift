import os

extension Logger {
    /// Every log from the app shares a subsystem, so you can filter for just ours in Console.
    init(category: String) {
        self.init(subsystem: "com.citelao.mumbo.native", category: category)
    }
}
