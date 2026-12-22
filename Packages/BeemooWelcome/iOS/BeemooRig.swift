import Foundation
import RealityKit
import QuartzCore

/// Sample both tracks in Swift so the embedded clip cannot overwrite a nod.
@MainActor
final class BeemooRig {
    private struct Target {
        let node: Entity
        var component: BlendShapeWeightsComponent
        let channels: [[Int?]]
    }
    private let idle: IdleTrack
    private let speechIndices: [(Int,Int)]
    private var targets = [Target]()
    private struct SkeletonTarget {
        let node: Entity
        var component: SkeletalPosesComponent
        let mappings: [(id: String, indices: [(Int,Int)])]
    }
    private var skeletonTargets = [SkeletonTarget]()
    private let skeleton: SkeletonTrack
    private(set) var hasFullSkeleton = false
    private let selected: [Int]
    private let face: ExpressionRig
    private var idleSeconds: Double = 0
    private var tick: CFTimeInterval?
    private var playback: AnimationPlaybackController?
    let model: Entity

    init(model: Entity, track: IdleTrack, skeleton: SkeletonTrack) throws {
        self.skeleton = skeleton
        self.selected = try skeleton.bindings()
        self.face = try ExpressionRig(names:track.names)
        try track.validate()
        self.model = model
        self.idle = track
        self.speechIndices = track.speechIndices
        func flatten(_ root: Entity) -> [Entity] {
            var result = [root]
            for child in root.children { result += flatten(child) }
            return result
        }
        let nodes = flatten(model)
        var found = Set<Int>()
        var mapped = [Target]()
        for node in nodes {
            guard let mesh = node.components[ModelComponent.self]?.mesh else { continue }
            var component = node.components[BlendShapeWeightsComponent.self]
            if component?.weightSet.isEmpty != false {
                component = BlendShapeWeightsComponent(weightsMapping: .init(meshResource:mesh))
            }
            guard let component, !component.weightSet.isEmpty else { continue }
            let channels = component.weightSet.map { set in
                set.weightNames.map { name -> Int? in
                    let key = name.replacingOccurrences(of:".",with:"_")
                    guard let index = track.names.firstIndex(where: { key == $0 || key.hasSuffix("/"+$0) || key.hasSuffix(":"+$0) || key.hasSuffix("_"+$0) }) else { return nil }
                    found.insert(index)
                    return index
                }
            }
            mapped.append(Target(node:node,component:component,channels:channels))
        }
        guard found.count == track.names.count else { throw SpeechProblem.missingRig }
        targets = mapped
        var attached = Set<Int>()
        for node in nodes {
            var component = node.components[SkeletalPosesComponent.self]
            if component?.poses.isEmpty != false,
               let mesh = node.components[ModelComponent.self]?.mesh {
                let poses = mesh.contents.skeletons.map { SkeletalPose(id:$0.id,from:$0) }
                if !poses.isEmpty { component = SkeletalPosesComponent(poses:poses) }
            }
            guard let component else { continue }
            var mappings = [(String,[(Int,Int)])]()
            for pose in component.poses {
                var indices = [(Int,Int)]()
                for (i,name) in pose.jointNames.enumerated() {
                    let key = String(name.split(separator:"/").last ?? "").replacingOccurrences(of:".",with:"_")
                    guard let k = skeleton.names.firstIndex(of:key), i < pose.jointTransforms.count else { continue }
                    indices.append((i,k))
                    attached.insert(k)
                }
                if !indices.isEmpty { mappings.append((pose.id,indices)) }
            }
            if !mappings.isEmpty { skeletonTargets.append(.init(node:node,component:component,mappings:mappings)) }
        }
        hasFullSkeleton = attached.count == skeleton.names.count
        if !Set(selected).isSubset(of:attached) {
            // Preserve idle playback and facial expressions on importers that
            // expose the animation but hide the rig's individual joints.
            skeletonTargets.removeAll()
            guard let owner = nodes.first(where:{ !$0.availableAnimations.isEmpty }),
                  let clip = owner.availableAnimations.first else { throw SpeechProblem.missingRig }
            playback = owner.playAnimation(clip.repeat(),transitionDuration:0,startsPaused:true)
        }
        apply(.rest)
    }

    var hasSpeechJoints: Bool { playback == nil }
    func animateIdle(_ permitted: Bool) {
        if permitted && tick == nil { tick = CACurrentMediaTime() }
        if !permitted { tick = nil }
        if let playback {
            if permitted && playback.isPaused { playback.resume() }
            if !permitted && !playback.isPaused { playback.pause() }
        }
    }
    func apply(_ pose: MouthPose, expression: ExpressionPose = .rest, arms: ArmWeights = .automatic) {
        if let previous = tick {
            let now = CACurrentMediaTime()
            idleSeconds = (idleSeconds + min(0.10,now-previous)).truncatingRemainder(dividingBy:12)
            tick = now
        }
        let seconds = playback?.time ?? idleSeconds
        var values = idle.sample(seconds:seconds,mouth:pose,indices:speechIndices)
        face.apply(expression,to:&values)
        let joints = skeleton.sample(seconds:seconds,expression:expression,bindings:selected,arms:arms,targets:idle.armTargets)
        present(values,joints:joints)
    }

    func beginIdle() {
        idleSeconds = 0
        animateIdle(true)
        apply(.rest)
    }

    func present(_ values: [Float], joints: [SkeletonTrack.Joint]) {
        if !skeletonTargets.isEmpty {
            let transforms = joints.map { Transform(scale:[1,1,1],rotation:$0.rotation,translation:$0.translation) }
            for i in skeletonTargets.indices {
                var component = skeletonTargets[i].component
                for (id,mapping) in skeletonTargets[i].mappings {
                    guard var skeletonPose = component.poses[id] else { continue }
                    for (dest,src) in mapping { skeletonPose.jointTransforms[dest] = transforms[src] }
                    component.poses.set(skeletonPose)
                }
                skeletonTargets[i].component = component
                skeletonTargets[i].node.components.set(component)
            }
        }
        for i in targets.indices {
            for (set,channels) in targets[i].channels.enumerated() {
                var data = targets[i].component.weightSet[set]
                for (k,j) in channels.enumerated() {
                    if let j { data.weights[k] = values[j] }
                }
                targets[i].component.weightSet[set] = data
            }
            targets[i].node.components.set(targets[i].component)
        }
    }
    func detach() { playback?.stop(); model.removeFromParent() }
}
