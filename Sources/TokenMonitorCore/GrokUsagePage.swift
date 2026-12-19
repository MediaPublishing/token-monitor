import Foundation

public enum GrokUsagePage: Sendable {
    case dashboard, timeline, other

    public init(_ url: URL?) {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { self = .other; return }
        if url.host == ServiceKind.grok.usageURL.host,
           url.path == "/dashboard" || url.path.hasPrefix("/dashboard/") {
            self = .dashboard
        } else if url.host == "x.com", url.path == "/home", url.query == nil, url.fragment == nil {
            self = .timeline
        } else {
            self = .other
        }
    }
}
