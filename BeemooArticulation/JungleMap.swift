import SwiftUI

/// The S sound's world, drawn as a painted jungle with a trail of stepping stones (landscape, like ABCmouse).
/// It replaces the old scrolling trail (LegacySoundMapView). Launching levels and recording progress
/// work exactly as before.
struct SoundMapView: View {
    let onDismiss: () -> Void

    @Environment(APIClient.self) private var apiClient
    @Environment(TrialLogger.self) private var trialLogger
    @Environment(RunnerSettings.self) private var runnerSettings
    @Environment(SProgressStore.self) private var progressStore

    static let config = WorldMapConfig(
        mapAsset: "s-sound/map/jungle_map_v4.png",
        mapAspect: 1.5,
        stops: [
            CGPoint(x: 0.138, y: 0.825), CGPoint(x: 0.381, y: 0.745), CGPoint(x: 0.650, y: 0.715), CGPoint(x: 0.766, y: 0.565),
            CGPoint(x: 0.629, y: 0.460), CGPoint(x: 0.462, y: 0.375), CGPoint(x: 0.555, y: 0.260), CGPoint(x: 0.721, y: 0.215),
        ],
        trail: [
            CGPoint(x: 0.138, y: 0.825), CGPoint(x: 0.255, y: 0.778), CGPoint(x: 0.381, y: 0.745), CGPoint(x: 0.515, y: 0.727),
            CGPoint(x: 0.650, y: 0.715), CGPoint(x: 0.755, y: 0.655), CGPoint(x: 0.766, y: 0.565), CGPoint(x: 0.715, y: 0.500),
            CGPoint(x: 0.629, y: 0.460), CGPoint(x: 0.525, y: 0.425), CGPoint(x: 0.462, y: 0.375), CGPoint(x: 0.478, y: 0.305),
            CGPoint(x: 0.555, y: 0.260), CGPoint(x: 0.640, y: 0.232), CGPoint(x: 0.721, y: 0.215), CGPoint(x: 0.815, y: 0.180),
            CGPoint(x: 0.870, y: 0.160),
        ],
        chest: CGPoint(x: 0.875, y: 0.150),
        stoneWidth: 0.068,
        title: "Jungle Trail",
        letter: "S",
        color: Color(hex: "23753A"),
        chestAsset: "s-sound/map/chest.png",
        chestOpenAsset: "s-sound/map/chest_open.png",
        chestAspect: 1.1646,
        flagAsset: "s-sound/map/flag_done.png",
        flagAspect: 0.7426,
        beemooAsset: "mascot/BEEMOO_02_Flying_Hovering.png",
        shownKey: "beemoo.s.mapShownLevel",
        ambience: SoundMapView.ambience
    )

