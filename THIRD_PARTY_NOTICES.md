# Third-party notices

## turnbitmoto-band

Copyright 2026 the turnbitmoto-band authors. Licensed under Apache-2.0.
<https://github.com/koitaro1153/turnbitmoto-band>（版 bba826595adad3a392aa0f850bb55b840f6868c1）

- iPhone の試験アプリ AskProbe は、Swift パッケージ `TurnBitMotoBand`（認証・通信・鍵の読み込み）を依存として使います。ソースは写さず、SwiftPM で版を固定して取り込みます。IPA にはこのパッケージと、下の BlueBand Map・Freeband 由来のコードが含まれます。
- `Sources/AskLink/AskSession.swift` のアプリを開く流れ（20/0・20/4・20/6・20/7・20/8・20/9、署名の指紋の記憶）と、`probe/AskProbe/AskProbeApp.swift` の鍵の読み込み画面は、turnbitmoto-band の BandProbe（`BandProbe/ProbeController.swift`、`BandProbe/BandProbeApp.swift`）を参考に書き直したものです。
- バンドのアプリ `band/` のページの作り（`interconnect` の扱い、長押しでの終了、`node:vm` でページを動かすテスト）は、turnbitmoto-band の `band-guidance-test/` を元にしています。

以下は turnbitmoto-band の THIRD_PARTY_NOTICES.md の写しです（TurnBitMotoBand に含まれるコードの表示）。リンク先のパスは turnbitmoto-band リポジトリ内のものです。

### BlueBand Map

Copyright 2026 LordierClaw. Licensed under Apache-2.0. See [license](https://github.com/koitaro1153/turnbitmoto-band/blob/bba826595adad3a392aa0f850bb55b840f6868c1/Sources/TurnBitMotoBand/BlueBand/LICENSE).
The original sources are pinned at [f470c6208bc390f40659019fbaafc555a88468ff](https://github.com/LordierClaw/blueband-map/tree/f470c6208bc390f40659019fbaafc555a88468ff/packages/BlueBandKit).

`BlueBand/*.swift` incorporates the SPP transport, authentication, session crypto, and protobuf/RPK codecs. Modified for TurnBitMoto's app module and Apple cryptography APIs, with upstream instrumentation and unrelated commands removed. Changes are noted in the source files. The Band RPK client follows the upstream authenticated, manual-launch session flow and pins the RPK fingerprint on first use.

`Tests/TurnBitMotoBandTests/BandProtocolTests.swift` and `Tests/TurnBitMotoBandTests/BandAuthenticatorTests.swift` adapt the upstream synthetic authentication transcript, public cryptographic test vectors, and synthetic codec fixtures for XCTest and CommonCrypto.

### Freeband

`MiFitnessKeyLoader.swift` adapts the SQLite and register-list decoding from
[Freeband's KeyLoader](https://github.com/cobanov/freeband/blob/main/ios/Freeband/Band/KeyStore.swift).
TurnBitMoto validates the decoded key with its existing AuthKey type and omits
MAC addresses and raw SQLite diagnostics from the results.

MIT License

Copyright (c) 2026 Mert Cobanov

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

### Swift Crypto

Linux builds use [Swift Crypto](https://github.com/apple/swift-crypto), licensed
under Apache-2.0. Its source distribution includes the BoringSSL license notices.

### Vela app

See [band/THIRD_PARTY_NOTICES.md](band/THIRD_PARTY_NOTICES.md) for BlueBand Map
and the Xiaomi Vela development tools used by the band app.
