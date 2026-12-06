import CryptoKit
import DeviceCheck
import Foundation
import OSLog

/// 中継の設定（Info.plist の InklingRelayHost と InklingAppAttestAppID。Config/Base.xcconfig から入る）。
enum RelayConfig {
    /// 中継の場所。空なら中継を使わない（デプロイ前・URL を書く前は、いままでどおり iCloud の知らせだけで動く）。
    /// localhost で始まるときだけ http にする（手元の wrangler dev で試すため）。
    static var baseURL: URL? {
        guard let host = Bundle.main.object(forInfoDictionaryKey: "InklingRelayHost") as? String,
              !host.trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        let scheme = host.hasPrefix("localhost") || host.hasPrefix("127.0.0.1") ? "http" : "https"
        return URL(string: "\(scheme)://\(host)")
    }

    /// どちらの中継か（要件 T-24）。Xcode から入れた開発用のビルドは開発用の APNs と App Attest の開発環境を使う。
    static var environment: String {
        #if DEBUG
        "development"
        #else
        "production"
        #endif
    }

    /// App Attest の rpId（チーム ID とバンドル ID）。開発用のソフトの鍵が、同じ形のアサーションを作るのに使う。
    static var appID: String {
        Bundle.main.object(forInfoDictionaryKey: "InklingAppAttestAppID") as? String ?? ""
    }
}

/// 受け取る側として中継に登録する中身（PUT /inbox。要件 T-31）。
struct RelayInbox: Codable, Equatable, Sendable {
    var deviceToken: String
    var widgetToken: String?
    /// 通知を出すか（要件 F-4）。切っていれば、中継はアプリを起こすプッシュとウィジェットだけを送る。
    var alerts: Bool
    /// 受け取ってよい相手の鍵の ID。
    var allowed: [String]
}

