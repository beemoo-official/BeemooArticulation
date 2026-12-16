import SwiftUI

/// Preloads all images for a screen before it renders.
/// Shows a progress bar and logs failures.
@Observable
final class AssetPreloader {
    var totalAssets = 0
    var loadedAssets = 0
    var failedAssets: [String] = []
    var isComplete = false
    var progress: Double {
        guard totalAssets > 0 else { return 0 }
        return Double(loadedAssets) / Double(totalAssets)
    }

    /// Preload a list of asset paths. Returns true if all loaded.
    @discardableResult
    func preload(_ paths: [String], from apiClient: APIClient) async -> Bool {
        let unique = Array(Set(paths))
        totalAssets = unique.count
        loadedAssets = 0
        failedAssets = []
        isComplete = false

        await withTaskGroup(of: (String, Bool).self) { group in
            for path in unique {
                group.addTask {
                    // Already cached?
                    if ImageCache.shared.image(for: path) != nil {
                        MediaLog.cache(path)
                        return (path, true)
                    }

                    let url = apiClient.mediaURL(for: path)

                    // Retry up to 3 times with backoff
                    for attempt in 0..<3 {
                        if attempt > 0 {
                            try? await Task.sleep(for: .milliseconds(500 * attempt))
                        }
                        do {
                            let (data, response) = try await MediaLog.fetch(url)
                            guard let http = response as? HTTPURLResponse,
                                  http.statusCode == 200,
                                  let image = UIImage(data: data) else {
                                continue
                            }
                            ImageCache.shared.store(image, for: path)
                            return (path, true)
                        } catch {
                            continue
                        }
                    }

                    // All retries failed
                    print("⚠️ ASSET LOAD FAILED: \(path) from \(url)")
                    return (path, false)
                }
            }

            for await (path, success) in group {
                loadedAssets += 1
                if !success {
                    failedAssets.append(path)
                }
            }
        }

        isComplete = true

        if !failedAssets.isEmpty {
            print("❌ ASSET PRELOAD: \(failedAssets.count) of \(totalAssets) FAILED:")
            for f in failedAssets {
                print("   - \(f)")
            }
        } else {
            print("✅ ASSET PRELOAD: all \(totalAssets) assets loaded")
        }

        return failedAssets.isEmpty
    }

