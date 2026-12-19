// SPDX-License-Identifier: GPL-2.0-or-later
import Testing

@testable import QBTCore

@Test func validatesInput() {
    #expect(Addition.accepts("https://example.org/sample.torrent"))
    #expect(Addition.accepts("magnet:?xt=urn:btih:1234567890123456789012345678901234567890"))
    #expect(!Addition.accepts("file:///etc/hosts"))
    #expect(!Addition.accepts("https://example.org/one\nhttps://example.org/two"))
    #expect(!Addition.accepts("magnet:?dn=Name"))
}
