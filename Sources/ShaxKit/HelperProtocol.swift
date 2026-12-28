import Foundation

/// This interface is deliberately limited to a single session per connection.
@objc(ShaxNetworkHelper)
public protocol HelperProtocol {
    func check(reply: @escaping @Sendable (Int) -> Void)
    /// Replies after the session has finished restoring network settings.
    func begin(_ payload: Data, reply: @escaping @Sendable (String?) -> Void)
    /// What each device has used in this session, as `SharedTraffic`. Nothing when the session isn't shared.
    func traffic(reply: @escaping @Sendable (Data?) -> Void)
    func end()
}

@objc(ShaxNetworkClient)
public protocol HelperClient {
    func networkReady()
}

public enum HelperService {
    public static let version = 3
    /// Earlier helpers keep running until the Mac restarts, so connecting has to work with them.
    /// Raise this only when a session itself changes, never for something extra.
    public static let oldestVersion = 2
    /// The first one that counts traffic by device.
    public static let countingVersion = 3
    public static let name = Distribution.Component.guardTool.rawValue
    public static let plist = name + ".plist"

    public static func request(from data: Data, peerPID: pid_t, user: uid_t, consoleUser: uid_t, link: Link?) throws
        -> NetworkRequest
    {
        guard data.count <= 8_192, user != 0, user != uid_t.max, user == consoleUser,
              let request = try? JSONDecoder().decode(NetworkRequest.self, from: data),
              request.appPID == peerPID, request.corePID != peerPID else {
            throw Problem("Only Span in the active Mac session can start the network helper.")
        }
        try request.validate(current: link)
        return request
    }
}
