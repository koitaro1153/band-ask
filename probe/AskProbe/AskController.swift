import AskCore
import AskLink
import Combine
import Foundation
import TurnBitMotoBand

/// 試験B: バンドの質問アプリとつなぎ、質問を送り、答えを受け取る。
@MainActor
final class AskController: ObservableObject {
    enum Phase: Equatable {
        case idle, searching, connecting, authenticating, openingApp, ready, closing
        case failed(String)

        var label: String {
            switch self {
            case .idle: return "未接続"
            case .searching: return "バンドを探しています"
            case .connecting: return "接続中"
            case .authenticating: return "認証中"
            case .openingApp: return "質問アプリを開いています"
            case .ready: return "質問アプリとつながりました"
            case .closing: return "切断中"
            case .failed(let reason): return "失敗: " + reason
            }
        }

        var isBusy: Bool { [.searching, .connecting, .authenticating, .openingApp, .closing].contains(self) }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var hasKey = false
    @Published private(set) var keyNotice: String?
    @Published private(set) var traces: [AskTrace] = []
    @Published private(set) var lengthRunning = false
    @Published private(set) var lines: [String] = []
    @Published private(set) var logFileName: String?

    private static let rememberedKey = "askProbePeripheral"
    private let bluetooth = BandBluetooth(manual: true)
    private let cipher = CommonCryptoAESBlockCipher()
    private let clock = ContinuousClock()
    private let origin = ContinuousClock().now
    private var credentials: BandKeychain.Credentials?
    private var session: AskSession?
    private var events: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var lengthTask: Task<Void, Never>?
    private var peripheralID: UUID?
    private var phaseStartedAt: TimeInterval = 0
    private var sequence = 0
    private let log = AskLog()

    var now: TimeInterval {
        let time = origin.duration(to: clock.now).components
        return Double(time.seconds) + Double(time.attoseconds) / 1e18
    }

    init() {
        logFileName = log.fileName
        bluetooth.rememberedID = UserDefaults.standard.string(forKey: Self.rememberedKey).flatMap(UUID.init(uuidString:))
        bluetooth.onDiscovery = { [weak self] found in self?.discovered(found) }
        bluetooth.onLink = { [weak self] id, link in self?.linked(id, link: link) }
        bluetooth.onStatus = { [weak self] status in
            if case .failed(let reason) = status { self?.fail(reason) }
        }
        loadKey()
    }

    // MARK: 鍵

    func loadKey() {
        do {
            credentials = try BandKeychain.load()
            hasKey = credentials != nil
            keyNotice = hasKey ? nil : "鍵がありません。Mi Fitness のフォルダから読み込んでください。"
        } catch {
            credentials = nil
            hasKey = false
            keyNotice = "鍵を読み出せませんでした"
        }
    }

    func installKey(_ key: AuthKey, deviceName: String) {
        guard !phase.isBusy, phase != .ready else { return }
        do {
            if credentials?.key != key.bytes {
                UserDefaults.standard.removeObject(forKey: Self.rememberedKey)
                bluetooth.rememberedID = nil
            }
            let replacement = BandKeychain.Credentials(key: key.bytes, fingerprint: nil)
            try BandKeychain.save(replacement)
            credentials = replacement
            hasKey = true
            keyNotice = "\(deviceName) の鍵を保存しました"
            record("鍵を保存: \(deviceName)")
        } catch {
            keyNotice = "鍵を保存できませんでした"
        }
    }

    func reportKeyFailure(_ failure: MiFitnessKeyLoader.Failure) {
        keyNotice = failure.localizedDescription
        record("鍵の読み込み失敗: \(failure.rawValue)")
    }

    // MARK: 接続

    /// 探す → 接続 → 認証 → 質問アプリを開く、を続けて行う。
    func connect() {
        guard hasKey, !phase.isBusy, phase != .ready else { return }
        enter(.searching, timeout: 20)
        bluetooth.start()
    }

