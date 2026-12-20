//
//  PaymentPlanSelectionView.swift
//  lastminute
//
//  Secure business onboarding payment step. Card details are always collected
//  through Stripe's PaymentSheet, never by the app itself.
//

import SwiftUI
import FirebaseAuth
import FirebaseFirestore
import StripePaymentSheet

struct PaymentPlanSelectionView: View {
    @EnvironmentObject var authViewModel: AuthViewModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedMethod: BusinessPaymentMethod?
    @State private var snapshot: BusinessBillingSnapshot?
    @State private var isLoading = true
    @State private var isProcessing = false
    @State private var processingMessage = "Preparing secure payment..."
    @State private var statusPopup: StatusPopupData?
    @State private var loadError: String?

    private let accentBlue = Color(red: 0.2, green: 0.4, blue: 0.8)

    var body: some View {
        ZStack {
            LinearGradient(
                gradient: Gradient(colors: [
                    Color(red: 0.7, green: 0.85, blue: 1.0),
                    Color(red: 0.85, green: 0.9, blue: 1.0),
                ]),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if isLoading {
                ProgressView("Loading payment details...")
                    .padding(24)
                    .background(Color.white)
                    .cornerRadius(12)
                    .shadow(radius: 10)
            } else {
                ScrollView {
                    VStack(spacing: 18) {
                        header

                        if selectedMethod == nil {
                            methodPicker
                        } else if let method = selectedMethod {
                            selectedMethodSummary(method)
                        }

                        if let method = selectedMethod {
                            methodTerms(method)

                            if let snapshot {
                                statusSection(snapshot)
                            }
                        }

                        securityNote

                        primaryButton

                        if let snapshot, snapshot.paymentMethod == .cash, snapshot.stripeCustomerId != nil {
                            Button {
                                Task { await openBillingPortal() }
                            } label: {
                                Text("Manage Billing")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(Color.white.opacity(0.85))
                                    .foregroundColor(accentBlue)
                                    .cornerRadius(12)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12)
                                            .stroke(accentBlue.opacity(0.5), lineWidth: 1)
                                    )
                            }
                            .disabled(isProcessing)
                        }

                        if let loadError {
                            Text(loadError)
                                .font(.caption)
                                .foregroundColor(.red)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 8)
                        }

                        Button("Sign Out") {
                            authViewModel.signOut()
                        }
                        .font(.footnote)
                        .foregroundColor(Color(red: 0.3, green: 0.4, blue: 0.55))
                        .padding(.top, 4)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 28)
                    .padding(.bottom, 36)
                }
                .scrollDismissesKeyboard(.interactively)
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
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Payments")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
            }
        }
        .statusPopup($statusPopup)
        .onAppear {
            Task { await loadBilling() }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await loadBilling() }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(accentBlue.opacity(0.12))
                    .frame(width: 72, height: 72)

                Image(systemName: selectedMethod == .cash ? "banknote.fill" : "creditcard.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundColor(accentBlue)
            }

            Text(headerTitle)
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
                .multilineTextAlignment(.center)

            Text(headerSubtitle)
                .font(.subheadline)
                .foregroundColor(Color(red: 0.3, green: 0.4, blue: 0.55))
                .multilineTextAlignment(.center)
        }
        .padding(.bottom, 4)
    }

    private var headerTitle: String {
        if snapshot?.hasAccess == true { return "You're All Set" }
        if let method = selectedMethod {
            return method == .cash ? "Start Your Subscription" : "Add a Payment Card"
        }
        return "Set Up Payments"
    }

    private var headerSubtitle: String {
        if snapshot?.hasAccess == true {
            return "Your business account is ready to use."
        }
        return "Step 2 of 2 • Secure setup through Stripe"
    }

    // MARK: - Method selection (legacy accounts)

    private var methodPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How will you pay workers?")
                .font(.headline)
                .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))

            Text("Choose the payment method you'll use for jobs you post.")
                .font(.caption)
                .foregroundColor(Color(red: 0.3, green: 0.4, blue: 0.55))

            ForEach(BusinessPaymentMethod.allCases) { method in
                PaymentMethodSelectionCard(
                    method: method,
                    isSelected: selectedMethod == method
                ) {
                    withAnimation(.easeOut(duration: 0.15)) {
                        selectedMethod = method
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func selectedMethodSummary(_ method: BusinessPaymentMethod) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(accentBlue.opacity(0.12))
                    .frame(width: 42, height: 42)

                Image(systemName: method.icon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(accentBlue)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(method.title)
                    .font(.subheadline.bold())
                    .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))

                Text("Selected during signup")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(accentBlue)
        }
        .padding(14)
        .background(Color.white.opacity(0.9))
        .cornerRadius(14)
    }

    // MARK: - Terms

    @ViewBuilder
    private func methodTerms(_ method: BusinessPaymentMethod) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch method {
            case .card:
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "shield.checkered")
                        .foregroundColor(accentBlue)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No charge today")
                            .font(.subheadline.bold())
                            .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
                        Text("We'll securely validate and save your card for future job payments.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Divider()

                PaymentSummaryRow(title: "Platform commission", value: "15% of each job fee")
                PaymentSummaryRow(title: "Worker receives", value: "85% of each job fee", valueColor: .green)
                Text("Example: a £100 job fee means £15 to the platform and £85 to the worker.")
                    .font(.caption2)
                    .foregroundColor(Color(red: 0.3, green: 0.4, blue: 0.55))
            case .cash:
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "calendar.badge.clock")
                        .foregroundColor(accentBlue)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("£30 per month")
                            .font(.subheadline.bold())
                            .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
                        Text("Billed today and automatically every month through Stripe.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Divider()

                PaymentSummaryRow(title: "Due today", value: "£30.00")
                PaymentSummaryRow(title: "Job commission", value: "None", valueColor: .green)
                Text("You'll pay workers directly in cash for each completed job.")
                    .font(.caption2)
                    .foregroundColor(Color(red: 0.3, green: 0.4, blue: 0.55))
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.92))
        .cornerRadius(14)
    }

    // MARK: - Status

    @ViewBuilder
    private func statusSection(_ snapshot: BusinessBillingSnapshot) -> some View {
        if snapshot.hasAccess {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundColor(.green)
                Text(snapshot.paymentMethod == .cash ? "Subscription active" : "Card saved securely")
                    .font(.subheadline.bold())
                    .foregroundColor(.green)
                Spacer()
            }
            .padding(14)
            .background(Color.green.opacity(0.1))
            .cornerRadius(12)
        } else if let status = snapshot.subscriptionStatus?.lowercased(), snapshot.paymentMethod == .cash {
            let isProblem = ["past_due", "unpaid", "incomplete", "canceled", "incomplete_expired"].contains(status)
            if isProblem {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(statusTitle(status))
                            .font(.subheadline.bold())
                            .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
                        Text(statusMessage(status))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
                .padding(14)
                .background(Color.orange.opacity(0.1))
                .cornerRadius(12)
            }
        }
    }

    private func statusTitle(_ status: String) -> String {
        switch status {
        case "past_due", "unpaid": return "Subscription payment failed"
        case "canceled", "incomplete_expired": return "Subscription is no longer active"
        case "incomplete": return "Subscription setup is incomplete"
        default: return "Subscription needs attention"
        }
    }

    private func statusMessage(_ status: String) -> String {
        switch status {
        case "past_due", "unpaid":
            return "Update your payment method or retry the payment in the secure Stripe billing page."
        case "canceled", "incomplete_expired":
            return "Start a new £30 monthly subscription to restore access."
        default:
            return "Complete the subscription payment to restore access."
        }
    }

    // MARK: - Security note

    private var securityNote: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .font(.caption)
                .foregroundColor(accentBlue)
            Text("Card details are handled securely by Stripe. The app never sees or stores your card number.")
                .font(.caption2)
                .foregroundColor(Color(red: 0.3, green: 0.4, blue: 0.55))
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Primary action

    private var primaryButton: some View {
        Button {
            Task { await handlePrimaryAction() }
        } label: {
            HStack(spacing: 8) {
                if isProcessing {
                    ProgressView().tint(.white)
                }
                Text(primaryButtonTitle)
                    .font(.headline)
                    .bold()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(accentBlue.opacity(canContinue ? 1 : 0.45))
            .foregroundColor(.white)
            .cornerRadius(12)
        }
        .disabled(!canContinue || isProcessing)
    }

    private var canContinue: Bool {
        selectedMethod != nil
    }

    private var primaryButtonTitle: String {
        guard let method = selectedMethod else { return "Select a Payment Method" }
        if snapshot?.hasAccess == true { return "Continue to Dashboard" }
        if method == .cash {
            if snapshot?.needsBillingPortal == true { return "Manage Billing" }
            if snapshot?.subscriptionStatus?.lowercased() == "canceled" { return "Restart Subscription – £30/month" }
            if snapshot?.paymentSetupCompleted == true { return "Continue to Dashboard" }
            return "Start Subscription – £30/month"
        }
        if snapshot?.paymentSetupCompleted == true { return "Continue to Dashboard" }
        return "Add Card Securely"
    }

    // MARK: - Actions

    private func loadBilling() async {
        guard let uid = authViewModel.user?.uid else {
            isLoading = false
            return
        }

        isLoading = true
        loadError = nil

        do {
            var billing = try await authViewModel.fetchBusinessBilling(uid: uid)

            // Reconcile with Stripe when possible so a delayed webhook cannot
            // leave a business locked out of its account.
            if let remote = try? await PaymentService.shared.syncBusinessBilling() {
                billing = remote
            }

            snapshot = billing
            selectedMethod = billing.paymentMethod ?? selectedMethod
            authViewModel.businessPaymentMethod = billing.paymentMethod
            authViewModel.businessBillingSnapshot = billing
        } catch {
            loadError = error.localizedDescription
        }

        isLoading = false
    }

    private func handlePrimaryAction() async {
        guard let method = selectedMethod else {
            statusPopup = StatusPopupData(kind: .info, title: "Choose a Payment Method", message: "Select how you'll pay workers before continuing.")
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

        if snapshot?.hasAccess == true {
            await authViewModel.refreshBusinessAccess()
            return
        }

        if method == .cash, snapshot?.needsBillingPortal == true {
            await openBillingPortal()
            return
        }

        isProcessing = true
        processingMessage = "Preparing secure payment..."

        do {
            let preparation = try await PaymentService.shared.prepareBusinessSetup(method: method)

            switch preparation.mode {
            case .active:
                await authViewModel.refreshBusinessAccess()
                await verifyAccessOrShowFailure()

            case .billingPortal:
                isProcessing = false
                await openBillingPortal()

            case .setup:
                guard let clientSecret = preparation.setupIntentClientSecret else {
                    throw PaymentServiceError.invalidResponse
                }

                isProcessing = false
                let result = try await StripeManager.shared.present(
                    clientSecret: clientSecret,
                    customerId: preparation.customerId,
                    ephemeralKey: preparation.ephemeralKey,
                    mode: .setup
                )
                try await handleResult(
                    result,
                    method: method,
                    setupIntentId: preparation.setupIntentId,
                    subscriptionId: nil,
                    canceledMessage: "Card setup was canceled. Your business registration is not complete."
                )

            case .subscription:
                guard let clientSecret = preparation.paymentIntentClientSecret else {
                    throw PaymentServiceError.invalidResponse
                }

                isProcessing = false
                let result = try await StripeManager.shared.present(
                    clientSecret: clientSecret,
                    customerId: preparation.customerId,
                    ephemeralKey: preparation.ephemeralKey,
                    mode: .payment
                )
                try await handleResult(
                    result,
                    method: method,
                    setupIntentId: nil,
                    subscriptionId: preparation.subscriptionId,
                    canceledMessage: "Subscription payment was canceled. Your business registration is not complete."
                )
            }
        } catch {
            showError(error)
        }

        isProcessing = false
    }

    private func handleResult(
        _ result: PaymentSheetResult,
        method: BusinessPaymentMethod,
        setupIntentId: String?,
        subscriptionId: String?,
        canceledMessage: String
    ) async throws {
        switch result {
        case .completed:
            isProcessing = true
            processingMessage = "Verifying your payment securely..."
            let confirmation = try await PaymentService.shared.confirmBusinessSetup(
                method: method,
                setupIntentId: setupIntentId,
                subscriptionId: subscriptionId
            )

            guard confirmation.active else {
                isProcessing = false
                statusPopup = StatusPopupData(
                    kind: .error,
                    title: "Payment Not Confirmed",
                    message: confirmation.message ?? "The payment has not completed yet. Please try again."
                )
                return
            }

            await authViewModel.refreshBusinessAccess()
            await verifyAccessOrShowFailure()

        case .canceled:
            isProcessing = false
            statusPopup = StatusPopupData(kind: .info, title: "Payment Canceled", message: canceledMessage)

        case .failed(let error):
            isProcessing = false
            statusPopup = StatusPopupData(kind: .error, title: "Payment Failed", message: error.localizedDescription)
        }
    }

    private func verifyAccessOrShowFailure() async {
        if authViewModel.currentScreen == .businessDashboard {
            return
        }

        await loadBilling()
        statusPopup = StatusPopupData(
            kind: .info,
            title: "Setup Incomplete",
            message: "We couldn't confirm your payment setup yet. If you were charged or completed your card setup, refresh in a moment."
        )
    }

    private func openBillingPortal() async {
        guard !isProcessing else { return }
        isProcessing = true
        processingMessage = "Opening secure billing..."
        do {
            let url = try await PaymentService.shared.createBillingPortalSession()
            StripeManager.shared.openExternalURL(url)
            statusPopup = StatusPopupData(
                kind: .info,
                title: "Secure Billing",
                message: "Complete your update in the Stripe billing page, then return to the app."
            )
        } catch {
            showError(error)
        }
        isProcessing = false
    }

    private func showError(_ error: Error) {
        statusPopup = StatusPopupData(kind: .error, title: "Payment Error", message: error.localizedDescription)
    }
}

#Preview {
    PaymentPlanSelectionView()
        .environmentObject(AuthViewModel())
        .environmentObject(JobStore())
}
