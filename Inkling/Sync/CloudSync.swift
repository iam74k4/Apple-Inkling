import CloudKit
import Foundation
import OSLog
import WidgetKit

extension Notification.Name {
    /// iCloud から一枚・グループ・状態が変わったとき。画面はこれを受けて読み直す。
    static let cloudDidChange = Notification.Name("InklingCloudDidChange")
}

/// iCloud の状態（画面に出すため）。
enum CloudStatus: Sendable, Equatable {
    case checking
    case available
    case noAccount
    case restricted
    case unavailable
}

/// 画面に渡す写し。
struct CloudSnapshot: Sendable {
    var status: CloudStatus = .checking
    var me: String?
    var groups: [CloudGroup] = []
    /// 一度だけ出す知らせ（相手が解除した、など）。
    var notice: String?
    var lastError: String?
}

/// 名前と、置いているウィジェットの寸法と、朝の時刻。相手に Device の記録で渡す（要件 T-3・D-2・F-21）。
/// 朝の時刻とタイムゾーンは後から足したので、前の形の控えには無い。
struct CloudProfile: Codable, Sendable, Equatable {
    var name: String
    var widgetSizes: [String: WidgetSizeRecord]
    var morningMinutes: Int?
    var timeZone: String?
}

enum CloudSyncError: LocalizedError {
    case notAvailable
    case otherApp
    case unknownLink
    case alreadyPaired
    case groupFull
    case ownLink
    case noName

    var errorDescription: String? {
        switch self {
        case .notAvailable: "iCloud にサインインしてください。"
        case .otherApp: "Inkling のリンクではありません。"
        case .unknownLink: "このリンクは使えません。新しいリンクを作ってもらってください。"
        case .alreadyPaired: "もう相手とつながっています。新しく始めるには、先に解除してください。"
        case .groupFull: "このリンクは、もう使われています。"
        case .ownLink: "自分で作ったリンクです。相手に送ってください。"
        case .noName: "先に名前を入れてください。"
        }
    }
}

