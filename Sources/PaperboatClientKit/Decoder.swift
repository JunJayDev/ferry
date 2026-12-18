import CoreMedia
import PaperboatKit
import VideoToolbox

/// Hardware HEVC decoder. Decoding is synchronous: `decode` returns after the
/// picture has been handed to `onPicture`.
public final class Decoder {
    private var session: VTDecompressionSession?
    private var description: CMVideoFormatDescription?
    /// True until a keyframe has been decoded; other pictures are useless
    /// before that.
    private var needsKeyframe = true

    /// Picture, its header, seconds spent decoding.
    public var onPicture: ((CVPixelBuffer, VideoFrameHeader, Double) -> Void)?
    /// The stream is unreadable until the host sends a keyframe.
    public var onFailure: (() -> Void)?

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    public init() {}

    @discardableResult
    public func configure(_ format: VideoFormat) -> Bool {
        let sets = format.parameterSets
        let buffers = sets.map { set -> UnsafeMutablePointer<UInt8> in
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(set.count, 1))
            set.copyBytes(to: pointer, count: set.count)
            return pointer
        }
        defer { buffers.forEach { $0.deallocate() } }
        var created: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
            allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
            parameterSetPointers: buffers.map { UnsafePointer($0) }, parameterSetSizes: sets.map(\.count),
            nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &created)
        guard status == noErr, let created else {
            Log.error("decoder: bad parameter sets (\(status))")
            return false
        }
        if let session, VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: created) {
            description = created
            return true
        }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil

        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var newSession: VTDecompressionSession?
        let created2 = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: created, decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
            decompressionSessionOut: &newSession)
        guard created2 == noErr, let newSession else {
            Log.error("decoder: could not create session (\(created2))")
            return false
        }
        VTSessionSetProperty(newSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = newSession
        description = created
        needsKeyframe = true
        Log.info("decoder: HEVC \(format.width)x\(format.height)")
        return true
    }

    public func decode(_ header: VideoFrameHeader, _ picture: Data) {
        guard let session, let description else { return }
        if needsKeyframe, !header.keyframe { return }

        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: picture.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: picture.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { return fail("block buffer \(status)") }
        status = picture.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: picture.count)
        }
        guard status == noErr else { return fail("copy \(status)") }

        var sample: CMSampleBuffer?
        var size = picture.count
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: description,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { return fail("sample buffer \(status)") }

        let started = uptime()
        var delivered = false
        status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            [weak self] status, _, imageBuffer, _, _ in
            guard let self, status == noErr, let imageBuffer else { return }
            delivered = true
            self.needsKeyframe = false
            self.onPicture?(imageBuffer, header, uptime() - started)
        }
        if status != noErr || !delivered { fail("decode \(status)") }
    }

    private func fail(_ what: String) {
        Log.error("decoder: \(what)")
        needsKeyframe = true
        onFailure?()
    }
}
