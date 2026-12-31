import Foundation

/// Grouping used by the Settings Plugins page and the notch "+" drawer.
public enum PluginCategory: String, Sendable, CaseIterable, Identifiable {
    case productivity, media, system, developer, other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .productivity: return "Productivity"
        case .media: return "Media"
        case .system: return "System"
        case .developer: return "Developer"
        case .other: return "Other"
        }
    }

    public static func category(forPluginId id: String) -> PluginCategory {
        switch id {
        case BuiltInPluginTemplates.lensPluginId,
             BuiltInPluginTemplates.focusPluginId,
             BuiltInPluginTemplates.scratchpadPluginId,
             BuiltInPluginTemplates.clipboardPluginId:
            return .productivity
        case BuiltInPluginTemplates.nowPlayingPluginId,
             BuiltInPluginTemplates.meetingsPluginId,
             BuiltInPluginTemplates.diarizationPluginId,
             BuiltInPluginTemplates.dictationPluginId:
            return .media
        case BuiltInPluginTemplates.cleanerPluginId,
             BuiltInPluginTemplates.portsPluginId,
             BuiltInPluginTemplates.statsPluginId,
             BuiltInPluginTemplates.eyeCarePluginId,
             BuiltInPluginTemplates.trackpadPluginId,
             BuiltInPluginTemplates.phonePluginId:
            return .system
        case BuiltInPluginTemplates.gitPluginId,
             BuiltInPluginTemplates.handoffPluginId:
            return .developer
        default:
            return .other
        }
    }

    /// Templates grouped by category in display order; empty categories are omitted and template order is preserved.
    public static func grouped(_ templates: [VelaPluginManifest]) -> [(category: PluginCategory, templates: [VelaPluginManifest])] {
        allCases.compactMap { cat in
            let items = templates.filter { category(forPluginId: $0.id) == cat }
            return items.isEmpty ? nil : (cat, items)
        }
    }
}
