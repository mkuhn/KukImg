import Network

/// macOS's Low Data Mode, which the user sets per network in System Settings.
/// While it is on, nothing is downloaded that the user didn't ask to see.
nonisolated final class LowDataMode: Sendable {
    static let shared = LowDataMode()

    private let monitor = NWPathMonitor()

    private init() { monitor.start(queue: .global(qos: .utility)) }

    var isOn: Bool { monitor.currentPath.isConstrained }
}
