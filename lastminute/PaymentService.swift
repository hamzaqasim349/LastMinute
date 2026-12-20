//
//  PaymentService.swift
//  lastminute
//
//  Client-side gateway for all Stripe operations. Card details are only ever
//  entered into Stripe's PaymentSheet; payment intents, subscriptions,
//  commissions and Connected account transfers are created by the backend.
//

import Foundation
import FirebaseFunctions
import StripePaymentSheet

enum PaymentServiceError: LocalizedError {
    case notAuthenticated
    case invalidResponse
    case alreadyPaid
    case canceled
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            return "You need to be signed in to continue."
        case .invalidResponse:
            return "The payment service returned an unexpected response. Please try again."
        case .alreadyPaid:
            return "This job has already been paid."
        case .canceled:
            return "The payment was canceled. Nothing has been charged."
        case .server(let message):
            return message
        }
    }
}

// MARK: - Response models

struct BusinessSetupResponse {
    enum Mode: String {
        case setup
        case subscription
        case active
        case billingPortal = "billing_portal"
    }

    let mode: Mode
    let setupIntentClientSecret: String?
    let setupIntentId: String?
    let subscriptionId: String?
    let paymentIntentClientSecret: String?
    let customerId: String?
    let ephemeralKey: String?
    let subscriptionStatus: String?
    let message: String?
}

struct BusinessSetupConfirmation {
    let active: Bool
    let subscriptionStatus: String?
    let message: String?
}

struct ConnectOnboardingLink {
    let url: URL?
    let alreadyOnboarded: Bool
}

struct JobPaymentPreparation {
    let clientSecret: String
    let paymentIntentId: String?
    let customerId: String?
    let ephemeralKey: String?
    let amount: Double
    let platformFee: Double
    let workerAmount: Double
    let alreadyPaid: Bool
}

struct JobPaymentConfirmation {
    let paid: Bool
    let processing: Bool
    let transactionId: String?
    let amount: Double
    let platformFee: Double
    let workerAmount: Double
}

/// Result of accepting a worker. Card jobs charge the business's saved card
/// and hold the money until the job is completed.
struct JobAcceptanceResult {
    let accepted: Bool
    let processing: Bool
    let refunded: Bool
    let requiresAction: Bool
    let clientSecret: String?
    let paymentIntentId: String?
    let customerId: String?
    let ephemeralKey: String?
    let message: String?
    let amount: Double
    let platformFee: Double
    let workerAmount: Double
}

struct JobCompletionResult {
    let paymentMethod: BusinessPaymentMethod
    let payoutReleased: Bool
    let payoutError: String?
    let awaitingBusinessPayment: Bool
    let workerAmount: Double
}

struct JobCancellationResult {
    let refunded: Bool
    let refundAmount: Double
}

// MARK: - Service

final class PaymentService {
    static let shared = PaymentService()

    private var functions: Functions {
        Functions.functions(region: StripeConfig.functionsRegion)
    }

    private init() {}

    // MARK: Business onboarding

    func prepareBusinessSetup(method: BusinessPaymentMethod) async throws -> BusinessSetupResponse {
        let data: [String: Any] = [
            "paymentMethod": method.rawValue,
            "apiVersion": STPAPIClient.apiVersion,
        ]
        let response = try await call("prepareBusinessPaymentSetup", data: data)

        guard let rawMode = response["mode"] as? String,
              let mode = BusinessSetupResponse.Mode(rawValue: rawMode) else {
            throw PaymentServiceError.invalidResponse
        }

        return BusinessSetupResponse(
            mode: mode,
            setupIntentClientSecret: response["setupIntentClientSecret"] as? String,
            setupIntentId: response["setupIntentId"] as? String,
            subscriptionId: response["subscriptionId"] as? String,
            paymentIntentClientSecret: response["paymentIntentClientSecret"] as? String,
            customerId: response["customerId"] as? String,
            ephemeralKey: response["ephemeralKey"] as? String,
            subscriptionStatus: response["subscriptionStatus"] as? String,
            message: response["message"] as? String
        )
    }

    func confirmBusinessSetup(
        method: BusinessPaymentMethod,
        setupIntentId: String?,
        subscriptionId: String?
    ) async throws -> BusinessSetupConfirmation {
        var data: [String: Any] = ["paymentMethod": method.rawValue]
        if let setupIntentId { data["setupIntentId"] = setupIntentId }
        if let subscriptionId { data["subscriptionId"] = subscriptionId }

        let response = try await call("confirmBusinessPaymentSetup", data: data)
        return BusinessSetupConfirmation(
            active: response["active"] as? Bool ?? false,
            subscriptionStatus: response["subscriptionStatus"] as? String,
            message: response["message"] as? String
        )
    }

    func syncBusinessBilling() async throws -> BusinessBillingSnapshot {
        let response = try await call("getBusinessBillingStatus")
        guard let snapshot = BusinessBillingSnapshot(response) else {
            throw PaymentServiceError.invalidResponse
        }
        return snapshot
    }

    func createBillingPortalSession() async throws -> URL {
        let response = try await call("createBillingPortalSession")
        guard let rawURL = response["url"] as? String,
              let url = URL(string: rawURL) else {
            throw PaymentServiceError.invalidResponse
        }
        return url
    }

    // MARK: Job payments

