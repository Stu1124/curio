import XCTest
import StoreKit
import StoreKitTest
@testable import Curio

/// Validates Curio.storekit and the purchase flow against a local StoreKit test session.
/// (The scheme also attaches Curio.storekit to Run and Test for UI tests and manual runs.)
@MainActor
final class PurchaseTests: XCTestCase {
    private var session: SKTestSession!

    override func setUp() async throws {
        let config = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // CurioTests
            .deletingLastPathComponent()   // ios
            .appending(path: "Curio/Resources/Curio.storekit")
        session = try SKTestSession(contentsOf: config)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
    }

    override func tearDown() async throws {
        // Don't leave a Pro purchase behind on the simulator for later UI runs.
        session.clearTransactions()
        session.resetToDefaultState()
    }

    func testLocalProductsLoad() async throws {
        let products = try await Product.products(for: PurchaseManager.productIDs)
        let byID = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0) })
        let yearly = try XCTUnwrap(byID[PurchaseManager.yearlyID])
        let monthly = try XCTUnwrap(byID[PurchaseManager.monthlyID])
        XCTAssertEqual(yearly.price, Decimal(string: "39.99"))
        XCTAssertEqual(monthly.price, Decimal(string: "6.99"))
        XCTAssertEqual(yearly.subscription?.subscriptionPeriod.unit, .year)
        XCTAssertEqual(yearly.subscription?.introductoryOffer?.paymentMode, .freeTrial)
        XCTAssertEqual(yearly.subscription?.introductoryOffer?.period.unit, .week)
        XCTAssertEqual(yearly.subscription?.subscriptionGroupID, monthly.subscription?.subscriptionGroupID)
    }

    func testPurchaseMakesProAndExposesJWS() async throws {
        let manager = PurchaseManager()
        await manager.start()
        XCTAssertFalse(manager.isPro)
        XCTAssertNil(manager.entitlementJWS)
        let yearly = try XCTUnwrap(manager.yearly)
        let ok = try await manager.purchase(yearly)
        XCTAssertTrue(ok)
        XCTAssertTrue(manager.isPro)
        XCTAssertEqual(manager.activeProductID, PurchaseManager.yearlyID)
        // A compact JWS: header.payload.signature
        XCTAssertEqual(manager.entitlementJWS?.split(separator: ".").count, 3)
    }
}
