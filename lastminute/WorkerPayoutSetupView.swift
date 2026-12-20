//
//  WorkerPayoutSetupView.swift
//  lastminute
//
//  Final signup step for workers: connect a Stripe payout account so their
//  85% share of card jobs can be sent to their bank. Bank details are entered
//  on Stripe's own secure page, never in the app.
//

import SwiftUI

struct WorkerPayoutSetupView: View {
    @EnvironmentObject var authViewModel: AuthViewModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var isLoading = false
    @State private var openedStripe = false
    @State private var statusPopup: StatusPopupData?

    private let accentBlue = Color(red: 0.2, green: 0.4, blue: 0.8)
    private let titleColor = Color(red: 0.12, green: 0.15, blue: 0.3)

    var body: some View {
        ZStack {
            Color(red: 0.92, green: 0.95, blue: 1.0)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "banknote.fill")
                        .font(.system(size: 48))
                        .foregroundColor(accentBlue)
                        .padding(.top, 32)

                    Text("Set Up Your Payouts")
                        .font(.title2.bold())
                        .foregroundColor(titleColor)

                    Text("Add the bank account your job earnings should be paid into. You enter your details on Stripe's secure page. LastMinute never sees your bank details.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)

                    VStack(alignment: .leading, spacing: 12) {
                        infoRow(icon: "creditcard.fill", text: "For card jobs, the business pays when they accept you. The money is held until the job is completed.")
                        infoRow(icon: "checkmark.seal.fill", text: "When you enter the completion code, your 85% share is sent to your Stripe account automatically.")
                        infoRow(icon: "building.columns.fill", text: "Stripe then pays it out to your bank.")
                    }
                    .padding(16)
                    .background(Color.white)
                    .cornerRadius(14)

                    Button {
                        Task { await openStripeOnboarding() }
                    } label: {
                        HStack(spacing: 8) {
                            if isLoading {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "lock.fill").font(.caption)
                            }
                            Text(openedStripe ? "Open Stripe Again" : "Set Up Payouts with Stripe")
                                .font(.subheadline.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(accentBlue)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                    }
                    .disabled(isLoading)

                    if openedStripe {
                        Button {
                            Task { await checkStatus(showPendingMessage: true) }
                        } label: {
                            Text("I've Finished – Continue")
                                .font(.subheadline.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Color.white)
                                .foregroundColor(accentBlue)
                                .cornerRadius(12)
                        }
                        .disabled(isLoading)
                    }

                    Button("Sign Out") {
                        authViewModel.signOut()
                    }
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .padding(.top, 8)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
        }
        .navigationBarBackButtonHidden(true)
        .statusPopup($statusPopup)
        .onChange(of: scenePhase) { _, phase in
            // Coming back from Stripe's page: check whether onboarding is done.
            if phase == .active, openedStripe {
                Task { await checkStatus(showPendingMessage: false) }
            }
        }
    }

    private func infoRow(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(accentBlue)
                .frame(width: 20)
            Text(text)
                .font(.caption)
                .foregroundColor(titleColor)
        }
    }

    private func openStripeOnboarding() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let link = try await PaymentService.shared.createConnectOnboardingLink()
            if link.alreadyOnboarded {
                authViewModel.finishWorkerPayoutSetup()
            } else if let url = link.url {
                openedStripe = true
                StripeManager.shared.openExternalURL(url)
            }
        } catch {
            statusPopup = StatusPopupData(kind: .error, title: "Payout Setup Error", message: error.localizedDescription)
        }
    }

    private func checkStatus(showPendingMessage: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let status = try await PaymentService.shared.refreshConnectStatus()
            if status.detailsSubmitted {
                authViewModel.finishWorkerPayoutSetup()
            } else if showPendingMessage {
                statusPopup = StatusPopupData(
                    kind: .info,
                    title: "Not Finished Yet",
                    message: "Stripe still needs some details. Tap \"Open Stripe Again\" to finish setting up your payouts."
                )
            }
        } catch {
            statusPopup = StatusPopupData(kind: .error, title: "Payout Setup Error", message: error.localizedDescription)
        }
    }
}
