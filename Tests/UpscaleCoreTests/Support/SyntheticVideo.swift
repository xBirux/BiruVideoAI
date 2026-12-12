import AVFoundation
import CoreVideo

/// Writes small synthetic H.264 videos for tests: a white square moving over a
/// dark grey background, optionally with sine-wave audio tracks. Extend with
/// parameters (defaults keep existing call sites valid).
enum SyntheticVideo {
    struct Failure: Error { let message: String }

    static let sampleRate = 44_100
    static let squareSide = 40
    /// Square displacement per drawing (px).
    static let step = 4

    /// - Parameters:
    ///   - audioTracks: number of mono sine tracks (440 Hz, 660 Hz, …).
    ///   - transform: the video track's `preferredTransform`.
    ///   - onTwos: each drawing is held for two frames (anime "on twos").
    ///   - pcmAudio: write the audio as 16-bit LPCM in a QuickTime file (instead
    ///     of AAC in MP4), to exercise the AAC re-encode fallback.
    ///   - pixelAspectRatio: non-square pixels (`horizontal:vertical`).
    ///   - cleanAperture: clean aperture (width, height), centred.
    ///   - frameTimes: explicit video PTS (variable frame rate); replaces the
    ///     regular `fps × seconds` timing. Audio still lasts `seconds`.
    ///   - audioLanguages: language code of each audio track (ISO 639-2/T).
    ///   - enabledAudioTrack: if set, only this audio track is enabled.
    ///   - metadata: container metadata items.
    ///   - undecodableAudioTrack: this audio track is written (passthrough, in a
    ///     QuickTime file) with an unknown codec ('zzzz') that no decoder reads.
    ///   - audioTicks: the sine is silent except for a `tickLength` burst at
    ///     every whole second (for measuring audio sync).
    ///   - frameMarker: draw the drawing index as a binary marker along the top
    ///     edge (`markerBits` black/white blocks; read back with `marker(in:)`).
    static func make(width: Int, height: Int, fps: Int, seconds: Int, audioTracks: Int = 0,
                     transform: CGAffineTransform = .identity, onTwos: Bool = false,
                     pcmAudio: Bool = false, pixelAspectRatio: (Int, Int)? = nil,
                     cleanAperture: (Int, Int)? = nil, frameTimes: [CMTime]? = nil,
                     audioLanguages: [String] = [], enabledAudioTrack: Int? = nil,
                     metadata: [AVMetadataItem] = [], undecodableAudioTrack: Int? = nil,
                     audioTicks: Bool = false, frameMarker: Bool = false) async throws -> URL {
        let quickTime = pcmAudio || undecodableAudioTrack != nil
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("synthetic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(quickTime ? "video.mov" : "video.mp4")

        let writer = try AVAssetWriter(outputURL: url, fileType: quickTime ? .mov : .mp4)
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_000_000],
        ]
        if let (h, v) = pixelAspectRatio {
            videoSettings[AVVideoPixelAspectRatioKey] = [
                AVVideoPixelAspectRatioHorizontalSpacingKey: h, AVVideoPixelAspectRatioVerticalSpacingKey: v,
            ]
        }
        if let (w, h) = cleanAperture {
            videoSettings[AVVideoCleanApertureKey] = [
                AVVideoCleanApertureWidthKey: w, AVVideoCleanApertureHeightKey: h,
                AVVideoCleanApertureHorizontalOffsetKey: 0, AVVideoCleanApertureVerticalOffsetKey: 0,
            ]
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        video.expectsMediaDataInRealTime = false
        video.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: video,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(video)

        let audioSettings: [String: Any] = pcmAudio ? [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ] : [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000,
        ]
        let audio = (0..<audioTracks).map { t in
            let input = t == undecodableAudioTrack
                ? AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: fakeFormat)
                : AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = false
            if t < audioLanguages.count { input.languageCode = audioLanguages[t] }
            if let enabledAudioTrack { input.marksOutputTrackAsEnabled = t == enabledAudioTrack }
            writer.add(input)
            return input
        }
        writer.metadata = metadata
        let audioFormat = try pcmFormat()

        guard writer.startWriting() else { throw writer.error ?? Failure(message: "startWriting") }
        writer.startSession(atSourceTime: .zero)

        // Feed every track round-robin so the writer can interleave them.
        let frameCount = frameTimes?.count ?? fps * seconds
        let audioFrames = sampleRate * seconds
        let chunk = 1024
        var nextVideo = 0
        var nextAudio = [Int](repeating: 0, count: audioTracks)
        while nextVideo < frameCount || nextAudio.contains(where: { $0 < audioFrames }) {
            var progressed = false
            if nextVideo < frameCount, video.isReadyForMoreMediaData {
                let buffer = try drawFrame(adaptor, width: width, height: height,
                                           drawing: onTwos ? nextVideo / 2 : nextVideo, marker: frameMarker)
                let pts = frameTimes?[nextVideo] ?? CMTime(value: Int64(nextVideo), timescale: Int32(fps))
                guard adaptor.append(buffer, withPresentationTime: pts) else {
                    throw writer.error ?? Failure(message: "append video")
                }
                nextVideo += 1
                if nextVideo == frameCount { video.markAsFinished() }
                progressed = true
            }
            for t in 0..<audioTracks where nextAudio[t] < audioFrames && audio[t].isReadyForMoreMediaData {
                let count = min(chunk, audioFrames - nextAudio[t])
                let sample = t == undecodableAudioTrack
                    ? try fakeBuffer(start: nextAudio[t], count: count, format: fakeFormat)
                    : try sineBuffer(frequency: 440 + 220 * Double(t), start: nextAudio[t],
                                     count: count, format: audioFormat, ticks: audioTicks)
                guard audio[t].append(sample) else { throw writer.error ?? Failure(message: "append audio") }
                nextAudio[t] += count
                if nextAudio[t] == audioFrames { audio[t].markAsFinished() }
                progressed = true
            }
            if !progressed {
                if writer.status == .failed { throw writer.error ?? Failure(message: "writer failed") }
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure(message: "finish") }
        return url
    }