/// 中継に頼む（要件 T-7・T-14・T-15・T-31・T-38）。
/// 宛先は相手の App Attest の鍵の ID。通るのは用件・グループの ID・記録の名前だけ（要件 T-8）。
/// 頼みは1つずつ順に送る（App Attest のカウンタが、送った順に中継へ届くように）。
/// うまくいかなかった知らせは送り直さない。iCloud の知らせ（CKSyncEngine）が、遅れても届けるため。
/// 時刻を決めた一枚の予約だけは、預けられなかった宛先を返し、CloudSync があとで預け直す（その時刻の知らせは iCloud では来ないため）。
actor RelayClient {
    static let shared = RelayClient()

    private let base: URL?
    private let session: URLSession
    private let defaults: UserDefaults
    private let log = Logger(subsystem: "com.iam74k4.Inkling", category: "Relay")

    private var deviceToken: String?
    private var allowed: [String]?
    /// 前に登録した中身。変わったときだけ登録し直す（アプリを開いたときは一度だけ登録し直す）。
    private var registered: RelayInbox?
    private var registeredThisLaunch = false
    /// 頼みを順に送るための、いちばん後ろの頼み。
    private var tail: Task<Void, Never>?
    /// 鍵を中継に登録できたときに呼ぶ（AppDelegate が、鍵の ID を Device の記録に載せる。要件 T-3）。
    /// 起動のときに中継へ届かなかった・途中で鍵を作り直した、という場合も、相手にすぐ伝わるように。
    private var keyObserver: (@Sendable (String) async -> Void)?

    private static let keyIDKey = "relayKeyID"
    private static let keyHostKey = "relayKeyHost"
    private static let inboxKey = "relayInbox"
    private static let registerFailuresKey = "relayRegisterFailures"
    private static let registerFailedAtKey = "relayRegisterFailedAt"
    static let alertsKey = "relayAlerts"

    init(base: URL? = RelayConfig.baseURL, session: URLSession = .shared, defaults: UserDefaults = .standard) {
        self.base = base
        self.session = session
        self.defaults = defaults
        registered = defaults.data(forKey: Self.inboxKey).flatMap { try? JSONDecoder().decode(RelayInbox.self, from: $0) }
    }

    var isEnabled: Bool { base != nil && RelaySigner.isAvailable }

    // MARK: 始める

    /// 鍵を用意して中継に登録し、鍵の ID を返す（Device の記録に載せて、相手に渡す。要件 T-3）。
    /// 中継を使わないとき・用意できなかったときは nil。
    func prepare() async -> String? {
        guard isEnabled else { return nil }
        return await serial { await self.ensureKey() }
    }

    /// 鍵を登録できたときに呼ぶ先を決める（AppDelegate。要件 T-3）。
    func observeKey(_ observer: @escaping @Sendable (String) async -> Void) {
        keyObserver = observer
    }

    // MARK: 受け取る側の登録（要件 T-31）

    /// 通知とアプリを起こすプッシュのトークン（AppDelegate）。
    func setDeviceToken(_ token: Data) async {
        deviceToken = token.map { String(format: "%02x", $0) }.joined()
        await syncInbox()
    }

    /// 受け取ってよい相手（つながっているグループの、相手の鍵の ID）。空なら登録を取り消す（解除）。
    func setAllowed(_ keys: [String]) async {
        allowed = Array(Set(keys)).sorted()
        await syncInbox()
    }

    /// 通知を出すか（設定の切り替えと、iOS の通知の許可。要件 F-4）。
    func setAlerts(_ on: Bool) async {
        defaults.set(on, forKey: Self.alertsKey)
        await syncInbox()
    }

    /// いまの中身で登録し直す（アプリが前に出たとき。ウィジェットのトークンが変わっていれば渡す）。
    func syncInbox() async {
        guard isEnabled, let allowed else { return }
        let alerts = defaults.object(forKey: Self.alertsKey) as? Bool ?? true
        let desired: RelayInbox? = if allowed.isEmpty {
            nil
        } else if let deviceToken {
            RelayInbox(deviceToken: deviceToken, widgetToken: SharedStore.loadWidgetToken()?.token, alerts: alerts, allowed: allowed)
        } else {
            // トークンがまだ届いていない。届いたら（setDeviceToken）登録する。
            registered
        }
        if desired == registered, registeredThisLaunch || desired == nil { return }
        await serial {
            await self.applyInbox(desired)
        }
    }

    private func applyInbox(_ desired: RelayInbox?) async {
        if let desired {
            guard await request("PUT", "/inbox", body: desired).status == 200 else { return }
        } else {
            let status = await request("DELETE", "/inbox", body: Optional<RelayInbox>.none).status
            guard status == 200 else { return }
        }
        registered = desired
        registeredThisLaunch = true
        if let desired, let data = try? JSONEncoder().encode(desired) {
            defaults.set(data, forKey: Self.inboxKey)
        } else {
            defaults.removeObject(forKey: Self.inboxKey)
        }
    }

    // MARK: 知らせ（要件 T-7・T-38）

    private struct NotifyBody: Encodable {
        let to: [String]
        let kind: String
        let group: String
        let record: String
    }

    private struct ScheduleBody: Encodable {
        let to: [String]
        let group: String
        let record: String
        /// 届ける時刻（1970 年からのミリ秒）。取り消しでは無い。
        let at: Int64?
    }

    /// 投函・スタンプ・取り消し・解除を、相手の端末に知らせてもらう。iCloud への保存と同時に呼ぶ（要件 R-5）。
    /// 届かなかった宛先があっても送り直さない（iCloud の知らせが遅れて追いつく）。
    func notify(_ kind: RelayNote.Kind, groupID: UUID, record: String, to keys: [String]) async {
        guard isEnabled, !keys.isEmpty else { return }
        let body = NotifyBody(to: keys, kind: kind.rawValue, group: groupID.uuidString, record: record)
        await serial { _ = await self.request("POST", "/notify", body: body) }
    }

    /// 時刻を決めて送った一枚の知らせを、その時刻まで中継に預ける（要件 T-38）。
    /// 預けられなかった宛先を返す（相手の箱がまだ無い・まだ受け取ってよい相手になっていない・中継に届かなかった、など）。
    /// 予約は iCloud の知らせでは追いつかないので、呼んだ側（CloudSync）が控えて、あとで預け直す。
    func schedule(groupID: UUID, record: String, at date: Date, to keys: [String]) async -> [String] {
        guard isEnabled, !keys.isEmpty else { return [] }
        let body = ScheduleBody(to: keys, group: groupID.uuidString, record: record, at: Int64(date.timeIntervalSince1970 * 1000))
        let (status, reply) = await serial { await self.request("POST", "/schedule", body: body) }
        return Self.unsettled(status: status, reply: reply, keys: keys)
    }

    /// 時刻を決めて送った一枚を取り消したら、予約も消す（要件 T-38）。
    func unschedule(groupID: UUID, record: String, to keys: [String]) async {
        guard isEnabled, !keys.isEmpty else { return }
        let body = ScheduleBody(to: keys, group: groupID.uuidString, record: record, at: nil)
        await serial { _ = await self.request("DELETE", "/schedule", body: body) }
    }

    /// 中継が預かった（か、時刻が来ていてすぐ送った）ときの返事。ほかは預け直す。
    private static let settledResults: Set<String> = ["scheduled", "sent", "queued", "retrying"]

    /// POST /schedule の返事（202 {"results": {宛先: 結果}}）から、預けられなかった宛先を読む。
    /// 返事が読めない・202 でないときは、全部の宛先を預け直す。
    static func unsettled(status: Int, reply: Data, keys: [String]) -> [String] {
        struct Reply: Decodable { let results: [String: String] }
        guard status == 202, let results = (try? JSONDecoder().decode(Reply.self, from: reply))?.results else { return keys }
        return keys.filter { !settledResults.contains(results[$0] ?? "") }
    }

    // MARK: 鍵（要件 T-15）

    /// 鍵を用意し、まだなら中継に登録する。登録できた鍵の ID を返す。
    private func ensureKey() async -> String? {
        guard let base else { return nil }
        let keyID: String
        if let stored = defaults.string(forKey: Self.keyIDKey) {
            keyID = stored
        } else {
            do {
                keyID = try await RelaySigner.generateKey()
            } catch {
                log.error("鍵を作れませんでした: \(error.localizedDescription, privacy: .public)")
                return nil
            }
            defaults.set(keyID, forKey: Self.keyIDKey)
            defaults.removeObject(forKey: Self.keyHostKey)
        }
        // この中継に登録済みならそのまま使う。中継の場所が変わった（開発用の中継を作り直した、など）ら登録し直す。
        if defaults.string(forKey: Self.keyHostKey) == base.host() { return keyID }
        // 続けて断られているときは、しばらく登録を試さない（App Attest の証明を何度も作らない）。
        let failures = defaults.integer(forKey: Self.registerFailuresKey)
        if let failedAt = defaults.object(forKey: Self.registerFailedAtKey) as? Date,
           Date.now.timeIntervalSince(failedAt) < Self.registerCooldown(failures: failures) {
            return nil
        }
        guard await register(keyID) else {
            defaults.set(failures + 1, forKey: Self.registerFailuresKey)
            defaults.set(Date.now, forKey: Self.registerFailedAtKey)
            return nil
        }
        defaults.removeObject(forKey: Self.registerFailuresKey)
        defaults.removeObject(forKey: Self.registerFailedAtKey)
        defaults.set(base.host(), forKey: Self.keyHostKey)
        keyRegistered(keyID)
        return keyID
    }

    /// 鍵を（作り直して・中継を変えて）登録できた。受け取る側の箱は鍵ごとなので、新しい鍵で登録し直す。
    /// 鍵の ID は、相手に渡すために Device の記録に載せる（要件 T-3）。どちらも頼みの列の後ろに回す（いまの頼みを待たせない）。
    private func keyRegistered(_ keyID: String) {
        registered = nil
        registeredThisLaunch = false
        defaults.removeObject(forKey: Self.inboxKey)
        let observer = keyObserver
        Task {
            await observer?(keyID)
            await self.syncInbox()
        }
    }

    /// 登録に続けて失敗したあと、次に試すまで待つ長さ。1回目の失敗はすぐ試し直す（鍵を作り直した直後など）。
    /// 2回目から 1 分・4 分・16 分…と延ばし、1日で止める。
    static func registerCooldown(failures: Int) -> TimeInterval {
        guard failures >= 2 else { return 0 }
        return min(60 * pow(4, Double(failures - 2)), 24 * 60 * 60)
    }

    private struct ChallengeBody: Encodable { let keyId: String }
    private struct ChallengeReply: Decodable { let challenge: String }
    private struct AttestBody: Encodable {
        let keyId: String
        let attestation: String?
        /// 中継がくれた challenge をそのまま返す。中継は challenge を覚えておかず、自分の署名で確かめる（relay/src/challenge.ts）。
        let challenge: String?
        let devPublicKey: String?
    }

    /// 鍵を中継に登録する。App Attest の証明か、開発用のビルドだけのソフトの鍵。
    private func register(_ keyID: String) async -> Bool {
        guard let base else { return false }
        do {
            let body: AttestBody
            if let devPublicKey = RelaySigner.devPublicKey(keyID) {
                body = AttestBody(keyId: keyID, attestation: nil, challenge: nil, devPublicKey: devPublicKey.base64EncodedString())
            } else {
                let (data, response) = try await post(base.appending(path: "attest/challenge"), body: ChallengeBody(keyId: keyID))
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let text = try? JSONDecoder().decode(ChallengeReply.self, from: data).challenge,
                      let challenge = Data(base64Encoded: text)
                else { return false }
                let attestation = try await RelaySigner.attest(keyID, challenge: challenge)
                body = AttestBody(keyId: keyID, attestation: attestation.base64EncodedString(), challenge: text, devPublicKey: nil)
            }
            let (reply, response) = try await post(base.appending(path: "attest"), body: body)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 || status == 201 { return true }
            // 中継が鍵を受け付けない（別の公開鍵で登録済み・証明が通らない）。次は新しい鍵で始める。
            // challenge が古かった（no-challenge）だけなら、同じ鍵で取り直せばよい。
            if Self.rejectsKey(status: status, reply: reply) { forgetKey() }
            log.error("鍵を登録できませんでした: \(status, privacy: .public)")
        } catch RelaySigner.Failure.invalidKey {
            forgetKey()
        } catch {
            log.error("鍵を登録できませんでした: \(error.localizedDescription, privacy: .public)")
        }
        return false
    }

    /// POST /attest の断りが、鍵そのものを受け付けないものか（invalid・conflict）。no-challenge は鍵のせいではない。
    static func rejectsKey(status: Int, reply: Data) -> Bool {
        guard status == 400 || status == 409 else { return false }
        return (try? JSONDecoder().decode([String: String].self, from: reply))?["result"] != "no-challenge"
    }

    private func forgetKey() {
        if let keyID = defaults.string(forKey: Self.keyIDKey) { RelaySigner.forget(keyID) }
        defaults.removeObject(forKey: Self.keyIDKey)
        defaults.removeObject(forKey: Self.keyHostKey)
    }

    // MARK: 送る

    /// アサーションを付けて頼む。中継が鍵を知らなければ（作り直した中継など）、登録し直して一度だけ送り直す。
    /// 返すのは、返事の番号と本文（届かなかったときは 0 と空）。
    private func request<Body: Encodable>(_ method: String, _ path: String, body: Body?) async -> (status: Int, reply: Data) {
        guard let base else { return (0, Data()) }
        for attempt in 0..<2 {
            guard let keyID = await ensureKey() else { return (0, Data()) }
            do {
                let data = try body.map { try Self.encoder.encode($0) } ?? Data()
                var request = URLRequest(url: base.appending(path: String(path.dropFirst())), timeoutInterval: Self.timeout)
                request.httpMethod = method
                request.httpBody = method == "GET" ? nil : data
                request.setValue("application/json", forHTTPHeaderField: "content-type")
                request.setValue(keyID, forHTTPHeaderField: "x-inkling-key")
                let assertion = try await RelaySigner.assertion(keyID, clientData: Self.clientData(method: method, path: path, body: data))
                request.setValue(assertion.base64EncodedString(), forHTTPHeaderField: "x-inkling-assertion")
                let (reply, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 401, attempt == 0 {
                    switch Self.errorCode(reply) {
                    case "unknown":
                        defaults.removeObject(forKey: Self.keyHostKey)
                        continue
                    case "stale":
                        // カウンタが進んでいない（前の頼みと届く順が入れ替わった）。アサーションを作り直して一度だけ送り直す。
                        continue
                    default:
                        break
                    }
                }
                if !(200..<300).contains(status) {
                    log.error("中継が断りました: \(method, privacy: .public) \(path, privacy: .public) \(status, privacy: .public)")
                }
                return (status, reply)
            } catch RelaySigner.Failure.invalidKey {
                forgetKey()
            } catch {
                log.error("中継に届きませんでした: \(error.localizedDescription, privacy: .public)")
                return (0, Data())
            }
        }
        return (0, Data())
    }

    /// アサーションに結びつける頼みの中身（relay/src/router.ts と同じ形：「メソッド パス\n本文」）。
    static func clientData(method: String, path: String, body: Data) -> Data {
        Data("\(method) \(path)\n".utf8) + body
    }

    /// 中継の断りの理由（{"error": "..."}）。
    static func errorCode(_ data: Data) -> String? {
        (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
    }

    /// 中継の返事を待つ長さ。知らせは急ぎだが、届かなくても iCloud の知らせが追いつく。
    /// 解除（CloudSync.leave）は知らせを待ってから進むので、中継が止まっていても長く待たせない。
    private static let timeout: TimeInterval = 10

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()

    private func post<Body: Encodable>(_ url: URL, body: Body) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.httpMethod = "POST"
        request.httpBody = try Self.encoder.encode(body)
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        return try await session.data(for: request)
    }

    /// 頼みを1つずつ順に動かす。
    private func serial<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        let previous = tail
        let task = Task<T, Never> {
            await previous?.value
            return await work()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }
}

/// 中継への頼みに署名する鍵（要件 T-15）。
/// 本物の端末は App Attest（Secure Enclave の鍵）。シミュレータでは App Attest が使えないので、
/// 開発用のビルドだけ、ソフトの鍵（CryptoKit）で同じ形のアサーションを作る。本番のビルドにこの道は入らない
/// （release.mk の archive が、印の文字列がアプリに無いことを確かめる）。
enum RelaySigner {
    enum Failure: Error {
        case unsupported
        /// 鍵が使えなくなった（端末を移した・アプリを入れ直した、など）。作り直す。
        case invalidKey
    }

    static var isAvailable: Bool {
        if DCAppAttestService.shared.isSupported { return true }
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    static func generateKey() async throws -> String {
        if DCAppAttestService.shared.isSupported {
            return try await mapErrors { try await DCAppAttestService.shared.generateKey() }
        }
        #if DEBUG
        return DevSigner.generateKey()
        #else
        throw Failure.unsupported
        #endif
    }

    static func attest(_ keyID: String, challenge: Data) async throws -> Data {
        let hash = Data(SHA256.hash(data: challenge))
        return try await mapErrors { try await DCAppAttestService.shared.attestKey(keyID, clientDataHash: hash) }
    }

    static func assertion(_ keyID: String, clientData: Data) async throws -> Data {
        #if DEBUG
        if let assertion = DevSigner.assertion(keyID, clientData: clientData) { return assertion }
        #endif
        let hash = Data(SHA256.hash(data: clientData))
        return try await mapErrors { try await DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: hash) }
    }

    /// 開発用のソフトの鍵なら、その公開鍵。App Attest の鍵なら nil。
    static func devPublicKey(_ keyID: String) -> Data? {
        #if DEBUG
        return DevSigner.publicKey(keyID)
        #else
        return nil
        #endif
    }

    static func forget(_ keyID: String) {
        #if DEBUG
        DevSigner.forget(keyID)
        #endif
    }

    /// 鍵を作り直すのは、鍵が使えなくなった（invalidKey）ときだけ。
    /// invalidInput（渡した値がおかしい）などは鍵のせいではないので、作り直しても直らない。作り直すと登録が終わらなくなる。
    private static func mapErrors<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as DCError where Self.isInvalidKey(error.code) {
            throw Failure.invalidKey
        }
    }

    static func isInvalidKey(_ code: DCError.Code) -> Bool {
        code == .invalidKey
    }
}

