import HorizonCore
import HorizonGlasses
import HorizonSystem
import IOKit
import SwiftUI

/// What the interface shows of the session and the glasses, as plain values. The drawings for review make up their own,
/// so every state can be looked at without glasses and without a session.
struct Look {
    var phase = SessionPhase.idle
    var glasses: String?
    var isGlassesSession = false
    var mayRecord = true
    var isLidClosed = false
    var isPaused = false
    var settings: [ControlWire.Setting: Int] = [:]
    var chip: Int?
    var outputs: [GlassesPanel.Output] = []
    var outputID: String?
    var volume: Double?
    /// Why monitors cannot be bent or moved now: the picture is fixed, and Horizon hangs nothing around the wearer.
    var heldBecause: String?
    var hasAgents = false
    /// Said by the parts below, one sentence or two each.
    var remarks: [String] = []

    var isActive: Bool {
        switch phase {
        case .idle, .failed: false
        default: true
        }
    }
    var isRunning: Bool { phase == .running }
    /// The glasses show the monitors right now.
    var isShown: Bool { isRunning && isGlassesSession && !isPaused }

    var status: String {
        switch phase {
        case .idle, .failed: glasses.map { "\($0) connected" } ?? "No glasses connected"
        case .starting(let step):
            switch step {
            case .virtualDisplays: "Adding monitors…"
            case .arrangement: "Arranging them…"
            case .capture: "Connecting the picture…"
            case .tracking: "Finding your head, hold still…"
            case .presentation: "Opening…"
            }
        case .running where isPaused: "Paused. The glasses show nothing."
        case .running: isGlassesSession ? (isLidClosed ? "On, with the lid closed" : "On, in the glasses") : "On, in Preview"
        case .waitingForGlasses: "Glasses unplugged. Your windows stay for 30 seconds."
        case .stopping: "Putting everything back…"
        }
    }

    /// For the menu bar panel, where Pause and Stop stand beside it.
    var shortStatus: String {
        switch phase {
        case .running where isPaused: "Paused"
        case .waitingForGlasses: "Glasses unplugged"
        default: status
        }
    }

    var statusColour: Color {
        switch phase {
        case .running where !isPaused: Dusk.light
        case .idle where glasses != nil: Color(red: 0.55, green: 0.80, blue: 0.70)
        default: Dusk.soft.opacity(0.7)
        }
    }

    /// The glasses' heat in words. Where warm begins is a guess: XREAL publishes no limits.
    var heat: String? {
        guard let chip else { return nil }
        return chip < 60 ? "The glasses are cool, \(chip) °C" : chip < 72 ? "The glasses are warm, \(chip) °C" : "The glasses are hot, \(chip) °C"
    }
}

extension AppModel {
    var look: Look {
        if let pretend { return pretend }
        let p = panel, s = session
        var remarks = [s.advice, s.motionAdvice, s.isActive ? s.windowAdvice : nil, saveProblem, companion.problem].compactMap { $0 }
        if s.isActive, !s.glassesHold || glassesState.is3D == true, let c = glassesState.trackingConflict { remarks.insert(c, at: 0) }
        return Look(phase: s.phase, glasses: s.glasses?.name, isGlassesSession: s.isGlassesSession, mayRecord: ScreenRecording.isAllowed && !s.needsScreenRecording,
                    isLidClosed: Lid.isClosed, isPaused: isPaused, settings: p.values, chip: p.chipTemperature, outputs: p.outputs, outputID: p.outputID, volume: p.volume,
                    heldBecause: !s.isHeld ? nil : s.glassesHold || s.scene.canvas != nil ? "Follow is not on in the glasses, so the picture stays flat. Choose it in their menu, without Ultrawide."
                        : s.followsHead ? "You chose Follow in the glasses, so the monitor moves with your head. ⌃⌥R hangs it up again." : "Without motion from the glasses the picture stays flat.", hasAgents: !companion.machines.isEmpty, remarks: remarks)
    }
}

enum Lid {
    /// False on a Mac without one.
    static var isClosed: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0)?.takeRetainedValue() as? Bool ?? false
    }
}
