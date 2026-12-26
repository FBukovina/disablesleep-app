import Foundation

final class HelperService: NSObject, NSXPCListenerDelegate, DisableSleepHelperProtocol, @unchecked Sendable {
    private var processMonitor: DispatchSourceProcess?
    private var monitoredPID: pid_t = 0
    private var sleepCurrentlyDisabledByHelper: Bool = false

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.setCodeSigningRequirement(HelperConstants.clientRequirement)
        newConnection.exportedInterface = NSXPCInterface(with: DisableSleepHelperProtocol.self)
        newConnection.exportedObject = self
        newConnection.resume()
        return true
    }

    func ping(withReply reply: @escaping @Sendable (Bool) -> Void) {
        reply(true)
    }

    func setSleepDisabled(_ disabled: Bool, clientPID: Int32, withReply reply: @escaping @Sendable (Bool, String?) -> Void) {
        DispatchQueue.main.async {
            let result = Self.runPmset(disabled: disabled)
            if result.succeeded {
                self.sleepCurrentlyDisabledByHelper = disabled
                if disabled && clientPID > 0 {
                    self.watchClientProcess(pid: pid_t(clientPID))
                } else {
                    self.cancelProcessWatch()
                }
                reply(true, nil)
            } else {
                reply(false, result.errorMessage)
            }
        }
    }

    private func watchClientProcess(pid: pid_t) {
        if monitoredPID == pid, processMonitor != nil {
            return
        }
        cancelProcessWatch()

        // Check that client is still alive right now
        if kill(pid, 0) != 0 && errno == ESRCH {
            _ = Self.runPmset(disabled: false)
            sleepCurrentlyDisabledByHelper = false
            return
        }

        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if self.sleepCurrentlyDisabledByHelper {
                _ = Self.runPmset(disabled: false)
                self.sleepCurrentlyDisabledByHelper = false
            }
            self.cancelProcessWatch()
        }
        source.resume()
        processMonitor = source
        monitoredPID = pid
    }

    private func cancelProcessWatch() {
        processMonitor?.cancel()
        processMonitor = nil
        monitoredPID = 0
    }

    private static func runPmset(disabled: Bool) -> (succeeded: Bool, errorMessage: String?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-a", "disablesleep", disabled ? "1" : "0"]

        let errPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errPipe

        do {
            try process.run()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus == 0 {
                return (true, nil)
            }
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (false, (msg?.isEmpty == false) ? msg : "pmset exited with status \(process.terminationStatus)")
        } catch {
            return (false, error.localizedDescription)
        }
    }
}

@main
enum DisableSleepHelperMain {
    static func main() {
        let service = HelperService()
        let listener = NSXPCListener(machServiceName: HelperConstants.machServiceName)
        listener.delegate = service
        listener.resume()
        RunLoop.current.run()
    }
}