    func disconnect() {
        guard phase != .idle, phase != .closing else { return }
        lengthTask?.cancel()
        lengthTask = nil
        lengthRunning = false
        let closing = session
        session = nil
        enter(.closing, timeout: nil)
        Task {
            // 「切れた」を伝えてから切る（Mi Fitness の同期を妨げないため）
            await closing?.close()
            closeLink()
            enter(.idle, timeout: nil)
            record("切断")
        }
    }

    private func discovered(_ found: BandBluetooth.Discovery) {
        guard phase == .searching else { return }
        record("発見: \(found.name ?? "名前なし")（\(found.source.rawValue)）")
        enter(.connecting, timeout: 15)
        bluetooth.connectDiscovered()
    }

    private func linked(_ id: UUID, link: BandGATTLink) {
        guard phase == .connecting, let credentials else { return }
        peripheralID = id
        record("接続: 書き込み上限 \(link.maximumWriteLength)B")
        enter(.authenticating, timeout: 15)
        let transport = BandTransport(link: link)
        let cipher = self.cipher
        Task {
            do {
                let key = try AuthKey(bytes: credentials.key)
                let result = try await BandAuthenticator(cipher: cipher).authenticate(authKey: key, transport: transport)
                guard phase == .authenticating else { await transport.close(); return }
                bluetooth.rememberedID = id
                UserDefaults.standard.set(id.uuidString, forKey: Self.rememberedKey)
                open(transport: transport, keys: result.keys)
            } catch {
                guard phase == .authenticating else { return }
                switch error as? BandAuthenticationError {
                case .hmacMismatch?, .rejected?: fail("鍵が合いません")
                case .timeout?: fail("認証の応答がありません")
                default: fail("認証に失敗しました")
                }
            }
        }
    }

    private func open(transport: BandTransport, keys: SessionKeys) {
        enter(.openingApp, timeout: 30)
        let pinned = credentials?.appFingerprints?[AskProtocol.packageName]
        let session = AskSession(transport: transport, keys: keys, cipher: cipher, pinnedFingerprint: pinned)
        self.session = session
        events = Task { [weak self] in
            for await event in session.events {
                guard let self, self.session === session else { return }
                self.handle(event)
            }
        }
        Task {
            await session.start()
            do {
                try await session.openApp()
                record(pinned == nil ? "アプリの一覧を要求（20/0）" : "質問アプリを起動（20/4）")
            } catch {
                // 送れなくても、バンドで手で開けば 20/6 が届く
                record("起動の要求を送れませんでした。バンドで「質問」を開いてください")
            }
        }
    }

    private func handle(_ event: AskSession.Event) {
        switch event {
        case .appConnected(let fingerprint):
            pin(fingerprint)
            if phase == .openingApp { enter(.ready, timeout: nil) }
            record("質問アプリとつながりました（20/6 → 20/7）")
        case .appMissing:
            fail("バンドに質問アプリがありません。AstroBox で入れてください")
        case .fingerprintMismatch:
            fail("質問アプリの署名が前と違います。入れ直した場合は鍵を登録し直してください")
        case .reply(let reply, let bytes):
            let time = now
            if let index = traces.firstIndex(where: { $0.question.id == reply.id }) {
                var trace = traces[index]
                if trace.apply(reply, at: time) {
                    traces[index] = trace
                    switch reply {
                    case .shown: record("表示 \(reply.id)（\(bytes)B）")
                    case .answer: record("答え " + trace.summary)
                    }
                }
            } else {
                record("知らない質問の返事 \(reply.id)")
            }
        case .ended:
            if phase != .closing && phase != .idle { fail("バンドとの通信が終わりました") }
        }
    }