    /// Swaying plants and flowers, the flowing waterfall with its froth, and ripples (see MapAmbience.swift).
    /// All numbers are pixels of the 1536×1024 map picture; the cut-outs come from that same picture.
    static let ambience = MapAmbienceSpec(
        pixelSize: CGSize(width: 1536, height: 1024),
        stillAsset: "s-sound/map/motion4/jungle_map_still.png",
        waterMaskAsset: "s-sound/map/motion4/water_mask.png",
        sprites: [
            .init(asset: "s-sound/map/motion4/sprite_palm_tl.png", frame: CGRect(x: 0, y: 0, width: 335, height: 270), pivot: CGPoint(x: 128, y: 112), amplitude: 0.9, frequency: 0.252, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_palm_tc.png", frame: CGRect(x: 700, y: 0, width: 271, height: 147), pivot: CGPoint(x: 835, y: 88), amplitude: 0.9, frequency: 0.228, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_palm_r.png", frame: CGRect(x: 1311, y: 210, width: 225, height: 260), pivot: CGPoint(x: 1505, y: 372), amplitude: 0.9, frequency: 0.24, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_wf.png", frame: CGRect(x: 638, y: 154, width: 148, height: 111), pivot: CGPoint(x: 706, y: 250), amplitude: 1.2, frequency: 0.33, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_tc.png", frame: CGRect(x: 922, y: 120, width: 112, height: 79), pivot: CGPoint(x: 975, y: 192), amplitude: 1.2, frequency: 0.36, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_tr.png", frame: CGRect(x: 1451, y: 107, width: 85, height: 99), pivot: CGPoint(x: 1500, y: 198), amplitude: 1.2, frequency: 0.3, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_c.png", frame: CGRect(x: 897, y: 288, width: 237, height: 125), pivot: CGPoint(x: 1015, y: 400), amplitude: 1.2, frequency: 0.3, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_plant_ml.png", frame: CGRect(x: 225, y: 428, width: 231, height: 223), pivot: CGPoint(x: 330, y: 650), amplitude: 1.2, frequency: 0.27, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_ml.png", frame: CGRect(x: 561, y: 412, width: 142, height: 130), pivot: CGPoint(x: 630, y: 545), amplitude: 1.2, frequency: 0.33, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_plant_bc.png", frame: CGRect(x: 980, y: 790, width: 302, height: 228), pivot: CGPoint(x: 1130, y: 1024), amplitude: 1.2, frequency: 0.24, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_plant_bm.png", frame: CGRect(x: 650, y: 820, width: 196, height: 123), pivot: CGPoint(x: 745, y: 1024), amplitude: 1.2, frequency: 0.27, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_bl.png", frame: CGRect(x: 350, y: 835, width: 125, height: 100), pivot: CGPoint(x: 410, y: 930), amplitude: 1.2, frequency: 0.33, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_plant_l.png", frame: CGRect(x: 0, y: 400, width: 121, height: 176), pivot: CGPoint(x: 45, y: 575), amplitude: 1.2, frequency: 0.27, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_plant_r.png", frame: CGRect(x: 1287, y: 611, width: 249, height: 192), pivot: CGPoint(x: 1420, y: 830), amplitude: 1.2, frequency: 0.27, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_m.png", frame: CGRect(x: 683, y: 488, width: 125, height: 105), pivot: CGPoint(x: 745, y: 588), amplitude: 1.2, frequency: 0.3, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_pl.png", frame: CGRect(x: 138, y: 262, width: 125, height: 106), pivot: CGPoint(x: 200, y: 378), amplitude: 1.2, frequency: 0.3, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_c1.png", frame: CGRect(x: 0, y: 710, width: 101, height: 85), pivot: CGPoint(x: 56, y: 792), amplitude: 1.2, frequency: 0.3, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_c2.png", frame: CGRect(x: 0, y: 841, width: 104, height: 103), pivot: CGPoint(x: 48, y: 944), amplitude: 1.2, frequency: 0.3, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_c3.png", frame: CGRect(x: 234, y: 897, width: 141, height: 115), pivot: CGPoint(x: 304, y: 1016), amplitude: 1.2, frequency: 0.3, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_c4.png", frame: CGRect(x: 353, y: 832, width: 111, height: 89), pivot: CGPoint(x: 408, y: 916), amplitude: 1.2, frequency: 0.3, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_fern_c5.png", frame: CGRect(x: 65, y: 915, width: 111, height: 101), pivot: CGPoint(x: 120, y: 1016), amplitude: 1.2, frequency: 0.3, onTop: false),
            .init(asset: "s-sound/map/motion4/sprite_flower_bop_l.png", frame: CGRect(x: 93, y: 326, width: 150, height: 122), pivot: CGPoint(x: 140, y: 445), amplitude: 1.2, frequency: 0.3, onTop: true),
            .init(asset: "s-sound/map/motion4/sprite_flower_bop_r.png", frame: CGRect(x: 1394, y: 520, width: 114, height: 93), pivot: CGPoint(x: 1445, y: 610), amplitude: 1.2, frequency: 0.3, onTop: true),
            .init(asset: "s-sound/map/motion4/sprite_flower_red_l.png", frame: CGRect(x: 62, y: 538, width: 124, height: 113), pivot: CGPoint(x: 115, y: 650), amplitude: 1.2, frequency: 0.33, onTop: true),
            .init(asset: "s-sound/map/motion4/sprite_flower_pur_l.png", frame: CGRect(x: 161, y: 640, width: 84, height: 71), pivot: CGPoint(x: 205, y: 706), amplitude: 1.2, frequency: 0.36, onTop: true),
            .init(asset: "s-sound/map/motion4/sprite_flower_org.png", frame: CGRect(x: 407, y: 574, width: 99, height: 86), pivot: CGPoint(x: 452, y: 662), amplitude: 1.2, frequency: 0.33, onTop: true),
            .init(asset: "s-sound/map/motion4/sprite_flower_pur_b.png", frame: CGRect(x: 824, y: 864, width: 133, height: 112), pivot: CGPoint(x: 890, y: 968), amplitude: 1.2, frequency: 0.3, onTop: true),
            .init(asset: "s-sound/map/motion4/sprite_flower_red_br.png", frame: CGRect(x: 1276, y: 787, width: 210, height: 178), pivot: CGPoint(x: 1365, y: 965), amplitude: 1.2, frequency: 0.27, onTop: true),
            .init(asset: "s-sound/map/motion4/sprite_flower_pur_tr.png", frame: CGRect(x: 1213, y: 704, width: 73, height: 58), pivot: CGPoint(x: 1245, y: 760), amplitude: 1.2, frequency: 0.36, onTop: true),
        ],
        tiers: [
            .init(tileAsset: "s-sound/map/motion4/fall_tile_0.png", maskAsset: "s-sound/map/motion4/fall_mask_0.png", frame: CGRect(x: 335, y: 97, width: 70, height: 43), tileHeight: 26, phase: 12),
            .init(tileAsset: "s-sound/map/motion4/fall_tile_1.png", maskAsset: "s-sound/map/motion4/fall_mask_1.png", frame: CGRect(x: 342, y: 142, width: 127, height: 149), tileHeight: 90, phase: 1),
        ],
        flows: [
            .init(textureAsset: "s-sound/map/motion4/flow_pond.png", maskAsset: "s-sound/map/motion4/flow_pond_mask.png", frame: CGRect(x: 195, y: 280, width: 446, height: 228), direction: CGVector(dx: -0.45, dy: 0.9), speed: 9.0),
            .init(textureAsset: "s-sound/map/motion4/flow_channel.png", maskAsset: "s-sound/map/motion4/flow_channel_mask.png", frame: CGRect(x: 659, y: 554, width: 358, height: 146), direction: CGVector(dx: 1.0, dy: 0.12), speed: 11.0),
            .init(textureAsset: "s-sound/map/motion4/flow_stream.png", maskAsset: "s-sound/map/motion4/flow_stream_mask.png", frame: CGRect(x: 1198, y: 441, width: 235, height: 301), direction: CGVector(dx: -0.42, dy: 0.91), speed: 14.0),
            .init(textureAsset: "s-sound/map/motion4/flow_inlet.png", maskAsset: "s-sound/map/motion4/flow_inlet_mask.png", frame: CGRect(x: 391, y: 515, width: 159, height: 114), direction: CGVector(dx: 1.0, dy: 0.2), speed: 9.0),
        ],
        splash: .init(baseY: 300, minX: 350, maxX: 462, ringCenter: CGPoint(x: 406, y: 318)),
        ripples: [
            CGPoint(x: 250, y: 400), CGPoint(x: 520, y: 395), CGPoint(x: 330, y: 440), CGPoint(x: 470, y: 430),
            CGPoint(x: 640, y: 592), CGPoint(x: 820, y: 598), CGPoint(x: 1300, y: 520), CGPoint(x: 1268, y: 610), CGPoint(x: 1330, y: 560),
        ]
    )