#if DEBUG
/// シミュレータ向けの抜け道（要件 T-15）。開発用の中継（ALLOW_DEV_KEYS=true）だけが受け付ける。
/// 鍵の ID は App Attest と同じく公開鍵の SHA-256。アサーションも App Attest と同じ形（CBOR の signature と authenticatorData）。
enum DevSigner {
    /// release.mk の archive が「本番のアプリにこの文字列が無い」ことを確かめる印。消したら release.mk も直す。
    static let marker = "INKLING-DEV-SOFTWARE-KEY"
    private static let keyPrefix = "relayDevKey."
    private static let counterPrefix = "relayDevCounter."

    static func generateKey() -> String {
        let key = P256.Signing.PrivateKey()
        let keyID = Data(SHA256.hash(data: key.publicKey.x963Representation)).base64EncodedString()
        UserDefaults.standard.set(key.rawRepresentation, forKey: keyPrefix + keyID)
        UserDefaults.standard.set(marker, forKey: "relayDevMarker")
        return keyID
    }

    static func publicKey(_ keyID: String) -> Data? {
        privateKey(keyID)?.publicKey.x963Representation
    }

    static func forget(_ keyID: String) {
        UserDefaults.standard.removeObject(forKey: keyPrefix + keyID)
        UserDefaults.standard.removeObject(forKey: counterPrefix + keyID)
    }

