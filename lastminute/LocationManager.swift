//
//  LocationManager.swift
//  lastminute
//
//  Created by Jabran Ali on 14/12/2025.
//

import Foundation
import CoreLocation
import SwiftUI

final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {

    private let manager = CLLocationManager()

    @Published var userLocation: CLLocation?
    @Published var authorizationStatus: CLAuthorizationStatus

    static let centralLondon = CLLocation(latitude: 51.5074, longitude: -0.1278)

    // With location access off, workers are shown jobs around central London
    // and told so (see LondonLocationNotice).
    var isUsingCentralLondon: Bool {
        userLocation == nil && (authorizationStatus == .denied || authorizationStatus == .restricted)
    }

    // Where to look for jobs. Nil while the phone is still finding its location.
    var jobSearchLocation: CLLocation? {
        userLocation ?? (isUsingCentralLondon ? Self.centralLondon : nil)
    }

    override init() {
        self.authorizationStatus = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager,
                         didChangeAuthorization status: CLAuthorizationStatus) {
        authorizationStatus = status
        if status == .denied || status == .restricted {
            userLocation = nil
        }
    }

    func locationManager(_ manager: CLLocationManager,
                         didUpdateLocations locations: [CLLocation]) {
        userLocation = locations.last
    }
}

struct LondonLocationNotice: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "location.slash.fill")
                .foregroundColor(.orange)
            Text("You haven't allowed location access, so your location is set to central London and jobs are shown accordingly. Turn on location in Settings to see jobs near you.")
                .font(.footnote)
                .foregroundColor(Color(red: 0.12, green: 0.15, blue: 0.3))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12))
        .cornerRadius(12)
        .accessibilityElement(children: .combine)
    }
}
