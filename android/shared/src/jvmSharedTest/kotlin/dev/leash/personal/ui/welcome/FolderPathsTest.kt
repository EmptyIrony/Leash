package dev.leash.personal.ui.welcome

import kotlin.test.Test
import kotlin.test.assertEquals

class FolderPathsTest {
    @Test fun crumbsCollapseTheHome() {
        assertEquals(
            listOf(PathCrumb("~", "/Users/j"), PathCrumb("workspace", "/Users/j/workspace"), PathCrumb("Leash", "/Users/j/workspace/Leash")),
            FolderPaths.crumbs("/Users/j/workspace/Leash", "/Users/j"),
        )
        assertEquals(listOf(PathCrumb("/", "/"), PathCrumb("opt", "/opt")), FolderPaths.crumbs("/opt", "/Users/j"))
        assertEquals(listOf(PathCrumb("C:", "C:\\"), PathCrumb("src", "C:\\src")), FolderPaths.crumbs("C:\\src", "C:\\Users\\j"))
    }

    @Test fun joinExpandAndName() {
        assertEquals("/a/b", FolderPaths.join("/a", "b"))
        assertEquals("/b", FolderPaths.join("/", "b"))
        assertEquals("C:\\src\\b", FolderPaths.join("C:\\src", "b"))
        assertEquals("/Users/j/x/y", FolderPaths.expandHome("~/x/y", "/Users/j"))
        assertEquals("C:\\Users\\j\\x\\y", FolderPaths.expandHome("~/x/y", "C:\\Users\\j"))
        assertEquals("/Users/j", FolderPaths.expandHome(" ~ ", "/Users/j"))
        assertEquals("/abs", FolderPaths.expandHome("/abs", "/Users/j"))
        assertEquals("Leash", FolderPaths.folderName("/Users/j/workspace/Leash/"))
        assertEquals("app", FolderPaths.folderName("C:\\src\\app"))
        assertEquals(listOf("Leash"), FolderPaths.filter(listOf("Leash", "notes"), " lea"))
    }
}
