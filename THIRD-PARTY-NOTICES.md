# Third-party notices

## LAN Nudge (MIT)

This plugin builds on LAN Nudge, included as the `upstream` git submodule (https://github.com/charliemail/lan-nudge, tag v0.6.0). The helper compiles five of its source files unchanged, through the symlinks in `helper/Sources/LanNudgeHelper/` (`Protocol.swift`, `Identity.swift`, `PeerNetwork.swift`, `ReceiveGate.swift`, `WindowShaker.swift`), and `helper/Sources/LanNudgeHelper/NudgeViewShim.swift` repeats `NudgeView.shakeOffset` from its `LANNudge/NudgeView.swift`. Its license:

```
MIT License

Copyright (c) 2026 Cillian Hsueh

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
```

## Swift packages (Apache License 2.0)

The helper links these packages, at the versions in `helper/Package.resolved`:

- swift-asn1 1.7.4: https://github.com/apple/swift-asn1
- swift-certificates 1.21.1: https://github.com/apple/swift-certificates
- swift-crypto 5.1.2: https://github.com/apple/swift-crypto

swift-crypto bundles BoringSSL (Apache License 2.0) and fiat-crypto generated code (MIT / Apache-2.0 / BSD-1-Clause, used under Apache-2.0). Each package's NOTICE and the full Apache License 2.0 text are in `Licenses.txt`, shipped next to the helper in every release.
