//
//  PaymentTests.swift
//  lastminuteTests
//
//  Verifies the commission split and business access gating that protect
//  payments. These tests do not call Stripe.
//

import Testing
import CoreLocation
import FirebaseFirestore
@testable import lastminute

struct PaymentTests {

    // MARK: - Commission split

    @Test func hundredPoundJobSplitsFifteenEightyFive() {
        let breakdown = JobPaymentBreakdown(total: 100)

        #expect(breakdown.totalPence == 10_000)
        #expect(breakdown.platformFeePence == 1_500)
        #expect(breakdown.workerAmountPence == 8_500)
        #expect(breakdown.platformFee == 15)
        #expect(breakdown.workerAmount == 85)
    }

    @Test func splitAlwaysAddsUpToTotal() {
        for pounds in stride(from: 0.30, through: 250.0, by: 0.01) {
            let breakdown = JobPaymentBreakdown(total: pounds)
            #expect(breakdown.platformFeePence + breakdown.workerAmountPence == breakdown.totalPence)
        }
    }

    @Test func penceTotalsAreRoundedNotTruncated() {
        let breakdown = JobPaymentBreakdown(total: 19.99)

        #expect(breakdown.totalPence == 1_999)
        #expect(breakdown.platformFeePence == 300)
        #expect(breakdown.workerAmountPence == 1_699)
    }

    @Test func commissionRateIsFifteenPercent() {
        #expect(JobPaymentBreakdown.commissionRate == 0.15)
    }

    @Test func jobsBelowStripeMinimumAreNotChargeable() {
        #expect(JobPaymentBreakdown(total: 0.29).isChargeable == false)
        #expect(JobPaymentBreakdown(total: 0.30).isChargeable == true)
    }

    // MARK: - Access gating

    @Test func cardBusinessWithSavedCustomerHasAccess() {
        let snapshot = BusinessBillingSnapshot([
            "paymentMethod": "card",
            "paymentSetupCompleted": true,
            "stripeCustomerId": "cus_test",
        ])

        #expect(snapshot?.hasAccess == true)
    }

    @Test func cardBusinessWithoutCompletedSetupIsLockedOut() {
        let snapshot = BusinessBillingSnapshot([
            "paymentMethod": "card",
            "paymentSetupCompleted": false,
            "stripeCustomerId": "cus_test",
        ])

        #expect(snapshot?.hasAccess == false)
    }

    @Test func cashBusinessNeedsAnActiveSubscription() {
        let active = BusinessBillingSnapshot([
            "paymentMethod": "cash",
            "paymentSetupCompleted": true,
            "stripeCustomerId": "cus_test",
            "subscriptionStatus": "active",
        ])
        #expect(active?.hasAccess == true)

        for status in ["canceled", "incomplete", "incomplete_expired", "past_due", "unpaid", "paused"] {
            let snapshot = BusinessBillingSnapshot([
                "paymentMethod": "cash",
                "paymentSetupCompleted": true,
                "stripeCustomerId": "cus_test",
                "subscriptionStatus": status,
            ])
            #expect(snapshot?.hasAccess == false)
        }
    }

    @Test func unknownPaymentMethodIsLockedOut() {
        let snapshot = BusinessBillingSnapshot([
            "paymentSetupCompleted": true,
            "stripeCustomerId": "cus_test",
        ])

        #expect(snapshot?.hasAccess == false)
    }

    @Test func legacyCashPlanMapsToCash() {
        let snapshot = BusinessBillingSnapshot(["paymentPlan": "cash"])

        #expect(snapshot?.paymentMethod == .cash)
    }

    @Test func legacyPayAsYouGoPlanMapsToCard() {
        let snapshot = BusinessBillingSnapshot(["paymentPlan": "payg"])

        #expect(snapshot?.paymentMethod == .card)
    }

    // MARK: - Subscription attention

    @Test func failedSubscriptionPromptsBillingPortal() {
        let snapshot = BusinessBillingSnapshot([
            "paymentMethod": "cash",
            "subscriptionStatus": "past_due",
        ])

        #expect(snapshot?.needsBillingPortal == true)
    }

    @Test func incompleteInitialSubscriptionRetriesPaymentSheet() {
        // An abandoned signup should resume the pending invoice in PaymentSheet
        // rather than being sent to the billing portal.
        let snapshot = BusinessBillingSnapshot([
            "paymentMethod": "cash",
            "subscriptionStatus": "incomplete",
        ])

        #expect(snapshot?.needsBillingPortal == false)
        #expect(snapshot?.hasAccess == false)
    }

    // MARK: - Held card payments

