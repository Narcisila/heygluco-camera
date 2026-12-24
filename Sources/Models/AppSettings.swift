import Foundation

/// Capture frame rate options.
///
/// 60 fps doubles the encoder and ISP load of *both* cameras at once, so it is
/// offered but is the first thing `MultiCamFormatSelector` gives up when the
/// combined hardware cost does not fit.
enum CaptureFrameRate: Int, CaseIterable, Codable, Sendable, Identifiable {
    case fps24 = 24
    case fps30 = 30
    case fps60 = 60

    var id: Int { rawValue }

    var displayName: String { "\(rawValue) fps" }

    var lowerRate: CaptureFrameRate? {
        switch self {
        case .fps60: .fps30
        case .fps30: .fps24
        case .fps24: nil
        }
    }
}

/// Container codec for the written files.
enum VideoCodecPreference: String, CaseIterable, Codable, Sendable, Identifiable {
    case hevc
    case h264

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hevc: "HEVC"
        case .h264: "H.264"
        }
    }

    var detailText: String {
        switch self {
        case .hevc: String(localized: "Smaller files, same quality", comment: "Codec detail")
        case .h264: String(localized: "Widest compatibility", comment: "Codec detail")
        }
    }
}

/// Everything the user can configure, as one `Codable` value.
///
/// Persisted whole rather than as loose `UserDefaults` keys so that adding a
/// field cannot leave the stored state half-migrated, and so the whole thing can
/// be round-tripped in a unit test.
struct AppSettings: Codable, Equatable, Sendable {
    var quality: VideoQuality
    var frameRate: CaptureFrameRate
    var codec: VideoCodecPreference

    var defaultLayout: VideoLayout
    var defaultDominantCamera: CameraSource
    var preferredRearLens: CameraLens

    /// Mirrors the front camera in **both** the preview and the recording.
    ///
    /// Deliberately not split into separate preview/recording switches: the
    /// whole design rests on the recording matching the preview, and a
    /// mirror-preview-only mode would quietly break that.
    var mirrorFrontCamera: Bool

    /// Also write untouched per-camera files next to the merged recording.
    var saveIndividualStreams: Bool
    var showsGluco = false
    var animatesGluco = false
    var glucoPlacement = GlucoPlacement()
    var entryCoverSeconds: Double = 1.8
    var returnCoverSeconds: Double = 1.8
    var autoCaptions = false

    var keepScreenAwakeWhileRecording: Bool
    var hapticsEnabled: Bool

    /// Last picture-in-picture window position and size, restored at launch.
    var pipPlacement: PiPPlacement

    init(
        quality: VideoQuality = .hd1080,
        frameRate: CaptureFrameRate = .fps30,
        codec: VideoCodecPreference = .hevc,
        defaultLayout: VideoLayout = .solo,
        defaultDominantCamera: CameraSource = .front,
        preferredRearLens: CameraLens = .wide,
        mirrorFrontCamera: Bool = true,
        saveIndividualStreams: Bool = false,
        keepScreenAwakeWhileRecording: Bool = true,
        hapticsEnabled: Bool = true,
        pipPlacement: PiPPlacement = .default
    ) {
        self.quality = quality
        self.frameRate = frameRate
        self.codec = codec
        self.defaultLayout = defaultLayout
        self.defaultDominantCamera = defaultDominantCamera
        self.preferredRearLens = preferredRearLens
        self.mirrorFrontCamera = mirrorFrontCamera
        self.saveIndividualStreams = saveIndividualStreams
        self.keepScreenAwakeWhileRecording = keepScreenAwakeWhileRecording
        self.hapticsEnabled = hapticsEnabled
        self.pipPlacement = pipPlacement
    }

    static let `default` = AppSettings()

    /// The starting arrangement for a fresh launch.
    var initialLayoutConfiguration: LayoutConfiguration {
        var result = LayoutConfiguration(
            layout: defaultLayout,
            soloSource: defaultDominantCamera,
            pip: pipPlacement
        )
        result.showsGluco = showsGluco
        result.animatesGluco = animatesGluco
        result.glucoPlacement = glucoPlacement.bounded
        return result
    }
}

// MARK: - Tolerant decoding

extension AppSettings {
    /// Decodes leniently so that a settings blob written by an older build — or
    /// one containing a value this build no longer knows — falls back per field
    /// instead of throwing away every preference the user has set.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AppSettings.default

        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) .flatMap { $0 } ?? fallback
        }

        self.init(
            quality: value(.quality, fallback.quality),
            frameRate: value(.frameRate, fallback.frameRate),
            codec: value(.codec, fallback.codec),
            defaultLayout: value(.defaultLayout, fallback.defaultLayout),
            defaultDominantCamera: value(.defaultDominantCamera, fallback.defaultDominantCamera),
            preferredRearLens: value(.preferredRearLens, fallback.preferredRearLens),
            mirrorFrontCamera: value(.mirrorFrontCamera, fallback.mirrorFrontCamera),
            saveIndividualStreams: value(.saveIndividualStreams, fallback.saveIndividualStreams),
            keepScreenAwakeWhileRecording: value(
                .keepScreenAwakeWhileRecording,
                fallback.keepScreenAwakeWhileRecording
            ),
            hapticsEnabled: value(.hapticsEnabled, fallback.hapticsEnabled),
            pipPlacement: value(.pipPlacement, fallback.pipPlacement)
        )
        showsGluco = value(.showsGluco, false)
        animatesGluco = value(.animatesGluco, false)
        glucoPlacement = value(.glucoPlacement, GlucoPlacement()).bounded
        autoCaptions = value(.autoCaptions, false)
        entryCoverSeconds = min(4, max(0, value(.entryCoverSeconds, 1.8)))
        returnCoverSeconds = min(4, max(0, value(.returnCoverSeconds, 1.8)))
    }
}
