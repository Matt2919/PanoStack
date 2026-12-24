# PanoStack

An iPhone app that gets a panorama onto Instagram without anyone having to turn their phone. It makes three kinds of post:

- **Stack**: cuts the panorama into strips and stacks them top to bottom in one tall image.
- **Carousel**: cuts it into slides that line up, so the picture continues as people swipe.
- **Video**: a short clip that slides across the panorama.

Everything runs on the phone. The app has no network code, and it can only add to your photo library, plus read the photo you pick.

## Use

1. Tap **Choose Panorama** and pick a wide photo.
2. Pick **Stack**, **Carousel** or **Video**. **Crop** trims the photo for all three.
3. Tap **Save** to add the result to Photos, or **Share** to send it to another app.

### Stack

- **4:5** (1080 × 1350) and **3:4** (1080 × 1440) suit feed posts, **9:16** (1080 × 1920) suits Stories and Reel covers. **Free** lets the height follow the strips, up to 4320 px, but Instagram crops anything taller than its feed ratio.
- **Automatic** picks the strip count that shows the panorama largest. Use the stepper to choose your own.
- **Overlap** (up to 50 %) repeats the end of each strip at the start of the next.
- **Continuity** has more ways to show the strips are one picture: repeat marks, fading, torn or puzzle edges, arrows or lines, strip numbers, position bars, an overview map, stagger and a frame.
- **Style** sets the gap, margin, corners and background.

### Carousel

- Slides are 4:5, 3:4 or 1:1, from 2 to 20 of them. **Automatic** picks the count that trims the least.
- **Fill slides** covers every slide edge to edge. **Whole photo** trims nothing and shows a background instead.
- In Instagram, select the saved slides in order, starting with slide 1.

### Video

- 9:16, 3:4 or 4:5, 3 to 30 seconds, 30 frames a second, H.264.
- Moves left to right, right to left, or there and back (which loops cleanly).

## Build and install

You need Xcode 16 or later and an iPhone on iOS 18 or later. Put your team ID in a file called `Local.xcconfig` next to the project (git ignores it):

```
DEVELOPMENT_TEAM = ABCDE12345
```

Change the bundle identifier under **Signing & Capabilities** to one of your own, choose your iPhone and run.

From the command line, `xcrun devicectl list devices` shows your iPhone's identifier:

```bash
xcodebuild -scheme PanoStack -configuration Release -destination 'id=<device id>' -derivedDataPath build/dd -allowProvisioningUpdates build
```

```bash
xcrun devicectl device install app --device <device id> build/dd/Build/Products/Release-iphoneos/PanoStack.app
```

## Test the renderers

`tools/` sits outside the app folder, so nothing in it builds into the app. The harness runs on a Mac and draws its own test panoramas:

```bash
mkdir -p build/harness && swiftc -O -target arm64-apple-macos15 -o build/harness/run tools/harness/*.swift PanoStack/{StackRenderer,FrameShape,CarouselRenderer,PanVideo}.swift && build/harness/run build/harness
```

It checks:

- **Stack**: sizes, strip order, overlap, crop, every cue on every format, a layout too tight for its cues, a Display P3 HEIC and an EXIF-rotated JPEG.
- **Carousel**: the slides side by side match the panorama drawn in one piece, nothing is stretched, and Automatic trims the least.
- **Video**: size, length, frame rate, the camera move, and frames read back from the file match the panorama. Cancelling leaves no file behind.

Add `stack`, `carousel` or `video` to the end to run one group.

`tools/reference` renders reference images. `tools/cmp.swift` compares two images row by row.

## Notes

- The Xcode project uses a synchronized folder, so any new file in `PanoStack/` builds without editing the project.
- `StackRenderer.swift`, `CarouselRenderer.swift` and `PanVideo.swift` hold the layout and rendering code. None of them import UIKit, so they also compile on macOS for the tests.
- A carousel slide is a window onto one long row, so neighbouring slides continue exactly at the seam.
- Video frames are drawn in the colour space Core Video reads the file's Rec. 709 tags as. `CGColorSpace.itur_709` has a different curve and visibly shifts brightness.
- Panoramas are decoded at no more than 10,800 px on the long side, so 16k-wide iPhone panoramas never decode at full size.
- Overlap (Strips section, 0–50 %) repeats the end of each strip at the start of the next. Strips stay equal width, and N strips with overlap f cover the panorama exactly: W = N·S − (N−1)·f·S. The panorama preview shades the shared bands.
- Crop (Panorama section) trims the photo before it is cut. It is stored as edge insets (fractions) and reset for each new photo. `StackRenderer.cropRect` is the one place that turns it into pixels.
- Continuity cues (all off by default): repeat marks (shade or dashed lines on the shared part), edges (fade, torn or puzzle; matching pairs), connector (bent wrap arrows or a line through the gap), strip numbers, position bars, an overview map, stagger and a frame card. `CueSpace` is the one source of the room they take. Each value is 0 while its cue is off, so output with every cue off is byte-identical to before. If a manual strip count doesn't fit with the gap, margin and cues, the most strips that fit are used and the Strips footer says so.
- Strip edges snap to even pixels. JPEG stores colour per 2 × 2 block, so an edge on an odd row smears colour across it.

## License

[MIT](LICENSE)
