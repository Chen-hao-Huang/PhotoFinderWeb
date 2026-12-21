import SwiftUI
import AVFoundation
import Photos
import Vision
import CoreImage

private struct IndexedPhoto {
    let id: String
    let date: Date?
    let print: VNFeaturePrintObservation
}

struct PrintOverlay {
    let id: String
    let date: Date?
    // Vision coordinates have their origin at the lower left.
    let bounds: CGRect
    let frameSize: CGSize
    var thumbnail: UIImage?
}

final class PhotoMatcher: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, PHPhotoLibraryChangeObserver {
    @Published private(set) var status = "Requesting camera and photo access…"
    @Published private(set) var overlay: PrintOverlay?
    @Published private(set) var scanning = false
    @Published private(set) var needsSettings = false
    let session = AVCaptureSession()
    private let cameraQueue = DispatchQueue(label: "PhotoFinder.camera")
    private let processing = DispatchQueue(label: "PhotoFinder.processing", qos: .userInitiated)
    private let context = CIContext()
    private let thumbnails = NSCache<NSString, UIImage>()
    private var entries: [IndexedPhoto] = []
    private var lastDetection = Date.distantPast
    private var lastSearch = Date.distantPast
    private var previous: PrintOverlay?
    private var processingEnabled = false
    private var configured = false
    private var started = false
    private var observing = false

    private func publish(_ message: String) {
        DispatchQueue.main.async { self.status = message }
    }

    func start() {
        guard !started else { return }
        started = true
        needsSettings = false
        status = "Requesting camera and photo access…"
        AVCaptureDevice.requestAccess(for: .video) { allowed in
            guard allowed else {
                DispatchQueue.main.async {
                    self.status = "Allow camera access in Settings."
                    self.needsSettings = true
                }
                return
            }
            DispatchQueue.main.async {
                guard self.started else { return }
                self.cameraQueue.async { self.startCamera() }
            }
        }
    }

