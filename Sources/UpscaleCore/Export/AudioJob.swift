import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// One audio track: its own reader (so tracks never block each other on the
/// read side, already reading) and writer input. Passthrough when the container
/// accepts the format, otherwise AAC 256 kbps. The track's language and enabled
/// state are carried to the output.
struct AudioJob {
    let reader: AVAssetReader
    let output: AVAssetReaderTrackOutput
    let input: AVAssetWriterInput
    /// The source track is enabled (plays by default).
    let isEnabled: Bool
    /// Subtracted from every sample's timestamps (the range start; zero for
    /// the whole input).
    let offset: CMTime

    /// `nil` when the track can be neither copied nor decoded for the AAC
    /// fallback: it is left out (the caller warns) instead of failing the export.
    /// `timeRange`: read only that range (its samples are rebased to 0 by `offset`).
    static func make(track: AVAssetTrack, asset: AVAsset, writer: AVAssetWriter,
                     passthrough: Bool = true, timeRange: CMTimeRange? = nil) async throws -> AudioJob? {
        let (formats, language, languageTag, isEnabled) = try await track.load(
            .formatDescriptions, .languageCode, .extendedLanguageTag, .isEnabled)
        let hint = formats.first

        /// Each attempt gets its own reader (a reader can start only once).
        func attempt(_ output: AVAssetReaderTrackOutput, _ input: AVAssetWriterInput) throws -> AudioJob? {
            let reader = try AVAssetReader(asset: asset)
            guard reader.canAdd(output), writer.canAdd(input) else { return nil }
            output.alwaysCopiesSampleData = false
            reader.add(output)
            if let timeRange { reader.timeRange = timeRange }
            // `canAdd` accepts formats with no decoder; starting the reader is
            // what finds them (-11800 'fmt?'). Do it before the writer gets an
            // input that could never be fed.
            guard reader.startReading() else { return nil }
            input.expectsMediaDataInRealTime = false
            if let language { input.languageCode = language }
            if let languageTag { input.extendedLanguageTag = languageTag }
            writer.add(input)
            return AudioJob(reader: reader, output: output, input: input, isEnabled: isEnabled,
                            offset: timeRange?.start ?? .zero)
        }

        if passthrough, let hint,
           let job = try attempt(AVAssetReaderTrackOutput(track: track, outputSettings: nil),
                                 AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)) {
            return job
        }

        // The container rejects the format: decode to PCM and encode AAC.
        let asbd = hint.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let sourceRate = asbd?.mSampleRate ?? 0
        let rate = sourceRate > 0 ? min(sourceRate, 48_000) : 48_000
        let channels = min(max(Int(asbd?.mChannelsPerFrame ?? 2), 1), 2)
        // AAC-LC carries at most 6 bits per sample per channel.
        let bitrate = min(ExportSettings.audioBitrate, Int(rate) * 6 * channels)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
        ])
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitrate,
        ])
        return try attempt(output, input)
    }

    /// Puts several audio tracks in one alternate group so players play one at
    /// a time: the default is the source's first enabled track; the others are
    /// written disabled.
    static func group(_ jobs: [AudioJob], writer: AVAssetWriter) {
        guard jobs.count > 1 else { return }
        let primary = jobs.firstIndex(where: \.isEnabled) ?? 0
        for (i, job) in jobs.enumerated() { job.input.marksOutputTrackAsEnabled = i == primary }
        let group = AVAssetWriterInputGroup(inputs: jobs.map(\.input), defaultInput: jobs[primary].input)
        if writer.canAdd(group) { writer.add(group) }
    }
}
