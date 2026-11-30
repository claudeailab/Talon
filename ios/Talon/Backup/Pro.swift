import StoreKit
import SwiftUI

/// Talon Pro: the monthly subscription that unlocks photo backup. Browsing files is free.
/// The sideloaded build (no App Store, so no purchases) has it unlocked.
@MainActor
final class Pro: ObservableObject {
    static let shared = Pro()
    static let productID = "io.github.claudeailab.talon.pro.monthly"
    static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let privacy = URL(string: "https://claudeailab.github.io/Talon/privacy.html")!
    static let manage = URL(string: "https://apps.apple.com/account/subscriptions")!

    #if SIDELOAD
    static let free = true
    #else
    static let free = false
    #endif

    @Published private(set) var product: Product?
    /// subscribed (kept between launches, so a backup in the background knows it)
    @Published private(set) var active: Bool
    @Published private(set) var busy = false
    @Published var error: String?
    private var updates: Task<Void, Never>?

    private init() {
        active = Pro.free || UserDefaults.standard.bool(forKey: "pro.active")
        guard !Pro.free else { return }
        // renewals, cancellations, refunds and purchases made on another device
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let t) = result { await t.finish() }
                await self?.refresh()
            }
        }
        Task { await refresh(); await loadProduct() }
    }

    func loadProduct() async {
        product = try? await Product.products(for: [Pro.productID]).first
    }

    func refresh() async {
        guard !Pro.free else { return }
        var on = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let t) = result, t.productID == Pro.productID, t.revocationDate == nil { on = true }
        }
        active = on
        UserDefaults.standard.set(on, forKey: "pro.active")
    }

    func subscribe() async {
        if product == nil { await loadProduct() }
        guard let product else {
            error = "The App Store is not reachable. Try again in a moment."
            return
        }
        busy = true
        defer { busy = false }
        do {
            if case .success(let result) = try await product.purchase(), case .verified(let t) = result {
                await t.finish()
            }
            await refresh()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func restore() async {
        busy = true
        defer { busy = false }
        do { try await AppStore.sync() } catch { self.error = error.localizedDescription }
        await refresh()
        if !active, error == nil { error = "No Talon Pro subscription was found for this Apple ID." }
    }
}
