import Darwin

/// Files that iCloud Drive or another cloud folder shows but has not downloaded. Reading one waits for the download, without
/// an end when the Mac is offline, and a search through such a folder would fetch all of it.
enum MacCloudFiles {
    static func isNotHere(_ info: stat) -> Bool { info.st_flags & UInt32(SF_DATALESS) != 0 }

    /// For the current thread: opening such a file or folder fails instead of waiting for it.
    static func neverDownload() {
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }
}
