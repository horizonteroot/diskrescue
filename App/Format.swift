import DiskCore
import SwiftUI

/// Localized string with `String(format:)` arguments.
func L(_ key: String, _ arguments: CVarArg...) -> String {
    let format = NSLocalizedString(key, comment: "")
    return arguments.isEmpty ? format : String(format: format, locale: .current, arguments: arguments)
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
}

func formatCount(_ count: Int) -> String {
    count.formatted(.number)
}

extension SafetyLevel {
    var color: Color {
        switch self {
        case .safe: return Color(red: 0.24, green: 0.68, blue: 0.42)
        case .review: return Color(red: 0.93, green: 0.62, blue: 0.20)
        case .protected: return Color(red: 0.52, green: 0.55, blue: 0.60)
        }
    }

    var title: String {
        switch self {
        case .safe: return L("Safe to remove")
        case .review: return L("Review first")
        case .protected: return L("Protected")
        }
    }

    var symbol: String {
        switch self {
        case .safe: return "checkmark.circle.fill"
        case .review: return "exclamationmark.circle.fill"
        case .protected: return "lock.fill"
        }
    }
}

/// The groups the map tells apart by colour.
enum MapCategory: CaseIterable {
    case safe
    case userFiles
    case appData
    case applications
    case protected

    var color: Color {
        switch self {
        case .safe: return Color(red: 0.24, green: 0.68, blue: 0.42)
        case .userFiles: return Color(red: 0.27, green: 0.55, blue: 0.90)
        case .appData: return Color(red: 0.93, green: 0.62, blue: 0.20)
        case .applications: return Color(red: 0.64, green: 0.46, blue: 0.86)
        case .protected: return Color(red: 0.52, green: 0.55, blue: 0.60)
        }
    }

    var title: String {
        switch self {
        case .safe: return L("Safe to remove")
        case .userFiles: return L("Your files")
        case .appData: return L("App data")
        case .applications: return L("Applications")
        case .protected: return L("Protected")
        }
    }
}

extension SafetyVerdict {
    var mapCategory: MapCategory {
        switch level {
        case .safe: return .safe
        case .protected: return .protected
        case .review:
            switch reason {
            case .application: return .applications
            case .userData, .installer, .dependencies: return .userFiles
            default: return .appData
            }
        }
    }
}

extension SafetyReason {
    /// What the item is and what removing it means, in one or two sentences.
    var explanation: String {
        switch self {
        case .cache:
            return L("Cache. Apps rebuild or download it again when they need it; the next launch may be slower.")
        case .logs:
            return L("Log files. Only useful for diagnosing past problems.")
        case .trash:
            return L("Already in the Trash. The space is freed when the Trash is emptied.")
        case .buildArtifacts:
            return L("Build output and developer support files. They are recreated the next time the project is built.")
        case .dependencies:
            return L("Project dependencies. They can be reinstalled with the project's package manager, which takes time and a network connection.")
        case .installer:
            return L("Installer or disk image. Usually not needed once the app is installed.")
        case .application:
            return L("An application. Removing it uninstalls the app; its settings and data stay in the Library.")
        case .appData:
            return L("Data kept by an app: settings, downloads or libraries. Check which app owns it and whether it can be downloaded again before removing it.")
        case .userData:
            return L("Your own files. Removing them is only undone by restoring from the Trash or a backup.")
        case .other:
            return L("Shared or third-party files. Check what uses them before removing them.")
        case .system:
            return L("Part of macOS. It cannot be removed here.")
        case .essentialFolder:
            return L("A folder that macOS and apps expect to exist. Open it and remove items inside instead.")
        }
    }
}

extension TrashOutcome.RefusalReason {
    var explanation: String {
        switch self {
        case .protected: return L("Protected by DiskRescue")
        case .containsEssentialFolder: return L("Contains a folder the system needs")
        case .symbolicLink: return L("It is now a symbolic link")
        case .missing: return L("No longer exists")
        case .outsideScan: return L("Outside the scanned folder")
        }
    }
}
