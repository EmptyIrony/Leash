/// Parts of the Mac app that are built but not offered yet.
enum MacFeatures {
    /// This Mac's own folders, MCP servers and skills for agents that run elsewhere: the Local tab in Settings and the
    /// connection that announces this Mac to the bridge. Off because it cannot work in the signed, sandboxed app yet.
    /// Working in the folders of another computer, such as a Windows PC, does not depend on it.
    static let hostsLocalWorkspace = false
}
