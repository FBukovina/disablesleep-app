import Foundation
import Darwin

actor AgentMonitor {
    static let shared = AgentMonitor()

    /// Maximum age for an unfinished transcript entry to still count as an in-flight turn
    /// (covers long cloud LLM thinking steps while ensuring cancelled/aborted turns expire cleanly).
    private static let maxInFlightTranscriptAge: TimeInterval = 120.0

    /// Short hold for binary-only session files (such as Devin's SQLite ACP database) between streaming chunks.
    private static let binaryGrowthHoldInterval: TimeInterval = 25.0

    /// Short hold for pure standalone CLI sustained-CPU fallback.
    private static let cliCPUHoldInterval: TimeInterval = 10.0

    private struct ProcessSample: Sendable {
        let pid: pid_t
        let ppid: pid_t
        let startSec: UInt64
        let comm: String
        let path: String
        let cpuTicks: UInt64
    }

    private struct CPURecord: Sendable {
        let cpuNanos: Double
        let startSec: UInt64
    }

    private struct CachedJSONTranscriptState: Sendable {
        let mtime: TimeInterval
        let size: UInt64
        let isTurnInProgress: Bool
        let expiresAfterShortRetryWindow: Bool
    }

    private struct BinaryFileRecord: Sendable {
        let mtime: TimeInterval
        let size: UInt64
    }

    private let homeURL = FileManager.default.homeDirectoryForCurrentUser
    private let currentUID = getuid()
    private let machTickToNanos: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let denom = max(1, UInt64(info.denom))
        return Double(info.numer) / Double(denom)
    }()

    private var previousPollTime: TimeInterval?
    private var previousCPUByPID: [pid_t: CPURecord] = [:]
    private var transcriptStateCache: [String: CachedJSONTranscriptState] = [:]
    private var binaryFileRecords: [String: BinaryFileRecord] = [:]
    private var hasCompletedInitialBinaryScan = false
    private var lastBinaryGrowthByAgent: [DetectedAgent: Date] = [:]
    private var standaloneCLICPUStreak: [DetectedAgent: Int] = [:]
    private var lastStandaloneCLICPUActive: [DetectedAgent: Date] = [:]
    private var nodeArgvCache: [pid_t: (startSec: UInt64, argsSummary: String)] = [:]

    /// Returns only agents that currently have an actively executing session/turn (never merely an opened app or idle REPL).
    func detectActiveAgents() -> [DetectedAgent] {
        let now = Date()
        let nowTimestamp = now.timeIntervalSince1970
        let elapsedSeconds: Double? = {
            guard let prev = previousPollTime else { return nil }
            let dt = nowTimestamp - prev
            return dt >= 0.25 ? dt : nil
        }()
        previousPollTime = nowTimestamp

        // 1. Sample user processes via libproc (zero subprocess forks)
        let samples = collectProcessSamples()
        var sampleByPID: [pid_t: ProcessSample] = [:]
        sampleByPID.reserveCapacity(samples.count)
        var childrenByPPID: [pid_t: [pid_t]] = [:]

        for sample in samples {
            sampleByPID[sample.pid] = sample
            childrenByPPID[sample.ppid, default: []].append(sample.pid)
        }

        // Compute instantaneous CPU % per PID since previous poll
        var cpuPercentByPID: [pid_t: Double] = [:]
        var nextCPUByPID: [pid_t: CPURecord] = [:]
        nextCPUByPID.reserveCapacity(samples.count)

        for sample in samples {
            let totalNanos = Double(sample.cpuTicks) * machTickToNanos
            nextCPUByPID[sample.pid] = CPURecord(cpuNanos: totalNanos, startSec: sample.startSec)

            if let dt = elapsedSeconds,
               let prev = previousCPUByPID[sample.pid],
               prev.startSec == sample.startSec,
               totalNanos >= prev.cpuNanos {
                let deltaNanos = totalNanos - prev.cpuNanos
                let pct = (deltaNanos / (dt * 1_000_000_000.0)) * 100.0
                cpuPercentByPID[sample.pid] = max(0.0, pct)
            }
        }
        previousCPUByPID = nextCPUByPID

        nodeArgvCache = nodeArgvCache.filter { pid, entry in
            sampleByPID[pid]?.startSec == entry.startSec
        }

        var subtreeCPUCache: [pid_t: Double] = [:]
        let nowUnixSec = UInt64(max(0, Int64(nowTimestamp)))

        // 2. Identify running host/CLI processes and check strict process-level active tool execution
        var hasHostOrCLI = Set<DetectedAgent>()
        var activeByToolSubprocess = Set<DetectedAgent>()
        var standaloneCLIHighCPU = Set<DetectedAgent>()

        for sample in samples {
            let path = sample.path
            if path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/") || path.hasPrefix("/sbin/") {
                continue
            }

            let baseName = ((path.isEmpty ? sample.comm : path) as NSString).lastPathComponent
            let lowerBase = baseName.lowercased()
            let age = Self.processAgeSeconds(sample, nowUnixSec: nowUnixSec)

            let scriptHint: String = {
                if lowerBase == "node" || lowerBase == "bun" || lowerBase == "deno" {
                    return resolveRuntimeArgsSummary(pid: sample.pid, startSec: sample.startSec)
                }
                return ""
            }()

            // --- 1) CLAUDE CODE ---
            let isClaudeStandaloneCLI =
                !path.contains(".app/Contents/") &&
                !Self.isDescendantOfAppBundle(sample, sampleByPID: sampleByPID) && (
                    path.contains("/.local/share/claude/versions/") ||
                    path.contains("/Caskroom/claude-code/") ||
                    path.contains("/Cellar/claude-code/") ||
                    path.hasSuffix("/bin/claude") ||
                    scriptHint.contains("@anthropic-ai/claude-code") ||
                    scriptHint.contains("/claude-code/")
                )

            let isClaudeBundledWorker =
                !isClaudeStandaloneCLI &&
                path.contains("/claude-code/") &&
                lowerBase == "claude"

            let isClaudeDesktopApp = path.contains("/Claude.app/Contents/MacOS/Claude")

            if isClaudeStandaloneCLI || isClaudeBundledWorker || isClaudeDesktopApp {
                hasHostOrCLI.insert(.claudeCode)
            }
            if (isClaudeStandaloneCLI || isClaudeBundledWorker) &&
                Self.hasActiveShellToolChild(
                    under: sample.pid,
                    nowUnixSec: nowUnixSec,
                    sampleByPID: sampleByPID,
                    childrenByPPID: childrenByPPID,
                    cpuPercentByPID: cpuPercentByPID,
                    subtreeCPUCache: &subtreeCPUCache
                ) {
                activeByToolSubprocess.insert(.claudeCode)
            }
            // Ignore initial 10s CLI launch CPU so merely opening `claude` TUI never triggers
            if isClaudeStandaloneCLI && age >= 10 &&
                Self.totalSubtreeCPU(
                    of: sample.pid,
                    childrenByPPID: childrenByPPID,
                    cpuPercentByPID: cpuPercentByPID,
                    cache: &subtreeCPUCache
                ) >= 3.0 {
                standaloneCLIHighCPU.insert(.claudeCode)
            }

            // --- 2) AGY (GOOGLE ANTIGRAVITY) ---
            let isAgyCLI =
                !path.contains("/Antigravity.app/") && (
                    lowerBase == "agy" ||
                    path.contains("/antigravity-cli/") ||
                    path.contains("/.gemini/antigravity/bin/agy") ||
                    scriptHint.contains("/antigravity-cli/")
                )

            let isAntigravityApp = path.contains("/Antigravity.app/")

            if isAgyCLI || isAntigravityApp {
                hasHostOrCLI.insert(.antigravity)
            }
            if isAgyCLI {
                if Self.hasActiveShellToolChild(
                    under: sample.pid,
                    nowUnixSec: nowUnixSec,
                    sampleByPID: sampleByPID,
                    childrenByPPID: childrenByPPID,
                    cpuPercentByPID: cpuPercentByPID,
                    subtreeCPUCache: &subtreeCPUCache
                ) {
                    activeByToolSubprocess.insert(.antigravity)
                }
                if age >= 10 &&
                    Self.totalSubtreeCPU(
                        of: sample.pid,
                        childrenByPPID: childrenByPPID,
                        cpuPercentByPID: cpuPercentByPID,
                        cache: &subtreeCPUCache
                    ) >= 3.0 {
                    standaloneCLIHighCPU.insert(.antigravity)
                }
            }

            // --- 3) GROK ---
            let isGrokCLI =
                lowerBase != "ngrok" &&
                !path.contains(".app/Contents/") && (
                    path.contains("/.grok/") ||
                    lowerBase == "grok" ||
                    lowerBase.hasPrefix("grok-") ||
                    scriptHint.contains("grok-cli") ||
                    scriptHint.contains("/.grok/") ||
                    scriptHint.contains("@xai/grok")
                )

            let isGrokDesktopApp =
                path.contains("/Grok Bot.app/") ||
                path.contains("/Grok.app/")

            if isGrokCLI || isGrokDesktopApp {
                hasHostOrCLI.insert(.grok)
            }
            if isGrokCLI {
                if Self.hasActiveShellToolChild(
                    under: sample.pid,
                    nowUnixSec: nowUnixSec,
                    sampleByPID: sampleByPID,
                    childrenByPPID: childrenByPPID,
                    cpuPercentByPID: cpuPercentByPID,
                    subtreeCPUCache: &subtreeCPUCache
                ) {
                    activeByToolSubprocess.insert(.grok)
                }
                if age >= 10 &&
                    Self.totalSubtreeCPU(
                        of: sample.pid,
                        childrenByPPID: childrenByPPID,
                        cpuPercentByPID: cpuPercentByPID,
                        cache: &subtreeCPUCache
                    ) >= 3.0 {
                    standaloneCLIHighCPU.insert(.grok)
                }
            } else if isGrokDesktopApp && (lowerBase == "grok bot" || lowerBase == "grok") {
                if Self.hasActiveShellToolChild(
                    under: sample.pid,
                    nowUnixSec: nowUnixSec,
                    sampleByPID: sampleByPID,
                    childrenByPPID: childrenByPPID,
                    cpuPercentByPID: cpuPercentByPID,
                    subtreeCPUCache: &subtreeCPUCache
                ) {
                    activeByToolSubprocess.insert(.grok)
                }
            }

            // --- 4) DEVIN ---
            let isDevinApp = path.contains("/Devin.app/")
            let isDevinStandaloneCLI =
                !isDevinApp && (
                    lowerBase == "devin" ||
                    path.contains("/.devin/bin/") ||
                    scriptHint.contains("@cognition/devin")
                )
            let isDevinBundledWorker = isDevinApp && path.contains("/devin/bin/devin")

            if isDevinStandaloneCLI || isDevinApp {
                hasHostOrCLI.insert(.devin)
            }
            if isDevinStandaloneCLI {
                if Self.hasActiveShellToolChild(
                    under: sample.pid,
                    nowUnixSec: nowUnixSec,
                    sampleByPID: sampleByPID,
                    childrenByPPID: childrenByPPID,
                    cpuPercentByPID: cpuPercentByPID,
                    subtreeCPUCache: &subtreeCPUCache
                ) {
                    activeByToolSubprocess.insert(.devin)
                }
                if age >= 10 &&
                    Self.totalSubtreeCPU(
                        of: sample.pid,
                        childrenByPPID: childrenByPPID,
                        cpuPercentByPID: cpuPercentByPID,
                        cache: &subtreeCPUCache
                    ) >= 3.0 {
                    standaloneCLIHighCPU.insert(.devin)
                }
            } else if isDevinBundledWorker &&
                Self.hasActiveShellToolChild(
                    under: sample.pid,
                    nowUnixSec: nowUnixSec,
                    sampleByPID: sampleByPID,
                    childrenByPPID: childrenByPPID,
                    cpuPercentByPID: cpuPercentByPID,
                    subtreeCPUCache: &subtreeCPUCache
                ) {
                activeByToolSubprocess.insert(.devin)
            }

            // --- 5) CURSOR ---
            let isCursorApp = path.contains("/Cursor.app/")
            let isCursorStandaloneCLI =
                !isCursorApp && (
                    lowerBase == "cursor-agent" ||
                    lowerBase == "cursor-agent-worker" ||
                    path.contains("/cursor-agent/") ||
                    scriptHint.contains("/cursor-agent/") ||
                    scriptHint.contains("/.cursor/agents/")
                )

            if isCursorStandaloneCLI || isCursorApp {
                hasHostOrCLI.insert(.cursor)
            }
            if isCursorStandaloneCLI {
                if Self.hasActiveShellToolChild(
                    under: sample.pid,
                    nowUnixSec: nowUnixSec,
                    sampleByPID: sampleByPID,
                    childrenByPPID: childrenByPPID,
                    cpuPercentByPID: cpuPercentByPID,
                    subtreeCPUCache: &subtreeCPUCache
                ) {
                    activeByToolSubprocess.insert(.cursor)
                }
                if age >= 10 &&
                    Self.totalSubtreeCPU(
                        of: sample.pid,
                        childrenByPPID: childrenByPPID,
                        cpuPercentByPID: cpuPercentByPID,
                        cache: &subtreeCPUCache
                    ) >= 3.0 {
                    standaloneCLIHighCPU.insert(.cursor)
                }
            }
        }

        // Update standalone CLI sustained-CPU fallback (requires 3 consecutive polls = ~6s of active work)
        var activeByStandaloneCLICPU = Set<DetectedAgent>()
        for agent in DetectedAgent.allCases {
            if standaloneCLIHighCPU.contains(agent) {
                let streak = (standaloneCLICPUStreak[agent] ?? 0) + 1
                standaloneCLICPUStreak[agent] = streak
                if streak >= 3 {
                    lastStandaloneCLICPUActive[agent] = now
                    activeByStandaloneCLICPU.insert(agent)
                }
            } else {
                standaloneCLICPUStreak[agent] = 0
                if let last = lastStandaloneCLICPUActive[agent],
                   hasHostOrCLI.contains(agent),
                   now.timeIntervalSince(last) <= Self.cliCPUHoldInterval {
                    activeByStandaloneCLICPU.insert(agent)
                } else {
                    lastStandaloneCLICPUActive.removeValue(forKey: agent)
                }
            }
        }

        // 3. Inspect deterministic session transcript state (JSONL turn state + Devin/GrokBot session DB growth)
        let activeBySessionState = evaluateActiveSessionFiles(
            now: now,
            nowTimestamp: nowTimestamp,
            hasHostOrCLI: hasHostOrCLI
        )

        var activeAgents: [DetectedAgent] = []
        for agent in DetectedAgent.allCases {
            guard hasHostOrCLI.contains(agent) else { continue }
            if activeBySessionState.contains(agent) ||
                activeByToolSubprocess.contains(agent) ||
                activeByStandaloneCLICPU.contains(agent) {
                activeAgents.append(agent)
            }
        }
        return activeAgents
    }

    // MARK: - Deterministic Session State Inspection

    private func evaluateActiveSessionFiles(
        now: Date,
        nowTimestamp: TimeInterval,
        hasHostOrCLI: Set<DetectedAgent>
    ) -> Set<DetectedAgent> {
        var active = Set<DetectedAgent>()
        let fm = FileManager.default
        var seenTranscriptPaths = Set<String>()
        var seenBinaryPaths = Set<String>()
        let isInitialBinaryScan = !hasCompletedInitialBinaryScan

        func checkJSONTranscript(_ url: URL, for agent: DetectedAgent) {
            guard hasHostOrCLI.contains(agent) else { return }
            let path = url.path
            seenTranscriptPaths.insert(path)

            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return }
            let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
            let age = nowTimestamp - mtime
            guard age <= Self.maxInFlightTranscriptAge else { return }

            let size = UInt64(max(0, st.st_size))
            guard size > 0 else { return }

            let inProgress: Bool
            if let cached = transcriptStateCache[path],
               cached.mtime == mtime,
               cached.size == size {
                inProgress = cached.expiresAfterShortRetryWindow ? (age <= 20.0) : cached.isTurnInProgress
            } else {
                let parsed = parseIsTurnInProgress(for: agent, path: path, fileSize: size)
                transcriptStateCache[path] = CachedJSONTranscriptState(
                    mtime: mtime,
                    size: size,
                    isTurnInProgress: parsed.inProgress,
                    expiresAfterShortRetryWindow: parsed.isShortRetry
                )
                inProgress = parsed.isShortRetry ? (age <= 20.0) : parsed.inProgress
            }

            if inProgress {
                active.insert(agent)
            }
        }

        func checkBinarySessionGrowth(_ url: URL, for agent: DetectedAgent) {
            let path = url.path
            seenBinaryPaths.insert(path)

            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return }
            let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
            let size = UInt64(max(0, st.st_size))

            if let prev = binaryFileRecords[path] {
                if size != prev.size {
                    binaryFileRecords[path] = BinaryFileRecord(mtime: mtime, size: size)
                    if hasHostOrCLI.contains(agent) {
                        lastBinaryGrowthByAgent[agent] = now
                    }
                } else if mtime != prev.mtime {
                    binaryFileRecords[path] = BinaryFileRecord(mtime: mtime, size: size)
                }
            } else {
                binaryFileRecords[path] = BinaryFileRecord(mtime: mtime, size: size)
                if !isInitialBinaryScan && (nowTimestamp - mtime) <= 15.0 && hasHostOrCLI.contains(agent) {
                    lastBinaryGrowthByAgent[agent] = now
                }
            }
        }

        // 1. Claude Code: ~/.claude/projects/<project>/*.jsonl (+ <session>/subagents/*.jsonl)
        if hasHostOrCLI.contains(.claudeCode) {
            let claudeProjects = homeURL.appendingPathComponent(".claude/projects", isDirectory: true)
            if let projectDirs = try? fm.contentsOfDirectory(at: claudeProjects, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for projDir in projectDirs {
                    guard let entries = try? fm.contentsOfDirectory(at: projDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                        continue
                    }
                    for entry in entries {
                        if entry.pathExtension == "jsonl" {
                            checkJSONTranscript(entry, for: .claudeCode)
                        } else {
                            let subagentsDir = entry.appendingPathComponent("subagents", isDirectory: true)
                            if let subFiles = try? fm.contentsOfDirectory(at: subagentsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                                for subFile in subFiles where subFile.pathExtension == "jsonl" {
                                    checkJSONTranscript(subFile, for: .claudeCode)
                                }
                            }
                        }
                    }
                }
            }
        }

        // 2. AGY (Antigravity): ~/.gemini/antigravity/brain/<conv-id>/.system_generated/logs/transcript.jsonl
        if hasHostOrCLI.contains(.antigravity) {
            let agyBrain = homeURL.appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)
            if let convDirs = try? fm.contentsOfDirectory(at: agyBrain, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for convDir in convDirs {
                    let transcript = convDir
                        .appendingPathComponent(".system_generated/logs/transcript.jsonl", isDirectory: false)
                    checkJSONTranscript(transcript, for: .antigravity)
                }
            }
        }

        // 3. Grok: ~/.grok/sessions/<workspace>/<session>/chat_history.jsonl + ~/.grokbot/local-exec-backend-return.json
        if hasHostOrCLI.contains(.grok) {
            let grokSessions = homeURL.appendingPathComponent(".grok/sessions", isDirectory: true)
            if let workspaceDirs = try? fm.contentsOfDirectory(at: grokSessions, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for wsDir in workspaceDirs {
                    if wsDir.lastPathComponent.hasPrefix("session_search") { continue }
                    guard let sessionDirs = try? fm.contentsOfDirectory(at: wsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                        continue
                    }
                    for sessDir in sessionDirs {
                        let chatHistory = sessDir.appendingPathComponent("chat_history.jsonl", isDirectory: false)
                        checkJSONTranscript(chatHistory, for: .grok)
                    }
                }
            }
        }
        let grokbotExecReturn = homeURL.appendingPathComponent(".grokbot/local-exec-backend-return.json", isDirectory: false)
        checkBinarySessionGrowth(grokbotExecReturn, for: .grok)

        // 4. Devin: ~/Library/Application Support/Devin/User/acp-messages/*.db* & ~/.codeium/windsurf/cascade/*
        let devinACPDir = homeURL.appendingPathComponent("Library/Application Support/Devin/User/acp-messages", isDirectory: true)
        if let acpFiles = try? fm.contentsOfDirectory(at: devinACPDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for file in acpFiles {
                let name = file.lastPathComponent
                if name.hasSuffix(".db") || name.hasSuffix(".db-wal") {
                    checkBinarySessionGrowth(file, for: .devin)
                }
            }
        }
        let devinCascadeDir = homeURL.appendingPathComponent(".codeium/windsurf/cascade", isDirectory: true)
        if let cascadeFiles = try? fm.contentsOfDirectory(at: devinCascadeDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for file in cascadeFiles {
                checkBinarySessionGrowth(file, for: .devin)
            }
        }

        // 5. Cursor: ~/.cursor/projects/<project>/agent-transcripts/<id>/<id>.jsonl
        if hasHostOrCLI.contains(.cursor) {
            let cursorProjects = homeURL.appendingPathComponent(".cursor/projects", isDirectory: true)
            if let projectDirs = try? fm.contentsOfDirectory(at: cursorProjects, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for projDir in projectDirs {
                    let transcriptsDir = projDir.appendingPathComponent("agent-transcripts", isDirectory: true)
                    guard let items = try? fm.contentsOfDirectory(at: transcriptsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                        continue
                    }
                    for item in items {
                        if item.pathExtension == "jsonl" {
                            checkJSONTranscript(item, for: .cursor)
                        } else if let subItems = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                            for sub in subItems where sub.pathExtension == "jsonl" {
                                checkJSONTranscript(sub, for: .cursor)
                            }
                        }
                    }
                }
            }
        }

        hasCompletedInitialBinaryScan = true

        // Apply short hold for binary session database growth (Devin ACP / GrokBot exec)
        for (agent, lastGrowth) in lastBinaryGrowthByAgent {
            if hasHostOrCLI.contains(agent) && now.timeIntervalSince(lastGrowth) <= Self.binaryGrowthHoldInterval {
                active.insert(agent)
            } else if now.timeIntervalSince(lastGrowth) > Self.binaryGrowthHoldInterval {
                lastBinaryGrowthByAgent.removeValue(forKey: agent)
            }
        }

        if transcriptStateCache.count > 128 {
            transcriptStateCache = transcriptStateCache.filter { seenTranscriptPaths.contains($0.key) }
        }
        if binaryFileRecords.count > seenBinaryPaths.count + 64 {
            binaryFileRecords = binaryFileRecords.filter { seenBinaryPaths.contains($0.key) }
        }

        return active
    }

    /// Parses only the last JSON record of a JSONL session transcript to determine whether a turn is actively running
    /// vs already finished (`end_turn`, `cost-state`, `turn_ended`, final `PLANNER_RESPONSE`, or final `assistant`).
    private func parseIsTurnInProgress(
        for agent: DetectedAgent,
        path: String,
        fileSize: UInt64
    ) -> (inProgress: Bool, isShortRetry: Bool) {
        guard let json = readLastJSONObject(atPath: path, fileSize: fileSize) else {
            return (false, false)
        }

        switch agent {
        case .claudeCode:
            let type = json["type"] as? String ?? ""
            let subtype = json["subtype"] as? String ?? ""
            let msg = json["message"] as? [String: Any]
            let stopReason = (json["stop_reason"] as? String) ?? (msg?["stop_reason"] as? String) ?? ""

            // Explicit end-of-turn / idle markers written by Claude Code when a turn completes
            let completedTypes: Set<String> = [
                "cost-state", "derived-from", "last-prompt", "atis-latch",
                "mode", "summary", "custom-title", "queue-operation"
            ]
            if completedTypes.contains(type) {
                return (false, false)
            }
            if type == "system" && (subtype == "stop_hook_summary" || subtype == "turn_duration" || subtype == "local_command" || subtype == "api_error") {
                return (false, false)
            }
            if stopReason == "end_turn" || stopReason == "stop_sequence" || stopReason == "refusal" || stopReason == "max_tokens" {
                return (false, false)
            }

            // Active mid-turn states
            if type == "user" || type == "api-request" || type == "progress" || type == "tool_progress" {
                return (true, false)
            }
            if type == "assistant" {
                return (true, false) // stop_reason is "tool_use" or nil (streaming)
            }
            return (false, false)

        case .antigravity:
            let type = json["type"] as? String ?? ""
            let status = json["status"] as? String ?? ""
            let toolCalls = json["tool_calls"] as? [Any]
            let hasToolCalls = !(toolCalls?.isEmpty ?? true)

            if status == "RUNNING" {
                return (true, false)
            }
            if type == "PLANNER_RESPONSE" {
                // Final response to user has no tool_calls; mid-turn planner step has tool_calls
                return (hasToolCalls, false)
            }
            if type == "ERROR_MESSAGE" {
                // Brief window while automatic API retries are in flight
                return (true, true)
            }
            if type == "USER_INPUT" || type == "SYSTEM_MESSAGE" || type == "GENERIC" {
                return (true, false)
            }
            return (false, false)

        case .grok:
            let type = json["type"] as? String ?? ""
            let synthetic = json["synthetic_reason"]
            let isSynthetic = (synthetic != nil && !(synthetic is NSNull))
            let toolCalls = json["tool_calls"] as? [Any]
            let hasToolCalls = !(toolCalls?.isEmpty ?? true)

            if type == "user" && !isSynthetic {
                return (true, false)
            }
            if type == "reasoning" || type == "tool_result" {
                return (true, false)
            }
            if type == "assistant" {
                return (hasToolCalls, false)
            }
            return (false, false)

        case .cursor:
            let type = json["type"] as? String ?? ""
            if type == "turn_ended" {
                return (false, false)
            }
            let role = json["role"] as? String ?? ""
            return (role == "user" || role == "assistant", false)

        case .devin:
            return (false, false)
        }
    }

    private func readLastJSONObject(atPath path: String, fileSize: UInt64) -> [String: Any]? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }

        for windowBytes: UInt64 in [65_536, 524_288, 2_097_152] {
            let readLen = min(fileSize, windowBytes)
            let offset = fileSize - readLen
            do {
                try handle.seek(toOffset: offset)
                guard let data = try handle.readToEnd(), !data.isEmpty else { return nil }

                // Trim trailing whitespace / newlines
                var end = data.count
                while end > 0 && (data[end - 1] == 0x0A || data[end - 1] == 0x0D || data[end - 1] == 0x20) {
                    end -= 1
                }
                guard end > 0 else { return nil }

                // Find start of the last line
                var lineStart = end - 1
                var foundNewline = false
                while lineStart > 0 {
                    if data[lineStart] == 0x0A {
                        foundNewline = true
                        lineStart += 1
                        break
                    }
                    lineStart -= 1
                }

                // If the last line exceeded our read window and more file precedes offset, retry with larger window
                if !foundNewline && offset > 0 && windowBytes < 2_097_152 {
                    continue
                }

                let lineSlice = data.subdata(in: lineStart..<end)
                if let obj = try? JSONSerialization.jsonObject(with: lineSlice) as? [String: Any] {
                    return obj
                }
            } catch {
                return nil
            }
        }
        return nil
    }

    // MARK: - Low-Overhead libproc Process Enumeration

    private func collectProcessSamples() -> [ProcessSample] {
        let countEstimate = proc_listallpids(nil, 0)
        guard countEstimate > 0 else { return [] }

        let capacity = Int(countEstimate) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let bufferByteSize = Int32(capacity * MemoryLayout<pid_t>.stride)
        let filledCount = pids.withUnsafeMutableBytes { rawBuf -> Int32 in
            proc_listallpids(rawBuf.baseAddress, bufferByteSize)
        }
        guard filledCount > 0 else { return [] }

        let validCount = min(Int(filledCount), capacity)
        let maxPathLen = 4 * Int(MAXPATHLEN)
        var pathBuffer = [UInt8](repeating: 0, count: maxPathLen)
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.stride)

        var results: [ProcessSample] = []
        results.reserveCapacity(validCount / 2)

        for i in 0..<validCount {
            let pid = pids[i]
            if pid <= 0 { continue }

            var bsdInfo = proc_bsdinfo()
            let gotBSD = withUnsafeMutablePointer(to: &bsdInfo) { ptr in
                proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, ptr, bsdSize)
            }
            guard gotBSD == bsdSize else { continue }
            guard bsdInfo.pbi_uid == currentUID else { continue }

            let comm: String = {
                let byName = withUnsafePointer(to: bsdInfo.pbi_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) {
                        String(cString: $0)
                    }
                }
                if !byName.isEmpty { return byName }
                return withUnsafePointer(to: bsdInfo.pbi_comm) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) {
                        String(cString: $0)
                    }
                }
            }()

            let pathLen = pathBuffer.withUnsafeMutableBytes { rawBuf -> Int32 in
                guard let base = rawBuf.baseAddress else { return 0 }
                return proc_pidpath(pid, base, UInt32(maxPathLen))
            }
            let path = pathLen > 0
                ? String(decoding: pathBuffer.prefix(Int(pathLen)), as: UTF8.self)
                : ""

            var taskInfo = proc_taskinfo()
            let gotTask = withUnsafeMutablePointer(to: &taskInfo) { ptr in
                proc_pidinfo(pid, PROC_PIDTASKINFO, 0, ptr, taskSize)
            }
            let cpuTicks: UInt64 = (gotTask == taskSize)
                ? (taskInfo.pti_total_user &+ taskInfo.pti_total_system)
                : 0

            results.append(
                ProcessSample(
                    pid: pid,
                    ppid: pid_t(bsdInfo.pbi_ppid),
                    startSec: bsdInfo.pbi_start_tvsec,
                    comm: comm,
                    path: path,
                    cpuTicks: cpuTicks
                )
            )
        }

        return results
    }

    /// Reads only argv[0..3] (never environment variables) for node/bun/deno processes to identify JS-wrapped agent CLIs.
    private func resolveRuntimeArgsSummary(pid: pid_t, startSec: UInt64) -> String {
        if let cached = nodeArgvCache[pid], cached.startSec == startSec {
            return cached.argsSummary
        }

        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            nodeArgvCache[pid] = (startSec, "")
            return ""
        }

        let cappedSize = min(size, 16 * 1024)
        var buffer = [UInt8](repeating: 0, count: cappedSize)
        var actualSize = cappedSize
        guard sysctl(&mib, 3, &buffer, &actualSize, nil, 0) == 0, actualSize > MemoryLayout<Int32>.size else {
            nodeArgvCache[pid] = (startSec, "")
            return ""
        }

        var argc: Int32 = 0
        _ = withUnsafeMutableBytes(of: &argc) { dst in
            buffer.prefix(MemoryLayout<Int32>.size).copyBytes(to: dst)
        }
        let maxArgsToInspect = min(max(0, Int(argc)), 4)
        guard maxArgsToInspect > 0 else {
            nodeArgvCache[pid] = (startSec, "")
            return ""
        }

        var idx = MemoryLayout<Int32>.size
        while idx < actualSize && buffer[idx] != 0 { idx += 1 }
        while idx < actualSize && buffer[idx] == 0 { idx += 1 }

        var parts: [String] = []
        parts.reserveCapacity(maxArgsToInspect)

        for _ in 0..<maxArgsToInspect {
            guard idx < actualSize else { break }
            let start = idx
            while idx < actualSize && buffer[idx] != 0 { idx += 1 }
            if idx > start, let arg = String(bytes: buffer[start..<idx], encoding: .utf8) {
                parts.append(arg)
            }
            idx += 1
        }

        let summary = parts.joined(separator: " ")
        nodeArgvCache[pid] = (startSec, summary)
        return summary
    }

    // MARK: - Process Tree Helpers

    private static func processAgeSeconds(_ sample: ProcessSample, nowUnixSec: UInt64) -> UInt64 {
        nowUnixSec >= sample.startSec ? (nowUnixSec - sample.startSec) : 0
    }

    private static func isDescendantOfAppBundle(
        _ sample: ProcessSample,
        sampleByPID: [pid_t: ProcessSample]
    ) -> Bool {
        var currentPID = sample.ppid
        var visited = Set<pid_t>([sample.pid])
        var depth = 0

        while currentPID > 1 && depth < 24 && !visited.contains(currentPID) {
            visited.insert(currentPID)
            guard let parent = sampleByPID[currentPID] else { break }
            if parent.path.contains(".app/Contents/") {
                return true
            }
            currentPID = parent.ppid
            depth += 1
        }
        return false
    }

    private static func totalSubtreeCPU(
        of rootPID: pid_t,
        childrenByPPID: [pid_t: [pid_t]],
        cpuPercentByPID: [pid_t: Double],
        cache: inout [pid_t: Double]
    ) -> Double {
        if let cached = cache[rootPID] {
            return cached
        }
        var visited = Set<pid_t>()

        func compute(_ pid: pid_t) -> Double {
            if let cached = cache[pid] {
                return cached
            }
            guard !visited.contains(pid) else { return 0.0 }
            visited.insert(pid)

            var sum = cpuPercentByPID[pid] ?? 0.0
            if let children = childrenByPPID[pid] {
                for child in children {
                    sum += compute(child)
                }
            }
            cache[pid] = sum
            return sum
        }

        return compute(rootPID)
    }

    private static let idleShellNames: Set<String> = [
        "zsh", "-zsh", "bash", "-bash", "sh", "-sh", "fish", "-fish", "login", "tmux"
    ]

    private static func hasActiveShellToolChild(
        under rootPID: pid_t,
        nowUnixSec: UInt64,
        sampleByPID: [pid_t: ProcessSample],
        childrenByPPID: [pid_t: [pid_t]],
        cpuPercentByPID: [pid_t: Double],
        subtreeCPUCache: inout [pid_t: Double]
    ) -> Bool {
        guard let directChildren = childrenByPPID[rootPID], !directChildren.isEmpty else {
            return false
        }

        var stack = directChildren
        var visited = Set<pid_t>([rootPID])

        while let pid = stack.popLast() {
            guard !visited.contains(pid) else { continue }
            visited.insert(pid)

            if let grandChildren = childrenByPPID[pid] {
                stack.append(contentsOf: grandChildren)
            }

            guard let proc = sampleByPID[pid] else { continue }
            let name = ((proc.path.isEmpty ? proc.comm : proc.path) as NSString)
                .lastPathComponent
                .lowercased()
            let age = processAgeSeconds(proc, nowUnixSec: nowUnixSec)
            let subCPU = totalSubtreeCPU(
                of: pid,
                childrenByPPID: childrenByPPID,
                cpuPercentByPID: cpuPercentByPID,
                cache: &subtreeCPUCache
            )

            // Ignore idle persistent shells or long-running idle MCP servers unless actively burning CPU
            if idleShellNames.contains(name) {
                continue
            }
            if subCPU >= 2.0 {
                return true
            }
            if age <= 6 && name != "node" && name != "python" && name != "python3" {
                return true
            }
        }
        return false
    }
}
