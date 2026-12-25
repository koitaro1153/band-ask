import Foundation
import NotifyCore
import UIKit
import UserNotifications

/// 案C の試験: 選択肢の通知を出し、バンドで消された知らせ（customDismissAction）が届くか、何秒で届くかを記録する。
/// アプリが裏や終了状態から起こされても続きが分かるように、質問と記録はファイルに残す。
@MainActor
final class NotifyStore: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = NotifyStore()

    struct Sample: Identifiable {
        let id: String
        let text: String
        let choices: [String]
    }

    static let samples = [
        Sample(id: "2択", text: "明日の打ち合わせは何時にしますか？", choices: ["10時", "14時"]),
        Sample(id: "3択", text: "週末の買い物リストに「牛乳」を追加しますか？", choices: ["追加する", "帰りに通知", "しない"]),
        Sample(id: "4択", text: "レビューの指摘3件をどう進めますか？急ぎは3件目のエラー処理です。",
               choices: ["全部直す", "3件目だけ", "相談したい", "あとで"])
    ]

    @Published private(set) var questions: [ChoiceQuestion] = []
    @Published private(set) var lines: [String] = []
    @Published private(set) var authorization = "未確認"
    @Published private(set) var locationAuthorization = "未確認"
    @Published private(set) var watching = false

    private let center = UNUserNotificationCenter.current()
    private let questionsURL: URL
    private let logURL: URL
    private var sequence = 0
    let watcher = BackgroundWatcher()
    /// 答えが決まったとき（待ち受けモードが Gate に送るのに使う）
    var onAnswered: ((ChoiceQuestion, Int) -> Void)?
    private var watchTask: Task<Void, Never>?
    /// 通知を出している最中の質問（まだ届いていない選択肢を「消えた」と誤って判断しないため）
    private var postingIDs: Set<String> = []

    override init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        questionsURL = documents.appendingPathComponent("questions.json")
        logURL = documents.appendingPathComponent("notifyprobe.log")
        super.init()
        locationAuthorization = watcher.authorizationText
        watcher.onAuthorizationChange = { [weak self] text in
            self?.locationAuthorization = text
            self?.record("位置の許可: \(text)")
        }
        if let data = try? Data(contentsOf: questionsURL),
           let saved = try? JSONDecoder().decode([ChoiceQuestion].self, from: data) {
            questions = saved
        }
        if let text = try? String(contentsOf: logURL, encoding: .utf8) {
            lines = Array(text.split(separator: "\n").suffix(300).map(String.init))
        }
    }

    /// 起動直後に呼ぶ（裏で起こされたときも）
    func launched(_ how: String) {
        center.delegate = self
        // customDismissAction がないと、消されたときの知らせは届かない
        let category = UNNotificationCategory(identifier: ChoiceNotifications.categoryID, actions: [],
                                              intentIdentifiers: [], options: [.customDismissAction])
        center.setNotificationCategories([category])
        record("起動（\(how)）")
    }

    func requestPermission() {
        Task {
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound])
                authorization = granted ? "許可" : "拒否"
            } catch {
                authorization = "エラー"
            }
            record("通知の許可: \(authorization)")
        }
    }

    /// 見張りのための位置の許可。位置は使わない。
    func requestLocationPermission() {
        watcher.requestPermission()
    }

    // MARK: 出す

    func post(_ sample: Sample) {
        sequence += 1
        post(id: "q\(Int(Date().timeIntervalSince1970))-\(sequence % 100)", text: sample.text, choices: sample.choices)
    }

    /// 選択肢の通知を出す（見本も Gate のカードもここを通る。Gate のカードは ID にカードの ID を使う）
    func post(id: String, text: String, choices: [String]) {
        guard !questions.contains(where: { $0.id == id }) else { return }
        let question = ChoiceQuestion(id: id, text: text, choices: choices, postedAt: Date())
        questions.insert(question, at: 0)
        save()
        postingIDs.insert(id)
        startWatching()
        Task {
            for request in ChoiceNotifications.requests(questionID: id, text: text, choices: choices) {
                let content = UNMutableNotificationContent()
                content.title = request.title
                content.body = request.body
                content.threadIdentifier = request.threadIdentifier
                content.categoryIdentifier = ChoiceNotifications.categoryID
                content.sound = .default
                do {
                    try await center.add(UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil))
                } catch {
                    record("通知を出せませんでした \(request.identifier)")
                }
                // 並び順を保つため、少し間をあける
                try? await Task.sleep(for: .milliseconds(400))
            }
            record("出した \(id)（\(choices.count)択）")
            // 出した通知が一覧に並ぶまで少し待ってから見比べの対象にする
            try? await Task.sleep(for: .seconds(1))
            postingIDs.remove(id)
        }
    }

    // MARK: 案1: 答えを待つ間だけ裏で動かし、数秒ごとに見比べる

    /// 前面にいる間に呼ぶ（質問を出したとき、アプリを開いたとき）
    func startWatching() {
        guard watchTask == nil, WatchPlan.shouldWatch(questions, now: Date()) || !postingIDs.isEmpty else { return }
        guard watcher.acquire("watch") else {
            record("見張りを始められません（位置の許可がありません）。アプリを開いたときに見比べます")
            return
        }
        watching = true
        let started = Date()
        record("見張り開始（最大 \(Int(WatchPlan.window / 60)) 分、\(Int(WatchPlan.interval)) 秒ごと）")
        watchTask = Task {
            var reason = "時間切れ"
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(WatchPlan.interval))
                guard !Task.isCancelled else { reason = "止めた"; break }
                await compare(reason: "自動", quiet: true)
                if postingIDs.isEmpty, !WatchPlan.shouldWatch(questions, now: Date()) {
                    reason = questions.contains { $0.decided == nil } ? "時間切れ" : "すべて決まった"
                    break
                }
            }
            watcher.release("watch")
            watching = false
            watchTask = nil
            record("見張り終了（\(reason)、\(Self.seconds(Date().timeIntervalSince(started)))）")
        }
    }

    func stopWatching() {
        watchTask?.cancel()
    }

    // MARK: 消された知らせ

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let identifier = response.notification.request.identifier
        let received = Date()
        Task { @MainActor in
            await self.handle(action: action, identifier: identifier, at: received)
            completionHandler()
        }
    }

    /// 前面にいるときも通知を出す（バンドに届くかも見る）
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    private func handle(action: String, identifier: String, at time: Date) async {
        let state = Self.stateText()
        guard let parsed = ChoiceNotifications.parse(identifier),
              let position = questions.firstIndex(where: { $0.id == parsed.questionID }) else {
            record("知らない通知の知らせ \(identifier)（\(state)）")
            return
        }
        let questionID = parsed.questionID, index = parsed.index
        let mark = ChoiceNotifications.marks[index]
        let delay = time.timeIntervalSince(questions[position].postedAt)
        switch action {
        case UNNotificationDismissActionIdentifier:
            record("消された \(questionID) \(mark)（アプリ: \(state)、出してから \(Self.seconds(delay))）")
            questions[position].dismissed(index: index, at: time, source: .dismissAction)
            save()
            // 「すべて消去」か見分けるため、少し待ってから決める。裏にいる間も続けられるよう時間をもらう
            let task = UIApplication.shared.beginBackgroundTask(withName: "settle")
            try? await Task.sleep(for: .seconds(ChoiceQuestion.settleSeconds + 0.3))
            settle(questionID)
            UIApplication.shared.endBackgroundTask(task)
        case UNNotificationDefaultActionIdentifier:
            record("開かれた \(questionID) \(mark)（アプリ: \(state)）")
        default:
            record("その他の操作 \(action) \(questionID) \(mark)")
        }
    }

    private func settle(_ questionID: String) {
        guard let position = questions.firstIndex(where: { $0.id == questionID }) else { return }
        let wasDecided = questions[position].decided != nil
        let outcome = questions[position].decide(now: Date())
        save()
        guard !wasDecided else { return }
        let question = questions[position]
        switch outcome {
        case .waiting:
            return
        case .answered(let index):
            record("答え \(questionID): \(ChoiceNotifications.marks[index]) \(question.choices[index])")
            // 残りの選択肢を消す（バンドからも消えるかを見る）
            center.removeDeliveredNotifications(withIdentifiers: question.remainingIdentifiers)
            record("残りを消した \(question.remainingIdentifiers.count) 件")
            onAnswered?(question, index)
        case .clearedAll:
            record("すべて消去とみなした \(questionID)（答えにしない）")
        case .ambiguous(let missing):
            record("決められない \(questionID)（消えたもの: \(missing.map { ChoiceNotifications.marks[$0] }.joined(separator: ","))）")
        }
    }

    // MARK: 予備: 表示中の通知と見比べる

    func compareWithDelivered(reason: String) {
        Task { await compare(reason: reason, quiet: false) }
    }

    /// 表示中の通知と見比べ、消えた選択肢を探す。`quiet` のときは変化がなければ記録しない（自動の見比べ用）。
    func compare(reason: String, quiet: Bool) async {
        let delivered = await center.deliveredNotifications()
        var shown: [String: Set<Int>] = [:]
        for notification in delivered {
            if let parsed = ChoiceNotifications.parse(notification.request.identifier) {
                shown[parsed.questionID, default: []].insert(parsed.index)
            }
        }
        let now = Date()
        var changed = false
        for position in questions.indices where WatchPlan.canCompare(questions[position], postingIDs: postingIDs) {
            let before = questions[position].dismissals.count
            questions[position].compare(deliveredIndices: shown[questions[position].id] ?? [], at: now)
            if questions[position].dismissals.count != before {
                changed = true
                let delay = now.timeIntervalSince(questions[position].postedAt)
                record("見比べで消えたものを発見 \(questions[position].id)（\(reason)、アプリ: \(Self.stateText())、出してから \(Self.seconds(delay))）")
                settle(questions[position].id)
            }
        }
        if !changed && !quiet { record("見比べ: 変化なし（\(reason)）") }
        save()
    }

    /// ほかで片付いた質問（Gate の画面で答えた・取り消した）の通知をバンドから消し、一覧から外す
    func withdraw(_ questionID: String, reason: String) {
        guard let position = questions.firstIndex(where: { $0.id == questionID }) else { return }
        let identifiers = questions[position].choices.indices.map { ChoiceNotifications.identifier(questionID: questionID, index: $0) }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        questions.remove(at: position)
        save()
        record("引っ込めた \(questionID)（\(reason)）")
    }

    func clearAll() {
        stopWatching()
        center.removeAllDeliveredNotifications()
        center.removeAllPendingNotificationRequests()
        questions.removeAll()
        save()
        record("全部消して記録の質問を空にした")
    }

    // MARK: 共通

    private func save() {
        if let data = try? JSONEncoder().encode(questions) {
            try? data.write(to: questionsURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func record(_ line: String) {
        let stamped = Self.clock.string(from: Date()) + " " + line
        lines.append(stamped)
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        let data = Data((stamped + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: logURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: logURL, options: [.completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd HH:mm:ss.SSS"
        return formatter
    }()

    static func seconds(_ value: TimeInterval) -> String { String(format: "%.1f秒", value) }

    private static func stateText() -> String {
        switch UIApplication.shared.applicationState {
        case .active: return "前面"
        case .inactive: return "切り替え中"
        case .background: return "裏"
        @unknown default: return "不明"
        }
    }
}
