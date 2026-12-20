import CoreImage
import Vision

/// Google Meet–style background blur: Vision finds the person, Core Image blurs the rest.
/// Runs on the camera's video queue; segmentation uses the Neural Engine.
final class BackgroundBlur {
    private let context = CIContext()
    private let request: VNGeneratePersonSegmentationRequest = {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced   // .accurate is too slow for live video
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return request
    }()
    /// The bubble is at most ~840 px wide on Retina, so blur a smaller image: much cheaper.
    private let maxWidth: CGFloat = 960

    private var frameIndex = 0
    private var lastMask: CVPixelBuffer?

    func render(_ pixels: CVPixelBuffer, mirrored: Bool) -> CGImage? {
        // You barely move in 1/30 s: find the person every other frame and reuse the mask between.
        if frameIndex % 2 == 0 || lastMask == nil {
            try? VNImageRequestHandler(cvPixelBuffer: pixels).perform([request])
            lastMask = request.results?.first?.pixelBuffer
        }
        frameIndex &+= 1
        guard let maskPixels = lastMask else { return nil }

        let source = CIImage(cvPixelBuffer: pixels)
        let scale = min(1, maxWidth / source.extent.width)
        let frame = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let maskImage = CIImage(cvPixelBuffer: maskPixels)
        let mask = maskImage.transformed(by: CGAffineTransform(scaleX: frame.extent.width / maskImage.extent.width,
                                                               y: frame.extent.height / maskImage.extent.height))
        let blurred = frame.clampedToExtent().applyingGaussianBlur(sigma: 18).cropped(to: frame.extent)
        var output = frame.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: blurred,
            kCIInputMaskImageKey: mask,
        ])
        if mirrored { output = output.oriented(.upMirrored) }
        return context.createCGImage(output, from: output.extent)
    }
}
