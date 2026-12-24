import XCTest
@testable import ShadyCore

final class DJMS11MixerEvidenceTests:XCTestCase {
    private func confirmed()->DJMS11MixerEvidence {
        var value=DJMS11MixerEvidence()
        value.connectionChanged(connected:true)
        XCTAssertTrue(value.confirmRouting(normalChannels:true,deckMappingVerified:true,standardCrossfaderVerified:true))
        return value
    }
    func testExactModelOnly() {
        XCTAssertTrue(DJMS11MixerEvidence.isExactModel("DJM-S11"))
        XCTAssertTrue(DJMS11MixerEvidence.isExactModel("Pioneer DJ DJM-S11"))
        for name in ["S11","DJM-S11 Fake","DJM-S11-SE","Virtual DJM-S11","DJM-S9"] {
            XCTAssertFalse(DJMS11MixerEvidence.isExactModel(name))
        }
    }
    func testCurrentObservationsAndHardChannelClosure() {
        var m=confirmed()
        XCTAssertEqual(m.snapshot.deck1,.unknown)
        m.consume([0xB0,0x13,0,0xB0,0x33,0],at:1)
        XCTAssertEqual(m.snapshot.deck1,.closed)
        XCTAssertEqual(m.snapshot.deck2,.unknown)
        m.consume([0xB1,0x13,127,0xB1,0x33,127],at:2)
        XCTAssertEqual(m.snapshot.deck2,.unknown) // no crossfader evidence yet
        m.consume([0xB6,0x1F,64,0xB6,0x3F,0],at:3)
        XCTAssertEqual(m.snapshot.deck1,.closed)
        XCTAssertEqual(m.snapshot.deck2,.open)
        m.consume([0xB0,0x13,127],at:4)
        XCTAssertEqual(m.snapshot.deck1,.unknown) // incomplete movement invalidates old closed observation
        m.consume([0xB0,0x33,127],at:4.05)
        XCTAssertEqual(m.snapshot.deck1,.open)
        m.consume([0xB1,0x13,20,0x33,0],at:5)
        XCTAssertEqual(m.snapshot.deck2,.open)
        m.consume([0xB1,0x13,2,0x33,0],at:6)
        XCTAssertEqual(m.snapshot.deck2,.unknown)
    }
    func testPairingDoesNotUseStaleOrOtherChannelBytes() {
        var m=confirmed()
        m.consume([0xB0,0x13,0],at:1)
        m.consume([0xB1,0x33,0],at:1.01)
        XCTAssertNil(m.snapshot.channel2)
        m.consume([0xB0,0x33,0],at:2)
        XCTAssertNil(m.snapshot.channel1)
        m.consume([0xB0,0x13,0,0xF8,0x33,0],at:3) // running status and realtime
        XCTAssertEqual(m.snapshot.channel1,0)
        m.consume([0xB2,0x13,0,0x33,0],at:4) // another MIDI channel
        XCTAssertNil(m.snapshot.channel2)
    }
    func testUnconfirmedSourceReverseAndReconnectFailClosed() {
        var m=DJMS11MixerEvidence()
        m.consume([0xB0,0x13,0,0x33,0],at:1)
        XCTAssertFalse(m.snapshot.connected)
        m.connectionChanged(connected:true)
        m.consume([0xB0,0x13,0,0x33,0],at:2)
        XCTAssertEqual(m.snapshot.deck1,.unknown)
        XCTAssertFalse(m.confirmRouting(normalChannels:true,deckMappingVerified:false,standardCrossfaderVerified:true))
        XCTAssertTrue(m.confirmRouting(normalChannels:true,deckMappingVerified:true,standardCrossfaderVerified:true))
        XCTAssertNil(m.snapshot.channel1)
        m.consume([0xB0,0x13,0,0x33,0],at:3)
        XCTAssertEqual(m.snapshot.deck1,.closed)
        m.consume([0x96,0x19,127],at:4)
        XCTAssertEqual(m.snapshot.deck1,.unknown)
        XCTAssertFalse(m.confirmRouting(normalChannels:true,deckMappingVerified:true,standardCrossfaderVerified:true))
        m.connectionChanged(connected:false)
        m.connectionChanged(connected:true)
        XCTAssertEqual(m.snapshot.deck1,.unknown)
        XCTAssertFalse(m.snapshot.routingConfirmed)
    }
    func testCrossOnlyVerifiedEndpointsAndCenter() {
        var m=confirmed()
        m.consume([0xB0,0x13,127,0x33,127,0xB1,0x13,127,0x33,127],at:1)
        m.consume([0xB6,0x1F,0,0x3F,0],at:2)
        XCTAssertEqual(m.snapshot.deck1,.open)
        XCTAssertEqual(m.snapshot.deck2,.closed)
        m.consume([0xB6,0x1F,127,0x3F,127],at:3)
        XCTAssertEqual(m.snapshot.deck1,.closed)
        XCTAssertEqual(m.snapshot.deck2,.open)
        m.consume([0xB6,0x1F,120,0x3F,0],at:4)
        XCTAssertEqual(m.snapshot.deck1,.unknown)
        XCTAssertEqual(m.snapshot.deck2,.unknown)
        m.consume([0x96,0x18,127],at:5)
        m.consume([0xB6,0x1F,0,0x3F,0],at:6)
        XCTAssertEqual(m.snapshot.deck2,.unknown)
    }
}