    /// Bits of the frame marker (drawings 0 ..< 4096).
    static let markerBits = 12
    /// Side of one marker block, in source pixels.
    static let markerBlock = 16

    /// Reads the marker of a decoded BGRA frame of a `frameMarker` video,
    /// upscaled by `scale` (the centre pixel of each block, thresholded).
    static func marker(in bgra: CVPixelBuffer, scale: Int = 1) -> Int {
        CVPixelBufferLockBaseAddress(bgra, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(bgra, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(bgra) else { return -1 }
        let rowBytes = CVPixelBufferGetBytesPerRow(bgra)
        let y = markerBlock / 2 * scale
        let row = (base + y * rowBytes).assumingMemoryBound(to: UInt8.self)
        var value = 0
        for bit in 0..<markerBits {
            let x = (bit * markerBlock + markerBlock / 2) * scale
            if row[x * 4 + 1] > 128 { value |= 1 << bit }  // green channel
        }
        return value
    }

    /// Dark grey frame with a white square whose x position depends on
    /// `drawing`, and optionally the drawing index as a binary marker.
    private static func drawFrame(_ adaptor: AVAssetWriterInputPixelBufferAdaptor, width: Int, height: Int,
                                  drawing: Int, marker: Bool) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess,
              let buffer = pb else { throw Failure(message: "pixel buffer") }
        let side = min(squareSide, width, height)
        let travel = max(1, width - side - 16)
        let x0 = 8 + (drawing * step) % travel
        let y0 = (height - side) / 2
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw Failure(message: "base address") }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let row = (base + y * rowBytes).assumingMemoryBound(to: UInt32.self)
            let inRows = y >= y0 && y < y0 + side
            for x in 0..<width {
                // BGRA little-endian: 0xAARRGGBB
                row[x] = inRows && x >= x0 && x < x0 + side ? 0xFFFF_FFFF : 0xFF28_2828
            }
        }
        if marker {
            precondition(width >= markerBits * markerBlock && y0 >= markerBlock, "frame too small for the marker")
            for y in 0..<markerBlock {
                let row = (base + y * rowBytes).assumingMemoryBound(to: UInt32.self)
                for x in 0..<(markerBits * markerBlock) {
                    row[x] = drawing >> (x / markerBlock) & 1 == 1 ? 0xFFFF_FFFF : 0xFF00_0000
                }
            }
        }
        return buffer
    }

    /// Audio of an unknown codec ('zzzz', 4 bytes per frame): QuickTime stores
    /// it, but no decoder can read it.
    private static let fakeFormat: CMAudioFormatDescription = {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: 0x7A7A_7A7A, mFormatFlags: 0, mBytesPerPacket: 4,
            mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
                                                    magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                    formatDescriptionOut: &format)
        precondition(status == noErr, "fake audio format \(status)")
        return format!
    }()

    /// `count` frames of meaningless 'zzzz' audio starting at sample `start`.
    private static func fakeBuffer(start: Int, count: Int, format: CMAudioFormatDescription) throws -> CMSampleBuffer {
        let length = count * 4
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { throw Failure(message: "fake block \(status)") }
        status = CMBlockBufferFillDataBytes(with: 1, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        guard status == noErr else { throw Failure(message: "fake fill \(status)") }
        var sample: CMSampleBuffer?
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: CMTime(value: Int64(start), timescale: Int32(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw Failure(message: "fake sample \(status)") }
        return sample
    }

    private static func pcmFormat() throws -> CMAudioFormatDescription {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
            mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
                                                    magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                    formatDescriptionOut: &format)
        guard status == noErr, let format else { throw Failure(message: "audio format \(status)") }
        return format
    }

    /// Length of each audio tick (`audioTicks`), in samples (10 ms).
    static let tickLength = sampleRate / 100

    /// `count` mono Int16 samples of a sine wave starting at sample `start`;
    /// with `ticks`, only the first `tickLength` samples of each second sound.
    private static func sineBuffer(frequency: Double, start: Int, count: Int,
                                   format: CMAudioFormatDescription, ticks: Bool = false) throws -> CMSampleBuffer {
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count where !ticks || (start + i) % sampleRate < tickLength {
            let t = Double(start + i) / Double(sampleRate)
            samples[i] = Int16(8000 * sin(2 * .pi * frequency * t))
        }
        let length = count * 2
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { throw Failure(message: "block buffer \(status)") }
        status = samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: length)
        }
        guard status == noErr else { throw Failure(message: "block bytes \(status)") }
        var sample: CMSampleBuffer?
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: CMTime(value: Int64(start), timescale: Int32(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw Failure(message: "sample buffer \(status)") }
        return sample
    }
}
