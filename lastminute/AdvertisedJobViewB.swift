//
//  AdvertisedJobViewB.swift
//  lastminute
//
//  Created by Jabran Ali on 22/06/2025.
//
import SwiftUI
import CoreLocation

struct AdvertisedJobsView: View {
    @EnvironmentObject var jobStore: JobStore
    @EnvironmentObject var authViewModel: AuthViewModel

    let isWorkerView: Bool
    let currentCandidate: Candidate?
    var userLocation: CLLocation? = nil
    var isUsingCentralLondon = false

    private let accentBlue = Color(red: 0.2, green: 0.4, blue: 0.8)

    // Held here, not in the row: deleting or accepting a job removes its row,
    // which would take the message with it.
    @State private var statusPopup: StatusPopupData?

    var body: some View {
        ZStack {
            Color(red: 0.92, green: 0.95, blue: 1.0)
                .ignoresSafeArea()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if isWorkerView {
                        if isUsingCentralLondon {
                            LondonLocationNotice()
                        }

                        if jobStore.unexpiredJobs.isEmpty {
                            emptyState(icon: "megaphone", message: "No jobs currently advertised.")
                        } else {
                            // Available (not yet applied)
                            if let userLocation {
                                let split = jobStore.splitByDistance(availableJobs, from: userLocation)

                                sectionHeader("Nearby Jobs", subtitle: "Within \(Int(JobStore.nearbyMiles)) miles of \(isUsingCentralLondon ? "central London" : "you")")
                                if split.nearby.isEmpty {
                                    Text("No nearby jobs right now.")
                                        .font(.subheadline)
                                        .foregroundColor(.gray)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                ForEach(split.nearby) { job in
                                    workerJobLink(job)
                                }

                                if !split.farther.isEmpty {
                                    sectionHeader("Farther Away", subtitle: "More than \(Int(JobStore.nearbyMiles)) miles from \(isUsingCentralLondon ? "central London" : "you")")
                                    ForEach(split.farther) { job in
                                        workerJobLink(job)
                                    }
                                }
                            } else if !availableJobs.isEmpty {
                                sectionHeader("Available Jobs", subtitle: "Finding your location…")
                                ForEach(availableJobs) { job in
                                    workerJobLink(job)
                                }
                            }

                            // Applied jobs
                            if !appliedJobs.isEmpty {
                                sectionHeader("Applied Jobs")
                                ForEach(appliedJobs) { job in
                                    workerJobLink(job)
                                }
                            }
                        }
                    } else {
                        if !jobStore.businessadvertisedJobs.isEmpty {
                            sectionHeader("Open Jobs")
                            ForEach(jobStore.businessadvertisedJobs) { job in
                                JobRowView(
                                    job: job,
                                    isWorkerView: false,
                                    currentCandidate: nil,
                                    onStatus: { statusPopup = $0 }
                                )
                                .environmentObject(jobStore)
                                // New identity per status, so a job that moves
                                // between sections isn't shown with stale content.
                                .id("\(job.id)-\(job.status)")
                            }
                        }

                        if !jobStore.businessAcceptedJobs.isEmpty {
                            sectionHeader("Accepted Jobs")
                            ForEach(jobStore.businessAcceptedJobs) { job in
                                JobRowView(
                                    job: job,
                                    isWorkerView: false,
                                    currentCandidate: nil,
                                    onStatus: { statusPopup = $0 }
                                )
                                .environmentObject(jobStore)
                                // New identity per status, so a job that moves
                                // between sections isn't shown with stale content.
                                .id("\(job.id)-\(job.status)")
                            }
                        }

                        if jobStore.businessadvertisedJobs.isEmpty && jobStore.businessAcceptedJobs.isEmpty {
                            emptyState(icon: "tray", message: "You haven't posted any jobs yet.")
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 20)
            }
            .refreshable {
                await jobStore.refresh()
            }
        }
        .statusPopup($statusPopup)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Advertised Jobs")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
            }
        }
    }

    // MARK: - Worker Job Partitioning

    private var appliedJobs: [Job] {
        guard let candidate = currentCandidate else { return [] }
        return jobStore.unexpiredJobs.filter { job in
            job.candidates?.contains(where: { $0.id == candidate.id }) ?? false
        }
    }

    private var availableJobs: [Job] {
        guard let candidate = currentCandidate else { return jobStore.unexpiredJobs }
        return jobStore.unexpiredJobs.filter { job in
            !(job.candidates?.contains(where: { $0.id == candidate.id }) ?? false)
        }
    }

    @ViewBuilder
    private func workerJobLink(_ job: Job) -> some View {
        NavigationLink {
            WorkerJobDetailView(job: job, candidate: currentCandidate)
                .environmentObject(jobStore)
        } label: {
            JobRowView(
                job: job,
                isWorkerView: true,
                currentCandidate: currentCandidate,
                distanceText: userLocation.flatMap { jobStore.distanceText(for: job, from: $0) }
            )
            .environmentObject(jobStore)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String, subtitle: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.headline)
                .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.gray)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    private func emptyState(icon: String, message: String) -> some View {
        VStack(spacing: 12) {
            Spacer(minLength: 80)
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundColor(.gray.opacity(0.5))
            Text(message)
                .font(.subheadline)
                .foregroundColor(.gray)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Job Row

struct JobRowView: View {
    @EnvironmentObject var jobStore: JobStore

    let job: Job
    let isWorkerView: Bool
    let currentCandidate: Candidate?
    var distanceText: String? = nil
    var onStatus: (StatusPopupData?) -> Void = { _ in }

    private let accentBlue = Color(red: 0.2, green: 0.4, blue: 0.8)

    @State private var remainingTime: TimeInterval = 0
    @State private var timer: Timer? = nil
    @State private var expandedCandidateID: String? = nil
    @State private var showDeleteAlert = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {

            // Header: title + delete
            HStack {
                Text(job.title)
                    .font(.headline)
                    .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))

                Spacer()

                if !isWorkerView {
                    Button(role: .destructive) {
                        showDeleteAlert = true
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 16))
                            .foregroundColor(.red.opacity(0.7))
                    }
                    .alert("Delete Job", isPresented: $showDeleteAlert) {
                        Button("Cancel", role: .cancel) { }
                        Button("Delete", role: .destructive) {
                            jobStore.deleteJob(job) { popup in
                                onStatus(popup)
                            }
                        }
                    } message: {
                        Text(job.paymentStatusValue == .held
                             ? "Are you sure you want to delete this job? The payment held for it will be refunded to your card. This action cannot be undone."
                             : "Are you sure you want to delete this job? This action cannot be undone.")
                    }
                }
            }

            // Job details
            VStack(alignment: .leading, spacing: 6) {
                jobDetailRow(icon: "mappin.circle.fill", text: job.location)
                if let distanceText {
                    jobDetailRow(icon: "location.fill", text: distanceText)
                }
                jobDetailRow(icon: "sterlingsign.circle.fill", text: "\(job.pay) /hr")
                jobDetailRow(icon: "calendar", text: formattedDate(job.date))
                jobDetailRow(icon: "clock", text: job.time)

                if isWorkerView {
                    WorkerPaymentLabel(job: job)
                } else if let method = job.paymentMethodValue {
                    jobDetailRow(
                        icon: method.icon,
                        text: method == .card
                            ? "Card • £\(String(format: "%.2f", job.resolvedJobFee)) total"
                            : "Cash payment"
                    )
                }
            }

            // Expiry timer
            if remainingTime > 0 {
                let hours = Int(remainingTime) / 3600
                let minutes = (Int(remainingTime) % 3600) / 60
                let seconds = Int(remainingTime) % 60

                HStack(spacing: 4) {
                    Image(systemName: "timer")
                        .font(.caption)
                    Text("Expires in: \(hours)h \(minutes)m \(seconds)s")
                        .font(.caption)
                }
                .foregroundColor(.orange)
                .padding(.top, 2)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "xmark.circle")
                        .font(.caption)
                    Text("Job expired")
                        .font(.caption)
                }
                .foregroundColor(.gray)
                .padding(.top, 2)
            }

            // Worker: applied status + tap hint (apply happens on detail screen)
            if isWorkerView, let candidate = currentCandidate {
                if job.candidates?.contains(where: { $0.id == candidate.id }) ?? false {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundColor(.green)
                        Text("Applied")
                            .font(.caption)
                            .foregroundColor(.green)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundColor(.gray)
                    }
                    .padding(.top, 4)
                } else {
                    HStack {
                        Text("Tap to view & apply")
                            .font(.caption)
                            .foregroundColor(accentBlue)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundColor(.gray)
                    }
                    .padding(.top, 4)
                }
            }

            // Business: Candidates
            if !isWorkerView {
                if let candidates = job.candidates, !candidates.isEmpty {
                    Divider()
                        .padding(.vertical, 4)

                    Text("Candidates (\(candidates.count))")
                        .font(.subheadline.bold())
                        .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))

                    ForEach(candidates, id: \.id) { candidate in
                        CandidateRowView(
                            candidate: candidate,
                            job: job,
                            isExpanded: expandedCandidateID == candidate.id,
                            onToggleExpand: {
                                withAnimation {
                                    expandedCandidateID = (expandedCandidateID == candidate.id) ? nil : candidate.id
                                }
                            },
                            onAccept: { done in
                                Task {
                                    onStatus(await JobActions.accept(job: job, candidate: candidate))
                                    done()
                                }
                            },
                            onReject: { done in
                                jobStore.rejectCandidate(job: job, candidate: candidate) { error in
                                    if let error = error {
                                        print("Error rejecting candidate: \(error.localizedDescription)")
                                    }
                                    done()
                                }
                            }
                        )
                    }
                } else {
                    Text("No candidates applied yet.")
                        .font(.caption)
                        .foregroundColor(.gray)
                        .padding(.top, 4)
                }

                // Completion code
                if job.status == "accepted" {
                    CompletionCodeView(job: job)
                        .padding(.top, 8)
                }
            }
        }
        .padding(16)
        .background(Color.white)
        .cornerRadius(14)
        .shadow(color: .black.opacity(0.04), radius: 4, x: 0, y: 2)
        .onAppear {
            updateRemainingTime()
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                updateRemainingTime()
            }
        }
        .onDisappear {
            timer?.invalidate()
            timer = nil
        }
    }

    // MARK: - Helpers

    private func jobDetailRow(icon: String, text: String) -> some View {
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

    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return formatter.string(from: date)
    }

    private func updateRemainingTime() {
        if let expiry = job.expiryDate {
            remainingTime = max(expiry.timeIntervalSinceNow, 0)
        } else {
            remainingTime = 0
        }
    }
}