    private func pin(_ fingerprint: Data) {
        guard var credentials, credentials.appFingerprints?[AskProtocol.packageName] != fingerprint else { return }
        var pins = credentials.appFingerprints ?? [:]
        pins[AskProtocol.packageName] = fingerprint
        credentials.appFingerprints = pins
        do {
            try BandKeychain.save(credentials)
            self.credentials = credentials
            record("質問アプリの署名を記憶しました")
        } catch {
            record("署名を記憶できませんでした（次回も一覧から探します）")
        }
    }

    // MARK: 質問

    func ask(text: String, choices: [String]) {
        guard phase == .ready, let session else { return }
        sequence += 1
        let question: AskQuestion
        do {
            question = try AskQuestion(id: AskSamples.makeID(sequence: sequence), text: text,
                                       choices: choices.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        } catch {
            record("質問の形が正しくありません: \(error)")
            return
        }
        Task { _ = await send(question, on: session) }
    }

    func cancelLatest() {
        guard phase == .ready, let session, let latest = traces.first(where: { $0.answer == nil }) else { return }
        Task {
            do {
                try await session.cancel(id: latest.question.id)
                record("取り消し \(latest.question.id)")
            } catch { record("取り消しを送れませんでした") }
        }
    }

    /// 長さ 100〜400 字の質問を順に送り、バンドが表示したと返すかを調べる。
    func runLengthTest() {
        guard phase == .ready, !lengthRunning, let session else { return }
        lengthRunning = true
        record("長さの試験を開始")
        lengthTask = Task {
            defer { lengthRunning = false; lengthTask = nil }
            for length in [100, 200, 300, 400] {
                guard !Task.isCancelled, phase == .ready else { return }
                sequence += 1
                let probe = AskSamples.lengthProbe(length: length)
                guard let question = try? AskQuestion(id: "len\(length)-\(sequence)", text: probe.text,
                                                      choices: probe.choices),
                      let sentAt = await send(question, on: session) else { return }
                // 表示の返事を最大 8 秒待つ
                while !Task.isCancelled, now - sentAt < 8,
                      traces.first(where: { $0.question.id == question.id })?.shownAt == nil {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                let trace = traces.first { $0.question.id == question.id }
                record("長さ \(length)字: " + (trace?.summary ?? "記録なし"))
            }
            record("長さの試験を終了")
        }
    }

    private func send(_ question: AskQuestion, on session: AskSession) async -> TimeInterval? {
        let sentAt = now
        do {
            let bytes = try await session.ask(question)
            traces.insert(AskTrace(question: question, bytes: bytes, sentAt: sentAt), at: 0)
            if traces.count > 30 { traces.removeLast() }
            record("送信 \(question.id)（\(question.text.utf16.count)字/\(question.choices.count)択, \(bytes)B）")
            return sentAt
        } catch {
            record("送れませんでした \(question.id)")
            return nil
        }
    }

    // MARK: 共通

    private func enter(_ next: Phase, timeout seconds: Int?) {
        let time = now
        if phase.isBusy, phase != next {
            record("\(phase.label) … \(AskTrace.seconds(time - phaseStartedAt))")
        }
        phase = next
        phaseStartedAt = time
        deadline?.cancel()
        deadline = nil
        guard let seconds else { return }
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, self.phase == next else { return }
            self.fail(next == .openingApp ? "質問アプリが開きません（バンドで手で開いても構いません）" : "時間切れ（\(next.label)）")
        }
    }

    private func fail(_ reason: String) {
        guard phase != .idle, phase != .closing else { return }
        record("失敗: " + reason)
        let failing = session
        session = nil
        lengthTask?.cancel()
        Task { await failing?.close() }
        closeLink()
        enter(.failed(reason), timeout: nil)
    }

    private func closeLink() {
        events?.cancel()
        events = nil
        deadline?.cancel()
        deadline = nil
        peripheralID = nil
        bluetooth.stop()
    }

    private func record(_ line: String) {
        let stamped = String(format: "%8.2f ", now) + line
        log.append(stamped)
        lines.append(stamped)
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
    }
}
