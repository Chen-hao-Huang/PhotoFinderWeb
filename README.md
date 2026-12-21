# Photo Finder Web

This single-page prototype compares printed photographs in a live camera view with photos you select from your library. When it detects a likely match, it places the capture date at the upper left of the print and a small library thumbnail at the lower right in the camera view.

## Open on an iPhone

Serve `index.html` from an HTTPS website and open its address in Safari. Camera access requires a secure context. Opening a downloaded HTML file on an iPhone may not provide camera access.

For a desktop test, serve this folder from localhost. With Python installed, run `python -m http.server 8000` in this folder and open `http://localhost:8000` on that same computer.

## Use

1. Choose photos from your library. Add more in batches as needed.
2. Start the camera and grant permission.
3. Start live scan and hold the full printed photo in view in good light.
4. Check the overlay and the possible matches below the camera. If automatic detection struggles, tap **Mark corners** and select the four corners clockwise from the top left. The frozen crop can then be compared.

## Limitations

- Browsers can access only the photos selected in the file picker. They cannot automatically search the entire iPhone Photos library.
- Dates are read from EXIF metadata in JPEG and supported HEIF containers. If the picker removes metadata, the format is unsupported, or the date is absent, the app displays “Date unavailable.”
- Detection and matching are approximate. Glare, low contrast, borders, perspective, similar images and other rectangles can cause missed or incorrect matches. Confirm the thumbnail visually.
- The overlays appear in the camera preview. They do not change the physical print or the original photo.
- Selected photos and camera frames are processed in the browser. The app does not upload them or retain the library after the page closes.
- HEIF image decoding depends on browser support. Large selections can take time and memory to prepare.

The prototype’s JavaScript syntax, a synthetic rectangle, perspective mapping and JPEG date extraction were checked locally. It has not been tested on a physical iPhone.
