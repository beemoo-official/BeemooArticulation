import Foundation
import StoreKit

/// Beemoo Premium through Apple in-app purchase (StoreKit 2).
///
/// Products and prices come from the App Store (in development: `Beemoo.storekit`, placeholder
/// prices — see TODO.md). Every verified transaction (purchase, renewal, restore, a purchase on
/// another device) is finished here and handed to the server through AppSync.
@Observable
final class PurchaseService {
    static let monthlyID = "beemoo.premium.monthly"
    static let yearlyID = "beemoo.premium.yearly"
    static let productIDs = [monthlyID, yearlyID]

    /// The app's instance, for code outside the SwiftUI environment.
    static weak var current: PurchaseService?

    enum Outcome: Equatable {
        /// Bought; carries Apple's signed transaction for the server.
        case purchased(signedTransaction: String)
        case cancelled
        /// Waiting for approval (Ask to Buy) — access comes later through `Transaction.updates`.
        case pending
        case failed(String)
    }

    private(set) var products: [String: Product] = [:]
    private(set) var isSubscribed = false
    /// Signed transactions of the current subscription(s), sent to the server at launch.
    private(set) var currentSignedTransactions: [String] = []
    /// Whether this Apple account can still get the free trial (Apple says so per product group).
    private(set) var trialEligible = true

    /// Called with each verified transaction that arrives outside a purchase on this screen.
    @ObservationIgnored var onTransactionUpdate: ((String) -> Void)?
    @ObservationIgnored private var updatesTask: Task<Void, Never>?

    init() { Self.current = self }

    /// Start listening for transactions (Apple requires finishing them) and load products.
    func start() {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                guard let self, case .verified(let t) = result else { continue }
                await t.finish()
                await self.refreshEntitlements()
                self.onTransactionUpdate?(result.jwsRepresentation)
            }
        }
    }

    func loadProducts() async {
        guard products.isEmpty else { return }
        do {
            let loaded = try await Product.products(for: Self.productIDs)
            products = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
            // The free week is on the yearly plan.
            if let yearly = products[Self.yearlyID], let sub = yearly.subscription {
                trialEligible = await sub.isEligibleForIntroOffer
            }
        } catch {
            print("⚠️ PurchaseService: couldn't load products: \(error)")
        }
    }

    /// Re-reads what this Apple account is entitled to right now.
    func refreshEntitlements() async {
        var subscribed = false
        var signed: [String] = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, t.productType == .autoRenewable,
                  t.revocationDate == nil else { continue }
            subscribed = true
            signed.append(result.jwsRepresentation)
        }
        isSubscribed = subscribed
        currentSignedTransactions = signed
    }

    /// `appAccountToken`: the signed-in Beemoo account's tag; Apple signs it into the transaction
    /// so the server knows which account bought it. nil when there's no account.
    func purchase(_ productID: String, appAccountToken: UUID? = nil) async -> Outcome {
        if products.isEmpty { await loadProducts() }
        guard let product = products[productID] else { return .failed("The App Store didn't return this plan.") }
        var options: Set<Product.PurchaseOption> = []
        if let appAccountToken { options.insert(.appAccountToken(appAccountToken)) }
        do {
            switch try await product.purchase(options: options) {
            case .success(let verification):
                guard case .verified(let t) = verification else {
                    return .failed("Apple couldn't verify the purchase.")
                }
                await t.finish()
                await refreshEntitlements()
                return .purchased(signedTransaction: verification.jwsRepresentation)
            case .userCancelled:
                return .cancelled
            case .pending:
                return .pending
            @unknown default:
                return .failed("Unknown result from the App Store.")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// "Restore Purchases": asks the App Store to sync, then re-reads entitlements.
    func restore() async -> Bool {
        try? await AppStore.sync()
        await refreshEntitlements()
        return isSubscribed
    }

    // MARK: Wording

    /// e.g. "$14.99/month" — the price as the App Store shows it, in the parent's currency.
    func priceText(_ productID: String) -> String? {
        guard let p = products[productID], let period = p.subscription?.subscriptionPeriod else { return nil }
        return "\(p.displayPrice)/\(Self.unitName(period))"
    }

    /// e.g. "7 days free, then $69.99/year. Cancel anytime." — or without the trial if the
    /// Apple account already used it.
    func termsLine(_ productID: String) -> String? {
        guard let price = priceText(productID) else { return nil }
        if trialEligible, let offer = products[productID]?.subscription?.introductoryOffer,
           offer.paymentMode == .freeTrial {
            return "\(Self.lengthText(offer.period)) free, then \(price). Cancel anytime."
        }
        return "\(price). Cancel anytime."
    }

    private static func unitName(_ period: Product.SubscriptionPeriod) -> String {
        let unit: String
        switch period.unit {
        case .day: unit = "day"
        case .week: unit = "week"
        case .month: unit = "month"
        case .year: unit = "year"
        @unknown default: unit = "period"
        }
        return period.value == 1 ? unit : "\(period.value) \(unit)s"
    }

    private static func lengthText(_ period: Product.SubscriptionPeriod) -> String {
        switch period.unit {
        case .week: return period.value == 1 ? "7 days" : "\(period.value * 7) days"
        case .day: return "\(period.value) day\(period.value == 1 ? "" : "s")"
        case .month: return "\(period.value) month\(period.value == 1 ? "" : "s")"
        case .year: return "\(period.value) year\(period.value == 1 ? "" : "s")"
        @unknown default: return "Free trial"
        }
    }
}
