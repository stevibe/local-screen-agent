import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ScreenSnapshot {
    let image: CGImage
}

struct DisplayGeometry {
    let displayID: CGDirectDisplayID
    let bounds: CGRect
    let pixelSize: CGSize
}

final class ScreenCaptureService {
    func captureMainDisplay() throws -> ScreenSnapshot {
        let displayID = CGMainDisplayID()
        guard let image = CGDisplayCreateImage(displayID) else {
            throw AgentError.capture("Failed to capture the main display. macOS screen recording permission may be missing.")
        }

        return ScreenSnapshot(image: image)
    }

    func mainDisplayGeometry() -> DisplayGeometry {
        let displayID = CGMainDisplayID()
        return DisplayGeometry(
            displayID: displayID,
            bounds: CGDisplayBounds(displayID),
            pixelSize: CGSize(
                width: CGFloat(CGDisplayPixelsWide(displayID)),
                height: CGFloat(CGDisplayPixelsHigh(displayID))
            )
        )
    }

    func currentCursorLocation() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    func crop(_ image: CGImage, to rect: CGRect) throws -> CGImage {
        let cropRect = CGRect(
            x: rect.origin.x,
            y: rect.origin.y,
            width: rect.width,
            height: rect.height
        )
        let boundedRect = CGRect(
            x: max(0, cropRect.origin.x),
            y: max(0, cropRect.origin.y),
            width: min(CGFloat(image.width) - max(0, cropRect.origin.x), cropRect.width),
            height: min(CGFloat(image.height) - max(0, cropRect.origin.y), cropRect.height)
        ).integral

        guard boundedRect.width > 0, boundedRect.height > 0, let cropped = image.cropping(to: boundedRect) else {
            throw AgentError.capture("Failed to crop the requested grid region.")
        }

        return cropped
    }

    func pngData(for image: CGImage) throws -> Data {
        let pngData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            pngData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw AgentError.capture("Failed to create the PNG encoder.")
        }

        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw AgentError.capture("Failed to encode the image as PNG.")
        }

        return pngData as Data
    }

    func resizedToExactSize(_ image: CGImage, size: CGSize) throws -> CGImage {
        let targetWidth = max(1, Int(size.width.rounded()))
        let targetHeight = max(1, Int(size.height.rounded()))
        guard targetWidth != image.width || targetHeight != image.height else {
            return image
        }

        return try resized(image, width: targetWidth, height: targetHeight)
    }

    private func resized(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
        guard let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw AgentError.capture("Failed to create an image context for resizing.")
        }

        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard let scaled = context.makeImage() else {
            throw AgentError.capture("Failed to generate the resized image.")
        }

        return scaled
    }
}
