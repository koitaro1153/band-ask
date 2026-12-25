import AskCore
import Foundation
import TurnBitMotoBand

/// 認証が済んだバンドとの間で、質問アプリ（`dev.bandask.ask`）を開き、質問を送り、返事を受け取る。
///
/// 流れは turnbitmoto-band の BandProbe と同じ:
/// - アプリが開くとバンドから 20/6 が届く。20/7 で「つながった」を返すまで、アプリ側の onopen は来ない。
/// - iPhone からアプリを開くときは 20/4。前に記憶した署名の指紋がなければ 20/0 の一覧から探す。
/// - 20/8 で送り、20/9 で受け取る。
/// - 終わるときは 20/7 で「切れた」を伝えてから切る（Mi Fitness の同期を妨げないため）。
public actor AskSession {
    public enum Event: Equatable, Sendable {
        /// アプリとつながった（指紋は初回なら記憶する値）
        case appConnected(fingerprint: Data)
        case reply(AskReply, bytes: Int)
        /// 一覧に質問アプリがなかった
        case appMissing
        /// 記憶した指紋と違う署名のアプリが開いた（入れ替えた可能性）
        case fingerprintMismatch
        case ended
    }

    public enum Failure: Error, Equatable {
        case notConnected
        case encoding
    }

    private let transport: any BandTransportProtocol
    private let keys: SessionKeys
    private let cipher: any AESBlockCipher
    private let packageName: String
    private var pinnedFingerprint: Data?
    private var identity: ThirdPartyAppIdentity?
    private var launchAfterList = false
    private var listener: Task<Void, Never>?
    private var continuation: AsyncStream<Event>.Continuation?
    public nonisolated let events: AsyncStream<Event>

    public init(transport: any BandTransportProtocol, keys: SessionKeys, cipher: any AESBlockCipher,
                packageName: String = AskProtocol.packageName, pinnedFingerprint: Data?) {
        self.transport = transport
        self.keys = keys
        self.cipher = cipher
        self.packageName = packageName
        self.pinnedFingerprint = pinnedFingerprint
        var continuation: AsyncStream<Event>.Continuation!
        events = AsyncStream { continuation = $0 }
        self.continuation = continuation
    }

    public var isAppConnected: Bool { identity != nil }

    /// 受信を始める。アプリがすでに開いていれば、届く 20/6 にそのまま答える。
    public func start() {
        guard listener == nil else { return }
        let transport = self.transport
        listener = Task { [weak self] in
            do {
                for try await message in await transport.incoming() {
                    guard let self, !Task.isCancelled else { return }
                    await self.consume(message)
                }
            } catch {
                // 通信の詳細は外に出さない。終わったことだけ伝える。
            }
            await self?.finishEvents()
        }
    }

    /// iPhone から質問アプリを開く。つながると `.appConnected` が届く。
    public func openApp() async throws {
        if let pinnedFingerprint {
            try await send(ThirdPartyAppCodec.launch(
                identity: ThirdPartyAppIdentity(packageName: packageName, fingerprint: pinnedFingerprint)))
        } else {
            launchAfterList = true
            try await send(ThirdPartyAppCodec.listRequest())
        }
    }

    /// 質問を送る。戻り値は送った JSON の大きさ（バイト）。
    @discardableResult
    public func ask(_ question: AskQuestion) async throws -> Int {
        guard let identity else { throw Failure.notConnected }
        let content: Data
        do { content = try question.encoded() } catch { throw Failure.encoding }
        try await send(ThirdPartyAppCodec.phoneMessage(identity: identity, content: content))
        return content.count
    }

    public func cancel(id: String) async throws {
        guard let identity else { throw Failure.notConnected }
        let content: Data
        do { content = try AskQuestion.cancel(id: id) } catch { throw Failure.encoding }
        try await send(ThirdPartyAppCodec.phoneMessage(identity: identity, content: content))
    }

    /// アプリに「切れた」を伝えてから通信を閉じる。
    public func close() async {
        if let identity {
            try? await send(ThirdPartyAppCodec.status(identity: identity, connected: false))
        }
        identity = nil
        listener?.cancel()
        listener = nil
        await transport.close()
        finishEvents()
    }

    private func consume(_ message: BandTransportMessage) async {
        guard message.channel == 1, message.opcode == 2,
              let plain = try? SessionCrypto.cryptCTR(message.body, key: keys.decryptKey, cipher: cipher),
              let command = try? BandCommand.decode(plain),
              let packet = try? ThirdPartyAppCodec.decode(command) else { return }
        switch packet {
        case .statusRequest(let request):
            guard request.packageName == packageName else { return }
            await accept(request)
        case .appList(let apps):
            guard launchAfterList else { return }
            launchAfterList = false
            guard let app = apps.first(where: { $0.packageName == packageName }) else {
                continuation?.yield(.appMissing)
                return
            }
            try? await send(ThirdPartyAppCodec.launch(identity: app))
        case .wearMessage(let origin, let content):
            guard origin == identity, let reply = AskReply.decode(content) else { return }
            continuation?.yield(.reply(reply, bytes: content.count))
        }
    }

    private func accept(_ request: ThirdPartyAppIdentity) async {
        if let pinnedFingerprint, !SessionCrypto.constantTimeEqual(pinnedFingerprint, request.fingerprint) {
            try? await send(ThirdPartyAppCodec.status(identity: request, connected: false))
            continuation?.yield(.fingerprintMismatch)
            return
        }
        do {
            try await send(ThirdPartyAppCodec.status(identity: request, connected: true))
        } catch {
            return
        }
        // アプリを開き直すたびに 20/6 が届く。同じアプリならつながり直しとして扱う。
        identity = request
        pinnedFingerprint = request.fingerprint
        continuation?.yield(.appConnected(fingerprint: request.fingerprint))
    }

    private func send(_ command: BandCommand) async throws {
        let body = try SessionCrypto.cryptCTR(command.encode(), key: keys.encryptKey, cipher: cipher)
        try await transport.send(channel: 1, opcode: 2, body: body)
    }

    private func finishEvents() {
        continuation?.yield(.ended)
        continuation?.finish()
        continuation = nil
    }
}