    static func assertion(_ keyID: String, clientData: Data) -> Data? {
        guard let key = privateKey(keyID) else { return nil }
        let counter = UInt32(UserDefaults.standard.integer(forKey: counterPrefix + keyID) + 1)
        UserDefaults.standard.set(Int(counter), forKey: counterPrefix + keyID)
        let authData = Self.authenticatorData(appID: RelayConfig.appID, counter: counter)
        let nonce = Data(SHA256.hash(data: authData + Data(SHA256.hash(data: clientData))))
        guard let signature = try? key.signature(for: nonce) else { return nil }
        return Self.assertionCBOR(signature: signature.derRepresentation, authenticatorData: authData)
    }

    /// rpIdHash（32）・flags（1）・counter（4。ビッグエンディアン）。
    static func authenticatorData(appID: String, counter: UInt32) -> Data {
        var data = Data(SHA256.hash(data: Data(appID.utf8)))
        data.append(0x40)
        withUnsafeBytes(of: counter.bigEndian) { data.append(contentsOf: $0) }
        return data
    }

    /// {"signature": バイト列, "authenticatorData": バイト列} の CBOR。
    static func assertionCBOR(signature: Data, authenticatorData: Data) -> Data {
        var out = Data([0xa2])
        for (key, value) in [("signature", signature), ("authenticatorData", authenticatorData)] {
            out.append(contentsOf: head(major: 3, length: key.utf8.count))
            out.append(contentsOf: Data(key.utf8))
            out.append(contentsOf: head(major: 2, length: value.count))
            out.append(value)
        }
        return out
    }

    private static func head(major: UInt8, length: Int) -> [UInt8] {
        if length < 24 { return [major << 5 | UInt8(length)] }
        if length < 0x100 { return [major << 5 | 24, UInt8(length)] }
        return [major << 5 | 25, UInt8(length >> 8), UInt8(length & 0xff)]
    }

    private static func privateKey(_ keyID: String) -> P256.Signing.PrivateKey? {
        UserDefaults.standard.data(forKey: keyPrefix + keyID).flatMap { try? P256.Signing.PrivateKey(rawRepresentation: $0) }
    }
}
#endif
