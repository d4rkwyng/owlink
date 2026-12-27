#if os(macOS)
import Testing
import Foundation
@testable import CedricCore

/// The decision on a Disk Arbitration description, pinned to dictionaries captured
/// from real DA in a macOS 15.7.7 / 26.6.2 VM (astra-369). A wrong answer here
/// makes Move to Applications trash the user's only copy on the image.
@Suite struct AppRelocationDiskImageDescriptionTests {
    /// Captured: DADiskCopyDescription for /Volumes/OwlHFS (HFS+ UDIF image).
    private var hfsImage: [String: Any] {
        [
            "DADeviceModel": "Disk Image",
            "DADevicePath": "IOService:/IOResources/IOHDIXController/IOHDIXHDDriveOutKernel@5/IODiskImageBlockStorageDeviceOutKernel",
            "DADeviceProtocol": "Virtual Interface",
            "DADeviceRevision": "671.140.2",
            "DADeviceUnit": 5,
            "DADeviceVendor": "Apple",
            "DAMediaBSDMajor": 1,
            "DAMediaBSDMinor": 20,
            "DAMediaBSDName": "disk5s1",
            "DAMediaBSDUnit": 5,
            "DAMediaBlockSize": 512,
            "DAMediaContent": "48465300-0000-11AA-AA11-00306543ECAC",
            "DAMediaEjectable": true,
            "DAMediaEncrypted": false,
            "DAMediaEncryptionDetail": 0,
            "DAMediaIcon": ["CFBundleIdentifier": "com.apple.iokit.IOStorageFamily",
                            "IOBundleResourceFile": "Removable.icns"],
            "DAMediaKind": "IOMedia",
            "DAMediaLeaf": true,
            "DAMediaName": "disk image",
            "DAMediaPath": "IOService:/IOResources/IOHDIXController/IOHDIXHDDriveOutKernel@5/IODiskImageBlockStorageDeviceOutKernel/IOBlockStorageDriver/Apple read/write Media/IOGUIDPartitionScheme/disk image@1",
            "DAMediaRemovable": true,
            "DAMediaSize": 209674240,
            "DAMediaWhole": false,
            "DAMediaWritable": true,
            "DAVolumeKind": "hfs",
            "DAVolumeMountable": true,
            "DAVolumeName": "OwlHFS",
            "DAVolumeNetwork": false,
            "DAVolumePath": "file:///Volumes/OwlHFS/",
            "DAVolumeType": "Mac OS Extended",
        ]
    }

    @Test func capturedWritableHFSImageIsADiskImage() {
        #expect(AppLocation.isDiskImage(description: hfsImage))
    }

    @Test func capturedAPFSImageIsADiskImage() {
        var d = hfsImage
        d["DAVolumeKind"] = "apfs"
        d["DAVolumeName"] = "OwlAPFS"
        d["DAMediaBlockSize"] = 4096
        d["DAMediaContent"] = "41504653-0000-11AA-AA11-00306543ECAC"
        #expect(AppLocation.isDiskImage(description: d))
    }

    @Test func readOnlyImageIsADiskImage() {
        var d = hfsImage
        d["DAMediaWritable"] = false
        #expect(AppLocation.isDiskImage(description: d))
    }

    /// Guard: a real external USB drive must not be classified as a disk image.
    @Test func externalUSBDiskIsNotADiskImage() {
        let usb: [String: Any] = [
            "DADeviceModel": "Portable SSD T7",
            "DADeviceProtocol": "USB",
            "DADeviceVendor": "Samsung",
            "DAMediaWritable": true,
            "DAMediaRemovable": false,
            "DAMediaEjectable": true,
            "DAVolumeKind": "apfs",
            "DAVolumeName": "Backup",
            "DAVolumePath": "file:///Volumes/Backup/",
        ]
        #expect(!AppLocation.isDiskImage(description: usb))
    }

    @Test func emptyDescriptionIsNotADiskImage() {
        #expect(!AppLocation.isDiskImage(description: [:]))
    }

    /// The old protocol-only shape is not what real DA returns and is not required.
    @Test func protocolAloneIsNotEnough() {
        #expect(!AppLocation.isDiskImage(description: ["DADeviceProtocol": "Disk Image"]))
    }
}
#endif
