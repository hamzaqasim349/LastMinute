//
//  JobHistoryView.swift
//  lastminute
//
//  Created by Jabran Ali on 22/06/2025.
//

import SwiftUI

struct JobHistoryView: View {
    @EnvironmentObject var jobStore: JobStore
    @EnvironmentObject var authViewModel: AuthViewModel

    @State private var statusPopup: StatusPopupData?
    @State private var isProcessing = false
    @State private var processingMessage = "Preparing secure payment..."

    private let accentBlue = Color(red: 0.2, green: 0.4, blue: 0.8)

    var body: some View {
        ZStack {
            Color(red: 0.92, green: 0.95, blue: 1.0)
                .ignoresSafeArea()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if jobStore.completedJobs.isEmpty && jobStore.deletedJobs.isEmpty {
                        emptyState
                    }

                    if !jobStore.completedJobs.isEmpty {
                        sectionHeader("Completed Jobs")

                        ForEach(jobStore.completedJobs) { job in
                            completedJobCard(job)
                        }
                    }

                    if !jobStore.deletedJobs.isEmpty {
                        sectionHeader("Deleted Jobs")

                        ForEach(jobStore.deletedJobs) { job in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(job.title)
                                        .font(.subheadline.bold())
                                        .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
                                    Text("Location: \(job.location)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundColor(.red.opacity(0.6))
                            }
                            .padding(14)
                            .background(Color.white)
                            .cornerRadius(12)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }

            if isProcessing {
                Color.black.opacity(0.25)
                    .ignoresSafeArea()

                ProgressView(processingMessage)
                    .padding(24)
                    .background(Color.white)
                    .cornerRadius(12)
                    .shadow(radius: 10)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Job History")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
            }
        }
        .statusPopup($statusPopup)
    }

    // MARK: - Cards

    private func completedJobCard(_ job: Job) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.title)
                        .font(.headline)
                        .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))

                    Text("Completed \(formattedDate(job.completedAt ?? job.date))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                if let method = job.paymentMethodValue {
                    Label(method == .cash ? "Cash" : "Card", systemImage: method.icon)
                        .font(.caption2.bold())
                        .foregroundColor(accentBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(accentBlue.opacity(0.1))
                        .cornerRadius(7)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                detailRow(icon: "mappin.circle.fill", text: job.location)
                detailRow(icon: "sterlingsign.circle.fill", text: "\(job.pay) /hr")
                detailRow(icon: "calendar", text: formattedDate(job.date))
            }

            Divider()

            paymentSection(for: job)

            // Only jobs accepted before card payments were held at
            // acceptance still need paying here.
            if job.requiresCardPayment {
                let status = job.paymentStatusValue ?? .unpaid
                if status != .processing {
                    Button {
                        payJob(job)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.fill")
                                .font(.caption)
                            Text("Pay \(String(format: "£%.2f", job.paymentBreakdown.total)) Securely")
                                .font(.subheadline.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(accentBlue)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                    }
                    .disabled(isProcessing)
                }
            }
        }
        .padding(16)
        .background(Color.white)
        .cornerRadius(14)
        .shadow(color: .black.opacity(0.04), radius: 4, x: 0, y: 2)
    }

    @ViewBuilder
    private func paymentSection(for job: Job) -> some View {
        if job.paymentMethodValue == .cash {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "banknote.fill")
                    .foregroundColor(.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Paid directly in cash")
                        .font(.subheadline.bold())
                        .foregroundColor(.green)
                    Text("No platform commission applies to cash jobs.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
        } else {
            let status = job.paymentStatusValue ?? .unpaid
            let breakdown = job.paymentBreakdown

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: statusIcon(status))
                        .foregroundColor(statusColor(status))
                    Text(status.displayName)
                        .font(.subheadline.bold())
                        .foregroundColor(statusColor(status))
                    Spacer()
                }

                PaymentSummaryRow(
                    title: "Job fee",
                    value: String(format: "£%.2f", breakdown.total)
                )
                PaymentSummaryRow(
                    title: "Platform commission (15%)",
                    value: String(format: "£%.2f", job.platformFee ?? breakdown.platformFee)
                )
                PaymentSummaryRow(
                    title: "Worker receives (85%)",
                    value: String(format: "£%.2f", job.workerPayout ?? breakdown.workerAmount),
                    valueColor: .green
                )

                if let failure = job.paymentFailureReason, !failure.isEmpty, status == .failed {
                    Text(failure)
                        .font(.caption2)
                        .foregroundColor(.red)
                }

                if status == .held {
                    Text("The worker's payout hasn't gone through yet.")
                        .font(.caption)
                        .foregroundColor(.orange)
                    if let reason = job.payoutFailureReason, !reason.isEmpty {
                        Text(reason)
                            .font(.caption2)
                            .foregroundColor(.red)
                    }
                    Button {
                        retryPayout(job)
                    } label: {
                        Text("Retry Payout")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(accentBlue.opacity(0.12))
                            .foregroundColor(accentBlue)
                            .cornerRadius(10)
                    }
                    .disabled(isProcessing)
                }
            }
        }
    }

    // MARK: - Payment

    private func retryPayout(_ job: Job) {
        guard !isProcessing else { return }
        isProcessing = true
        processingMessage = "Sending the worker's payout..."
        Task {
            statusPopup = await JobActions.retryPayout(job: job)
            isProcessing = false
        }
    }

    private func payJob(_ job: Job) {
        guard !isProcessing else { return }
        guard authViewModel.user?.uid != nil else {
            statusPopup = StatusPopupData(kind: .error, title: "Not Signed In", message: "Please sign in again to pay for this job.")
            return
        }
        guard StripeManager.shared.isConfigured || StripeManager.shared.setup() else {
            statusPopup = StatusPopupData(
                kind: .error,
                title: "Stripe Not Configured",
                message: StripeManager.shared.configurationError ?? StripeManagerError.missingPublishableKey.localizedDescription
            )
            return
        }

        isProcessing = true
        processingMessage = "Preparing secure payment..."

        Task {
            do {
                let preparation = try await PaymentService.shared.createJobPayment(jobId: job.id)

                if preparation.alreadyPaid {
                    isProcessing = false
                    statusPopup = StatusPopupData(
                        kind: .info,
                        title: "Already Paid",
                        message: "This job has already been paid. Your records will refresh shortly."
                    )
                    return
                }

                isProcessing = false
                let result = try await StripeManager.shared.present(
                    clientSecret: preparation.clientSecret,
                    customerId: preparation.customerId,
                    ephemeralKey: preparation.ephemeralKey,
                    mode: .payment
                )

                switch result {
                case .completed:
                    guard let paymentIntentId = preparation.paymentIntentId else {
                        throw PaymentServiceError.invalidResponse
                    }

                    isProcessing = true
                    processingMessage = "Confirming payment securely..."
                    let confirmation = try await PaymentService.shared.confirmJobPayment(
                        jobId: job.id,
                        paymentIntentId: paymentIntentId
                    )

                    if confirmation.paid {
                        statusPopup = StatusPopupData(
                            kind: .success,
                            title: "Payment Sent",
                            message: String(
                                format: "£%.2f was charged. £%.2f platform commission was retained and £%.2f will be transferred to the worker's Stripe account.",
                                confirmation.amount,
                                confirmation.platformFee,
                                confirmation.workerAmount
                            )
                        )
                    } else if confirmation.processing {
                        statusPopup = StatusPopupData(
                            kind: .info,
                            title: "Payment Processing",
                            message: "Stripe is still processing this payment. We'll update the job automatically."
                        )
                    } else {
                        statusPopup = StatusPopupData(
                            kind: .error,
                            title: "Payment Not Confirmed",
                            message: "The payment has not completed. Nothing has been recorded as paid. Please try again."
                        )
                    }

                case .canceled:
                    statusPopup = StatusPopupData(
                        kind: .info,
                        title: "Payment Canceled",
                        message: "No charge was made. You can retry the payment whenever you're ready."
                    )

                case .failed(let error):
                    statusPopup = StatusPopupData(
                        kind: .error,
                        title: "Payment Failed",
                        message: error.localizedDescription
                    )
                }
            } catch {
                statusPopup = StatusPopupData(kind: .error, title: "Payment Error", message: error.localizedDescription)
            }

            isProcessing = false
        }
    }

    // MARK: - Helpers

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 80)
            Image(systemName: "clock")
                .font(.system(size: 44))
                .foregroundColor(.gray.opacity(0.4))
            Text("No job history available.")
                .font(.subheadline)
                .foregroundColor(.gray)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.headline)
                .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
            Spacer()
        }
        .padding(.top, 6)
    }

    private func detailRow(icon: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundColor(accentBlue)
                .frame(width: 16)
            Text(text)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }

    private func statusIcon(_ status: JobPaymentStatus) -> String {
        switch status {
        case .paid: return "checkmark.circle.fill"
        case .processing: return "clock.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .refunded: return "arrow.uturn.backward.circle.fill"
        default: return "creditcard.fill"
        }
    }

    private func statusColor(_ status: JobPaymentStatus) -> Color {
        switch status {
        case .paid: return .green
        case .processing, .pending, .held: return .orange
        case .failed: return .red
        case .cash: return .green
        case .refunded, .unpaid: return .gray
        }
    }

    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }
}
