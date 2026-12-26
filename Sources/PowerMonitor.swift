import Foundation
import IOKit.ps

enum PowerMonitor {
    static func runCommand(
        executable: String,
        arguments: [String]
    ) async -> (exitCode: Int32, stdout: String, stderr: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()

                    let outStr = String(data: outData, encoding: .utf8) ?? ""
                    let errStr = String(data: errData, encoding: .utf8) ?? ""
                    continuation.resume(returning: (process.terminationStatus, outStr, errStr))
                } catch {
                    continuation.resume(returning: (-1, "", error.localizedDescription))
                }
            }
        }
    }

    /// Reads live `SleepDisabled` state from `pmset -g` (with fallback to PowerManagement.plist).
    static func fetchSleepDisabled() async -> Bool {
        let result = await runCommand(executable: "/usr/bin/pmset", arguments: ["-g"])
        if result.exitCode == 0 {
            for line in result.stdout.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("SleepDisabled") {
                    let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
                    if let last = parts.last {
                        return last == "1" || last.lowercased() == "true"
                    }
                }
            }
        }

        if let dict = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.PowerManagement.plist"),
           let sysSettings = dict["SystemPowerSettings"] as? [String: Any],
           let disabled = sysSettings["SleepDisabled"] as? Bool {
            return disabled
        }
        return false
    }

    /// Reads current battery percentage and power source directly via IOKit without spawning a process.
    static func fetchBatteryStatus() -> BatteryStatus {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
              !list.isEmpty else {
            return .desktopDefault
        }

        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let isPresent = (desc[kIOPSIsPresentKey] as? Bool) ?? true
            if !isPresent { continue }

            let state = (desc[kIOPSPowerSourceStateKey] as? String) ?? ""
            let isOnAC = (state == kIOPSACPowerValue)
            let isCharging = (desc[kIOPSIsChargingKey] as? Bool) ?? false

            let currentCap = (desc[kIOPSCurrentCapacityKey] as? Int) ?? 100
            let maxCap = max(1, (desc[kIOPSMaxCapacityKey] as? Int) ?? 100)
            let pct = min(100, max(0, Int((Double(currentCap) / Double(maxCap)) * 100.0)))

            let timeToEmpty = desc[kIOPSTimeToEmptyKey] as? Int
            let validRemaining: Int? = {
                guard let t = timeToEmpty, t > 0 else { return nil }
                return t
            }()

            return BatteryStatus(
                hasBattery: true,
                percentage: pct,
                isOnACPower: isOnAC,
                isCharging: isCharging,
                timeRemainingMinutes: validRemaining
            )
        }

        return .desktopDefault
    }
}
