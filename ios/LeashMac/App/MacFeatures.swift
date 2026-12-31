/// Switches for whole parts of the Mac app.
enum MacFeatures {
    /// This Mac's own folders, MCP servers and skills for agents that run elsewhere: the Local tab in Settings and the
    /// connection that announces this Mac to the bridge. Offering it opens nothing: the user has to switch Local Workspace on
    /// there (`MacLocalWorkspaceConfig.enabled` starts off) and choose a folder (`MacWorkspaceRoots`).
    /// Working in the folders of another computer, such as a Windows PC, does not depend on it.
    static let hostsLocalWorkspace = true
}
