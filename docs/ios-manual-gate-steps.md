# iOS manual gate steps

Steps the automated iOS gate (`Scripts/ios-gate.sh`) does not drive. Run them on a simulator with a Debug build.

## Keep Mine with the other version's copy failed (astra-611)

Pinned by unit tests `IOSDraftsTests.testChooserMessageNeverClaimsOtherVersionKeptWhenDiskCopyFailed`
and `testChooserMessageSaysOtherVersionKeptWhenDiskCopyWorked`; this step checks the real alert.

1. Launch the Debug app with `-OwlinkForceKeepDiskFailure YES` (the seam in `DocumentCopies.keepDisk`, `#if DEBUG` only:
   it reports the copy as failed without copying). Open a text file in the app's Documents.
2. Type something, so the file has unsaved changes.
3. Change the same file from outside the app (on the simulator, edit it in Files or write it from the Mac).
4. Come back to the app. The "was changed somewhere else" alert must say Owlink couldn't keep a copy of the other
   version (Keep Mine would replace it with no copy anywhere). It must NOT say "Both are kept in Restore Previous Version".
5. Relaunch without the argument and repeat 2-4: the alert says both are kept in Restore Previous Version.
