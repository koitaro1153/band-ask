import Foundation
import NotifyCore

/// 待ち受けモード: オンの間は裏で動き続け、Gate（ai-dev の approvals）から答えていないカードを取りに行く。
/// バンドに出せるカードは選択肢の通知にし、バンドで消された答えを Gate に返す。
/// Gate の URL は iPhone の中にだけ保存する（公開リポジトリには書かない）。本人確認は Tailscale のログイン名で Gate が行う。
@MainActor
final class GateStandby: ObservableObject {
    static let shared = GateStandby(store: .shared)

    private struct Delivery: Codable, Equatable {
        let cardID: String
        let answer: GateBridge.Answer
        var attempts: Int
    }

    /// 保存する状態（アプリが終了しても、送り損ねた答えを次に送れるように）
    private struct Saved: Codable {
        var known: [String: [GateBridge.Answer]] = [:]
        var deliveries: [Delivery] = []
    }

    @Published var urlText: String {
        didSet { UserDefaults.standard.set(urlText, forKey: Self.urlKey) }
    }
    @Published private(set) var enabled = false
    @Published private(set) var startedAt: Date?
    @Published private(set) var lastPollAt: Date?
    @Published private(set) var problem: String?
    @Published private(set) var pendingDeliveries = 0

    private static let urlKey = "gateURL"
    private static let holder = "standby"
    private static let tick: TimeInterval = 3
    private let store: NotifyStore
    private let stateURL: URL
    private let session: URLSession
    private var saved = Saved()
    private var loop: Task<Void, Never>?
    private var delivering = false

    init(store: NotifyStore) {
        self.store = store
        urlText = UserDefaults.standard.string(forKey: Self.urlKey) ?? ""
        stateURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("gate-standby.json")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
        if let data = try? Data(contentsOf: stateURL), let value = try? JSONDecoder().decode(Saved.self, from: data) {
            saved = value
        }
        pendingDeliveries = saved.deliveries.count
        store.onAnswered = { [weak self] question, index in self?.answered(question, index: index) }
    }

    var baseURL: URL? {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    // MARK: オン・オフ

    /// 前面にいるうちに呼ぶ（裏で動き続けるための位置の更新は前面でしか始められない）
    func start() {
        guard !enabled else { return }
        guard baseURL != nil else {
            problem = "Gate の URL を https:// から入れてください"
            return
        }
        guard store.watcher.acquire(Self.holder) else {
            problem = "位置の許可がないため、裏で待ち受けられません"
            store.record("待ち受けを始められません（位置の許可がありません）")
            return
        }
        enabled = true
        problem = nil
        let started = Date()
        startedAt = started
        store.record("待ち受け開始（最大 \(Int(StandbyPlan.maxDuration / 3600)) 時間、\(Int(StandbyPlan.pollInterval)) 秒ごとに Gate を確認）")
        loop = Task { [weak self] in
            var lastPoll = Date.distantPast
            var reason = "止めた"
            while let self, !Task.isCancelled {
                let now = Date()
                guard StandbyPlan.shouldContinue(startedAt: started, now: now) else { reason = "8 時間たった"; break }
                if now.timeIntervalSince(lastPoll) >= StandbyPlan.pollInterval {
                    lastPoll = now
                    await self.poll()
                }
                await self.store.compare(reason: "待ち受け", quiet: true)
                await self.deliver()
                try? await Task.sleep(for: .seconds(Self.tick))
            }
            self?.finish(reason: reason, started: started)
        }
    }

    func stop() {
        loop?.cancel()
    }

    private func finish(reason: String, started: Date) {
        loop = nil
        enabled = false
        startedAt = nil
        store.watcher.release(Self.holder)
        store.record("待ち受け終了（\(reason)、\(NotifyStore.seconds(Date().timeIntervalSince(started)))）")
    }

    // MARK: カードを取る

    private func poll() async {
        guard let base = baseURL else { return }
        do {
            let (data, response) = try await session.data(from: base.appendingPathComponent("api/cards"))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                report(status == 403 ? "Gate に断られました（HTTP 403。Tailscale のログイン名を確認）" : "Gate の応答が HTTP \(status)")
                return
            }
            let cards = try JSONDecoder().decode(GateBridge.CardList.self, from: data).cards
            lastPollAt = Date()
            report(nil)
            apply(cards)
        } catch is DecodingError {
            report("Gate の応答を読めません")
        } catch {
            report("Gate につながりません（Tailscale がオンか確認）")
        }
    }

    private func apply(_ cards: [GateBridge.Card]) {
        let pendingIDs = Set(cards.map(\.id))
        // ほかで片付いたカードは、バンドからも引っ込める
        for id in StandbyPlan.vanished(local: store.questions, gateCardIDs: Set(saved.known.keys), pendingCardIDs: pendingIDs) {
            store.withdraw(id, reason: "Gate でほかに片付いた")
        }
        for question in StandbyPlan.newCards(cards, known: Set(saved.known.keys)) {
            saved.known[question.cardID] = question.answers
            store.post(id: question.cardID, text: question.text, choices: question.choices)
            store.record("Gate のカードをバンドに出した \(question.cardID)")
        }
        // Gate から消え、送る答えも残っていないカードは忘れる
        let sending = Set(saved.deliveries.map(\.cardID))
        saved.known = saved.known.filter { pendingIDs.contains($0.key) || sending.contains($0.key) }
        persist()
    }

    // MARK: 答えを返す

    private func answered(_ question: ChoiceQuestion, index: Int) {
        guard let answers = saved.known[question.id], answers.indices.contains(index) else { return }
        saved.deliveries.removeAll { $0.cardID == question.id }
        saved.deliveries.append(Delivery(cardID: question.id, answer: answers[index], attempts: 0))
        persist()
        Task { await deliver() }
    }

    /// 送り損ねた答えも含めて送る（アプリを開いたときにも呼ぶ）
    func deliver() async {
        guard !delivering, !saved.deliveries.isEmpty, let base = baseURL else { return }
        delivering = true
        defer { delivering = false }
        for delivery in saved.deliveries {
            var request = URLRequest(url: base.appendingPathComponent("api/answers"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let outcome: GateBridge.Delivery
            do {
                request.httpBody = try GateBridge.answerBody(cardID: delivery.cardID, answer: delivery.answer)
                let (data, response) = try await session.data(for: request)
                outcome = GateBridge.delivery(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
            } catch {
                outcome = .retry
            }
            switch outcome {
            case .accepted:
                store.record("Gate に答えを送った \(delivery.cardID)（\(delivery.answer.decision)\(delivery.answer.option.map { " " + $0 } ?? "")）")
                remove(delivery)
            case .settledElsewhere(let why):
                store.record("Gate ではもう決まっていた \(delivery.cardID)（\(why)）")
                remove(delivery)
            case .rejected(let why):
                store.record("Gate に断られた \(delivery.cardID)（\(why)）")
                remove(delivery)
            case .retry:
                if let position = saved.deliveries.firstIndex(of: delivery) {
                    saved.deliveries[position].attempts += 1
                    if saved.deliveries[position].attempts == 1 { store.record("答えを送れません。あとで送り直します \(delivery.cardID)") }
                }
            }
        }
        persist()
    }

    private func remove(_ delivery: Delivery) {
        saved.deliveries.removeAll { $0.cardID == delivery.cardID }
    }

    // MARK: 共通

    private func report(_ text: String?) {
        guard text != problem else { return }
        problem = text
        if let text { store.record(text) }
    }

    private func persist() {
        pendingDeliveries = saved.deliveries.count
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: stateURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}
