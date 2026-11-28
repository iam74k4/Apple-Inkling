#!/usr/bin/env swift
// ウィジェットのプッシュを1回送る（試し打ち M1）。Mac で動かす。
//
//   swift scripts/send-widget-push.swift \
//     --token <アプリの「試作の道具」で写したトークン> \
//     --key-id <APNs の鍵の ID> --team-id NL9ZXK2SGR --key ~/keys/AuthKey_XXXX.p8
//
// 既定は開発用の APNs（Xcode から入れたアプリ）。TestFlight と App Store のアプリには --production を付ける。
// 鍵（.p8）は Apple Developer の「Keys」で作る。リポジトリには置かない（.gitignore 済み）。

import CryptoKit
import Foundation

func argument(_ name: String) -> String? {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
    return args[index + 1]
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard let rawToken = argument("--token"),
      let keyID = argument("--key-id"),
      let teamID = argument("--team-id"),
      let keyPath = argument("--key")
else {
    fail("使い方: swift scripts/send-widget-push.swift --token <トークン> --key-id <鍵の ID> --team-id <チーム ID> --key <.p8 のパス> [--bundle-id com.iam74k4.Inkling] [--production]")
}
// 写したときに混ざった空白や改行を取り除く。トークンは 16 進の文字だけ。
let token = rawToken.filter { !$0.isWhitespace }
guard !token.isEmpty, token.allSatisfy(\.isHexDigit) else {
    fail("トークンの形が違います（16 進の文字だけにしてください）")
}
let bundleID = argument("--bundle-id") ?? "com.iam74k4.Inkling"
let production = CommandLine.arguments.contains("--production")

func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

// APNs の認証の JWT（ES256）を作る。
let pem: String
do {
    pem = try String(contentsOfFile: (keyPath as NSString).expandingTildeInPath, encoding: .utf8)
} catch {
    fail("鍵を読めませんでした: \(keyPath)")
}
let key: P256.Signing.PrivateKey
do {
    key = try P256.Signing.PrivateKey(pemRepresentation: pem)
} catch {
    fail("鍵の形が違います（Apple の .p8 を渡してください）")
}
let header = base64URL(Data(#"{"alg":"ES256","kid":"\#(keyID)"}"#.utf8))
let claims = base64URL(Data(#"{"iss":"\#(teamID)","iat":\#(Int(Date().timeIntervalSince1970))}"#.utf8))
let signingInput = "\(header).\(claims)"
let signature = try key.signature(for: Data(signingInput.utf8))
let jwt = "\(signingInput).\(base64URL(signature.rawRepresentation))"

// ウィジェットのプッシュ: apns-push-type は widgets、apns-topic は「バンドル ID + .push-type.widgets」。
let host = production ? "api.push.apple.com" : "api.sandbox.push.apple.com"
guard let url = URL(string: "https://\(host)/3/device/\(token)") else { fail("送り先の URL を作れませんでした") }
var request = URLRequest(url: url)
request.httpMethod = "POST"
request.setValue("bearer \(jwt)", forHTTPHeaderField: "authorization")
request.setValue("widgets", forHTTPHeaderField: "apns-push-type")
request.setValue("\(bundleID).push-type.widgets", forHTTPHeaderField: "apns-topic")
request.httpBody = Data(#"{"aps":{"content-changed":true}}"#.utf8)

let sentAt = Date()
let (body, response) = try await URLSession.shared.data(for: request)
guard let http = response as? HTTPURLResponse else { fail("APNs から返事がありませんでした") }
let apnsID = http.value(forHTTPHeaderField: "apns-id") ?? "-"
let formatter = ISO8601DateFormatter()
formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
print("送った時刻: \(formatter.string(from: sentAt))")
print("APNs: \(http.statusCode)  apns-id: \(apnsID)  (\(production ? "本番" : "開発用"))")
if !body.isEmpty {
    print(String(decoding: body, as: UTF8.self))
}
exit(http.statusCode == 200 ? 0 : 1)
