//
//  PaymentComponents.swift
//  lastminute
//
//  Reusable payment UI that follows the app's existing visual language.
//

import SwiftUI

struct PaymentMethodSelectionCard: View {
    let method: BusinessPaymentMethod
    let isSelected: Bool
    let onSelect: () -> Void

    private let accentBlue = Color(red: 0.2, green: 0.4, blue: 0.8)

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(accentBlue.opacity(0.12))
                        .frame(width: 42, height: 42)

                    Image(systemName: method.icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(accentBlue)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(method.title)
                        .font(.subheadline.bold())
                        .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))

                    Text(method.shortDescription)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.leading)

                    Text(method.detail)
                        .font(.caption2)
                        .foregroundColor(Color(red: 0.3, green: 0.4, blue: 0.55))
                        .multilineTextAlignment(.leading)
                        .padding(.top, 2)
                }

                Spacer(minLength: 4)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundColor(isSelected ? accentBlue : .gray.opacity(0.45))
                    .padding(.top, 2)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(isSelected ? 0.98 : 0.85))
            .cornerRadius(14)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(isSelected ? accentBlue : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }
}

struct PaymentSummaryRow: View {
    let title: String
    let value: String
    var valueColor: Color = Color(red: 0.12, green: 0.15, blue: 0.3)

    var body: some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.bold())
                .foregroundColor(valueColor)
        }
    }
}

// MARK: - Completion code (business only)

/// Shows an accepted job's completion code to the business. The code is
/// loaded from the job's private subcollection, which workers can't read.
struct CompletionCodeView: View {
    let job: Job
    var font: Font = .subheadline.bold()

    @State private var code: String?
    @State private var loaded = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.shield.fill")
                .foregroundColor(.green)
            if let code {
                Text("Completion Code: \(code)")
                    .font(font)
                    .foregroundColor(.green)
            } else if loaded {
                Text("Completion code unavailable")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: job.id) {
            code = await JobActions.completionCode(for: job)
            loaded = true
        }
    }
}

// MARK: - Worker-facing payment type

extension Job {
    /// Short line telling a worker how this job pays.
    var workerPaymentSummary: String {
        if paymentMethodValue == .card {
            return String(format: "Paid by card · £%.2f to you", paymentBreakdown.workerAmount)
        }
        return "Cash · paid by the business in person"
    }

    /// Longer explanation for the job details screen.
    var workerPaymentExplanation: String {
        if paymentMethodValue == .card {
            return String(
                format: "The business pays £%.2f by card when they accept you. It's held securely until the job is done. When you enter the completion code, your £%.2f (85%%) is sent to your bank automatically.",
                paymentBreakdown.total,
                paymentBreakdown.workerAmount
            )
        }
        return "The business pays you directly in cash when the job is done. The app doesn't handle this payment."
    }

    var workerPaymentIcon: String {
        paymentMethodValue == .card ? "creditcard.fill" : "banknote.fill"
    }
}

/// Small coloured label showing a worker whether a job is paid by card or cash.
struct WorkerPaymentLabel: View {
    let job: Job

    var body: some View {
        Label(job.workerPaymentSummary, systemImage: job.workerPaymentIcon)
            .font(.caption.bold())
            .foregroundColor(job.paymentMethodValue == .card
                             ? Color(red: 0.2, green: 0.4, blue: 0.8)
                             : Color(red: 0.1, green: 0.55, blue: 0.3))
            .lineLimit(1)
    }
}
