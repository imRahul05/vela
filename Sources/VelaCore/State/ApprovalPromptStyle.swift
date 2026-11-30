import Foundation

/// How the notch presents an agent permission request.
/// `.compact` keeps the notch at hardware height and only widens it around the camera;
/// `.expanded` grows the notch into the larger alert card.
public enum ApprovalPromptStyle: String, Sendable, CaseIterable, Identifiable {
    case compact, expanded
    public var id: String { rawValue }

    public static let defaultsKey = "vela.approval.promptStyle"
    public static let `default`: ApprovalPromptStyle = .compact

    public static func load(from defaults: UserDefaults = .standard) -> ApprovalPromptStyle {
        defaults.string(forKey: defaultsKey).flatMap(ApprovalPromptStyle.init(rawValue:)) ?? .default
    }
}
