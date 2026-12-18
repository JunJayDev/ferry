import CoreVideo

/// Copies a rectangle out of a picture into a buffer of its own: on the host,
/// so that the encoder only has to work on the part around the windows; on a
/// phone, to give picture in picture the window and nothing around it.
public final class PixelCropper {
    private var pool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0

    public init() {}

    /// `rect` must have even coordinates and lie inside `source`, which must
    /// be a two-plane 4:2:0 buffer.
    public func crop(_ source: CVPixelBuffer, to rect: PixelRect) -> CVPixelBuffer? {
        let sourceWidth = CVPixelBufferGetWidth(source), sourceHeight = CVPixelBufferGetHeight(source)
        if rect.x == 0, rect.y == 0, rect.width == sourceWidth, rect.height == sourceHeight {
            return source
        }
        guard rect.x >= 0, rect.y >= 0, rect.x + rect.width <= sourceWidth, rect.y + rect.height <= sourceHeight,
              CVPixelBufferGetPlaneCount(source) == 2 else { return nil }

        if pool == nil || poolWidth != rect.width || poolHeight != rect.height {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: CVPixelBufferGetPixelFormatType(source),
                kCVPixelBufferWidthKey: rect.width,
                kCVPixelBufferHeightKey: rect.height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
            pool = created
            poolWidth = rect.width
            poolHeight = rect.height
        }
        guard let pool else { return nil }
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess, let output else { return nil }

        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(output, [])
        defer {
            CVPixelBufferUnlockBaseAddress(output, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        // Plane 0: one byte per pixel. Plane 1: two colour bytes for every
        // 2x2 pixels, so half the rows and the same number of bytes per row.
        for plane in 0..<2 {
            guard let from = CVPixelBufferGetBaseAddressOfPlane(source, plane),
                  let to = CVPixelBufferGetBaseAddressOfPlane(output, plane) else { return nil }
            let fromStride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
            let toStride = CVPixelBufferGetBytesPerRowOfPlane(output, plane)
            let firstRow = plane == 0 ? rect.y : rect.y / 2
            let rows = plane == 0 ? rect.height : rect.height / 2
            for row in 0..<rows {
                memcpy(to + row * toStride, from + (firstRow + row) * fromStride + rect.x, rect.width)
            }
        }
        CVBufferPropagateAttachments(source, output)
        return output
    }
}
