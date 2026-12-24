import Foundation

/// Passive fader evidence for Pioneer DJ DJM-S11 only. Official DJM-S11
/// MIDI Message v1.00, pp. 2–3: CH1/2 B0/B1 0x13/0x33, crossfader
/// B6 0x1F/0x3F, reverse 96 notes 0x19/0x20/0x18.
/// No MIDI output, audio inspection, assumed input assignment or speaker claim.
public struct DJMS11MixerEvidence: Sendable {
    public enum Route: Equatable, Sendable { case open, closed, unknown }
    public struct Snapshot: Equatable, Sendable {
        public let connected:Bool
        public let routingConfirmed:Bool
        public let channel1:Int?
        public let channel2:Int?
        public let crossfader:Int?
        public let deck1:Route
        public let deck2:Route
        public func route(for deck:Int)->Route {
            deck==1 ? deck1 : deck==2 ? deck2 : .unknown
        }
    }

    /// Device identity must be exact, not merely a virtual endpoint named
    /// "S11" or another model containing the same substring.
    public static func isExactModel(_ text:String)->Bool {
        let value=text.uppercased().trimmingCharacters(in:.whitespacesAndNewlines)
            .replacingOccurrences(of:"–",with:"-")
        return ["DJM-S11","PIONEER DJ DJM-S11","PIONEER DJM-S11","ALPHATHETA DJM-S11"].contains(value)
    }

    private enum Fader:Int,Hashable,Sendable { case left,right,cross }
    private struct Pending:Sendable { let msb:UInt8;let stamp:Double }
    private var connected=false
    private var routingConfirmed=false
    private var crossConfirmed=false
    private var reverse:[Fader:Bool]=[:]
    private var pending:[Fader:Pending]=[:]
    private var values:[Fader:Int]=[:]
    // Running status may legitimately span CoreMIDI packets. Retain only
    // two bytes of the current MIDI message, never any event history/audio.
    private var status:UInt8?
    private var data:[UInt8]=[]
    private var inSysEx=false

    public init() {}
    /// Reconnection/new endpoint never inherits even an identical previous
    /// device's fader positions, orientation or routing calibration.
    public mutating func connectionChanged(connected:Bool) {
        self=Self()
        self.connected=connected
    }

    /// Explicit user confirmation for THIS live connection: Deck1 -> CH1,
    /// Deck2 -> CH2 on this Serato USB host, channel reverse OFF. Additionally
    /// confirm standard CH1-left/CH2-right cross assignment and reverse OFF
    /// only if the user actually verified it. No hardware setting is changed.
    @discardableResult
    public mutating func confirmRouting(normalChannels:Bool,deckMappingVerified:Bool,
                                        standardCrossfaderVerified:Bool)->Bool {
        guard connected,normalChannels,deckMappingVerified,
              reverse[.left] != true,reverse[.right] != true else { return false }
        routingConfirmed=true
        reverse[.left]=false;reverse[.right]=false
        crossConfirmed=standardCrossfaderVerified && reverse[.cross] != true
        if crossConfirmed { reverse[.cross]=false }
        // Require complete fader observations *after* this explicit
        // confirmation. A previously held fader does not imply its value.
        pending=[:];values=[:];status=nil;data=[];inSysEx=false
        return true
    }

    public mutating func invalidateRouting() {
        routingConfirmed=false;crossConfirmed=false;pending=[:];values=[:]
        status=nil;data=[];inSysEx=false
    }

    /// Input parse error/discarded packet means previous values are uncertain.
    public mutating func invalidateMeasurements() {
        pending=[:];values=[:];status=nil;data=[];inSysEx=false
    }

    public mutating func consume(_ bytes:[UInt8],at stamp:Double) {
        guard connected,stamp.isFinite,bytes.count<=4096 else { invalidateMeasurements();return }
        for byte in bytes {
            if byte>=0xF8 {
                // System Reset invalidates all state; other real-time bytes
                // do not interrupt a MIDI channel message.
                if byte==0xFF { invalidateRouting();reverse=[:] }
                continue
            }
            if inSysEx {
                if byte==0xF7 { inSysEx=false }
                continue
            }
            if byte>=0x80 {
                data=[]
                if byte==0xF0 { inSysEx=true;status=nil }
                else if byte>=0xF0 { status=nil }
                else { status=byte }
                continue
            }
            guard let message=status else { continue }
            let family=message & 0xF0
            let expected=(family==0xC0 || family==0xD0) ? 1 : 2
            data.append(byte)
            if data.count==expected {
                if expected==2 { receive(status:message,number:data[0],value:data[1],at:stamp) }
                data=[]
            }
        }
    }

    private mutating func receive(status:UInt8,number:UInt8,value:UInt8,at stamp:Double) {
        if status==0x96 {
            let fader:Fader?
            switch number { case 0x19:fader = .left;case 0x20:fader = .right;case 0x18:fader = .cross;default:fader=nil }
            if let fader {
                let newValue:Bool? = value==0 ? false : value==127 ? true : nil
                let changed=reverse[fader] != newValue
                reverse[fader]=newValue
                if changed || newValue != false {
                    pending[fader]=nil;values[fader]=nil
                    if fader == .cross { crossConfirmed=false }
                    else { routingConfirmed=false }
                }
            }
            return
        }
        // A curve change can change the effective route for an interior
        // slider position; never preserve cross calibration after adjustment.
        if status==0xB6 && [UInt8(0x01),0x21].contains(number) { crossConfirmed=false;pending[.cross]=nil;values[.cross]=nil;return }
        let fader:Fader
        let high:Bool
        switch (status,number) {
        case (0xB0,0x13):fader = .left;high=true
        case (0xB0,0x33):fader = .left;high=false
        case (0xB1,0x13):fader = .right;high=true
        case (0xB1,0x33):fader = .right;high=false
        case (0xB6,0x1F):fader = .cross;high=true
        case (0xB6,0x3F):fader = .cross;high=false
        default:return
        }
        // Each newly observed part invalidates the old complete reading.
        // Only a matched MSB then LSB from the same physical control and
        // short interval can authorize a 14-bit endpoint observation.
        values[fader]=nil
        if high { pending[fader] = .init(msb:value,stamp:stamp);return }
        defer { pending[fader]=nil }
        guard let upper=pending[fader],(0...0.12).contains(stamp-upper.stamp) else { return }
        values[fader]=Int(upper.msb)*128+Int(value)
    }

    public var snapshot:Snapshot {
        .init(connected:connected,routingConfirmed:connected && routingConfirmed,
              channel1:values[.left],channel2:values[.right],crossfader:values[.cross],
              deck1:route(.left),deck2:route(.right))
    }
    private func route(_ fader:Fader)->Route {
        guard connected,routingConfirmed,reverse[fader]==false else { return .unknown }
        // Exact physical bottom with confirmed normal direction closes this
        // channel independently of the crossfader.
        if values[fader]==0 { return .closed }
        guard crossConfirmed,reverse[.cross]==false,let cross=values[.cross] else { return .unknown }
        if (fader == .left && cross==16383) || (fader == .right && cross==0) { return .closed }
        // A materially raised normal channel (>=10% travel) plus standard
        // crossfader center/assigned end is a hardware route observation,
        // not a volume or signal estimate. Near-zero and ambiguous cross
        // cut regions remain unknown.
        let crossesOpen=(7373...9010).contains(cross) ||
            (fader == .left && cross==0) || (fader == .right && cross==16383)
        return (values[fader] ?? 0)>=1639 && crossesOpen ? .open : .unknown
    }
}
