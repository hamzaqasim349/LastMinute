//
//  AuthView.swift
//  lastminute
//
//  Created by Jabran Ali on 26/06/2025.
//

import SwiftUI
import FirebaseAuth
import FirebaseFirestore
import FirebaseCore
import CoreLocation
enum AuthState {
    case loggedOut
    case loggedIn(userID: String, role: UserRole)
}

enum UserRole: String, Hashable, Equatable {
    case business
    case worker
    case unknown
}

enum AppScreen: Equatable {
    case login
    case signUp(role: UserRole)
    case loading
    case signUpChoice
    case workerDashboard
    case businessDashboard
    case businessPaymentSelection
    case workerPayoutSetup
    case profileView
    
    static func == (lhs: AppScreen, rhs: AppScreen) -> Bool {
        switch (lhs, rhs) {
        case (.login, .login),
             (.loading, .loading),
             (.workerDashboard, .workerDashboard),
             (.businessDashboard, .businessDashboard),
             (.businessPaymentSelection, .businessPaymentSelection),
             (.workerPayoutSetup, .workerPayoutSetup):
            return true
        case let (.signUp(role1), .signUp(role2)):
            return role1 == role2
        default:
            return false
        }
    }
}

@MainActor
class AuthViewModel: ObservableObject {
    @Published var user: User? = nil
    @Published var userRole: UserRole = .unknown
    @Published var isLoading = false
    @Published var currentScreen: AppScreen = .loading
    @Published var businessPaymentMethod: BusinessPaymentMethod?
    @Published var businessBillingSnapshot: BusinessBillingSnapshot?
    @Published var locationManager = LocationManager() // inject
    
    private var authStateListenerHandle: AuthStateDidChangeListenerHandle?
    private var billingListener: ListenerRegistration?
    let jobStore: JobStore  // make accessible publicly for SignUpView
    
    init(jobStore: JobStore = JobStore()) {
        self.jobStore = jobStore
        if FirebaseApp.app() != nil {
            listenToAuthState()
        } else {
            print("❌ Firebase not configured.")
        }
    }
    