    private var current: Int { min(progressStore.highestUnlockedLevel, LegacySoundMapView.levels.count) }

    var body: some View {
        WorldTrailMapView(
            config: Self.config,
            stops: LegacySoundMapView.levels,
            current: current,
            isDone: { progressStore.levelAccuracy[$0] != nil },
            onBack: onDismiss,
            onFlashcards: { launchFlashcards() },
            onPlay: { launchLevel($0) }
        )
    }

    private func launchLevel(_ level: Int) {
        let activityId = "s-sound-level-\(level)"
        let config = SeedData.loadActivityConfig(activityId)
        let runStart = Date()
        let runner = ActivityRunnerView(config: config) { [self] in
            // Score this run only from the attempts it logged (saved attempts from earlier
            // runs of the same level are kept on the device but don't count here).
            let trials = trialLogger.records().filter { $0.activityId == activityId && $0.timestamp >= runStart }
            let firstAttemptCorrect = trials.filter { $0.firstAttemptOutcome == "correct" }.count
            progressStore.recordLevelCompletion(
                level: level,
                correctFirstAttempts: firstAttemptCorrect,
                totalTrials: trials.count,
                trialThreshold: runnerSettings.trialThreshold,
                accuracyThreshold: runnerSettings.accuracyThreshold
            )
            AppSync.current?.syncSoon()   // signed-in families: send this run to the server
            LandscapePresenter.dismiss()
        }
        .environment(apiClient)
        .environment(trialLogger)
        .environment(runnerSettings)
        .environment(progressStore)
        LandscapePresenter.present(runner)
    }

    private func launchFlashcards() {
        let config = SeedData.loadActivityConfig("s-sound-flashcards")
        let runner = ActivityRunnerView(config: config) {
            LandscapePresenter.dismiss()
        }
        .environment(apiClient)
        .environment(trialLogger)
        .environment(runnerSettings)
        .environment(progressStore)
        LandscapePresenter.present(runner)
    }
}
