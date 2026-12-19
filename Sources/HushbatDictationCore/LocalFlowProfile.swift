/// The app and its helper processes are compiled for the same profile.
/// Paths never come from an environment variable or an incoming file.
public enum LocalFlowProfile {
    // A public name is for display only. File formats, keys and helper names
    // must not depend on the wording of a title or a menu command.
    public static let displayName = "Hushbat"
    public static let folder = "LocalFlow"
}
