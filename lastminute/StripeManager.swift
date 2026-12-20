//
//  StripeManager.swift
//  lastminute
//
//  Stripe SDK configuration and shared client-side presentation helpers.
//

import Foundation
import StripePayments
import StripePaymentSheet
import UIKit

enum StripeConfig {
    /// Firebase Functions region used by the payment backend.
    static let functionsRegion = "europe-west2"
    static let merchantDisplayName = "LastMinute"

    /// The publishable key is injected through the bundled StripeConfig.plist
    /// or the STRIPE_PUBLISHABLE_KEY launch environment variable. It is never
    /// hard-coded or committed to source control.
    static var publishableKey: String? {
        if let key = Bundle.main.object(forInfoDictionaryKey: "StripePublishableKey") as? String,
           !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return key.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let url = Bundle.main.url(forResource: "StripeConfig", withExtension: "plist"),
           let data = try? Data(contentsOf: url),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let key = plist["StripePublishableKey"] as? String,
           !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return key.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let key = ProcessInfo.processInfo.environment["STRIPE_PUBLISHABLE_KEY"],
           !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return key.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return nil
    }
}

enum StripeManagerError: LocalizedError {
    case missingPublishableKey
    case missingRootViewController

    var errorDescription: String? {
        switch self {
        case .missingPublishableKey:
            return "Stripe is not configured. Add your Stripe publishable key to the app configuration."
        case .missingRootViewController:
            return "Unable to present the secure payment screen. Please try again."
        }
    }
}

final class StripeManager {
    static let shared = StripeManager()

    private(set) var isConfigured = false
    private(set) var configurationError: String?

    private init() {}

    @discardableResult
    func setup() -> Bool {
        switch StripeConfig.publishableKey {
        case .some(let key):
            STPAPIClient.shared.publishableKey = key
            isConfigured = true
            configurationError = nil
            return true
        case .none:
            isConfigured = false
            configurationError = StripeManagerError.missingPublishableKey.localizedDescription
            return false
        }
    }

    /// Presents Stripe's PaymentSheet from the top-most view controller.
    @MainActor
    func present(
        clientSecret: String,
        customerId: String?,
        ephemeralKey: String?,
        mode: PaymentSheetMode
    ) async throws -> PaymentSheetResult {
        guard isConfigured || setup() else {
            throw StripeManagerError.missingPublishableKey
        }

        var configuration = PaymentSheet.Configuration()
        configuration.merchantDisplayName = StripeConfig.merchantDisplayName
        configuration.allowsDelayedPaymentMethods = false

        if let customerId, let ephemeralKey, !ephemeralKey.isEmpty {
            configuration.customer = .init(id: customerId, ephemeralKeySecret: ephemeralKey)
        }

        let paymentSheet: PaymentSheet
        switch mode {
        case .payment:
            paymentSheet = PaymentSheet(paymentIntentClientSecret: clientSecret, configuration: configuration)
        case .setup:
            paymentSheet = PaymentSheet(setupIntentClientSecret: clientSecret, configuration: configuration)
        }

        guard let viewController = Self.topViewController() else {
            throw StripeManagerError.missingRootViewController
        }

        return await withCheckedContinuation { continuation in
            paymentSheet.present(from: viewController) { result in
                continuation.resume(returning: result)
            }
        }
    }

    @MainActor
    func openExternalURL(_ url: URL) {
        UIApplication.shared.open(url)
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }

        let window = windowScene?.windows.first(where: { $0.isKeyWindow })
            ?? windowScene?.windows.first

        guard var controller = window?.rootViewController else { return nil }

        while let presented = controller.presentedViewController {
            controller = presented
        }

        if let navigation = controller as? UINavigationController {
            return navigation.visibleViewController ?? navigation
        }
        if let tab = controller as? UITabBarController {
            return tab.selectedViewController ?? tab
        }
        return controller
    }
}

enum PaymentSheetMode {
    case payment
    case setup
}
