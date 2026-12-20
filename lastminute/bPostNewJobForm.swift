//
//  bPostNewJobForm.swift
//  lastminute
//
//  Created by Jabran Ali on 22/06/2025.
//

import SwiftUI
import FirebaseFirestore

struct bPostNewJobForm: View {
    @State private var jobTitle = ""
    @State private var location = ""
    @State private var pay = ""
    @State private var jobFee = ""
    @State private var selectedDate = Date()
    @State private var selectedTime = Date()
    @State private var paymentMethod: BusinessPaymentMethod? = nil
    @State private var paymentMethodLoadFailed = false

    @EnvironmentObject var jobStore: JobStore
    @EnvironmentObject var authViewModel: AuthViewModel
    @Binding var path: NavigationPath

    @State private var isPosting = false
    @State private var statusPopup: StatusPopupData? = nil

    let allSkills = ["Cashier", "Delivery Driver", "Stock Replenisher", "Waiter", "Cook/Chef"]
    @State private var selectedSkills: Set<String> = []
    @State private var requiresDrivingLicense = false

    private let accentBlue = Color(red: 0.2, green: 0.4, blue: 0.8)

    var formIsValid: Bool {
        !jobTitle.isEmpty &&
        !location.isEmpty &&
        !pay.isEmpty &&
        !selectedSkills.isEmpty &&
        (Double(jobFee) ?? 0) > 0 &&
        resolvedPaymentMethod != nil
    }

    /// The account's payment method from signup. There is deliberately no
    /// fallback: posting waits until it is known, so a job can never be saved
    /// with the wrong method (the rules would reject it anyway).
    private var resolvedPaymentMethod: BusinessPaymentMethod? {
        paymentMethod ?? authViewModel.businessPaymentMethod
    }

    private var feeBreakdown: JobPaymentBreakdown {
        JobPaymentBreakdown(total: Double(jobFee) ?? 0)
    }

