import AskCore
import AskLink
import Foundation
import TurnBitMotoBand
import XCTest

/// 架空の鍵と架空のバンドで、アプリを開く・送る・受け取る・閉じるの流れを確かめる。
final class AskSessionTests: XCTestCase {
    private let keys = SessionKeys(decryptKey: Data(repeating: 1, count: 16), encryptKey: Data(repeating: 2, count: 16),
                                   decryptNonce: Data(repeating: 3, count: 4), encryptNonce: Data(repeating: 4, count: 4))
    // CTR は暗号化と復号が同じ計算なので、試験では AES の代わりに単純な計算で足りる（Linux でも動く）
    private let cipher = TestBlockCipher()
    private let fingerprint = Data([0xAA, 0xBB, 0xCC])
    private var app: ThirdPartyAppIdentity { ThirdPartyAppIdentity(packageName: AskProtocol.packageName, fingerprint: fingerprint) }

    func testFindsTheAppInTheListLaunchesItAndAcceptsTheSession() async throws {
        let band = FakeBand(keys: keys, cipher: cipher)
        let session = AskSession(transport: band, keys: keys, cipher: cipher, pinnedFingerprint: nil)
        var events = session.events.makeAsyncIterator()
        await session.start()

        try await session.openApp()
        let list = try await band.nextSent()
        XCTAssertEqual([list.type, list.subtype], [20, 0])

        await band.receive(appList: [("com.example.other", Data([9])), (AskProtocol.packageName, fingerprint)])
        let launch = try await band.nextSent()
        XCTAssertEqual([launch.type, launch.subtype], [20, 4])
        XCTAssertEqual(launch, ThirdPartyAppCodec.launch(identity: app))

        await band.receive(sessionRequest: app)
        let status = try await band.nextSent()
        XCTAssertEqual(status, ThirdPartyAppCodec.status(identity: app, connected: true))
        let connected = await events.next()
        XCTAssertEqual(connected, .appConnected(fingerprint: fingerprint))
        let isConnected = await session.isAppConnected
        XCTAssertTrue(isConnected)
    }

