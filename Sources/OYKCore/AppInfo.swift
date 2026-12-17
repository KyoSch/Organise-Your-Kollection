import Foundation

/// Version and project links in one place.
public enum AppInfo {
    public static let name = "OYK"
    public static let version = "0.1.0"
    /// Set this to the GitHub repository once it exists. MusicBrainz asks every app
    /// to identify itself with a contact URL.
    public static let repositoryURL = "https://github.com/KyoSch/Organise-Your-Kollection"
    public static var userAgent: String { "\(name)/\(version) ( \(repositoryURL) )" }
}
