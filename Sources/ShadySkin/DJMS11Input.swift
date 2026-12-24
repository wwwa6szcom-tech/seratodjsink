import Foundation
import Combine
import CoreMIDI
import ShadyCore

/// Optional, explicit-session passive CoreMIDI listener. No MIDI destination,
/// MIDI sends, device configuration, CoreAudio/USB exclusivity, audio
/// recording, or persistence. Multiple/virtual/non-S11 sources fail closed.
@MainActor
final class DJMS11Input:ObservableObject {
    @Published private(set) var snapshot=DJMS11MixerEvidence().snapshot
    @Published private(set) var status="DJM-S11 监听未开启 / S11 MIDI monitor off"
    private var evidence=DJMS11MixerEvidence()
    private var client:MIDIClientRef=0
    private var port:MIDIPortRef=0
    private var enabled=false
    private var connection:Source?
    private var epoch:UInt=1
    private var lastAcceptedStamp:Double=0
    private struct Source:Equatable {
        let endpoint:MIDIEndpointRef
        let entity:MIDIEntityRef
        let device:MIDIDeviceRef
        let endpointID:Int32
        let deviceID:Int32
    }

    /// Call only when the DJ explicitly enables S11 monitoring. This is a
    /// normal shared, read-only CoreMIDI input subscription, not device open.
    func start() {
        guard !enabled else { refresh();return }
        var newClient:MIDIClientRef=0
        let result=MIDIClientCreateWithBlock("DJ NB S11 listener" as CFString,&newClient) { [weak self] notice in
            // Capture the removed object immediately: the system may reuse
            // a numeric reference before the main actor receives the event.
            let removed:MIDIObjectRef?
            if notice.pointee.messageID == .msgObjectRemoved,
               Int(notice.pointee.messageSize)>=MemoryLayout<MIDIObjectAddRemoveNotification>.size {
                removed=UnsafeRawPointer(notice).assumingMemoryBound(to:MIDIObjectAddRemoveNotification.self).pointee.child
            } else { removed=nil }
            let ioError=notice.pointee.messageID == .msgIOError
            Task { @MainActor in self?.topologyChanged(removed:removed,ioError:ioError) }
        }
        guard result==noErr,newClient != 0 else {
            status="CoreMIDI 不可用 / CoreMIDI unavailable";return
        }
        var newPort:MIDIPortRef=0
        // MIDI 1.0 byte input matches the documented S11 control messages;
        // this API is deprecated in new SDKs but supported on our macOS
        // baseline. No destination/output port is created.
        let input=MIDIInputPortCreateWithBlock(newClient,"DJ NB passive faders" as CFString,&newPort) { [weak self] packets,context in
            guard let context else { return }
            let token=UInt(bitPattern:context)
            let stamp=ProcessInfo.processInfo.systemUptime
            let bytes=Self.packetBytes(packets)
            Task { @MainActor in
                self?.receive(bytes,token:token,at:stamp)
            }
        }
        guard input==noErr,newPort != 0 else {
            MIDIClientDispose(newClient)
            status="CoreMIDI 输入不可用 / MIDI input unavailable";return
        }
        client=newClient;port=newPort;enabled=true
        refresh()
    }

    func stop() {
        enabled=false;disconnect()
        if port != 0 { MIDIPortDispose(port);port=0 }
        if client != 0 { MIDIClientDispose(client);client=0 }
        status="DJM-S11 监听未开启 / S11 MIDI monitor off"
    }

    /// Revalidate topology periodically while a session is enabled, as well
    /// as on CoreMIDI notifications. No probing/sending to the device.
    func refresh() {
        guard enabled,port != 0 else { return }
        let sources=Self.sources()
        guard sources.count==1,let item=sources.first else {
            disconnect()
            status=sources.isEmpty ? "未检测到 DJM-S11 / S11 not connected" : "多个 DJM-S11 MIDI 来源，已停用 / Ambiguous S11 sources"
            return
        }
        if connection==item { return }
        disconnect()
        // An opaque generation value, never dereferenced, prevents delayed
        // callbacks from a previous connection from reviving stale values.
        epoch &+= 1
        if epoch==0 { epoch=1 }
        guard let context=UnsafeMutableRawPointer(bitPattern:epoch),
              MIDIPortConnectSource(port,item.endpoint,context)==noErr else {
            status="DJM-S11 MIDI 订阅失败 / S11 MIDI subscription unavailable";return
        }
        connection=item;evidence.connectionChanged(connected:true)
        lastAcceptedStamp=ProcessInfo.processInfo.systemUptime
        publish()
        status="DJM-S11 已连接，等待确认通道与推子方向 / S11 connected; verify channel routing"
    }

    /// This session-only confirmation must reflect the DJ's actual device
    /// setup (Deck1→CH1, Deck2→CH2, both physical inputs from this Serato host,
    /// CH reverse OFF; optionally standard crossfader). Then the DJ's
    /// ordinary fader movements establish positions; no automated exercise.
    @discardableResult
    func confirmRouting(normalChannels:Bool,deckMappingVerified:Bool,
                        standardCrossfaderVerified:Bool)->Bool {
        refresh()
        guard connection != nil else { return false }
        let okay=evidence.confirmRouting(normalChannels:normalChannels,deckMappingVerified:deckMappingVerified,
                                         standardCrossfaderVerified:standardCrossfaderVerified)
        if okay { lastAcceptedStamp=ProcessInfo.processInfo.systemUptime }
        publish()
        status=okay ? "已确认通道，等待读取实际推子 / Routing confirmed; waiting for fader values" :
            "通道或反向设置未确认 / Routing or reverse unverified"
        return okay
    }

