//
//  PaymentModels.swift
//  lastminute
//
//  Shared payment and billing models.
//

import Foundation
import FirebaseFirestore

// MARK: - Business Payment Method

enum BusinessPaymentMethod: String, CaseIterable, Identifiable {
    case cash
    case card

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cash: return "Cash Payment"
        case .card: return "Card Payment"
        }
    }

    var shortDescription: String {
        switch self {
        case .cash: return "Pay workers directly in cash"
        case .card: return "Pay securely by card through the app"
        }
    }

    var detail: String {
        switch self {
        case .cash:
            return "£30 per month subscription. No 15% commission on individual jobs."
        case .card:
            return "No charge today. Each job is charged when you accept a worker and held until it's completed. The worker then receives 85%, and 15% is the platform fee."
        }
    }

    var icon: String {
        switch self {
        case .cash: return "banknote.fill"
        case .card: return "creditcard.fill"
        }
    }
}

// MARK: - Billing snapshot

struct BusinessBillingSnapshot {
    let paymentMethod: BusinessPaymentMethod?
    let paymentSetupCompleted: Bool
    let stripeCustomerId: String?
    let stripeSubscriptionId: String?
    let subscriptionStatus: String?
    let subscriptionCurrentPeriodEnd: Date?

    init?(_ data: [String: Any]) {
        guard !data.isEmpty else { return nil }

        if let raw = data["paymentMethod"] as? String {
            paymentMethod = BusinessPaymentMethod(rawValue: raw)
        } else if let legacyPlan = data["paymentPlan"] as? String {
            // Older documents used "plan"/"paymentPlan" values of "payg" and "cash".
            switch legacyPlan.lowercased() {
            case "cash": paymentMethod = .cash
            case "payg", "card": paymentMethod = .card
            default: paymentMethod = nil
            }
        } else {
            paymentMethod = nil
        }

        paymentSetupCompleted = data["paymentSetupCompleted"] as? Bool ?? false
        stripeCustomerId = data["stripeCustomerId"] as? String
        stripeSubscriptionId = data["stripeSubscriptionId"] as? String
        subscriptionStatus = data["subscriptionStatus"] as? String

        if let timestamp = data["subscriptionCurrentPeriodEnd"] as? Timestamp {
            subscriptionCurrentPeriodEnd = timestamp.dateValue()
        } else if let seconds = data["subscriptionCurrentPeriodEnd"] as? NSNumber {
            subscriptionCurrentPeriodEnd = Date(timeIntervalSince1970: seconds.doubleValue)
        } else {
            subscriptionCurrentPeriodEnd = nil
        }
    }

    var isSubscriptionActive: Bool {
        guard let status = subscriptionStatus?.lowercased() else { return false }
        return status == "active" || status == "trialing"
    }

    var needsBillingPortal: Bool {
        guard paymentMethod == .cash else { return false }
        let status = subscriptionStatus?.lowercased() ?? ""
        return ["past_due", "unpaid"].contains(status)
    }

    /// Business users may only reach the dashboard when their selected payment
    /// method has been fully configured and, for cash, the subscription is live.
    var hasAccess: Bool {
        guard paymentSetupCompleted, let paymentMethod else { return false }
        switch paymentMethod {
        case .card:
            return stripeCustomerId != nil
        case .cash:
            return stripeCustomerId != nil && isSubscriptionActive
        }
    }
}

// MARK: - Worker Connected account

struct WorkerConnectStatus {
    let onboardingCompleted: Bool
    let payoutsEnabled: Bool
    let chargesEnabled: Bool
    let detailsSubmitted: Bool

    init?(_ data: [String: Any]) {
        guard !data.isEmpty else { return nil }
        onboardingCompleted = data["onboardingCompleted"] as? Bool
            ?? data["connectOnboardingCompleted"] as? Bool
            ?? false
        payoutsEnabled = data["payoutsEnabled"] as? Bool
            ?? data["connectPayoutsEnabled"] as? Bool
            ?? false
        chargesEnabled = data["chargesEnabled"] as? Bool
            ?? data["connectChargesEnabled"] as? Bool
            ?? false
        detailsSubmitted = data["detailsSubmitted"] as? Bool
            ?? data["connectDetailsSubmitted"] as? Bool
            ?? false
    }

    var canReceivePayments: Bool {
        onboardingCompleted && payoutsEnabled
    }
}

// MARK: - Job payment status

enum JobPaymentStatus: String {
    case unpaid
    case pending
    case processing
    /// Card charged when the worker was accepted; held by the platform
    /// until the job is completed.
    case held
    case paid
    case failed
    case cash
    case refunded

    var displayName: String {
        switch self {
        case .unpaid: return "Not paid"
        case .pending: return "Payment due"
        case .processing: return "Processing"
        case .held: return "Payment held"
        case .paid: return "Paid to worker"
        case .failed: return "Payment failed"
        case .cash: return "Cash payment"
        case .refunded: return "Refunded"
        }
    }
}

// MARK: - Payment breakdown

struct JobPaymentBreakdown {
    static let commissionRate = 0.15

    let totalPence: Int

    init(total: Double) {
        totalPence = Int((max(total, 0) * 100).rounded())
    }

    init(totalPence: Int) {
        self.totalPence = max(totalPence, 0)
    }

    var platformFeePence: Int {
        Int((Double(totalPence) * Self.commissionRate).rounded())
    }

    var workerAmountPence: Int {
        totalPence - platformFeePence
    }

    var total: Double { Double(totalPence) / 100 }
    var platformFee: Double { Double(platformFeePence) / 100 }
    var workerAmount: Double { Double(workerAmountPence) / 100 }

    var isChargeable: Bool { totalPence >= 30 }
}

// MARK: - Job payment helpers

extension Job {
    var paymentMethodValue: BusinessPaymentMethod? {
        BusinessPaymentMethod(rawValue: paymentMethod)
    }

    var paymentStatusValue: JobPaymentStatus? {
        guard let paymentStatus else { return nil }
        return JobPaymentStatus(rawValue: paymentStatus)
    }

    /// Total fee stored on the job. Older jobs only have an hourly `pay` string,
    /// so fall back to its numeric value when a total fee is missing.
    var resolvedJobFee: Double {
        if let jobFee, jobFee > 0 { return jobFee }
        let numeric = pay.filter { $0.isNumber || $0 == "." }
        return Double(numeric) ?? 0
    }

    var paymentBreakdown: JobPaymentBreakdown {
        JobPaymentBreakdown(total: resolvedJobFee)
    }

    /// Card jobs accepted before payments were held at acceptance still need
    /// the business to pay from Job History after completion.
    var requiresCardPayment: Bool {
        guard paymentMethodValue == .card, status == "completed" else { return false }
        let status = paymentStatusValue ?? .unpaid
        return [.unpaid, .pending, .failed].contains(status)
    }

    var isPaid: Bool {
        paymentStatusValue == .paid
    }

    /// What the worker has earned from this job so far. Card jobs count once
    /// the 85% share has been sent; cash jobs count their full fee once
    /// completed. Older cash jobs without a recorded fee count as zero, since
    /// only their hourly rate is known.
    var workerEarnings: Double {
        guard status == "completed" else { return 0 }
        if paymentMethodValue == .card {
            return isPaid ? (workerPayout ?? paymentBreakdown.workerAmount) : 0
        }
        return jobFee ?? 0
    }
}
