// SPDX-License-Identifier: GPL-3.0-or-later
// HanaWorld 내장 JIT 도우미. 구조는 Madeira(willfaust/Madeira, GPL-3.0) 의
// MadeiraJITHelper 를 따랐다. 하나월드 앱이 NSExtension 사설 API 로 이 확장을 띄우고,
// 요청 하나(userInfo 사전)마다 답 하나를 돌려준다.
//
// 디버거가 붙는 동안 호스트 앱은 멈추므로, WireGuard 루프백 터널(em_proxy)은
// 호스트가 아니라 이 확장 안에서 돌린다.

import Foundation
import StikJIT
import EMProxy

private enum Work {
    static let queue = DispatchQueue(label: "world.hana.jit-helper")
    static var proxyStarted = false

    static func fail(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "HanaJITHelper", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// WireGuard 앱이 127.0.0.1:51830 으로 붙어 오면 10.7.0.1 이 이 기기 자신이 된다.
    static func startProxy() throws {
        if !proxyStarted {
            let rc = start_emotional_damage("127.0.0.1:51830")
            // 51820 은 SideStore·StikDebug 가 잡고 뒤에서 잠들어 답을 안 해(12-13 실측) 하나월드 전용 51830 을 쓴다.
            // 멈춰 있어 터널이 답하지 않는다(12-13 실측: SideStore 멈춤 → 12초 연결 정지).
            if rc == -4 { throw fail(11, "JIT 연결 자리가 이미 쓰이고 있어요. 하나월드를 완전히 닫았다가 다시 켜 주세요.") }
            guard rc == 0 else { throw fail(10, "em_proxy 시작 실패(\(rc))") }
            proxyStarted = true
        }
    }

    /// 일이 끝나면 포트를 놓는다. 확장은 끝난 뒤 멈춘 채 남아 있어, 잡고 있으면
    /// 앱 기간 연장(HanaRefresh)의 터널이 답 없는 프록시로 간다(12-13 폰 실측: 연장 device 실패).
    static func stopProxy() {
        // 닫는 신호(FIN)가 폰에 닿은 뒤 끈다. 바로 끄면 폰 쪽 연결이 남아 다음 연결이 끊길 수 있다(12-15).
        if proxyStarted { Thread.sleep(forTimeInterval: 2); stop_emotional_damage(); proxyStarted = false }
    }

    static func handle(_ info: [AnyHashable: Any]) -> [String: Any] {
        let manager = FileManager.default
        let root = manager.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StikJIT", isDirectory: true)
        let paths = DDIPaths.default(in: root)
        let logURL = root.appendingPathComponent("idevice.log")
        var logStart: UInt64 = 0
        do {
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            HanaLog.start(path: logURL.path)
            logStart = (try? manager.attributesOfItem(atPath: logURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
            guard let pairing = info["pairing"] as? Data, !pairing.isEmpty else {
                throw fail(1, "페어링 파일이 없어요.")
            }
            let pairingURL = root.appendingPathComponent("pairing-\(UUID().uuidString).plist")
            try pairing.write(to: pairingURL, options: .atomic)
            defer { try? manager.removeItem(at: pairingURL) }

            try startProxy()
            defer { stopProxy() }

            guard let pid = (info["pid"] as? NSNumber)?.int32Value,
                  let script = info["script"] as? String, !script.isEmpty else {
                throw fail(2, "대상 프로세스나 JIT 스크립트가 없어요.")
            }
            // 본앱이 Bonjour 로 찾은 이 폰의 원격 짝 포트(끝은 49152). iOS 27 은 켤 때마다 바뀐다(HanaBuiltInJIT remotePairingPorts).
            var ports = ((info["ports"] as? [NSNumber]) ?? []).map { $0.uint16Value }
            if !ports.contains(49152) { ports.append(49152) }
            // 잘 되는 '앱 받기'(HanaRefresh deliver)처럼: 연결 단계에서 끊기면 프록시를 켠 채 2초 쉬고 다음 포트로, 40초까지.
            // 예전엔 한 번 끊기면 본앱으로 돌아가 짝 확인(30초 동안 반복)을 끼워 넣어 폰에 연결이 더 몰렸다(12-15 iOS 27.2.1 ConnectionReset).
            let deadline = Date().addingTimeInterval(40)
            var lastError: Error?
            var turn = 0
            while true {
                let port = ports[turn % ports.count]
                turn += 1
                do {
                    do {
                        try enable(pid, pairingURL, paths, script, port)
                    } catch {
                        // 다른 준비가 먼저 DDI 를 올린 경우 한 번만 다시 (Madeira 와 같은 처리).
                        guard error.localizedDescription.contains("cryptex already exists"),
                              (try? StikJIT.isDDIMounted(pairingFile: pairingURL)) == true else { throw error }
                        try enable(pid, pairingURL, paths, script, port)
                    }
                    return ["ok": true, "message": "JIT 켜짐(포트 \(port), \(turn)번째)"]
                } catch {
                    lastError = error
                    let m = error.localizedDescription
                    guard m.contains("RSD tunnel") || m.contains("Connection reset") || m.contains("Connection refused")
                            || m.contains("eof") || m.contains("Broken pipe"), Date() < deadline else { break }
                    NSLog("[HanaJIT] try %d failed, again in 2s: %@", turn, m)
                    Thread.sleep(forTimeInterval: 2)
                }
            }
            throw fail(20, "\(lastError?.localizedDescription ?? "?") [ports \(ports.map(String.init).joined(separator: ",")), tries \(turn)]")
        } catch {
            return ["ok": false, "message": error.localizedDescription, "log": connectionLog(logURL, from: logStart)]
        }
    }

    /// 이번 요청의 연결 기록. 기록 머리줄만 남기고(여러 줄 덤프는 빠짐) 짝 파일·키가 찍힐 수 있는 줄은 빼고 끝 80줄.
    static func connectionLog(_ url: URL, from offset: UInt64) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "(연결 기록 없음)" }
        defer { try? h.close() }
        try? h.seek(toOffset: offset)
        let text = String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
        let secret = ["rppairingfile", "decrypted", "plaintext", "proof", "pairingdata", "tlv", "private", "psk", "secret", "salt"]
        let lines = text.split(separator: "\n").filter { line in
            let l = line.lowercased()
            return ["debug", "info", "warn", "error"].contains { l.contains($0) } && !secret.contains { l.contains($0) }
        }.map { String($0.prefix(220)) }
        return lines.isEmpty ? "(연결 기록 없음, \(text.count)자)" : lines.suffix(80).joined(separator: "\n")
    }

    static func enable(_ pid: Int32, _ pairing: URL, _ paths: DDIPaths, _ script: String, _ port: UInt16) throws {
        // 프록시가 바뀌면 WireGuard 앱은 키를 다시 맞출 때까지(약 15초, 그 뒤 SYN 재전송 19초) 답이 없어 30초 기다린다(12-15 연장 직후 시작 Timed out 재현).
        // (em_proxy 헤더의 test_emotional_damage 는 lib.rs 에 구현이 없어 쓰지 않는다.)
        try StikJIT.enableJIT(targetPID: pid, pairingFile: pairing, ddiPaths: paths,
                              configuration: StikJIT.Configuration(rsdPort: port,
                                                                   automaticallyDiscoverRSDPort: false,
                                                                   connectionTimeout: 30),
                              script: .customBase64(script), forceScript: true,
                              preparationProgress: { NSLog("[HanaJIT] prepare: %@", String(describing: $0)) },
                              progress: { NSLog("[HanaJIT] %@", $0) })
    }
}

/// 요청은 첫 입력 항목의 userInfo: pairing(Data) · pid(Number) · script(base64 String).
/// 답은 userInfo ok(Bool) · message(String). enable 은 스크립트가 디버거를 뗄 때 끝난다.
@objc(HanaJITHelperHandler)
final class HanaJITHelperHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let info = (context.inputItems.first as? NSExtensionItem)?.userInfo ?? [:]
        Work.queue.async {
            let item = NSExtensionItem()
            item.userInfo = Work.handle(info)
            context.completeRequest(returningItems: [item], completionHandler: nil)
        }
    }
}