/// iCloud の共有ゾーンとの同期（要件 T-2）。
/// 自分が作ったゾーンは自分のデータベース、招かれたゾーンは共有のデータベースにあり、CKSyncEngine を1つずつ置く。
/// 一枚の中身はこの端末の綴り（HistoryStore）に写し、ウィジェットの一枚（WidgetFeed）を選び直す。
actor CloudSync: CKSyncEngineDelegate {
    static let shared = CloudSync()

    private let container: CKContainer?
    private let history: HistoryStore?
    private let reactions: ReactionStore?
    private let groupStore: GroupStore?
    /// 送れなかった一枚の印（綴りの画面が読む）。
    private let failed: FailedSends?
    private let directory: URL?
    private let deviceID: UUID
    private let log = Logger(subsystem: "com.iam74k4.Inkling", category: "CloudSync")

    private var privateEngine: CKSyncEngine?
    private var sharedEngine: CKSyncEngine?
    private var started = false
    private var status: CloudStatus = .checking
    private var me: String?
    /// ゾーンの名前 → グループ。
    private var groups: [String: CloudGroup] = [:]
    /// 「ゾーンの名前/記録の名前」→ サーバーの版の印。書き換える記録（Device）だけ持つ。
    private var systemFields: [String: Data] = [:]
    private var profile: CloudProfile
    /// ゾーンの名前 → そのゾーンの Device に最後に書いた名前と寸法。変わったときだけ書き直す。
    private var savedProfiles: [String: CloudProfile] = [:]
    private var notice: String?
    private var lastError: String?
    /// 自分で解除している途中のゾーンの名前。その間に消えたことが分かっても「相手が解除しました」は出さない。
    private var leaving: Set<String> = []
    /// ウィジェットの ♡ ボタンに最後に渡した手がかり。変わったときだけ書く。
    private var savedContext: CloudContext?

    private static let meKey = "cloudUserRecordName"
    private static let deviceKey = "cloudDeviceID"
    private static let profileKey = "cloudProfile"

    init() {
        if let identifier = Bundle.main.object(forInfoDictionaryKey: "InklingCloudContainer") as? String,
           identifier.hasPrefix("iCloud.") {
            container = CKContainer(identifier: identifier)
        } else {
            container = nil
        }
        history = .standard
        reactions = .standard
        groupStore = .standard
        failed = .standard
        directory = CloudFiles.directory
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: Self.deviceKey).flatMap(UUID.init(uuidString:)) {
            deviceID = stored
        } else {
            deviceID = UUID()
            defaults.set(deviceID.uuidString, forKey: Self.deviceKey)
        }
        me = defaults.string(forKey: Self.meKey)
        profile = defaults.data(forKey: Self.profileKey).flatMap { try? JSONDecoder().decode(CloudProfile.self, from: $0) }
            ?? CloudProfile(name: "", widgetSizes: [:])
        for group in GroupStore.standard?.load() ?? [] {
            groups[group.zoneName] = group
        }
        if let directory {
            systemFields = Self.read([String: Data].self, from: directory.appending(path: "system-fields.json")) ?? [:]
            savedProfiles = Self.read([String: CloudProfile].self, from: directory.appending(path: "saved-profiles.json")) ?? [:]
        }
    }

    // MARK: 始める・取りに行く

    /// アプリを開いたときに1回だけ呼ぶ。
    func start() async {
        guard !started, let container else {
            if container == nil { status = .unavailable }
            return
        }
        started = true
        privateEngine = CKSyncEngine(CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: loadState(.private),
            delegate: self
        ))
        sharedEngine = CKSyncEngine(CKSyncEngine.Configuration(
            database: container.sharedCloudDatabase,
            stateSerialization: loadState(.shared),
            delegate: self
        ))
        await refreshAccount()
        await takeReactionOutbox()
    }

    /// アプリが前に出たとき・知らせが届いたときに、待たずに取りに行く（要件 R-1・R-5）。
    func refresh() async {
        guard started else { return }
        await refreshAccount()
        guard status == .available else { return }
        await takeReactionOutbox()
        for engine in [privateEngine, sharedEngine].compactMap({ $0 }) {
            do {
                try await engine.fetchChanges()
            } catch {
                log.error("取りに行けませんでした: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func snapshot() -> CloudSnapshot {
        CloudSnapshot(
            status: status,
            me: me,
            groups: groups.values.sorted { $0.createdAt < $1.createdAt },
            notice: notice,
            lastError: lastError
        )
    }

    func clearNotice() {
        notice = nil
        lastError = nil
    }

    /// 名前とウィジェットの寸法を受け取り、変わっていれば各グループの Device に書く。
    func updateProfile(_ newProfile: CloudProfile) {
        guard newProfile != profile else { return }
        profile = newProfile
        if let data = try? JSONEncoder().encode(newProfile) {
            UserDefaults.standard.set(data, forKey: Self.profileKey)
        }
        enqueueDevices()
    }

    // MARK: 一枚

    /// 投函（要件 R-5）。一枚の ID は投函の前に決まっていて、そのまま記録の名前にする。待たずにすぐ送る。
    /// 送れなかった一枚をもう一度送るときも、これを呼ぶ（「送れなかった」の印を外してから送る）。
    func send(_ doodle: StoredDoodle) async {
        guard let group = group(id: doodle.meta.groupID), let engine = engine(for: group) else { return }
        if failed?.all().contains(doodle.id) == true {
            failed?.remove(doodle.id)
            notify()
        }
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(CloudRecords.doodleRecordID(doodle.id, in: group.zoneID))])
        await sendNow(engine)
    }

    /// 取り消し（要件 F-8）。相手の綴りとウィジェットからも消える。その一枚への返事も一緒に消す。
    func delete(_ doodle: StoredDoodle) async {
        failed?.remove(doodle.id)
        guard let group = group(id: doodle.meta.groupID), let engine = engine(for: group) else { return }
        enqueueDeletion(of: doodle, in: group, engine: engine)
        changed()
        await sendNow(engine)
    }

    /// 自分の絵をまとめて消す（要件 F-9）。ひとり使いの絵はこの端末から、ふたりの絵は iCloud からも消える（相手の画面からも消える）。
    func deleteAllMine() async {
        if started, me == nil { await refreshAccount() }
        var touched: [CKSyncEngine] = []
        for doodle in (history?.all() ?? []) where doodle.meta.isMine(me: me) {
            try? history?.remove(doodle.id)
            failed?.remove(doodle.id)
            if let group = group(id: doodle.meta.groupID), let engine = engine(for: group) {
                enqueueDeletion(of: doodle, in: group, engine: engine)
                if !touched.contains(where: { $0 === engine }) { touched.append(engine) }
            }
        }
        changed()
        for engine in touched { await sendNow(engine) }
    }

    private func enqueueDeletion(of doodle: StoredDoodle, in group: CloudGroup, engine: CKSyncEngine) {
        var recordIDs = [CloudRecords.doodleRecordID(doodle.id, in: group.zoneID)]
        for reaction in reactions?.all() ?? [] where reaction.doodleID == doodle.id {
            recordIDs.append(ReactionRecord.recordID(reaction, in: group.zoneID))
        }
        reactions?.removeAll { $0.doodleID == doodle.id }
        engine.state.remove(pendingRecordZoneChanges: recordIDs.map { .saveRecord($0) })
        engine.state.add(pendingRecordZoneChanges: recordIDs.map { .deleteRecord($0) })
    }

    // MARK: 返事（要件 F-5）

    /// スタンプを付ける・外す。一枚・スタンプ・付けた人で記録の名前が決まるので、何度押しても1つ。待たずにすぐ送る。
    func setReaction(_ kind: ReactionKind, on doodle: StoredDoodle, to on: Bool) async {
        guard let me, let group = group(id: doodle.meta.groupID), let engine = engine(for: group) else { return }
        let reaction = StoredReaction(doodleID: doodle.id, kind: kind, fromID: me, groupID: group.id, createdAt: .now)
        apply(ReactionChange(reaction: reaction, added: on, at: .now, sent: false), in: group, engine: engine)
        reactionsChanged(for: [doodle.id])
        await sendNow(engine)
    }

    /// ウィジェットの ♡ ボタン（別のプロセス）が置いていった操作を、写しと iCloud に入れる（要件 T-13・T-26）。
    /// ウィジェットが iCloud に送れていれば写しにだけ入れ、送れていなければここで送る。
    private func takeReactionOutbox() async {
        // 自分が誰か分かるまでは読まずに残す（iCloud にまだつながっていないときに、♡ を捨てないように）。
        guard status == .available, me != nil else { return }
        let pending = ReactionOutbox.pending()
        guard !pending.isEmpty else { return }
        var touched: [CKSyncEngine] = []
        var doodleIDs: Set<UUID> = []
        for (url, change) in pending {
            ReactionOutbox.remove(url)
            guard change.reaction.fromID == me, let group = group(id: change.reaction.groupID), let engine = engine(for: group) else { continue }
            apply(change, in: group, engine: engine)
            doodleIDs.insert(change.reaction.doodleID)
            if !touched.contains(where: { $0 === engine }) { touched.append(engine) }
        }
        reactionsChanged(for: doodleIDs)
        for engine in touched { await sendNow(engine) }
    }

    private func apply(_ change: ReactionChange, in group: CloudGroup, engine: CKSyncEngine) {
        let recordID = ReactionRecord.recordID(change.reaction, in: group.zoneID)
        let plan = ReactionPlan.make(for: change, doodleExists: history?.contains(change.reaction.doodleID) ?? false)
        if plan.keep {
            reactions?.add(change.reaction)
        } else {
            reactions?.remove(id: change.reaction.id)
        }
        // まだ送っていない前の変更は、向きによらず外す。ウィジェットが送り済みのときに、アプリに残っていた逆の変更が
        // あとから送られて、♡ が元に戻らないように（要件 T-13）。
        engine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID), .deleteRecord(recordID)])
        if let save = plan.send {
            engine.state.add(pendingRecordZoneChanges: [save ? .saveRecord(recordID) : .deleteRecord(recordID)])
        }
    }

    /// 返事が変わったとき。画面に知らせ、ウィジェットに出ている一枚の返事なら、ウィジェットの ♡ を描き直させる。
    private func reactionsChanged(for doodleIDs: Set<UUID>) {
        if let latest = SharedStore.doodle(at: .now)?.id, doodleIDs.contains(latest) {
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetPlacement.doodleWidgetKind)
        }
        notify()
    }

    // MARK: 通報（要件 F-9・T-19）

    /// 公開のデータベースに Report を作る。運営は CloudKit Console で見る。送るのは、その絵の画像と、描いた人・一枚の ID だけ（要件 T-28）。
    func report(_ doodle: StoredDoodle, image: Data) async throws {
        try await ensureAvailable()
        guard let container else { throw CloudSyncError.notAvailable }
        let file = FileManager.default.temporaryDirectory.appending(path: "report-\(UUID().uuidString).png")
        do {
            try image.write(to: file, options: .atomic)
            defer { try? FileManager.default.removeItem(at: file) }
            _ = try await container.publicCloudDatabase.save(CloudRecords.report(of: doodle, imageFile: file))
        } catch {
            throw Self.friendly(error)
        }
    }

    // MARK: ふたりで始める（招待・参加・解除）

    /// カップルのグループを作り、招待のリンクを返す。
    /// リンクは一度だけ使えるもの（iOS 18 の one-time URL）。転送されても、最初に参加した1人のほかは入れない（要件 G-7 の考え）。
    func createCouple() async throws -> CloudGroup {
        guard let container, status == .available, me != nil else { throw CloudSyncError.notAvailable }
        guard !profile.name.isEmpty else { throw CloudSyncError.noName }
        if groups.values.contains(where: { $0.kind == .couple && $0.isPaired }) { throw CloudSyncError.alreadyPaired }
        // まだ相手が来ていないグループがあれば、それを使う（リンクを作り直さない。カップルのゾーンが2つにならないように）。
        // リンクをまだ持っていなければ（別の端末で作った、など）、共有の記録を取り直す。取れなければ、そのゾーンは閉じて作り直す。
        if let waiting = groups.values.first(where: { $0.kind == .couple && $0.isOwner && !$0.isPaired }) {
            if waiting.shareURL != nil { return waiting }
            let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: waiting.zoneID)
            do {
                if let share = try await container.privateCloudDatabase.record(for: shareID) as? CKShare,
                   let url = Self.inviteURL(in: share),
                   var current = groups[waiting.zoneName] {
                    current.shareURL = url
                    groups[current.zoneName] = current
                    saveGroups()
                    notify()
                    return current
                }
            } catch where Self.isGone(error) {
                // ゾーンか共有の記録が無い。下で閉じて作り直す。
            } catch {
                // つながらない・混んでいるなどでは、待っている招待を消さない（相手がいま参加しようとしているかもしれない）。
                throw Self.friendly(error)
            }
            try? await leave(waiting.id)
        }
        var group = CloudGroup(id: UUID(), kind: .couple, ownerName: CKCurrentUserDefaultName, createdAt: .now)
        let database = container.privateCloudDatabase
        do {
            let zone = CKRecordZone(zoneID: group.zoneID)
            let zoneResult = try await database.modifyRecordZones(saving: [zone], deleting: [])
            if case .failure(let error)? = zoneResult.saveResults[zone.zoneID] { throw error }

            let share = CKShare(recordZoneID: group.zoneID)
            share[CKShare.SystemFieldKey.title] = "Inkling"
            share.publicPermission = .none
            let invitee = CKShare.Participant.oneTimeURLParticipant()
            invitee.permission = .readWrite
            share.addParticipant(invitee)
            let shareResult = try await database.modifyRecords(saving: [share], deleting: [])
            guard case .success(let saved)? = shareResult.saveResults[share.recordID], let savedShare = saved as? CKShare else {
                if case .failure(let error)? = shareResult.saveResults[share.recordID] { throw error }
                throw CloudSyncError.unknownLink
            }
            group.shareURL = Self.inviteURL(in: savedShare)
        } catch {
            throw Self.friendly(error)
        }
        groups[group.zoneName] = group
        enqueueDevice(for: group)
        saveGroups()
        notify()
        if let engine = engine(for: group) { await sendNow(engine) }
        return group
    }

    /// 貼り付けた招待のリンクで参加する（シミュレータや、リンクを開いても参加の画面が出ないときの道）。
    func accept(url: URL) async throws {
        try await ensureAvailable()
        guard let container else { throw CloudSyncError.notAvailable }
        let metadata: CKShare.Metadata
        do {
            metadata = try await container.shareMetadata(for: url)
        } catch {
            throw Self.friendly(error)
        }
        try await accept(metadata)
    }

    /// 招待を受け入れる（要件 T-27）。リンクを開いたとき（シーンのデリゲート）と、貼り付けたときの両方から呼ぶ。
    func accept(_ metadata: CKShare.Metadata) async throws {
        do {
            try await acceptMetadata(metadata)
            lastError = nil
        } catch {
            let friendly = Self.friendly(error)
            lastError = friendly.localizedDescription
            notify()
            throw friendly
        }
    }

    private func acceptMetadata(_ metadata: CKShare.Metadata) async throws {
        try await ensureAvailable()
        guard let container else { throw CloudSyncError.notAvailable }
        guard metadata.containerIdentifier == container.containerIdentifier else { throw CloudSyncError.otherApp }
        guard !profile.name.isEmpty else { throw CloudSyncError.noName }
        let zoneID = metadata.share.recordID.zoneID
        guard let group = groups[zoneID.zoneName] ?? CloudGroup(zoneID: zoneID) else { throw CloudSyncError.unknownLink }
        if metadata.participantRole == .owner { throw CloudSyncError.ownLink }
        if groups.values.contains(where: { $0.kind == group.kind && $0.isPaired && $0.zoneName != zoneID.zoneName }) {
            throw CloudSyncError.alreadyPaired
        }
        if metadata.participantStatus != .accepted {
            let others = metadata.share.participants.filter { $0.role != .owner && $0.acceptanceStatus == .accepted }
            if others.count >= group.kind.maxMembers - 1 { throw CloudSyncError.groupFull }
            _ = try await container.accept(metadata)
        }
        // 自分が作って相手を待っていたグループは、もう要らないので閉じる。
        for waiting in groups.values where waiting.kind == group.kind && waiting.isOwner && !waiting.isPaired {
            try? await leave(waiting.id)
        }
        // 待っている間に、取りに行った結果（相手の Device など）が入っていることがあるので、いまの形を読み直してから書く。
        var current = groups[group.zoneName] ?? group
        current.pairedAt = current.pairedAt ?? .now
        groups[current.zoneName] = current
        enqueueDevice(for: current)
        saveGroups()
        notify()
        if let sharedEngine {
            try? await sharedEngine.fetchChanges()
            await sendNow(sharedEngine)
        }
    }

    /// 解除（要件 T-18）。ふたりの端末と iCloud から全部の一枚が消える。
    /// 作った人はゾーンごと消す。参加した人は、ゾーンの一枚を消してから共有を抜ける（作った人のアプリが、相手が抜けたのを見てゾーンを消す）。
    func leave(_ groupID: UUID) async throws {
        guard let container, let group = group(id: groupID) else { return }
        leaving.insert(group.zoneName)
        defer { leaving.remove(group.zoneName) }
        do {
            if group.isOwner {
                let result = try await container.privateCloudDatabase.modifyRecordZones(saving: [], deleting: [group.zoneID])
                if case .failure(let error)? = result.deleteResults[group.zoneID], !Self.isGone(error) { throw error }
            } else {
                let database = container.sharedCloudDatabase
                let doodleIDs = (history?.all() ?? [])
                    .filter { $0.meta.groupID == group.id }
                    .map { CloudRecords.doodleRecordID($0.id, in: group.zoneID) }
                if !doodleIDs.isEmpty {
                    _ = try? await database.modifyRecords(saving: [], deleting: doodleIDs, atomically: false)
                }
                let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: group.zoneID)
                do {
                    _ = try await database.deleteRecord(withID: shareID)
                } catch where Self.isGone(error) {}
            }
        } catch {
            throw Self.friendly(error)
        }
        removeGroup(group.zoneName, notice: nil)
    }

    // MARK: CKSyncEngineDelegate

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        let scope = syncEngine.database.databaseScope
        switch event {
        case .stateUpdate(let update):
            saveState(update.stateSerialization, scope: scope)

        case .accountChange(let change):
            await handleAccountChange(change)

        case .fetchedDatabaseChanges(let changes):
            for modification in changes.modifications where groups[modification.zoneID.zoneName] == nil {
                if let group = CloudGroup(zoneID: modification.zoneID) {
                    groups[group.zoneName] = group
                    enqueueDevice(for: group)
                }
            }
            for deletion in changes.deletions {
                let isOwner = groups[deletion.zoneID.zoneName]?.isOwner ?? false
                removeGroup(deletion.zoneID.zoneName, notice: SendFailure.zoneGoneNotice(isOwner: isOwner))
            }
            saveGroups()
            notify()

        case .fetchedRecordZoneChanges(let changes):
            for modification in changes.modifications {
                apply(modification.record)
            }
            var reacted: Set<UUID> = []
            for modification in changes.modifications where modification.record.recordType == CloudRecords.reactionType {
                if let id = (modification.record[ReactionRecord.Field.doodleID] as? String).flatMap(UUID.init(uuidString:)) { reacted.insert(id) }
            }
            for deletion in changes.deletions {
                switch deletion.recordType {
                case CloudRecords.doodleType:
                    if let id = CloudRecords.doodleID(of: deletion.recordID) {
                        try? history?.remove(id)
                        reactions?.removeAll { $0.doodleID == id }
                    }
                case CloudRecords.reactionType:
                    let name = deletion.recordID.recordName
                    if let reaction = reactions?.all().first(where: { $0.id == name }) { reacted.insert(reaction.doodleID) }
                    reactions?.remove(id: name)
                default:
                    break
                }
            }
            // 綴りに無い一枚への返事は残さない（消した一枚に、あとから相手のウィジェットの ♡ が届いた、など）。
            if let history {
                reactions?.removeAll { !history.contains($0.doodleID) }
            }
            saveGroups()
            saveSystemFields()
            changed()
            if !reacted.isEmpty { reactionsChanged(for: reacted) }

        case .sentRecordZoneChanges(let sent):
            handleSent(sent, engine: syncEngine)

        case .sentDatabaseChanges(let sent):
            for zoneID in sent.deletedZoneIDs {
                removeGroup(zoneID.zoneName, notice: nil)
            }
            for failure in sent.failedZoneSaves {
                log.error("ゾーンを作れませんでした: \(failure.error.localizedDescription, privacy: .public)")
            }

        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        var records: [CKRecord.ID: CKRecord] = [:]
        var dropped: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in pending {
            guard case .saveRecord(let recordID) = change else { continue }
            if let record = makeRecord(for: recordID) {
                records[recordID] = record
            } else {
                dropped.append(change)
            }
        }
        if !dropped.isEmpty { syncEngine.state.remove(pendingRecordZoneChanges: dropped) }
        let prepared = records
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending.filter { change in
            if case .saveRecord(let id) = change { return prepared[id] != nil }
            return true
        }) { recordID in
            prepared[recordID]
        }
    }

    // MARK: 受け取った変更

    /// グループは、取りに行ったゾーン（fetchedDatabaseChanges）と参加（accept）でだけ作る。
    /// 知らないゾーンの記録は捨てる（消したばかりのグループが、同じ取り込みの残りの記録で作り直されないように）。
    private func apply(_ record: CKRecord) {
        guard var group = groups[record.recordID.zoneID.zoneName] else { return }
        switch record.recordType {
        case CloudRecords.doodleType:
            // 取り消して、まだ iCloud から消し終えていない一枚は、取り込み直さない。
            if !isPendingDeletion(record.recordID), let doodle = CloudRecords.doodle(from: record, groupID: group.id, me: me) {
                try? history?.add(doodle)
            }
        case CloudRecords.deviceType:
            systemFields[fieldKey(record.recordID)] = CloudRecords.systemFields(of: record)
            if let member = CloudRecords.member(from: record) {
                group.upsert(member)
            }
        case CloudRecords.reactionType:
            if let reaction = ReactionRecord.reaction(from: record, groupID: group.id) {
                reactions?.add(reaction)
            }
        case CKRecord.SystemType.share:
            if let share = record as? CKShare {
                if applyShare(share, to: &group) { return }
            }
        default:
            break
        }
        groups[group.zoneName] = group
    }

    /// 共有の記録（作った人の側）。相手が参加したか、抜けたかを見る。
    /// 抜けたなら true を返す（ゾーンを消し始めたので、グループはもう残さない）。
    private func applyShare(_ share: CKShare, to group: inout CloudGroup) -> Bool {
        let others = share.participants.filter { $0.role != .owner }
        let accepted = others.filter { $0.acceptanceStatus == .accepted }
        if !accepted.isEmpty {
            if group.pairedAt == nil { group.pairedAt = .now }
            group.shareURL = nil
            return false
        }
        if group.isOwner, group.isPaired {
            // 一度つながった相手が抜けた（要件 T-18）。ふたりとも全部消えるように、ゾーンごと消す。
            groups[group.zoneName] = group
            privateEngine?.state.add(pendingDatabaseChanges: [.deleteZone(group.zoneID)])
            removeGroup(group.zoneName, notice: "相手が解除しました。")
            return true
        }
        if group.isOwner, group.shareURL == nil {
            group.shareURL = Self.inviteURL(in: share)
        }
        return false
    }

    private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, engine: CKSyncEngine) {
        for record in sent.savedRecords {
            let zoneName = record.recordID.zoneID.zoneName
            if record.recordType == CloudRecords.deviceType {
                systemFields[fieldKey(record.recordID)] = CloudRecords.systemFields(of: record)
                if let member = CloudRecords.member(from: record), var group = groups[zoneName] {
                    group.upsert(member)
                    groups[zoneName] = group
                    savedProfiles[zoneName] = CloudProfile(name: member.name, widgetSizes: member.widgetSizes, morningMinutes: member.morningMinutes, timeZone: member.timeZone)
                }
            } else if record.recordType == CloudRecords.doodleType, let group = groups[zoneName],
                      let id = CloudRecords.doodleID(of: record.recordID) {
                failed?.remove(id)
                // サーバーが付けた作成日時に置き換える（要件 T-25）。
                // 送っている間に取り消した一枚は書き戻さない（取り消した絵が綴りに戻らないように）。
                if history?.contains(id) == true, !isPendingDeletion(record.recordID),
                   let doodle = CloudRecords.doodle(from: record, groupID: group.id, me: me) {
                    try? history?.add(doodle)
                }
            }
        }
        var retry: [CKSyncEngine.PendingRecordZoneChange] = []
        for failure in sent.failedRecordSaves {
            let recordID = failure.record.recordID
            let zoneName = recordID.zoneID.zoneName
            switch SendFailure.classify(failure.error.code) {
            case .conflict:
                if let server = failure.error.serverRecord {
                    if server.recordType == CloudRecords.deviceType {
                        // 版の印を新しくして、こちらの名前と寸法で書き直す。
                        systemFields[fieldKey(recordID)] = CloudRecords.systemFields(of: server)
                        retry.append(.saveRecord(recordID))
                    } else if server.recordType != CloudRecords.doodleType
                                || CloudRecords.doodleID(of: server.recordID).map({ history?.contains($0) == true }) == true {
                        apply(server)
                    }
                }
            case .unknownItem:
                systemFields[fieldKey(recordID)] = nil
                if CloudRecords.isDevice(recordID) { retry.append(.saveRecord(recordID)) }
            case .zoneGone:
                removeGroup(zoneName, notice: SendFailure.zoneGoneNotice(isOwner: groups[zoneName]?.isOwner ?? false))
            case .retryLater:
                break // CKSyncEngine があとで送り直す
            case .failed(let message):
                log.error("送れませんでした: \(failure.error.localizedDescription, privacy: .public)")
                lastError = message
                // 一枚なら「送れなかった」の印を付ける。綴りの絵を長押しして、もう一度送れる。
                if let id = CloudRecords.doodleID(of: recordID), history?.contains(id) == true {
                    failed?.insert(id)
                }
            }
        }
        if !retry.isEmpty { engine.state.add(pendingRecordZoneChanges: retry) }
        saveGroups()
        saveSystemFields()
        changed()
    }

    private func handleAccountChange(_ change: CKSyncEngine.Event.AccountChange) async {
        switch change.changeType {
        case .signIn:
            me = nil
            await refreshAccount()
        case .signOut, .switchAccounts:
            // 別の人の iCloud の一枚が残らないように、ふたりの一枚とグループを消す（ひとり使いの一枚は残す）。
            for zoneName in Array(groups.keys) { removeGroup(zoneName, notice: nil) }
            systemFields = [:]
            savedProfiles = [:]
            me = nil
            UserDefaults.standard.removeObject(forKey: Self.meKey)
            saveSystemFields()
            await refreshAccount()
        @unknown default:
            break
        }
    }

    // MARK: 送る記録を作る

    private func makeRecord(for recordID: CKRecord.ID) -> CKRecord? {
        guard let group = groups[recordID.zoneID.zoneName] else { return nil }
        if CloudRecords.isDevice(recordID) {
            guard let me else { return nil }
            let record = systemFields[fieldKey(recordID)].flatMap(CloudRecords.record(fromSystemFields:))
                ?? CKRecord(recordType: CloudRecords.deviceType, recordID: recordID)
            CloudRecords.fill(record, with: CloudRecords.DeviceInfo(
                memberID: me, name: profile.name, widgetSizes: profile.widgetSizes, updatedAt: .now,
                morningMinutes: profile.morningMinutes, timeZone: profile.timeZone
            ))
            return record
        }
        if ReactionRecord.isReaction(recordID) {
            guard let reaction = reactions?.all().first(where: { $0.id == recordID.recordName }), reaction.groupID == group.id else { return nil }
            let record = CKRecord(recordType: CloudRecords.reactionType, recordID: recordID)
            ReactionRecord.fill(record, with: reaction)
            return record
        }
        if let id = CloudRecords.doodleID(of: recordID), var doodle = history?.load(id), doodle.meta.groupID == group.id {
            // 送った時に自分が誰かまだ分からなかった絵は、ここで送り主を入れる（相手の端末で、送り主が分かるように）。
            if doodle.meta.fromID == nil, let me {
                doodle.meta.fromID = me
                try? history?.add(doodle)
            }
            let record = CKRecord(recordType: CloudRecords.doodleType, recordID: recordID)
            CloudRecords.fill(record, with: doodle)
            return record
        }
        return nil
    }

    private func enqueueDevices() {
        for group in groups.values { enqueueDevice(for: group) }
    }

    private func enqueueDevice(for group: CloudGroup) {
        guard me != nil, !profile.name.isEmpty, savedProfiles[group.zoneName] != profile, let engine = engine(for: group) else { return }
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(CloudRecords.deviceRecordID(deviceID, in: group.zoneID))])
    }

    /// その記録を消すのを、まだ送っていないか（取り消したばかり）。
    private func isPendingDeletion(_ recordID: CKRecord.ID) -> Bool {
        [privateEngine, sharedEngine].compactMap { $0 }.contains { engine in
            engine.state.pendingRecordZoneChanges.contains { change in
                if case .deleteRecord(let id) = change { return id == recordID }
                return false
            }
        }
    }

    private func sendNow(_ engine: CKSyncEngine) async {
        do {
            try await engine.sendChanges()
        } catch {
            // 届かなかった分は CKSyncEngine が持っていて、つながったら送り直す。
            log.error("すぐには送れませんでした: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: グループ

    private func group(id: UUID?) -> CloudGroup? {
        guard let id else { return nil }
        return groups.values.first { $0.id == id }
    }

    private func engine(for group: CloudGroup) -> CKSyncEngine? {
        group.isOwner ? privateEngine : sharedEngine
    }

    private func removeGroup(_ zoneName: String, notice newNotice: String?) {
        guard let group = groups.removeValue(forKey: zoneName) else { return }
        history?.removeAll(groupID: group.id)
        reactions?.removeAll { $0.groupID == group.id }
        systemFields = systemFields.filter { !$0.key.hasPrefix(zoneName + "/") }
        savedProfiles[zoneName] = nil
        for engine in [privateEngine, sharedEngine].compactMap({ $0 }) {
            let stale = engine.state.pendingRecordZoneChanges.filter { change in
                switch change {
                case .saveRecord(let id), .deleteRecord(let id): id.zoneID.zoneName == zoneName
                @unknown default: false
                }
            }
            if !stale.isEmpty { engine.state.remove(pendingRecordZoneChanges: stale) }
        }
        if group.isPaired, let newNotice, !leaving.contains(zoneName) { notice = newNotice }
        saveGroups()
        saveSystemFields()
        changed()
    }

    // MARK: iCloud の状態

    /// リンクを開いてアプリが起きた直後でも使えるように、始めていなければ始め、状態を確かめる。
    private func ensureAvailable() async throws {
        if !started { await start() }
        if status != .available || me == nil { await refreshAccount() }
        guard status == .available, me != nil else { throw CloudSyncError.notAvailable }
    }

    private func refreshAccount() async {
        guard let container else { return }
        do {
            switch try await container.accountStatus() {
            case .available:
                status = .available
                if me == nil {
                    me = try await container.userRecordID().recordName
                    UserDefaults.standard.set(me, forKey: Self.meKey)
                }
                enqueueDevices()
            case .noAccount:
                status = .noAccount
            case .restricted:
                status = .restricted
            default:
                status = .unavailable
            }
        } catch {
            log.error("iCloud の状態を確かめられませんでした: \(error.localizedDescription, privacy: .public)")
            status = .unavailable
        }
        saveCloudContext()
        notify()
    }

    // MARK: 知らせる

    /// 一枚が変わったとき。ウィジェットの一枚を選び直し、画面に知らせる。
    private func changed() {
        WidgetFeed.refresh(groups: Array(groups.values), me: me, store: history)
        notify()
    }

    private func notify() {
        Task { @MainActor in
            NotificationCenter.default.post(name: .cloudDidChange, object: nil)
        }
    }

    // MARK: 保存

    private func fieldKey(_ recordID: CKRecord.ID) -> String {
        "\(recordID.zoneID.zoneName)/\(recordID.recordName)"
    }

    private func stateURL(_ scope: CKDatabase.Scope) -> URL? {
        directory?.appending(path: scope == .shared ? "state-shared.json" : "state-private.json")
    }

    private func loadState(_ scope: CKDatabase.Scope) -> CKSyncEngine.State.Serialization? {
        guard let url = stateURL(scope) else { return nil }
        return Self.read(CKSyncEngine.State.Serialization.self, from: url)
    }

    private func saveState(_ state: CKSyncEngine.State.Serialization, scope: CKDatabase.Scope) {
        guard let url = stateURL(scope) else { return }
        Self.write(state, to: url)
    }

    private func saveGroups() {
        try? groupStore?.save(groups.values.sorted { $0.createdAt < $1.createdAt })
        saveCloudContext()
    }

    /// ウィジェットの ♡ ボタンが iCloud に直に書くための手がかりを App Group に置く（変わったときだけ）。
    private func saveCloudContext() {
        let context = CloudContext(
            me: me,
            zones: groups.values
                .filter(\.isPaired)
                .map { CloudContext.Zone(groupID: $0.id, zoneName: $0.zoneName, ownerName: $0.ownerName) }
                .sorted { $0.zoneName < $1.zoneName }
        )
        guard context != savedContext else { return }
        savedContext = context
        SharedStore.saveCloudContext(context)
    }

    private func saveSystemFields() {
        guard let directory else { return }
        Self.write(systemFields, to: directory.appending(path: "system-fields.json"))
        Self.write(savedProfiles, to: directory.appending(path: "saved-profiles.json"))
    }

    private static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func write<T: Encodable>(_ value: T, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    // MARK: 小さな道具

    /// まだ誰も使っていない一度だけのリンク。無ければ、ふつうのリンク。
    private static func inviteURL(in share: CKShare) -> URL? {
        if let pending = share.participants.first(where: { $0.role != .owner && $0.acceptanceStatus == .pending }),
           let url = share.oneTimeURL(for: pending.participantID) {
            return url
        }
        return share.url
    }

    private static func isGone(_ error: Error) -> Bool {
        guard let error = error as? CKError else { return false }
        return error.code == .unknownItem || error.code == .zoneNotFound || error.code == .userDeletedZone
    }

    /// 画面に出す言葉に直す。
    static func friendly(_ error: Error) -> Error {
        if error is CloudSyncError { return error }
        guard let error = error as? CKError else { return error }
        let message: String = switch error.code {
        case .networkUnavailable, .networkFailure: "インターネットにつながっていません。"
        case .notAuthenticated: "iCloud にサインインしてください。"
        case .quotaExceeded: "iCloud の空きが足りません。"
        case .unknownItem, .participantMayNeedVerification: "このリンクは使えません。新しいリンクを作ってもらってください。"
        // コンテナが無い・権限が無い（開発の設定の誤り）。
        case .badContainer, .missingEntitlement: "iCloud の準備ができていません。"
        case .serviceUnavailable, .requestRateLimited, .zoneBusy: "iCloud が混み合っています。少し待ってから試してください。"
        default: "うまくいきませんでした。もう一度試してください。"
        }
        return NSError(domain: "Inkling", code: error.code.rawValue, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