    func createJobPayment(jobId: String) async throws -> JobPaymentPreparation {
        let response = try await call("createJobPaymentIntent", data: ["jobId": jobId])

        if response["alreadyPaid"] as? Bool == true {
            return JobPaymentPreparation(
                clientSecret: "",
                paymentIntentId: response["paymentIntentId"] as? String,
                customerId: response["customerId"] as? String,
                ephemeralKey: response["ephemeralKey"] as? String,
                amount: number(response["amount"]),
                platformFee: number(response["platformFee"]),
                workerAmount: number(response["workerAmount"]),
                alreadyPaid: true
            )
        }

        guard let clientSecret = response["clientSecret"] as? String, !clientSecret.isEmpty else {
            throw PaymentServiceError.invalidResponse
        }

        return JobPaymentPreparation(
            clientSecret: clientSecret,
            paymentIntentId: response["paymentIntentId"] as? String,
            customerId: response["customerId"] as? String,
            ephemeralKey: response["ephemeralKey"] as? String,
            amount: number(response["amount"]),
            platformFee: number(response["platformFee"]),
            workerAmount: number(response["workerAmount"]),
            alreadyPaid: false
        )
    }

    func confirmJobPayment(jobId: String, paymentIntentId: String) async throws -> JobPaymentConfirmation {
        let response = try await call("confirmJobPayment", data: [
            "jobId": jobId,
            "paymentIntentId": paymentIntentId,
        ])

        return JobPaymentConfirmation(
            paid: response["paid"] as? Bool ?? false,
            processing: response["processing"] as? Bool ?? false,
            transactionId: response["transactionId"] as? String,
            amount: number(response["amount"]),
            platformFee: number(response["platformFee"]),
            workerAmount: number(response["workerAmount"])
        )
    }

    // MARK: Job lifecycle

    func acceptJobCandidate(jobId: String, workerId: String) async throws -> JobAcceptanceResult {
        let response = try await call("acceptJobCandidate", data: [
            "jobId": jobId,
            "workerId": workerId,
            "apiVersion": STPAPIClient.apiVersion,
        ])
        return acceptanceResult(response)
    }

    func confirmJobAcceptance(jobId: String, paymentIntentId: String) async throws -> JobAcceptanceResult {
        let response = try await call("confirmJobAcceptance", data: [
            "jobId": jobId,
            "paymentIntentId": paymentIntentId,
        ])
        return acceptanceResult(response)
    }

    func completeJob(jobId: String, code: String) async throws -> JobCompletionResult {
        let response = try await call("completeJob", data: ["jobId": jobId, "code": code])
        return JobCompletionResult(
            paymentMethod: BusinessPaymentMethod(rawValue: response["paymentMethod"] as? String ?? "") ?? .cash,
            payoutReleased: response["payoutReleased"] as? Bool ?? false,
            payoutError: response["payoutError"] as? String,
            awaitingBusinessPayment: response["awaitingBusinessPayment"] as? Bool ?? false,
            workerAmount: number(response["workerAmount"])
        )
    }

    func releaseJobPayment(jobId: String) async throws {
        _ = try await call("releaseJobPayment", data: ["jobId": jobId])
    }

    func cancelJob(jobId: String) async throws -> JobCancellationResult {
        let response = try await call("cancelJob", data: ["jobId": jobId])
        return JobCancellationResult(
            refunded: response["refunded"] as? Bool ?? false,
            refundAmount: number(response["refundAmount"])
        )
    }

    private func acceptanceResult(_ response: [String: Any]) -> JobAcceptanceResult {
        JobAcceptanceResult(
            accepted: response["accepted"] as? Bool ?? false,
            processing: response["processing"] as? Bool ?? false,
            refunded: response["refunded"] as? Bool ?? false,
            requiresAction: response["requiresAction"] as? Bool ?? false,
            clientSecret: response["clientSecret"] as? String,
            paymentIntentId: response["paymentIntentId"] as? String,
            customerId: response["customerId"] as? String,
            ephemeralKey: response["ephemeralKey"] as? String,
            message: response["message"] as? String,
            amount: number(response["amount"]),
            platformFee: number(response["platformFee"]),
            workerAmount: number(response["workerAmount"])
        )
    }

    // MARK: Worker Connected accounts

    func createConnectOnboardingLink() async throws -> ConnectOnboardingLink {
        let response = try await call("createConnectOnboardingLink")
        if response["alreadyOnboarded"] as? Bool == true {
            return ConnectOnboardingLink(url: nil, alreadyOnboarded: true)
        }
        guard let rawURL = response["url"] as? String,
              let url = URL(string: rawURL) else {
            throw PaymentServiceError.invalidResponse
        }
        return ConnectOnboardingLink(url: url, alreadyOnboarded: false)
    }

    func refreshConnectStatus() async throws -> WorkerConnectStatus {
        let response = try await call("refreshConnectStatus")
        guard let status = WorkerConnectStatus(response) else {
            throw PaymentServiceError.invalidResponse
        }
        return status
    }

    // MARK: Helpers

    private func call(_ name: String, data: [String: Any] = [:]) async throws -> [String: Any] {
        do {
            let result = try await functions.httpsCallable(name).call(data)
            guard let dictionary = result.data as? [String: Any] else {
                throw PaymentServiceError.invalidResponse
            }
            return dictionary
        } catch let error as PaymentServiceError {
            throw error
        } catch {
            throw PaymentServiceError.server(error.localizedDescription)
        }
    }

    private func number(_ value: Any?) -> Double {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let number = value as? NSNumber { return number.doubleValue }
        return 0
    }
}
