import Foundation
import Network
import Observation

/// Whether the phone has a connection, so a photo or map that couldn't load offline can try
/// again once it's back. Only watches the network's state on the device: it sends nothing.
@Observable
final class Connectivity: @unchecked Sendable {
    static let shared = Connectivity()

    /// False while there is no connection. Turns true a moment after one returns.
    private(set) var isOnline = true

    @ObservationIgnored private var pathSatisfied = true
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        // Updates arrive on the main queue, where the views read `isOnline`.
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.pathSatisfied = path.status == .satisfied
            guard self.pathSatisfied else {
                if self.isOnline { self.isOnline = false }
                return
            }
            // A request sent the instant a connection appears can still fail: give it a second.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.pathSatisfied, !self.isOnline else { return }
                self.isOnline = true
            }
        }
        monitor.start(queue: .main)
    }
}
