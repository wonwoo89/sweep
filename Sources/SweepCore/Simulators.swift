import Foundation

enum Simulators {
    private struct DeviceList: Decodable {
        let devices: [String: [Device]]
    }

    private struct Device: Decodable {
        let udid: String
        let name: String
        let dataPath: String?
        let availabilityError: String?
    }

    static func scan() -> ScanResult {
        let devicesDir = Paths.lib("Developer/CoreSimulator/Devices")
        guard FS.exists(devicesDir) else { return ScanResult(category: .simulators, items: []) }

        let selected = Shell.run("/usr/bin/xcode-select", ["-p"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if selected.contains("CommandLineTools") {
            return ScanResult(category: .simulators, items: [], issues: [
                "xcode-select 가 CommandLineTools 를 가리켜 simctl 을 쓸 수 없습니다. "
                    + "`sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` 로 전환하세요.",
            ])
        }
        let r = Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "unavailable", "-j"])
        guard r.ok, let list = try? JSONDecoder().decode(DeviceList.self, from: Data(r.stdout.utf8)) else {
            let reason = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return ScanResult(category: .simulators, items: [], issues: ["simctl 실행 실패: \(reason.isEmpty ? "알 수 없는 오류" : reason)"])
        }
        var candidates: [Candidate] = []
        for (runtime, devices) in list.devices {
            for d in devices {
                let url = d.dataPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
                    ?? devicesDir.appendingPathComponent(d.udid)
                candidates.append(Candidate(url: url, name: d.name, detail: "\(runtimeName(runtime)) · \(d.udid.prefix(8))",
                                            note: d.availabilityError, removal: .simctlDelete(udid: d.udid)))
            }
        }
        return ScanResult(category: .simulators, items: materialize(candidates, dropEmpty: false))
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-17-2" -> "iOS 17.2"
    static func runtimeName(_ id: String) -> String {
        guard let last = id.split(separator: ".").last else { return id }
        let parts = last.split(separator: "-")
        guard let os = parts.first else { return String(last) }
        return parts.count > 1 ? "\(os) \(parts.dropFirst().joined(separator: "."))" : String(os)
    }
}
