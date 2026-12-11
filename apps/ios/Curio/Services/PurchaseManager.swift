import Foundation
import StoreKit
import os

/// StoreKit 2: products, purchase, restore, live entitlement.
@Observable
@MainActor
final class PurchaseManager {
    nonisolated static let yearlyID = "curio.pro.yearly"
    nonisolated static let monthlyID = "curio.pro.monthly"
    nonisolated static let productIDs = [yearlyID, monthlyID]

    private(set) var products: [Product] = []
    private(set) var isPro = false
    /// Product id of the active Pro subscription.
    private(set) var activeProductID: String?
    /// Expiration of the active subscription, if any.
    private(set) var expiresAt: Date?
    /// JWS of the latest verified Pro transaction, sent as `x-curio-entitlement`.
    private(set) var entitlementJWS: String?
    private(set) var isLoadingProducts = false
    private(set) var loadError: String?

    var yearly: Product? { products.first { $0.id == Self.yearlyID } }
    var monthly: Product? { products.first { $0.id == Self.monthlyID } }

    private let log = Logger(subsystem: "com.aristu.curio", category: "purchases")
    private var updatesTask: Task<Void, Never>?

    init() {
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let t) = result { await t.finish() }
                await self?.refreshEntitlements()
            }
        }
    }

    func start() async {
        await loadProducts()
        await refreshEntitlements()
    }

    func loadProducts() async {
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        do {
            let loaded = try await Product.products(for: Self.productIDs)
            products = loaded.sorted { $0.price > $1.price }
            loadError = nil
        } catch {
            loadError = error.localizedDescription
            log.error("products failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Returns true when the purchase completed and verified.
    @discardableResult
    func purchase(_ product: Product) async throws -> Bool {
        let result = try await product.purchase()
        switch result {
        case .success(let verification):
            guard case .verified(let transaction) = verification else { return false }
            await transaction.finish()
            await refreshEntitlements()
            return true
        case .userCancelled, .pending:
            return false
        @unknown default:
            return false
        }
    }

    func restore() async throws {
        try await AppStore.sync()
        await refreshEntitlements()
    }

    func refreshEntitlements() async {
        var best: (jws: String, transaction: Transaction)?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, Self.productIDs.contains(t.productID),
                  t.revocationDate == nil, (t.expirationDate ?? .distantFuture) > .now else { continue }
            if best == nil || t.purchaseDate > best!.transaction.purchaseDate {
                best = (result.jwsRepresentation, t)
            }
        }
        isPro = best != nil
        activeProductID = best?.transaction.productID
        expiresAt = best?.transaction.expirationDate
        entitlementJWS = best?.jws
    }
}
