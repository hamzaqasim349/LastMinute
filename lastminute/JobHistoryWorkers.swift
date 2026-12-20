//
//  JobHistoryWorkers.swift
//  lastminute
//
//  Created by Jabran Ali on 25/06/2025.
//

import SwiftUI

struct JobHistoryViewWorkers: View {
    @EnvironmentObject var jobStore: JobStore
    @State private var statusPopup: StatusPopupData?
    @State private var retryingJobId: String?

    var body: some View {
        List {
            if jobStore.completedJobs.isEmpty {
                Text("No past jobs yet.")
                    .foregroundColor(.gray)
            } else {
                ForEach(jobStore.completedJobs) { job in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(job.title)
                            .font(.headline)

                        Text("Location: \(job.location)")
                            .font(.subheadline)

                        Text("Date: \(formattedDate(job.date)) at \(job.time)")
                            .font(.subheadline)

                        Text("Pay: \(job.pay)")
                            .font(.subheadline)

                        if let status = job.paymentStatusValue {
                            HStack(spacing: 4) {
                                Image(systemName: status == .paid ? "checkmark.circle.fill" : "creditcard.fill")
                                    .font(.caption)
                                Text(paymentDescription(for: job, status: status))
                                    .font(.caption)
                            }
                            .foregroundColor(paymentColor(status))

                            if status == .held, job.status == "completed" {
                                if let reason = job.payoutFailureReason, !reason.isEmpty {
                                    Text(reason)
                                        .font(.caption2)
                                        .foregroundColor(.red)
                                }
                                Button {
                                    retryingJobId = job.id
                                    Task {
                                        statusPopup = await JobActions.retryPayout(job: job)
                                        retryingJobId = nil
                                    }
                                } label: {
                                    if retryingJobId == job.id {
                                        ProgressView()
                                    } else {
                                        Text("Retry Payout")
                                            .font(.caption.bold())
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(retryingJobId != nil)
                            }
                        }

                        Text("Status: \(job.status.capitalized)")
                            .font(.footnote)
                            .foregroundColor(statusColor(job.status))
                            .padding(.top, 4)
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .navigationTitle("Job History")
        .statusPopup($statusPopup)
    }

    func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }

    func statusColor(_ status: String) -> Color {
        switch status.lowercased() {
        case "completed":
            return .green
        case "cancelled":
            return .red
        case "rejected":
            return .orange
        default:
            return .gray
        }
    }

    private func paymentDescription(for job: Job, status: JobPaymentStatus) -> String {
        switch status {
        case .paid:
            return "Card payment received • £\(String(format: "%.2f", job.workerPayout ?? job.paymentBreakdown.workerAmount)) to you"
        case .pending, .processing:
            return "Card payment pending from business"
        case .held:
            return "Payout of £\(String(format: "%.2f", job.workerPayout ?? job.paymentBreakdown.workerAmount)) pending"
        case .failed:
            return "Card payment failed – the business needs to retry"
        case .cash:
            return "Paid directly in cash"
        case .refunded:
            return "Payment refunded"
        case .unpaid:
            return "Awaiting payment"
        }
    }

    private func paymentColor(_ status: JobPaymentStatus) -> Color {
        switch status {
        case .paid, .cash: return .green
        case .pending, .processing, .held: return .orange
        case .failed: return .red
        case .refunded, .unpaid: return .gray
        }
    }
}