    private func startCamera() {
        if !configured {
            session.beginConfiguration()
            session.sessionPreset = .hd1280x720
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                session.commitConfiguration()
                publish("Unable to open the rear camera.")
                return
            }
            session.addInput(input)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: processing)
            guard session.canAddOutput(output) else {
                session.removeInput(input)
                session.commitConfiguration()
                publish("Unable to configure camera output.")
                return
            }
            session.addOutput(output)
            if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            session.commitConfiguration()
            configured = true
        }
        if !session.isRunning { session.startRunning() }
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { access in
            guard access == .authorized else {
                DispatchQueue.main.async {
                    self.status = "Choose Full Access in Settings to search all photos."
                    self.needsSettings = true
                }
                return
            }
            self.processing.async {
                if !self.observing {
                    PHPhotoLibrary.shared().register(self)
                    self.observing = true
                }
                self.indexLibrary()
            }
        }
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        processing.async { self.indexLibrary() }
    }

    private func feature(_ image: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision1
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return request.results?.first as? VNFeaturePrintObservation
        } catch { return nil }
    }

    private func normalized(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up { return image.cgImage }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }.cgImage
    }

    private var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PhotoFinderFeatures-v1.plist")
    }

    private func indexLibrary() {
        processingEnabled = false
        publish("Preparing your photo library…")
        DispatchQueue.main.async { self.scanning = false; self.overlay = nil }
        let cached: [String: Data]
        if let data = try? Data(contentsOf: cacheURL),
           let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Data] {
            cached = dict
        } else { cached = [:] }
        var updated: [String: Data] = [:]
        var assets: [PHAsset] = []
        var seen = Set<String>()
        func append(_ result: PHFetchResult<PHAsset>) {
            result.enumerateObjects { asset, _, _ in
                if asset.mediaType == .image && seen.insert(asset.localIdentifier).inserted {
                    assets.append(asset)
                }
            }
        }
        append(PHAsset.fetchAssets(with: .image, options: nil))
        // Shared albums can contain assets outside the main library fetch.
        let shared = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumCloudShared, options: nil)
        shared.enumerateObjects { collection, _, _ in
            append(PHAsset.fetchAssets(in: collection, options: nil))
        }
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        var indexed: [IndexedPhoto] = []
        for (index, asset) in assets.enumerated() {
            autoreleasepool {
                let key = asset.localIdentifier + "|" + String(asset.modificationDate?.timeIntervalSince1970 ?? 0)
                var observation: VNFeaturePrintObservation?
                if let data = cached[key] {
                    observation = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data)
                    if observation != nil { updated[key] = data }
                }
                if observation == nil {
                    var thumbnail: UIImage?
                    PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 512, height: 512),
                        contentMode: .aspectFit, options: options) { image, _ in thumbnail = image }
                    if let image = thumbnail, let cg = normalized(image) { observation = feature(cg) }
                    if let observation,
                       let data = try? NSKeyedArchiver.archivedData(withRootObject: observation, requiringSecureCoding: true) {
                        updated[key] = data
                    }
                }
                if let observation {
                    indexed.append(IndexedPhoto(id: asset.localIdentifier, date: asset.creationDate, print: observation))
                }
            }
            if index % 25 == 0 { publish("Preparing photos: \(index + 1) of \(assets.count)") }
        }
        if let data = try? PropertyListSerialization.data(fromPropertyList: updated, format: .binary, options: 0) {
            try? data.write(to: cacheURL, options: .atomic)
        }
        entries = indexed
        processingEnabled = true
        previous = nil
        lastSearch = .distantPast
        DispatchQueue.main.async {
            guard self.started else { return }
            self.needsSettings = false
            self.scanning = !indexed.isEmpty
            self.status = indexed.isEmpty ? "No photos could be indexed." : "Scanning automatically"
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let now = Date()
        guard processingEnabled, !entries.isEmpty, now.timeIntervalSince(lastDetection) > 0.5,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastDetection = now
        autoreleasepool {
            let request = VNDetectRectanglesRequest()
            request.maximumObservations = 3
            request.minimumConfidence = 0.65
            request.minimumSize = 0.22
            do {
                try VNImageRequestHandler(cvPixelBuffer: buffer, options: [:]).perform([request])
            } catch { return }
            let rectangles = request.results as? [VNRectangleObservation] ?? []
            guard !rectangles.isEmpty else {
                previous = nil
                DispatchQueue.main.async { self.overlay = nil }
                return
            }
            let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
            if now.timeIntervalSince(lastSearch) < 1.5, let old = previous,
               let rect = rectangles.min(by: { centerDistance($0.boundingBox, old.bounds) < centerDistance($1.boundingBox, old.bounds) }),
               centerDistance(rect.boundingBox, old.bounds) < 0.18 {
                let moved = PrintOverlay(id: old.id, date: old.date, bounds: rect.boundingBox, frameSize: size)
                previous = moved
                DispatchQueue.main.async { self.show(moved) }
                return
            }
            lastSearch = now
            let input = CIImage(cvPixelBuffer: buffer)
            var bestDistance = Float.greatestFiniteMagnitude
            var best: PrintOverlay?
            for rectangle in rectangles {
                let bounds = input.extent
                func point(_ p: CGPoint) -> CIVector {
                    CIVector(x: bounds.minX + p.x * bounds.width, y: bounds.minY + p.y * bounds.height)
                }
                let corrected = input.applyingFilter("CIPerspectiveCorrection", parameters: [
                    "inputTopLeft": point(rectangle.topLeft), "inputTopRight": point(rectangle.topRight),
                    "inputBottomLeft": point(rectangle.bottomLeft), "inputBottomRight": point(rectangle.bottomRight)
                ])
                guard !corrected.extent.isInfinite, !corrected.extent.isEmpty,
                      let cg = context.createCGImage(corrected, from: corrected.extent),
                      let query = feature(cg) else { continue }
                for entry in entries {
                    var distance: Float = 0
                    guard (try? query.computeDistance(&distance, to: entry.print)) != nil,
                          distance < bestDistance else { continue }
                    bestDistance = distance
                    best = PrintOverlay(id: entry.id, date: entry.date, bounds: rectangle.boundingBox, frameSize: size)
                }
            }
            // Revision 1 distances are approximate. Suppress weak matches.
            if bestDistance > 12 { best = nil }
            previous = best
            DispatchQueue.main.async {
                if let best { self.show(best) } else { self.overlay = nil }
            }
        }
    }

    private func centerDistance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        hypot(a.midX - b.midX, a.midY - b.midY)
    }

    private func show(_ value: PrintOverlay) {
        guard scanning else { return }
        var next = value
        next.thumbnail = thumbnails.object(forKey: value.id as NSString)
        overlay = next
        guard next.thumbnail == nil else { return }
        let id = value.id
        let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
        guard let asset else { return }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 200, height: 200),
            contentMode: .aspectFit, options: options) { image, _ in
            guard let image else { return }
            DispatchQueue.main.async {
                self.thumbnails.setObject(image, forKey: id as NSString)
                if self.overlay?.id == id { self.overlay?.thumbnail = image }
            }
        }
    }

    func stop() {
        started = false
        scanning = false
        overlay = nil
        processing.async { self.processingEnabled = false }
        cameraQueue.async { if self.session.isRunning { self.session.stopRunning() } }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewHost {
        let view = PreviewHost()
        view.preview.session = session
        view.preview.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ uiView: PreviewHost, context: Context) { uiView.updateRotation() }
    final class PreviewHost: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        override func layoutSubviews() {
            super.layoutSubviews()
            updateRotation()
        }
        func updateRotation() {
            if let connection = preview.connection, connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        }
    }
}

