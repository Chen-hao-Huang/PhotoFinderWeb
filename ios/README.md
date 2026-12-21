# Photo Finder for iPhone

This native iPhone prototype requests full Photos access and searches automatically while the rear camera is running. It detects rectangular prints and places the likely match's date at the upper left and its thumbnail at the lower right of the detected bounds in the camera preview.

## Install

1. Open `PhotoFinder.xcodeproj` on a Mac with Xcode 15 or later.
2. Select the PhotoFinder target. Under Signing & Capabilities, select your Apple development team and set a unique bundle identifier if needed.
3. Connect an iPhone running iOS 17 or later, select it as the run destination, and press Run.
4. Allow camera access and choose **Full Access** for Photos. If access was limited or denied, use the app's Open Settings button to change it.

## Use

Open the app and wait for photo preparation. Point the rear camera at a printed photo in good light. Scanning starts automatically. The date and thumbnail appear over the detected print when a sufficiently close match is found. Move the print fully into view if detection struggles.

## Notes

- PhotoKit searches accessible image assets across the main library and shared albums. Some shared items may have no capture date.
- The app caches Vision features in its local cache and updates them when the library changes. The first preparation can be slow and may download iCloud originals or thumbnails through Photos.
- Matching is approximate. Glare, cropping, weak edges and similar shots can produce misses or incorrect matches. Overlay placement uses the detected rectangular bounding box.
- The date comes from the Photos asset creation date and may be missing or edited.
- This source project has not been compiled or tested on an iPhone. Xcode and a physical device are needed to verify it.
