import SwiftUI
import AppKit

struct PopoverView: View {
    @ObservedObject var controller: SleepController

    /// Restrained Braun vermilion indicator color (matches app icon emblem).
    private static let signalColor = Color(red: 0.885, green: 0.345, blue: 0.155)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if controller.helperNeedsSetup {
                setupCard
            } else {
                masterSwitchCard
            }

            if let banner = controller.statusBanner {
                bannerView(text: banner, isWarning: controller.isBannerWarning)
            }

            durationSection
                .opacity(controller.helperNeedsSetup ? 0.5 : 1.0)
                .disabled(controller.helperNeedsSetup)

            preferencesGroup

            footerBar
        }
        .padding(13)
        .frame(width: 316)
    }

    // MARK: - One-Time Helper Setup

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Self.signalColor)
                    .frame(width: 7, height: 7)
                Text("Background Helper Required")
                    .font(.system(size: 12.5, weight: .semibold))
            }

            Text("Enable **DisableSleep** under **System Settings → General → Login Items & Extensions** to allow passwordless `pmset` control.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if case .error(let msg) = controller.helperState {
                Text(msg)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Self.signalColor)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: { controller.setupHelperAndOpenSettings() }) {
                Text("Open System Settings…")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(11)
        .background(cardSurface)
    }

    // MARK: - Master Switch Card

    private var masterSwitchCard: some View {
        let active = controller.isSleepDisabled

        return Button(action: { controller.toggle() }) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(active ? 0.10 : 0.05))
                        .frame(width: 28, height: 28)

                    if controller.isTransitioning {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Circle()
                            .fill(active ? Self.signalColor : Color.secondary.opacity(0.35))
                            .frame(width: 7.5, height: 7.5)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Lid-Closed Awake")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)

                    Text(masterSubtitleText)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                hardwareRocker(isOn: active)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .background(cardSurface)
        }
        .buttonStyle(.plain)
        .disabled(controller.isTransitioning)
    }

    private var masterSubtitleText: String {
        if controller.isTransitioning {
            return "Applying power state…"
        }
        guard controller.isSleepDisabled else {
            return "Off · sleeps on lid close"
        }
        if controller.isAutoManagedSession {
            if let cooldown = controller.autoCooldownRemainingSeconds {
                return "Idle · restoring sleep in \(cooldown)s"
            } else if !controller.activeAgents.isEmpty {
                return "Held by \(controller.activeAgentsSummary)"
            } else {
                return "Active · auto-wake session"
            }
        }
        if let secs = controller.remainingSeconds {
            return "Active · \(TimeFormatter.formatCountdown(secs)) left"
        }
        if !controller.activeAgents.isEmpty {
            return "Active · \(controller.activeAgentsSummary) running"
        }
        return "Active · safe to close lid"
    }

    private func hardwareRocker(isOn: Bool) -> some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule(style: .continuous)
                .fill(isOn ? Self.signalColor : Color.primary.opacity(0.14))
                .frame(width: 34, height: 19)

            Circle()
                .fill(Color.white)
                .shadow(color: .black.opacity(0.18), radius: 1, x: 0, y: 0.5)
                .frame(width: 15, height: 15)
                .padding(.horizontal, 2)
        }
        .animation(.easeOut(duration: 0.14), value: isOn)
    }

    // MARK: - Status Banner

    private func bannerView(text: String, isWarning: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Circle()
                .fill(isWarning ? Self.signalColor : Color.secondary)
                .frame(width: 5.5, height: 5.5)
                .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 2 }

            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            Button(action: { controller.statusBanner = nil }) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(cardSurface)
    }

    // MARK: - Duration Strip (Single 6-stop horizontal track)

    private var durationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Duration")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                Text(durationReadoutText)
                    .font(.system(size: 10.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 2) {
                ForEach(WakeDuration.allCases) { duration in
                    let isSelected = !(controller.isSleepDisabled && controller.isAutoManagedSession)
                        && (controller.selectedDuration == duration)

                    Button(action: {
                        controller.selectedDuration = duration
                    }) {
                        Text(duration.chipLabel)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                    .fill(isSelected ? Color.primary.opacity(0.13) : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color.primary.opacity(0.14) : Color.clear,
                                        lineWidth: 0.5
                                    )
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(duration.title)
                }
            }
            .padding(2.5)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                    )
            )
        }
    }

    private var durationReadoutText: String {
        if controller.isSleepDisabled {
            if controller.isAutoManagedSession {
                return "auto"
            } else if let secs = controller.remainingSeconds {
                return TimeFormatter.formatCountdown(secs)
            } else {
                return "until off"
            }
        }
        return controller.selectedDuration.title.lowercased()
    }

    // MARK: - Grouped Preferences & Agent Watch

    private var preferencesGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. Agent Auto-Wake
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Watch Coding Agents")
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                    Spacer()
                    Toggle("", isOn: $controller.autoEnableForAgents)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }

                HStack(spacing: 9) {
                    ForEach(DetectedAgent.allCases) { agent in
                        let isRunning = controller.activeAgents.contains(agent)
                        HStack(spacing: 3.5) {
                            if isRunning {
                                Circle()
                                    .fill(Self.signalColor)
                                    .frame(width: 4.5, height: 4.5)
                            }
                            Text(agent.shortBadgeLabel)
                                .font(.system(size: 10.5, weight: isRunning ? .medium : .regular, design: .monospaced))
                                .foregroundStyle(isRunning ? .primary : .tertiary)
                        }
                        .help("\(agent.displayName): \(isRunning ? "Running" : "Idle")")
                    }

                    Spacer(minLength: 0)

                    if controller.isAutoSuppressedForCurrentRun && !controller.activeAgents.isEmpty {
                        Text("paused")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    } else if let cooldown = controller.autoCooldownRemainingSeconds, controller.isAutoManagedSession {
                        Text("\(cooldown)s")
                            .font(.system(size: 10, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Self.signalColor)
                    }
                }
                .opacity(controller.autoEnableForAgents ? 1.0 : 0.42)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)

            rowHairline

            // 2. Power Status
            HStack {
                Text("Power")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(controller.battery.summaryText)
                    .font(.system(size: 11.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(
                        (!controller.battery.isOnACPower && controller.battery.percentage <= 15)
                        ? Self.signalColor
                        : .secondary
                    )
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)

            // 3. Low-Battery Cutoff
            if controller.battery.hasBattery {
                rowHairline

                HStack {
                    Text("Battery Cutoff")
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                    Spacer()
                    HStack(spacing: 1.5) {
                        ForEach(LowBatteryCutoff.allCases) { cutoff in
                            let selected = (controller.lowBatteryCutoff == cutoff)
                            Button(action: { controller.lowBatteryCutoff = cutoff }) {
                                Text(cutoff.label)
                                    .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                    .monospacedDigit()
                                    .foregroundStyle(selected ? .primary : .secondary)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(selected ? Color.primary.opacity(0.13) : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(
                        RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                    )
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
            }

            rowHairline

            // 4. Keep Display Awake
            preferenceToggleRow(
                title: "Keep Display Awake",
                isOn: $controller.keepDisplayOnWhenLidOpen
            )

            rowHairline

            // 5. Menu Bar Readout
            preferenceToggleRow(
                title: "Menu Bar Readout",
                isOn: $controller.showTimerInMenuBar
            )

            rowHairline

            // 6. Launch at Login
            preferenceToggleRow(
                title: "Launch at Login",
                isOn: Binding(
                    get: { controller.launchAtLogin },
                    set: { controller.setLaunchAtLogin($0) }
                )
            )
        }
        .background(cardSurface)
    }

    private func preferenceToggleRow(title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
    }

    private var rowHairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.07))
            .frame(height: 0.5)
    }

    private var cardSurface: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.primary.opacity(0.04))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            Text("⌥-Click icon to toggle")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)

            Spacer()

            Button(action: {
                NSApplication.shared.terminate(nil)
            }) {
                HStack(spacing: 5) {
                    Text(controller.isSleepDisabled ? "Restore & Quit" : "Quit")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("⌘Q")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, 2)
    }
}