    func listenToAuthState() {
        guard FirebaseApp.app() != nil else {
            print("❌ Firebase not configured")
            return
        }
        
        if let handle = authStateListenerHandle {
            Auth.auth().removeStateDidChangeListener(handle)
        }
        
        authStateListenerHandle = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            guard let self = self else { return }
            
            Task { @MainActor in
                self.user = user
                print("📡 Auth state changed. Firebase user: \(String(describing: user?.uid))")
                
                if let uid = user?.uid {
                    let role = try await self.fetchUserRole(uid: uid)
                    self.userRole = role
                    print("✅ User role: \(role)")
                    
                    // Start job listeners after we know role
                    self.jobStore.startListeners(for: uid, userRole: role.rawValue)
                } else {
                    self.userRole = .unknown
                }
                
                // Update screen after role is resolved
                await self.updateCurrentScreen()
            }
        }
    }
    
    private func updateCurrentScreen() async {
        if user == nil {
            currentScreen = .login
        } else {
            switch userRole {
            case .worker:
                // Workers must connect a Stripe payout account before they
                // can use the app, so card-job earnings can reach them.
                currentScreen = await workerHasPayoutAccount(uid: user!.uid)
                    ? .workerDashboard
                    : .workerPayoutSetup
            case .business:
                do {
                    var billing = try await fetchBusinessBilling(uid: user!.uid)
                    // Cash access depends on a live subscription, so reconcile
                    // with Stripe on launch. This prevents a delayed webhook
                    // from leaving stale dashboard access after a cancellation.
                    if billing.paymentMethod == .cash,
                       let remote = try? await PaymentService.shared.syncBusinessBilling() {
                        billing = remote
                    }
                    businessPaymentMethod = billing.paymentMethod
                    businessBillingSnapshot = billing
                    currentScreen = billing.hasAccess ? .businessDashboard : .businessPaymentSelection
                } catch {
                    print("❌ Failed to fetch billing status: \(error.localizedDescription)")
                    // Fail closed: never allow access when billing state is unknown.
                    currentScreen = .businessPaymentSelection
                }
                startBillingListener(uid: user!.uid)
            case .unknown:
                currentScreen = .loading
            }
        }
        print("🧭 Navigated to screen: \(currentScreen)")
    }
    
    private func workerHasPayoutAccount(uid: String) async -> Bool {
        let snapshot = try? await Firestore.firestore().collection("users").document(uid).getDocument()
        let data = snapshot?.data() ?? [:]
        return data["stripeConnectAccountId"] as? String != nil
            && data["connectDetailsSubmitted"] as? Bool == true
    }

    /// Called once Stripe reports the worker's payout details are submitted.
    func finishWorkerPayoutSetup() {
        guard userRole == .worker else { return }
        currentScreen = .workerDashboard
    }

    func fetchUserRole(uid: String) async throws -> UserRole {
        let db = Firestore.firestore()
        let snapshot = try await db.collection("users").document(uid).getDocument()
        
        guard let data = snapshot.data(),
              let roleString = data["role"] as? String else {
            print("❌ Role not found.")
            return .unknown
        }
        
        let resolved = UserRole(rawValue: roleString.lowercased()) ?? .unknown
        print("✅ fetchUserRole: \(resolved)")
        return resolved
    }
    
    func fetchBusinessBilling(uid: String) async throws -> BusinessBillingSnapshot {
        let db = Firestore.firestore()
        let doc = try await db.collection("users").document(uid).getDocument()
        guard let data = doc.data(),
              let billing = BusinessBillingSnapshot(data) else {
            throw NSError(
                domain: "lastminute.billing",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Business billing profile not found."]
            )
        }
        return billing
    }

    func fetchPaymentPlanCompleted(uid: String) async throws -> Bool {
        let billing = try await fetchBusinessBilling(uid: uid)
        return billing.paymentSetupCompleted
    }

    /// Re-reads billing state after returning from Stripe and routes the user
    /// to the dashboard only when the account is fully set up.
    func refreshBusinessAccess() async {
        guard let uid = user?.uid, userRole == .business else { return }
        do {
            let billing = try await fetchBusinessBilling(uid: uid)
            businessPaymentMethod = billing.paymentMethod
            businessBillingSnapshot = billing
            currentScreen = billing.hasAccess ? .businessDashboard : .businessPaymentSelection
        } catch {
            print("❌ Failed to refresh billing status: \(error.localizedDescription)")
            currentScreen = .businessPaymentSelection
        }
        startBillingListener(uid: uid)
    }

    /// Watches the business's billing fields, which only the payment backend
    /// writes (Stripe webhooks for renewals, failures and cancellations). If
    /// access lapses while the dashboard is open, route back to the payment
    /// screen instead of waiting for the next launch.
    func startBillingListener(uid: String) {
        billingListener?.remove()
        billingListener = Firestore.firestore()
            .collection("users")
            .document(uid)
            .addSnapshotListener { [weak self] snapshot, error in
                if let error {
                    print("❌ Billing listener error: \(error.localizedDescription)")
                    return
                }
                guard let data = snapshot?.data(),
                      let billing = BusinessBillingSnapshot(data) else { return }
                Task { @MainActor [weak self] in
                    self?.applyBillingUpdate(billing, uid: uid)
                }
            }
    }

    private func stopBillingListener() {
        billingListener?.remove()
        billingListener = nil
    }

    private func applyBillingUpdate(_ billing: BusinessBillingSnapshot, uid: String) {
        // Ignore late events from a previous account or role.
        guard user?.uid == uid, userRole == .business else { return }
        businessBillingSnapshot = billing
        businessPaymentMethod = billing.paymentMethod
        // Only ever remove access here. Granting access stays with the
        // server-confirmed flow in PaymentPlanSelectionView.
        if currentScreen == .businessDashboard, !billing.hasAccess {
            print("🔒 Business billing access lapsed; returning to payment setup")
            currentScreen = .businessPaymentSelection
        }
    }
    
    // MARK: - Async login/signup
    
    func signIn(email: String, password: String) async throws {
        await MainActor.run { self.isLoading = true }
        defer { Task { @MainActor in self.isLoading = false } }
        
        let result = try await Auth.auth().signIn(withEmail: email, password: password)
        let uid = result.user.uid
        
        let role = try await fetchUserRole(uid: uid)
        
        await MainActor.run {
            self.user = result.user
            self.userRole = role
            self.jobStore.startListeners(for: uid, userRole: role.rawValue)
            Task { await self.updateCurrentScreen() }
        }
    }
    
    func signUp(email: String, password: String, role: UserRole) async throws {
        await MainActor.run { self.isLoading = true }
        defer { Task { @MainActor in self.isLoading = false } }
        
        let result = try await Auth.auth().createUser(withEmail: email, password: password)
        let uid = result.user.uid
        
        let db = Firestore.firestore()
        try await db.collection("users").document(uid).setData([
            "email": email,
            "role": role.rawValue,
            "createdAt": Timestamp(date: Date())
        ])
        
        await MainActor.run {
            self.user = result.user
            self.userRole = role
            self.jobStore.startListeners(for: uid, userRole: role.rawValue)
            
            if role == .business {
                self.currentScreen = .businessPaymentSelection
            } else {
                Task { await self.updateCurrentScreen() }
            }
        }
    }
    
    // MARK: - Completion versions
    
    func signIn(email: String, password: String, completion: @escaping (Error?) -> Void) {
        Task {
            do {
                try await signIn(email: email, password: password)
                await MainActor.run { completion(nil) }
            } catch { await MainActor.run { completion(error) } }
        }
    }
    
    func signUp(email: String, password: String, role: UserRole, completion: @escaping (Error?) -> Void) {
        Task {
            do {
                try await signUp(email: email, password: password, role: role)
                await MainActor.run { completion(nil) }
            } catch { await MainActor.run { completion(error) } }
        }
    }
    
    func signOut() {
        guard FirebaseApp.app() != nil else { return }
        try? Auth.auth().signOut()
        user = nil
        userRole = .unknown
        stopBillingListener()
        businessPaymentMethod = nil
        businessBillingSnapshot = nil
        currentScreen = .login
        print("🚪 Signed out")
    }
    
    deinit {
        if let handle = authStateListenerHandle {
            Auth.auth().removeStateDidChangeListener(handle)
        }
    }
    
    func saveWorkerLocation(_ location: CLLocation) {
        guard let uid = Auth.auth().currentUser?.uid else { return }
        
        Firestore.firestore()
            .collection("users")
            .document(uid)
            .setData([
                "location": GeoPoint(
                    latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude
                )
            ], merge: true)
    }
    
    
}