    /// Extract all image paths referenced in a ScreenConfig
    static func assetPaths(for screen: ScreenConfig) -> [String] {
        var paths: [String] = []

        if let scene = screen.scene { paths.append(scene) }
        if let choices = screen.choices {
            paths.append(contentsOf: choices.map(\.asset))
        }
        if let stimuli = screen.stimuli {
            paths.append(contentsOf: stimuli.map(\.wordImage))
            paths.append(contentsOf: stimuli.compactMap(\.sentenceImage))
        }
        if let spotMap = screen.spotMap {
            paths.append(spotMap.asset)
        }
        if let drag = screen.dragToGoal {
            paths.append(drag.goalBack)
            paths.append(drag.goalFront)
            paths.append(contentsOf: drag.items.map(\.asset))
        }
        if let monkey = screen.monkeyClimb {
            paths.append(monkey.treeAsset)
            paths.append(monkey.crouchAsset)
            paths.append(monkey.jumpAsset)
        }
        if let river = screen.riverHop {
            paths.append(river.backgroundAsset)
            paths.append(river.standAsset)
            paths.append(river.jumpAsset)
            paths.append(river.stoneAsset)
            if let crouch = river.crouchAsset { paths.append(crouch) }
            if let fall = river.fallAsset { paths.append(fall) }
            if let chest = river.chest { paths.append(contentsOf: [chest.closedAsset, chest.openAsset]) }
            if let motion = river.motion {
                paths.append(motion.maskAsset)
                paths.append(contentsOf: (motion.clouds ?? []).map(\.asset))
            }
        }
        if let anchor = screen.anchorRaise {
            paths.append(anchor.backgroundAsset)
            paths.append(anchor.anchorAsset)
            paths.append(contentsOf: (anchor.creatures ?? []).map(\.asset))
            if let cheer = anchor.cheerAsset { paths.append(cheer) }
            if let railing = anchor.railingAsset { paths.append(railing) }
            if let wide = anchor.wideTopAsset { paths.append(wide) }
        }
        if let kraken = screen.kraken {
            paths.append(contentsOf: [kraken.backgroundAsset, kraken.shipAsset, kraken.headAsset, kraken.headScaredAsset])
            paths.append(contentsOf: kraken.tentacles.map(\.asset))
            paths.append(contentsOf: kraken.headBlinkAssets ?? [])
            paths.append(contentsOf: kraken.tentacles.compactMap(\.waterAsset))
            if let w = kraken.headWaterAsset { paths.append(w) }
            if let w = kraken.shipWaterAsset { paths.append(w) }
            if let p = kraken.pirateAsset { paths.append(p) }
            if let c = kraken.cheerAsset { paths.append(c) }
        }
        if let bg = screen.backgroundAsset { paths.append(bg) }
        if let mascot = screen.mascotAsset { paths.append(mascot) }
        if let mask = screen.backgroundMotion?.maskAsset { paths.append(mask) }
        if let treasure = screen.treasureCoins {
            paths.append(treasure.backgroundAsset)
            paths.append(treasure.chestAsset)
            paths.append(treasure.slotAsset)
            paths.append(contentsOf: treasure.coins.map(\.asset))
            if let mask = treasure.backgroundMotion?.maskAsset { paths.append(mask) }
        }
        if let d = screen.dressPirate {
            paths += [d.backgroundAsset, d.scrollAsset,
                      screen.mascotAsset ?? "r-sound/pirate/BEEMOO_R_Sail_to_Treasure_Island_Pirate_Beemoo.png"]
            paths += d.stageAssets
            paths += d.items.map(\.asset)
            paths += d.items.map(\.wornAsset)
            if let mask = d.backgroundMotion?.maskAsset { paths.append(mask) }
        }
        if let ls = screen.lightStars { paths.append(ls.backgroundAsset) }
        if let fs = screen.farmSound {
            paths.append(fs.backgroundAsset)
            paths += [fs.fenceAsset, fs.henAsset, fs.eggAsset, fs.basketAsset, fs.basketFrontAsset,
                      fs.henSitAsset, fs.nestAsset, fs.nestFrontAsset, fs.haybaleAsset, fs.rampAsset,
                      fs.towerAsset, fs.bladesAsset, fs.sailAsset, fs.hubCapAsset, fs.sackAsset,
                      fs.stemAsset, fs.centerAsset, fs.petalAsset].compactMap { $0 }
        }
        if let sw = screen.spaceWords {
            paths.append(sw.backgroundAsset)
            paths += [sw.alienAsset, sw.alienOpenAsset, sw.alienChewAsset, sw.bowlAsset, sw.bowlFrontAsset,
                      sw.shipAsset, sw.roverAsset, sw.roverWheelAsset, sw.roverBasketFrontAsset,
                      sw.craneClawBodyAsset, sw.carrotAsset, sw.soilAsset, sw.crateAsset, sw.crateFrontAsset,
                      sw.stemAsset, sw.centerAsset, sw.petalAsset].compactMap { $0 }
            paths += (sw.scarecrowStages ?? []) + (sw.scarecrowPieces ?? []) + (sw.scarecrowIcons ?? [])
            paths += [sw.scarecrowAsset, sw.wagonAsset, sw.wagonFrontAsset, sw.crowUpAsset, sw.crowDownAsset].compactMap { $0 }
            paths += (sw.harvestCrops ?? []).map(\.asset)
            paths += (sw.farmAnimals ?? []).flatMap { [$0.asset, $0.eatAsset] }
            paths += (sw.craneArmAssets ?? []) + (sw.craneFingerAssets ?? [])
            paths += (sw.snackAssets ?? []) + (sw.asteroidAssets ?? [])
        }
        if let rl = screen.rocketLaunch { paths += [rl.backgroundAsset, rl.rocketAsset, rl.padAsset] }
        if let c = screen.cannonFire {
            paths += [c.backgroundAsset, c.deckAsset, c.cannonAsset, c.ballAsset, c.crateAsset,
                      c.smokeAsset, c.flashAsset, c.splashAsset, c.splinterAsset,
                      "r-sound/pirate/BEEMOO_R_Sail_to_Treasure_Island_Pirate_Beemoo.png"]
            paths += c.targets
            if let mask = c.backgroundMotion?.maskAsset { paths.append(mask) }
        }

        return paths
    }

    /// Extract all image paths for an entire activity config
    static func allAssetPaths(for config: ActivityConfig) -> [String] {
        var paths: [String] = []
        for screen in config.screens {
            paths.append(contentsOf: assetPaths(for: screen))
        }
        // Add common assets used by all S-sound screens
        paths.append("backgrounds/Jungle_Background.png")
        paths.append("mascot/BEEMOO_02_Flying_Hovering.png")
        paths.append("mascot/BEEMOO_04_Smiling_Happy.png")
        paths.append("ui/speaker_button.png")
        return Array(Set(paths))
    }
}

/// A loading overlay view with progress bar
struct AssetLoadingOverlay: View {
    let preloader: AssetPreloader
    let activityTitle: String

    var body: some View {
        ZStack {
            Color.bmCream.ignoresSafeArea()

            VStack(spacing: 20) {
                Image("beemoo_fly")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 100, height: 100)

                Text(activityTitle)
                    .font(.baloo2(22))
                    .foregroundStyle(Color.bmNavy)

                VStack(spacing: 8) {
                    ProgressView(value: preloader.progress)
                        .progressViewStyle(.linear)
                        .frame(width: 220)
                        .tint(Color.bmConceptGreen)

                    Text("Loading... \(preloader.loadedAssets)/\(preloader.totalAssets)")
                        .font(.nunito(13))
                        .foregroundStyle(Color.bmNavy62)
                }

                if !preloader.failedAssets.isEmpty {
                    Text("\(preloader.failedAssets.count) images failed to load")
                        .font(.nunito(12))
                        .foregroundStyle(Color.bmOrange)
                }
            }
        }
    }
}
