//
//  JobActions.swift
//  lastminute
//
//  Accepting, completing and cancelling jobs. These steps move money for card
//  jobs, so they all run on the payment backend; the app only shows the
//  result (and Stripe's PaymentSheet when the bank asks the business to
//  confirm a charge).
//

import Foundation
import FirebaseFirestore

@MainActor
enum JobActions {

    // MARK: Accept

    /// Accepts a worker. For card jobs the business's saved card is charged
    /// now and the money is held until the job is completed.
    static func accept(job: Job, candidate: Candidate) async -> StatusPopupData {
        do {
            var result = try await PaymentService.shared.acceptJobCandidate(
                jobId: job.id,
                workerId: candidate.id
            )

            if result.requiresAction {
                guard let clientSecret = result.clientSecret,
                      let paymentIntentId = result.paymentIntentId else {
                    throw PaymentServiceError.invalidResponse
                }
                guard StripeManager.shared.isConfigured || StripeManager.shared.setup() else {
                    throw StripeManagerError.missingPublishableKey
                }

                let sheetResult = try await StripeManager.shared.present(
                    clientSecret: clientSecret,
                    customerId: result.customerId,
                    ephemeralKey: result.ephemeralKey,
                    mode: .payment
                )

                switch sheetResult {
                case .completed:
                    result = try await PaymentService.shared.confirmJobAcceptance(
                        jobId: job.id,
                        paymentIntentId: paymentIntentId
                    )
                case .canceled:
                    return StatusPopupData(
                        kind: .info,
                        title: "Worker Not Accepted",
                        message: "The payment wasn't confirmed, so nothing was charged and the job is still open."
                    )
                case .failed(let error):
                    return StatusPopupData(kind: .error, title: "Payment Failed", message: error.localizedDescription)
                }
            }

            if result.accepted {
                let name = "\(candidate.name) \(candidate.surname)".trimmingCharacters(in: .whitespaces)
                if job.paymentMethodValue == .card {
                    return StatusPopupData(
                        kind: .success,
                        title: "Worker Accepted",
                        message: String(
                            format: "%@ has been accepted. £%.2f was charged to your card and is held securely until the job is completed. Give the worker the completion code when the job is done.",
                            name.isEmpty ? "The worker" : name,
                            result.amount
                        )
                    )
                }
                return StatusPopupData(
                    kind: .success,
                    title: "Worker Accepted",
                    message: "\(name.isEmpty ? "The worker" : name) has been accepted. Give them the completion code when the job is done."
                )
            }

            if result.processing {
                return StatusPopupData(
                    kind: .info,
                    title: "Payment Processing",
                    message: "Your bank is still processing the payment. The worker will be accepted automatically once it goes through."
                )
            }
            if result.refunded {
                return StatusPopupData(
                    kind: .error,
                    title: "Worker Not Accepted",
                    message: "The job changed while your card was being charged, so the payment was refunded."
                )
            }
            return StatusPopupData(
                kind: .error,
                title: "Payment Not Completed",
                message: result.message ?? "The payment didn't go through, so the worker wasn't accepted. Please try again."
            )
        } catch {
            return StatusPopupData(kind: .error, title: "Couldn't Accept Worker", message: error.localizedDescription)
        }
    }

    // MARK: Complete

    /// Worker enters the business's completion code. For card jobs the
    /// backend then sends the worker's 85% automatically.
    static func complete(job: Job, code: String) async -> (success: Bool, popup: StatusPopupData) {
        do {
            let result = try await PaymentService.shared.completeJob(jobId: job.id, code: code)
            let message: String
            switch result.paymentMethod {
            case .cash:
                message = "The job has been marked complete. The business pays you directly in cash."
            case .card where result.payoutReleased:
                message = String(
                    format: "The job has been marked complete and £%.2f has been sent to your Stripe account. Stripe pays it out to your bank on its usual schedule.",
                    result.workerAmount
                )
            case .card where result.awaitingBusinessPayment:
                message = "The job has been marked complete. The business will now pay for it by card."
            case .card:
                message = "The job has been marked complete, but your payout couldn't be sent yet. You can retry it from Job History."
                    + (result.payoutError.map { "\n\n\($0)" } ?? "")
            }
            return (true, StatusPopupData(kind: .success, title: "Job Completed", message: message))
        } catch {
            return (false, StatusPopupData(kind: .error, title: "Couldn't Complete Job", message: error.localizedDescription))
        }
    }

    // MARK: Cancel

    /// Cancels and deletes a job. A held card payment is refunded in full.
    static func cancel(job: Job) async -> StatusPopupData? {
        do {
            let result = try await PaymentService.shared.cancelJob(jobId: job.id)
            if result.refunded {
                return StatusPopupData(
                    kind: .success,
                    title: "Job Cancelled",
                    message: String(format: "The job was cancelled and £%.2f was refunded to your card.", result.refundAmount)
                )
            }
            return nil
        } catch {
            return StatusPopupData(kind: .error, title: "Couldn't Cancel Job", message: error.localizedDescription)
        }
    }

    // MARK: Payout retry

    static func retryPayout(job: Job) async -> StatusPopupData {
        do {
            try await PaymentService.shared.releaseJobPayment(jobId: job.id)
            return StatusPopupData(kind: .success, title: "Payout Sent", message: "The worker's 85% share has been sent to their Stripe account.")
        } catch {
            return StatusPopupData(kind: .error, title: "Payout Failed", message: error.localizedDescription)
        }
    }

    // MARK: Completion code

    /// The completion code lives in a subcollection only the business can
    /// read, so the worker can't complete the job without being given it.
    static func completionCode(for job: Job) async -> String? {
        let snapshot = try? await Firestore.firestore()
            .collection("jobs").document(job.id)
            .collection("private").document("completion")
            .getDocument()
        if let code = snapshot?.data()?["code"] as? String, !code.isEmpty {
            return code
        }
        // Jobs accepted before the code moved kept it on the job itself.
        return job.completionCode
    }
}