    var body: some View {
        ZStack {
            // Background
            Color(red: 0.92, green: 0.95, blue: 1.0)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 20) {

                    // Job Info Section
                    VStack(alignment: .leading, spacing: 14) {
                        sectionHeader("Job Info")

                        styledField("Job Title", text: $jobTitle)
                        styledField("Address", text: $location)

                        // Pay field with currency
                        HStack(spacing: 0) {
                            TextField("", text: $pay, prompt: Text("Pay").foregroundColor(.gray.opacity(0.7)))
                                .keyboardType(.decimalPad)
                                .foregroundColor(.black)
                                .padding()
                                .onChange(of: pay) { newValue in
                                    let filtered = newValue.filter { $0.isNumber || $0 == "." }
                                    if filtered != newValue {
                                        pay = filtered
                                    }
                                }

                            Text("£/hr")
                                .foregroundColor(.gray)
                                .padding(.trailing, 16)
                        }
                        .background(Color.white)
                        .cornerRadius(12)

                        // Date & Time
                        VStack(spacing: 10) {
                            DatePicker("Date", selection: $selectedDate, displayedComponents: .date)
                                .padding()
                                .background(Color.white)
                                .cornerRadius(12)

                            DatePicker("Time", selection: $selectedTime, displayedComponents: .hourAndMinute)
                                .padding()
                                .background(Color.white)
                                .cornerRadius(12)
                        }
                    }
                    .padding(.horizontal, 20)

                    // Payment Section
                    VStack(alignment: .leading, spacing: 14) {
                        sectionHeader("Payment")

                        HStack(spacing: 12) {
                            if let method = resolvedPaymentMethod {
                                Image(systemName: method.icon)
                                    .font(.system(size: 17))
                                    .foregroundColor(accentBlue)
                                    .frame(width: 24)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(method.title)
                                        .font(.subheadline.bold())
                                        .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
                                    Text("Selected at business signup")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            } else if paymentMethodLoadFailed {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 17))
                                    .foregroundColor(.orange)
                                    .frame(width: 24)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Couldn't load your payment method")
                                        .font(.subheadline.bold())
                                        .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
                                    Button("Try again") {
                                        loadPaymentMethodIfNeeded()
                                    }
                                    .font(.caption.bold())
                                    .foregroundColor(accentBlue)
                                }
                            } else {
                                ProgressView()
                                    .frame(width: 24)

                                Text("Loading your payment method...")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()
                        }
                        .padding(14)
                        .background(Color.white)
                        .cornerRadius(12)

                        // Total fee field with currency
                        HStack(spacing: 0) {
                            TextField("", text: $jobFee, prompt: Text("Total Job Fee").foregroundColor(.gray.opacity(0.7)))
                                .keyboardType(.decimalPad)
                                .foregroundColor(.black)
                                .padding()
                                .onChange(of: jobFee) { newValue in
                                    let filtered = newValue.filter { $0.isNumber || $0 == "." }
                                    if filtered != newValue {
                                        jobFee = filtered
                                    }
                                }

                            Text("£")
                                .foregroundColor(.gray)
                                .padding(.trailing, 16)
                        }
                        .background(Color.white)
                        .cornerRadius(12)

                        Text("This is the total fee for the job. Your hourly pay rate is separate.")
                            .font(.caption)
                            .foregroundColor(.gray)
                            .padding(.horizontal, 4)

                        if resolvedPaymentMethod == .card {
                            VStack(spacing: 8) {
                                PaymentSummaryRow(title: "Job fee", value: String(format: "£%.2f", feeBreakdown.total))
                                PaymentSummaryRow(title: "Platform fee (15%)", value: String(format: "£%.2f", feeBreakdown.platformFee))
                                PaymentSummaryRow(
                                    title: "Worker receives (85%)",
                                    value: String(format: "£%.2f", feeBreakdown.workerAmount),
                                    valueColor: .green
                                )
                            }
                            .padding(14)
                            .background(Color.white)
                            .cornerRadius(12)
                        } else if resolvedPaymentMethod == .cash {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "banknote.fill")
                                    .font(.caption)
                                    .foregroundColor(accentBlue)
                                Text("You'll pay the worker directly in cash on completion. No 15% job commission applies.")
                                    .font(.caption)
                                    .foregroundColor(Color(red: 0.3, green: 0.4, blue: 0.55))
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white)
                            .cornerRadius(12)
                        }
                    }
                    .padding(.horizontal, 20)

                    // Requirements Section
                    VStack(alignment: .leading, spacing: 14) {
                        sectionHeader("Job Requirements")

                        Text("Required Skills")
                            .font(.subheadline)
                            .foregroundColor(.gray)
                            .padding(.horizontal, 4)

                        VStack(spacing: 8) {
                            ForEach(allSkills, id: \.self) { skill in
                                Button {
                                    if selectedSkills.contains(skill) {
                                        selectedSkills.remove(skill)
                                    } else {
                                        selectedSkills.insert(skill)
                                    }
                                } label: {
                                    HStack {
                                        Text(skill)
                                            .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
                                        Spacer()
                                        if selectedSkills.contains(skill) {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundColor(accentBlue)
                                        } else {
                                            Image(systemName: "circle")
                                                .foregroundColor(.gray.opacity(0.5))
                                        }
                                    }
                                    .padding(.vertical, 6)
                                }
                            }
                        }
                        .padding()
                        .background(Color.white)
                        .cornerRadius(12)

                        Toggle("Requires Driving License", isOn: $requiresDrivingLicense)
                            .padding()
                            .background(Color.white)
                            .cornerRadius(12)
                            .tint(accentBlue)
                    }
                    .padding(.horizontal, 20)

                    // Post Button
                    Button {
                        postJob()
                    } label: {
                        Text("Post Job")
                            .font(.headline)
                            .bold()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(formIsValid ? accentBlue : accentBlue.opacity(0.4))
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }
                    .disabled(!formIsValid || isPosting)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 30)
                }
                .padding(.top, 16)
            }
            .scrollDismissesKeyboard(.interactively)

            // Loading overlay
            if isPosting {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()

                ProgressView("Posting job...")
                    .padding(24)
                    .background(Color.white)
                    .cornerRadius(12)
                    .shadow(radius: 10)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("New Job")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
            }
        }
        .statusPopup($statusPopup)
        .onAppear {
            loadPaymentMethodIfNeeded()
        }
    }

    // MARK: - Helpers

    private func loadPaymentMethodIfNeeded() {
        if let method = authViewModel.businessPaymentMethod {
            paymentMethod = method
            return
        }

        guard let uid = authViewModel.user?.uid else {
            paymentMethodLoadFailed = true
            return
        }
        paymentMethodLoadFailed = false
        Firestore.firestore().collection("users").document(uid).getDocument { snapshot, _ in
            let method = snapshot?.data()
                .flatMap { BusinessBillingSnapshot($0) }?
                .paymentMethod
            DispatchQueue.main.async {
                guard let method else {
                    paymentMethodLoadFailed = true
                    return
                }
                paymentMethod = method
                authViewModel.businessPaymentMethod = method
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
    }

    private func styledField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(placeholder).foregroundColor(.gray.opacity(0.7)))
            .padding()
            .background(Color.white)
            .cornerRadius(12)
            .foregroundColor(.black)
    }

    // MARK: - Post Job

    private func postJob() {
        guard !isPosting && formIsValid, let methodCopy = resolvedPaymentMethod else { return }

        isPosting = true

        let skillsCopy = Array(selectedSkills)
        let requiresLicenseCopy = requiresDrivingLicense
        let titleCopy = jobTitle
        let locationCopy = location
        let payCopy = pay
        let dateCopy = selectedDate
        let timeCopy = selectedTime
        let feeCopy = Double(jobFee) ?? 0
        let latitude: Double = 51.5074
        let longitude: Double = -0.1278

        let geoPoint = GeoPoint(latitude: latitude, longitude: longitude)
        let combinedDate = combine(date: dateCopy, time: timeCopy)

        let newJob = Job(
            id: "",
            title: titleCopy,
            location: locationCopy,
            pay: payCopy,
            date: combinedDate,
            time: formattedTime(combinedDate),
            postedBy: "",
            status: "open",
            geoLocation: geoPoint,
            requiredSkills: skillsCopy,
            requiresDrivingLicense: requiresLicenseCopy,
            paymentMethod: methodCopy,
            jobFee: feeCopy,
            paymentStatus: methodCopy == .card ? .unpaid : .cash
        )

        jobStore.addJob(newJob) { error in
            DispatchQueue.main.async {
                isPosting = false
                if let error = error {
                    withAnimation {
                        statusPopup = StatusPopupData(kind: .error, title: "Error", message: error.localizedDescription)
                    }
                } else {
                    path.append(BusinessRoute.postSuccess)
                }
            }
        }
    }
}

func combine(date: Date, time: Date) -> Date {
    let calendar = Calendar.current
    var components = calendar.dateComponents([.year, .month, .day], from: date)
    let timeComponents = calendar.dateComponents([.hour, .minute], from: time)
    components.hour = timeComponents.hour
    components.minute = timeComponents.minute
    return calendar.date(from: components) ?? Date()
}

func formattedTime(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.timeStyle = .short
    return formatter.string(from: date)
}

#Preview {
    bPostNewJobForm(path: .constant(NavigationPath()))
        .environmentObject(JobStore())
}
