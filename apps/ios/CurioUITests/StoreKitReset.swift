import Foundation
import StoreKitTest

/// StoreKit test transactions outlive the app (storekitd keeps them), so a purchase in one UI test
/// would make every later run start as Pro. Tests that need a free account clear them first.
enum StoreKitReset {
    static var configURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // CurioUITests
            .deletingLastPathComponent()   // ios
            .appending(path: "Curio/Resources/Curio.storekit")
    }

    /// Clears all local StoreKit test transactions for the app.
    static func clear() {
        guard let session = try? SKTestSession(contentsOf: configURL) else { return }
        session.resetToDefaultState()
        session.clearTransactions()
    }
}
