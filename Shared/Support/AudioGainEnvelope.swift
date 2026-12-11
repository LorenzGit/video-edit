import AVFoundation

/// Transitions stay in the louder section. A muted spot remains silent for
/// its entire duration while its neighbors fade down to it and back up.
enum AudioGainEnvelope {
    struct Span {
        var timeRange: CMTimeRange
        var volume: Float
        var fades: Bool
    }
    struct Ramp {
        var timeRange: CMTimeRange
        var from: Float
        var to: Float
        func apply(to parameters: AVMutableAudioMixInputParameters) {
            parameters.setVolumeRamp(fromStartVolume: from, toEndVolume: to, timeRange: timeRange)
        }
    }
    static func ramps(at index: Int, in spans: [Span]) -> [Ramp] {
        let span = spans[index]
        let start = span.timeRange.start
        let end = span.timeRange.end
        let duration = span.timeRange.duration
        guard duration > .zero else { return [] }
        let previous = index > 0 && abs((spans[index - 1].timeRange.end - start).seconds) < 0.001 ? spans[index - 1] : nil
        let next = index + 1 < spans.count && abs((end - spans[index + 1].timeRange.start).seconds) < 0.001 ? spans[index + 1] : nil
        let entry = previous?.volume ?? (span.fades ? 0 : span.volume)
        let exit = next?.volume ?? (span.fades ? 0 : span.volume)
        let halfDuration = CMTime(value: duration.value / 2, timescale: duration.timescale)
        let fade = min(CMTime(value: 1, timescale: 5), halfDuration)
        let fadeIn = (span.fades || previous?.fades == true) && entry < span.volume
        let fadeOut = (span.fades || next?.fades == true) && exit < span.volume
        let holdStart = fadeIn ? start + fade : start
        let holdEnd = fadeOut ? end - fade : end
        var result: [Ramp] = []
        if holdStart > start {
            result.append(Ramp(timeRange: CMTimeRange(start: start, end: holdStart), from: entry, to: span.volume))
        }
        if holdEnd > holdStart {
            result.append(Ramp(timeRange: CMTimeRange(start: holdStart, end: holdEnd), from: span.volume, to: span.volume))
        }
        if end > holdEnd {
            result.append(Ramp(timeRange: CMTimeRange(start: holdEnd, end: end), from: span.volume, to: exit))
        }
        return result
    }
}
