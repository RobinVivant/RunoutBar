#if canImport(ActivityKit)
import ActivityKit
import Foundation
import RunoutDomain

public struct RunoutActivityAttributes: ActivityAttributes, Sendable {
    public typealias ContentState = LiveActivityContent

    public var hostName: String

    public init(hostName: String) {
        self.hostName = hostName
    }
}
#endif