    func invalidateRouting() {
        evidence.invalidateRouting();lastAcceptedStamp=ProcessInfo.processInfo.systemUptime;publish()
        if snapshot.connected { status="请重新确认 DJM-S11 通道与方向 / Reconfirm S11 routing" }
    }

    private func topologyChanged(removed:MIDIObjectRef?,ioError:Bool) {
        guard enabled else { return }
        if let old=connection,let removed,
           [old.endpoint,old.entity,old.device].contains(removed) { disconnect() }
        if ioError {
            evidence.invalidateMeasurements();lastAcceptedStamp=ProcessInfo.processInfo.systemUptime;publish()
        }
        refresh()
    }

    private func disconnect() {
        if let old=connection,port != 0 { MIDIPortDisconnectSource(port,old.endpoint) }
        connection=nil;epoch &+= 1
        if epoch==0 { epoch=1 }
        evidence.connectionChanged(connected:false);publish()
    }
    private func receive(_ bytes:[UInt8]?,token:UInt,at stamp:Double) {
        guard enabled,connection != nil,token==epoch,stamp.isFinite else { return }
        guard stamp>=lastAcceptedStamp else {
            // Old callbacks queued before calibration or out-of-order
            // delivery must not resurrect a previously observed endpoint.
            evidence.invalidateMeasurements();publish();return
        }
        lastAcceptedStamp=stamp
        if let bytes { evidence.consume(bytes,at:stamp) }
        else { evidence.invalidateMeasurements() }
        publish()
        let next:String
        if !snapshot.routingConfirmed { next="DJM-S11 通道或反向未确认 / S11 routing unverified" }
        else if snapshot.channel1==nil || snapshot.channel2==nil { next="DJM-S11 等待实际推子数值 / Waiting for fader values" }
        else { next="DJM-S11 正在读取推子通路；非实际音量 / Reading S11 routes, not speaker sound" }
        if status != next { status=next }
    }
    private func publish() {
        let next=evidence.snapshot
        if snapshot != next { snapshot=next }
    }

    /// Read only actual device-owned endpoint/entity/model metadata, not
    /// arbitrary virtual-source names. Require nonzero stable IDs.
    nonisolated private static func string(_ object:MIDIObjectRef,_ property:CFString)->String? {
        var value:Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(object,property,&value)==noErr,let value else { return nil }
        return value.takeRetainedValue() as String
    }
    nonisolated private static func integer(_ object:MIDIObjectRef,_ property:CFString)->Int32? {
        var value:Int32=0
        return MIDIObjectGetIntegerProperty(object,property,&value)==noErr ? value : nil
    }
    nonisolated private static func sources()->[Source] {
        var items:[Source]=[]
        for index in 0..<MIDIGetNumberOfSources() {
            let endpoint=MIDIGetSource(index)
            guard endpoint != 0 else { continue }
            var entity:MIDIEntityRef=0
            var device:MIDIDeviceRef=0
            guard MIDIEndpointGetEntity(endpoint,&entity)==noErr,entity != 0,
                  MIDIEntityGetDevice(entity,&device)==noErr,device != 0,
                  integer(device,kMIDIPropertyOffline) != 1,
                  integer(endpoint,kMIDIPropertyOffline) != 1 else { continue }
            let names=[string(device,kMIDIPropertyModel),string(device,kMIDIPropertyName)].compactMap{$0}
            guard names.contains(where:DJMS11MixerEvidence.isExactModel),
                  let endpointID=integer(endpoint,kMIDIPropertyUniqueID),endpointID != 0,
                  let deviceID=integer(device,kMIDIPropertyUniqueID),deviceID != 0 else { continue }
            items.append(.init(endpoint:endpoint,entity:entity,device:device,endpointID:endpointID,deviceID:deviceID))
        }
        return items
    }

    /// Traverse actual CoreMIDI packet memory, not a copied first packet.
    /// Bounded transient bytes are passed directly to the in-memory parser.
    /// Oversized/invalid event batches invalidate fader evidence.
    nonisolated private static func packetBytes(_ list:UnsafePointer<MIDIPacketList>)->[UInt8]? {
        guard list.pointee.numPackets<=128,
              let offset=MemoryLayout<MIDIPacketList>.offset(of:\.packet) else { return nil }
        var current=UnsafeRawPointer(list).advanced(by:offset).assumingMemoryBound(to:MIDIPacket.self)
        var result:[UInt8]=[]
        for _ in 0..<list.pointee.numPackets {
            let length=Int(current.pointee.length)
            var payload=current.pointee.data
            guard length<=MemoryLayout.size(ofValue:payload),result.count+length<=4096 else { return nil }
            withUnsafeBytes(of:&payload) { result.append(contentsOf:$0.prefix(length)) }
            current=UnsafePointer(MIDIPacketNext(current))
        }
        return result
    }

    deinit {
        // Explicit stop() is preferred; dispose own subscription/client even
        // if the owner goes away. These are our ports, never the device.
        if port != 0 { MIDIPortDispose(port) }
        if client != 0 { MIDIClientDispose(client) }
    }
}