// MARK: - Candidate Row

struct CandidateRowView: View {
    let candidate: Candidate
    let job: Job
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onAccept: (@escaping () -> Void) -> Void
    var onReject: ((@escaping () -> Void) -> Void)? = nil

    private let accentBlue = Color(red: 0.2, green: 0.4, blue: 0.8)

    @State private var isAccepting = false
    @State private var isRejecting = false
    @State private var showCardChargeConfirm = false

    private var isBusy: Bool { isAccepting || isRejecting }

    var isCandidateAccepted: Bool {
        if ["accepted", "completed"].contains(job.status), let acceptedId = job.acceptedCandidate?.id {
            return acceptedId == candidate.id
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onToggleExpand) {
                HStack {
                    Image(systemName: "person.fill")
                        .font(.caption)
                        .foregroundColor(accentBlue)
                    Text("\(candidate.name) \(candidate.surname)")
                        .font(.subheadline)
                        .foregroundColor(accentBlue)
                    Text("• \(candidate.experience)")
                        .font(.caption)
                        .foregroundColor(.gray)
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundColor(.gray)
                }
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    detailRow("Name", value: "\(candidate.name) \(candidate.surname)")
                    detailRow("Age", value: candidate.age > 0 ? "\(candidate.age)" : "Not specified")
                    detailRow("Phone", value: candidate.number.isEmpty ? "Not specified" : candidate.number)
                    detailRow("Experience", value: candidate.experience.isEmpty ? "Not specified" : candidate.experience)

                    if !isCandidateAccepted && job.status != "completed" {
                        HStack(spacing: 10) {
                            Button {
                                if job.paymentMethodValue == .card {
                                    showCardChargeConfirm = true
                                } else {
                                    startAccept()
                                }
                            } label: {
                                Group {
                                    if isAccepting {
                                        ProgressView().tint(.white)
                                    } else {
                                        Text("Accept").font(.subheadline.bold())
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.green)
                                .foregroundColor(.white)
                                .cornerRadius(8)
                            }
                            .disabled(isBusy)

                            Button {
                                isRejecting = true
                                onReject? {
                                    isRejecting = false
                                }
                            } label: {
                                Group {
                                    if isRejecting {
                                        ProgressView().tint(.red)
                                    } else {
                                        Text("Reject").font(.subheadline.bold())
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.red.opacity(0.1))
                                .foregroundColor(.red)
                                .cornerRadius(8)
                            }
                            .disabled(isBusy)
                        }
                        .padding(.top, 4)
                    } else if isCandidateAccepted {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                            Text("Candidate accepted")
                                .foregroundColor(.green)
                                .italic()
                        }
                        .font(.subheadline)
                        .padding(.top, 4)
                    }
                }
                .padding(.leading, 24)
                .padding(.top, 4)
            }
        }
        .padding(.vertical, 4)
        .alert("Accept and Pay?", isPresented: $showCardChargeConfirm) {
            Button("Cancel", role: .cancel) { }
            Button(String(format: "Pay £%.2f", job.paymentBreakdown.total)) {
                startAccept()
            }
        } message: {
            Text(String(
                format: "Your saved card will be charged £%.2f now. The money is held securely until the job is completed, then £%.2f (85%%) goes to the worker. If you cancel the job before it's completed, you're refunded in full.",
                job.paymentBreakdown.total,
                job.paymentBreakdown.workerAmount
            ))
        }
    }

    private func startAccept() {
        isAccepting = true
        onAccept {
            isAccepting = false
        }
    }

    private func detailRow(_ label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text("\(label):")
                .font(.caption)
                .foregroundColor(.gray)
            Text(value)
                .font(.caption)
                .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
        }
    }
}

#Preview {
    NavigationView {
        AdvertisedJobsView(isWorkerView: true,
                           currentCandidate: Candidate(id: "user123",
                                                       name: "John",
                                                       surname: "Doe",
                                                       experience: "2 years",
                                                       age: 30,
                                                       number: "123-456-7890",
                                                       skills: ["waiter"],
                                                       hasDrivingLicense: false))
        .environmentObject(JobStore())
    }
}