    func testSendsQuestionsAndReportsReplies() async throws {
        let band = FakeBand(keys: keys, cipher: cipher)
        let session = AskSession(transport: band, keys: keys, cipher: cipher, pinnedFingerprint: fingerprint)
        var events = session.events.makeAsyncIterator()
        await session.start()
        await band.receive(sessionRequest: app)
        _ = try await band.nextSent()
        _ = await events.next()

        let question = try AskQuestion(id: "q-1", text: "晴れますか？", choices: ["はい", "いいえ"])
        let bytes = try await session.ask(question)
        let sent = try await band.nextSent()
        XCTAssertEqual(sent, ThirdPartyAppCodec.phoneMessage(identity: app, content: try question.encoded()))
        XCTAssertEqual(bytes, try question.encoded().count)

        await band.receive(message: #"{"v":1,"t":"r","id":"q-1"}"#, from: app)
        await band.receive(message: #"{"ack":1}"#, from: app)
        await band.receive(message: #"{"v":1,"t":"a","id":"q-1","i":1}"#,
                           from: ThirdPartyAppIdentity(packageName: "com.example.other", fingerprint: Data([9])))
        await band.receive(message: #"{"v":1,"t":"a","id":"q-1","i":1}"#, from: app)
        let shown = await events.next()
        let answer = await events.next()
        XCTAssertEqual(shown, .reply(.shown(id: "q-1"), bytes: 26))
        XCTAssertEqual(answer, .reply(.answer(id: "q-1", index: 1), bytes: 32))

        try await session.cancel(id: "q-1")
        let cancel = try await band.nextSent()
        XCTAssertEqual(cancel, ThirdPartyAppCodec.phoneMessage(identity: app, content: try AskQuestion.cancel(id: "q-1")))
    }

    func testRefusesAnAppSignedWithAnotherKey() async throws {
        let band = FakeBand(keys: keys, cipher: cipher)
        let session = AskSession(transport: band, keys: keys, cipher: cipher, pinnedFingerprint: Data([1]))
        var events = session.events.makeAsyncIterator()
        await session.start()
        await band.receive(sessionRequest: app)
        let status = try await band.nextSent()
        XCTAssertEqual(status, ThirdPartyAppCodec.status(identity: app, connected: false))
        let mismatch = await events.next()
        XCTAssertEqual(mismatch, .fingerprintMismatch)
        do {
            try await session.ask(AskQuestion(id: "q", text: "質問", choices: ["a", "b"]))
            XCTFail("should not send before the app is connected")
        } catch {
            XCTAssertEqual(error as? AskSession.Failure, .notConnected)
        }
    }

    func testReportsAMissingAppAndIgnoresOtherAppsOpening() async throws {
        let band = FakeBand(keys: keys, cipher: cipher)
        let session = AskSession(transport: band, keys: keys, cipher: cipher, pinnedFingerprint: nil)
        var events = session.events.makeAsyncIterator()
        await session.start()
        await band.receive(sessionRequest: ThirdPartyAppIdentity(packageName: "dev.turnbitmoto.band", fingerprint: Data([5])))
        try await session.openApp()
        _ = try await band.nextSent()
        await band.receive(appList: [("dev.turnbitmoto.band", Data([5]))])
        let missing = await events.next()
        XCTAssertEqual(missing, .appMissing)
        let sentCount = await band.sentCount
        XCTAssertEqual(sentCount, 1)
    }

    func testCloseTellsTheAppAndEndsEvents() async throws {
        let band = FakeBand(keys: keys, cipher: cipher)
        let session = AskSession(transport: band, keys: keys, cipher: cipher, pinnedFingerprint: fingerprint)
        var events = session.events.makeAsyncIterator()
        await session.start()
        await band.receive(sessionRequest: app)
        _ = try await band.nextSent()
        _ = await events.next()

        await session.close()
        let status = try await band.nextSent()
        XCTAssertEqual(status, ThirdPartyAppCodec.status(identity: app, connected: false))
        let ended = await events.next()
        XCTAssertEqual(ended, .ended)
        let closed = await band.closed
        XCTAssertTrue(closed)
    }
}

/// 送られた命令を復号して覚え、バンドからの命令を暗号化して流す架空のバンド。
private actor FakeBand: BandTransportProtocol {
    private let keys: SessionKeys
    private let cipher: any AESBlockCipher
    private var sent: [BandCommand] = []
    private var read = 0
    private(set) var closed = false
    private let stream: AsyncThrowingStream<BandTransportMessage, Swift.Error>
    private let input: AsyncThrowingStream<BandTransportMessage, Swift.Error>.Continuation

    init(keys: SessionKeys, cipher: any AESBlockCipher) {
        self.keys = keys
        self.cipher = cipher
        var input: AsyncThrowingStream<BandTransportMessage, Swift.Error>.Continuation!
        stream = AsyncThrowingStream { input = $0 }
        self.input = input
    }

    var sentCount: Int { sent.count }

    func configure() async throws {}

    func send(channel: UInt8, opcode: UInt8, body: Data) async throws {
        precondition(channel == 1 && opcode == 2)
        // iPhone は encryptKey で暗号化する
        sent.append(try BandCommand.decode(SessionCrypto.cryptCTR(body, key: keys.encryptKey, cipher: cipher)))
    }

    func incoming() async -> AsyncThrowingStream<BandTransportMessage, Swift.Error> { stream }

    func close() async {
        closed = true
        input.finish()
    }

    /// 次に送られた命令（届くまで少し待つ）
    func nextSent() async throws -> BandCommand {
        for _ in 0..<200 where read >= sent.count {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        guard read < sent.count else { throw CancellationError() }
        defer { read += 1 }
        return sent[read]
    }

    func receive(sessionRequest identity: ThirdPartyAppIdentity) {
        var body = Proto()
        body.bytes(5, Self.identity(identity))
        deliver(subtype: 6, body: body.data)
    }

    func receive(appList apps: [(String, Data)]) {
        var list = Proto()
        for (name, sha) in apps {
            var entry = Proto()
            entry.bytes(1, Data(name.utf8))
            entry.bytes(2, sha)
            list.bytes(1, entry.data)
        }
        var body = Proto()
        body.bytes(1, list.data)
        deliver(subtype: 0, body: body.data)
    }

    func receive(message: String, from identity: ThirdPartyAppIdentity) {
        var inner = Proto()
        inner.bytes(1, Self.identity(identity))
        inner.bytes(2, Data(message.utf8))
        var body = Proto()
        body.bytes(9, inner.data)
        deliver(subtype: 9, body: body.data)
    }

    private func deliver(subtype: UInt32, body: Data) {
        let plain = BandCommand(type: 20, subtype: subtype, bodyField: 22, body: body).encode()
        // バンドからの命令は iPhone の decryptKey で読める
        let encrypted = try! SessionCrypto.cryptCTR(plain, key: keys.decryptKey, cipher: cipher)
        input.yield(BandTransportMessage(channel: 1, opcode: 2, body: encrypted))
    }

    private static func identity(_ identity: ThirdPartyAppIdentity) -> Data {
        var info = Proto()
        info.bytes(1, Data(identity.packageName.utf8))
        info.bytes(2, identity.fingerprint)
        return info.data
    }
}

/// 長さつきフィールドだけを書く小さな protobuf 書き込み（試験用）
private struct Proto {
    var data = Data()

    mutating func bytes(_ field: Int, _ value: Data) {
        varint(UInt64(field << 3 | 2))
        varint(UInt64(value.count))
        data.append(value)
    }

    private mutating func varint(_ value: UInt64) {
        var value = value
        while value >= 0x80 {
            data.append(UInt8(value & 0x7F) | 0x80)
            value >>= 7
        }
        data.append(UInt8(value))
    }
}

/// 試験用のブロック暗号（AES ではない）。同じ入力に同じ 16 バイトを返すだけ。
private struct TestBlockCipher: AESBlockCipher {
    func encrypt(block: Data, key: Data) throws -> Data {
        Data(zip(block, key).map { ($0 &* 31) ^ $1 ^ 0x5A })
    }
}
