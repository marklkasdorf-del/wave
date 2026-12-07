import Foundation

public enum FeedbackMessage {
    public static func url(app: String, version: String, macOS: String, model: String) -> URL {
        var parts = URLComponents()
        parts.scheme = "mailto"; parts.path = "mark.l.kasdorf@gmail.com"
        parts.queryItems = [URLQueryItem(name: "subject", value: "\(app) \(version) feedback"),
                            URLQueryItem(name: "body", value: "App: \(app) \(version)\nmacOS: \(macOS)\nMac model: \(model)\n\n")]
        return parts.url!
    }
}