    private func cardJob(status: String, paymentStatus: String?) -> Job? {
        var data: [String: Any] = [
            "title": "Test job",
            "location": "London",
            "pay": "100",
            "date": Timestamp(date: Date()),
            "time": "09:00",
            "postedBy": "business-1",
            "status": status,
            "paymentMethod": "card",
            "jobFee": 100.0,
        ]
        if let paymentStatus { data["paymentStatus"] = paymentStatus }
        return Job(id: "job-1", data: data)
    }

    @Test func heldStatusIsRecognised() {
        #expect(JobPaymentStatus(rawValue: "held") == .held)
        #expect(cardJob(status: "accepted", paymentStatus: "held")?.paymentStatusValue == .held)
    }

    @Test func heldOrReleasedJobsNeverShowThePayButton() {
        #expect(cardJob(status: "completed", paymentStatus: "held")?.requiresCardPayment == false)
        #expect(cardJob(status: "completed", paymentStatus: "paid")?.requiresCardPayment == false)
        #expect(cardJob(status: "accepted", paymentStatus: "held")?.requiresCardPayment == false)
    }

    @Test func legacyCompletedCardJobsStillNeedPaying() {
        #expect(cardJob(status: "completed", paymentStatus: "pending")?.requiresCardPayment == true)
        #expect(cardJob(status: "completed", paymentStatus: "failed")?.requiresCardPayment == true)
        // Older completed jobs without a status default to "payment due".
        #expect(cardJob(status: "completed", paymentStatus: nil)?.requiresCardPayment == true)
    }

    // MARK: - Worker earnings

    @Test func cardEarningsCountOnlyOnceThePayoutIsSent() {
        #expect(cardJob(status: "completed", paymentStatus: "paid")?.workerEarnings == 85)
        #expect(cardJob(status: "completed", paymentStatus: "held")?.workerEarnings == 0)
        #expect(cardJob(status: "accepted", paymentStatus: "held")?.workerEarnings == 0)
    }

    @Test func cashEarningsAreTheFullFeeOnceCompleted() {
        var job = cardJob(status: "completed", paymentStatus: "cash")
        job?.paymentMethod = BusinessPaymentMethod.cash.rawValue
        #expect(job?.workerEarnings == 100)
        job?.jobFee = nil
        #expect(job?.workerEarnings == 0)
        job?.jobFee = 100
        job?.status = "accepted"
        #expect(job?.workerEarnings == 0)
    }

    // MARK: - Nearby and farther jobs

    @Test func jobsSplitAtFiveMilesClosestFirst() {
        func job(_ id: String, _ latitude: Double, _ longitude: Double) -> Job {
            Job(id: id, title: id, location: "", pay: "20", date: Date(), time: "09:00",
                postedBy: "business-1", status: "open",
                geoLocation: GeoPoint(latitude: latitude, longitude: longitude))
        }
        let london = CLLocation(latitude: 51.5074, longitude: -0.1278)
        let jobs = [
            job("manchester", 53.4844, -2.2459),
            job("four-miles", 51.5653, -0.1278),
            job("six-miles", 51.5943, -0.1278),
            job("bloomsbury", 51.5194, -0.1268),
        ]

        let split = JobStore().splitByDistance(jobs, from: london)

        #expect(split.nearby.map(\.id) == ["bloomsbury", "four-miles"])
        #expect(split.farther.map(\.id) == ["six-miles", "manchester"])

        #expect(JobStore().distanceText(for: jobs[3], from: london) == "0.8 miles away")
        #expect(JobStore().distanceText(for: jobs[0], from: london) == "163 miles away")
        #expect(JobStore().distanceText(for: job("no-location", 0, 0), from: london) == nil)
    }

    @Test func workersOnlySeeUnexpiredJobs() {
        func job(_ id: String, expiresIn seconds: TimeInterval?) -> Job {
            var job = Job(id: id, title: id, location: "", pay: "20", date: Date(), time: "09:00",
                          postedBy: "business-1", status: "open",
                          geoLocation: GeoPoint(latitude: 51.5074, longitude: -0.1278))
            job.expiryDate = seconds.map { Date().addingTimeInterval($0) }
            return job
        }
        let store = JobStore()
        store.businessadvertisedJobs = [
            job("live", expiresIn: 3600),
            job("expired", expiresIn: -3600),
            job("no-expiry", expiresIn: nil),
        ]
        let worker = Candidate(id: "worker-1", name: "Test", surname: "Worker", experience: "",
                               age: 30, number: "", skills: [], hasDrivingLicense: false)
        store.updateEligibleJobs(worker: worker, userLocation: CLLocation(latitude: 51.5074, longitude: -0.1278))

        #expect(store.unexpiredJobs.map(\.id) == ["live"])
        #expect(store.eligibleJobs.map(\.id) == ["live"])

        // Location not found yet: nothing can be called nearby.
        store.updateEligibleJobs(worker: worker, userLocation: nil)
        #expect(store.eligibleJobs.isEmpty)
    }
}
