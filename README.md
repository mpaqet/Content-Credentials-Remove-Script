# Content Credentials Remover

A macOS Finder Quick Action that removes embedded C2PA Content Credentials from photos, videos, and audio files. It saves a cleaned copy beside the original without recompressing the image or re-encoding the audio or video.

**Supported formats:** JPG, JPEG, MP4, MOV, M4V, and M4A.

## Requirements

- macOS 13 or later.
- An Intel or Apple silicon Mac. The included executable contains both architectures.
- No Homebrew, Python, FFmpeg, or internet connection is required to use the tool.

Tested on Apple silicon running macOS 26. Intel Macs and earlier macOS versions have not been run-tested.

## Install

1. Download this repository using **Code → Download ZIP**, then unzip it.
2. In Finder, press **⌘⇧G** (Go to Folder), enter `~/Library/Services/`, and press Return. If the folder does not exist, open `~/Library/` and create a folder named `Services`.
3. Copy **Remove Content Credentials.workflow** into the `Services` folder. If updating an existing installation, replace the old workflow.

Keep the workflow's name exactly as supplied and copy the entire bundle. You can rename the enclosing repository folder freely.

## Use

1. Select one or more supported files in Finder.
2. Right-click and choose **Remove Content Credentials**. Depending on your setup, it may appear under **Services** or **Quick Actions**.
3. A dialog reports the result for each file.

Cleaned copies are saved in the same folder:

```text
photo.jpg → photo - no credentials.jpg
video.mp4 → video - no credentials.mp4
```

The original stays untouched. Existing output files are preserved using numbered filenames. If no embedded C2PA credentials are found, no copy is created.

## How it works

The tool removes recognized embedded C2PA manifest stores, including ingredient manifests inside them, regardless of issuer.

| Format | Removal method | Preserved content |
| --- | --- | --- |
| JPG / JPEG | Removes C2PA APP11/JUMBF segments, including continuation segments. | Compressed image data and unrelated metadata, including EXIF, XMP, and colour profiles. |
| MP4 / MOV / M4V / M4A | Zeroes C2PA UUID box payloads and converts the boxes into equal-sized `free` boxes. | Audio/video data, track offsets, file size, and unrelated metadata. |

Each cleaned copy is re-scanned before and after saving to check that no recognized C2PA containers remain.

### Scope

- Removes embedded credentials; it does not remove audiovisual watermarks, sidecar files, or remote provenance records.
- Does not remove unrelated AI labels or other metadata outside the recognized C2PA containers.
- Supports only the formats listed above. Other formats are rejected.
- Reads each file into memory, so very large files require sufficient free RAM.

## Troubleshooting

**The menu item is missing:** Check that the complete workflow is in `~/Library/Services/` with its original name. Log out and back in if Finder has not refreshed the Services menu.

**macOS blocks the downloaded tool:** The included executable has an ad-hoc signature. It is not signed with an Apple Developer ID or notarized by Apple, so macOS or workplace policy may block it. See [Apple's guidance on opening apps safely](https://support.apple.com/en-us/102445), or consult your IT team. Source code is included for review and local builds.

## Build from source

With Apple's Command Line Tools installed, run this from the repository folder:

```sh
swiftc -O RemoveCredentials.swift \
  -o "Remove Content Credentials.workflow/Contents/Resources/remove-content-credentials"
```

This replaces the bundled executable with a build for your Mac's architecture. Copy the updated workflow into `~/Library/Services/` to install it.

You can also run the helper directly:

```sh
"./Remove Content Credentials.workflow/Contents/Resources/remove-content-credentials" \
  -- "/path/to/photo.jpg"
```

## Verification

[jpeg-verification.json](jpeg-verification.json) records 14 JPEG test cases covering fragmented metadata, multiple manifest stores, progressive scans, unrelated JUMBF data, and malformed input. Eight native ImageIO comparisons produced identical decoded pixels, and every byte outside the removed credential segments was preserved. A video regression against the previous build also passed.

These JPEG tests use generated images with C2PA-shaped metadata. They are not independent validation of signed manifests or C2PA conformance certification.

## Uninstall

Move `~/Library/Services/Remove Content Credentials.workflow` to Trash.

## Reference

[C2PA Technical Specification](https://spec.c2pa.org/specifications/specifications/2.4/specs/C2PA_Specification.html)
