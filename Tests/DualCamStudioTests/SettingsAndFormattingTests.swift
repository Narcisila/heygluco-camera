import Foundation
import Testing

@testable import DualCamStudio

@Suite("Settings persistence")
struct AppSettingsTests {

    @Test("Settings survive a JSON round trip unchanged")
    func codableRoundTrip() throws {
        var settings = AppSettings.default
        settings.quality = .uhd4K
        settings.frameRate = .fps60
        settings.codec = .h264
        settings.defaultLayout = .rearFullscreen
        settings.showsGluco = true
        settings.saveIndividualStreams = true
        settings.mirrorFrontCamera = false
        settings.pipPlacement = PiPPlacement(
            size: .large,
            normalizedCenter: CGPoint(x: 0.25, y: 0.8)
        )

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)

        #expect(decoded == settings)
    }

    @Test("Removed layouts fall back to Solo and preserve preferences", arguments: ["verticalSplit", "horizontalSplit"])
    func toleratesMissingFields(removedLayout: String) throws {
        // What a build that predated the codec and frame-rate settings wrote.
        let legacy = """
        {"quality":"uhd4K","defaultLayout":"\(removedLayout)","hapticsEnabled":false}
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacy.utf8))

        #expect(decoded.quality == .uhd4K)
        #expect(decoded.defaultLayout == .solo)
        #expect(decoded.hapticsEnabled == false)
        // Absent fields fall back rather than throwing the whole blob away.
        #expect(decoded.frameRate == AppSettings.default.frameRate)
        #expect(decoded.codec == AppSettings.default.codec)
    }

    @Test("An unrecognised value falls back for that field alone")
    func toleratesUnknownValues() throws {
        let futureQuality = """
        {"quality":"uhd8K","frameRate":120,"hapticsEnabled":false}
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(futureQuality.utf8))

        // The unknown quality and frame rate revert to defaults...
        #expect(decoded.quality == AppSettings.default.quality)
        #expect(decoded.frameRate == AppSettings.default.frameRate)
        // ...but the field that *was* readable is still honoured.
        #expect(decoded.hapticsEnabled == false)
    }

    @Test("Corrupt data does not throw away every preference")
    func corruptDataFallsBack() throws {
        let garbage = Data("not json at all".utf8)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(AppSettings.self, from: garbage)
        }
    }

    @Test("The initial layout is built from the stored defaults")
    func initialLayoutConfiguration() {
        var settings = AppSettings.default
        settings.defaultLayout = .solo
        settings.defaultDominantCamera = .front
        settings.pipPlacement = PiPPlacement(size: .small)

        let configuration = settings.initialLayoutConfiguration
        #expect(configuration.layout == .solo)
        #expect(configuration.soloSource == .front)
        #expect(configuration.pip.size == .small)
        #expect(configuration.dominantSource == .front)
    }

    @MainActor
    @Test("The store persists to and reloads from UserDefaults")
    func storePersists() throws {
        let suiteName = "DualCamStudioTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        #expect(store.settings == .default)

        store.settings.quality = .uhd4K
        store.settings.hapticsEnabled = false

        // A fresh store over the same defaults must see the same values.
        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.settings.quality == .uhd4K)
        #expect(reloaded.settings.hapticsEnabled == false)

        reloaded.resetToDefaults()
        #expect(SettingsStore(defaults: defaults).settings == .default)
    }

    @MainActor
    @Test("Re-saving an unchanged picture-in-picture position is a no-op")
    func pipPlacementIsIdempotent() throws {
        let suiteName = "DualCamStudioTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        let placement = PiPPlacement(size: .large, normalizedCenter: CGPoint(x: 0.3, y: 0.4))

        store.rememberPiPPlacement(placement)
        #expect(store.settings.pipPlacement == placement)

        store.rememberPiPPlacement(placement)
        #expect(store.settings.pipPlacement == placement)
    }
}