struct FinderView: View {
    @StateObject private var matcher = PhotoMatcher()
    @Environment(\.scenePhase) private var phase
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                CameraPreview(session: matcher.session)
                if let overlay = matcher.overlay {
                    overlayView(overlay, in: geometry.size)
                }
                if !matcher.scanning {
                    VStack(spacing: 12) {
                        Text(matcher.status).multilineTextAlignment(.center)
                        if matcher.needsSettings {
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }.buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(18).background(.black.opacity(0.75)).foregroundStyle(.white)
                    .cornerRadius(14).padding(24)
                }
            }.clipped()
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onAppear { matcher.start() }
        .onDisappear { matcher.stop() }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .background { matcher.stop() }
            if newPhase == .active { matcher.start() }
        }
    }

    @ViewBuilder private func overlayView(_ value: PrintOverlay, in size: CGSize) -> some View {
        let scale = max(size.width / value.frameSize.width, size.height / value.frameSize.height)
        let w = value.frameSize.width * scale, h = value.frameSize.height * scale
        let rect = CGRect(x: (size.width - w) / 2 + value.bounds.minX * w,
                          y: (size.height - h) / 2 + (1 - value.bounds.maxY) * h,
                          width: value.bounds.width * w, height: value.bounds.height * h)
        ZStack(alignment: .topLeading) {
            Text(value.date?.formatted(date: .abbreviated, time: .omitted) ?? "Date unavailable")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 7).padding(.vertical, 5)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(.white)
            if let image = value.thumbnail {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(width: min(70, rect.width * 0.25), height: min(54, rect.height * 0.25))
                    .background(.black.opacity(0.65))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white, lineWidth: 1))
                    .position(x: max(0, rect.width - min(70, rect.width * 0.25) / 2 - 5),
                              y: max(0, rect.height - min(54, rect.height * 0.25) / 2 - 5))
            }
        }
        .frame(width: max(1, rect.width), height: max(1, rect.height), alignment: .topLeading)
        .position(x: rect.midX, y: rect.midY)
        .allowsHitTesting(false)
    }
}