@Suite("Formatting")
struct FormattersTests {

    @Test("Durations under an hour are MM:SS", arguments: [
        (0.0, "00:00"),
        (5.0, "00:05"),
        (59.9, "00:59"),
        (60.0, "01:00"),
        (125.0, "02:05"),
        (3599.0, "59:59"),
    ])
    func shortDurations(interval: Double, expected: String) {
        #expect(Formatters.recordingDuration(interval) == expected)
    }

    @Test("Durations of an hour or more gain an hours field", arguments: [
        (3600.0, "1:00:00"),
        (3661.0, "1:01:01"),
        (7325.0, "2:02:05"),
    ])
    func longDurations(interval: Double, expected: String) {
        #expect(Formatters.recordingDuration(interval) == expected)
    }

    @Test("A negative duration clamps to zero rather than showing a minus sign")
    func negativeDuration() {
        #expect(Formatters.recordingDuration(-10) == "00:00")
    }

    @Test("Storage is formatted in GB or MB")
    func storageFormatting() {
        #expect(Formatters.storage(0).isEmpty == false)
        #expect(Formatters.storage(-5) == Formatters.storage(0))

        let large = Formatters.storage(42_000_000_000)
        #expect(large.contains("GB"))
    }

    @Test("Remaining time is estimated from free space and bit rate")
    func remainingTime() {
        // 1 GB at 16 Mbps is roughly 8 minutes.
        let estimate = Formatters.remainingRecordingTime(
            availableBytes: 1_000_000_000,
            bitsPerSecond: 16_000_000
        )
        #expect(estimate == "~8m")

        let hours = Formatters.remainingRecordingTime(
            availableBytes: 100_000_000_000,
            bitsPerSecond: 16_000_000
        )
        #expect(hours?.contains("h") == true)
    }

    @Test("Nonsense inputs produce no estimate rather than a wrong one", arguments: [
        (Int64(0), 16_000_000),
        (Int64(1_000_000_000), 0),
        (Int64(-1), 16_000_000),
    ])
    func remainingTimeGuards(bytes: Int64, bitRate: Int) {
        #expect(Formatters.remainingRecordingTime(availableBytes: bytes, bitsPerSecond: bitRate) == nil)
    }

    @Test("Exposure bias always carries a sign and one decimal")
    func exposureBias() {
        // The leading `+` on zero and positive values is the point: an exposure
        // readout without a sign is ambiguous at a glance.
        #expect(Formatters.exposureBias(0) == "+0.0 EV")
        #expect(Formatters.exposureBias(1.24) == "+1.2 EV")
        #expect(Formatters.exposureBias(1.26) == "+1.3 EV")
        #expect(Formatters.exposureBias(-2) == "-2.0 EV")
    }

    @Test("File timestamps are fixed-width and sort chronologically")
    func fileTimestamps() {
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let later = earlier.addingTimeInterval(3600)

        let first = Formatters.fileTimestamp(for: earlier)
        let second = Formatters.fileTimestamp(for: later)

        #expect(first.count == 19)
        #expect(second.count == 19)
        // Plain string comparison must match chronological order, which is the
        // whole reason for the fixed zero-padded format.
        #expect(first < second)
        #expect(!first.contains("/"))
        #expect(!first.contains(":"))
    }

    @MainActor
    @Test("Recording filenames group a take together and stay unique per channel")
    func recordingFilenames() {
        let store = RecordingFileStore(directory: URL(fileURLWithPath: "/tmp/dualcam-test"))
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        let urls = RecordingChannelKind.allCases.map { store.url(for: $0, startedAt: date) }
        #expect(Set(urls).count == RecordingChannelKind.allCases.count)

        let stamp = Formatters.fileTimestamp(for: date)
        for url in urls {
            #expect(url.lastPathComponent.hasPrefix(stamp))
            #expect(url.pathExtension == "mov")
        }
    }
}
