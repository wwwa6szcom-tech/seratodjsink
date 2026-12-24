import Foundation
import AppKit
import Darwin

/// One idle, read-only helper for demand-driven recommendation queries.
/// The caller serializes requests on the existing utility I/O queue.
final class LiveRecommendationProcess: @unchecked Sendable {
    static let shared=LiveRecommendationProcess()
    enum Failure: Error { case transport, cancelled }
    private final class Child: @unchecked Sendable {
        let process:Process
        let input:FileHandle
        let output:FileHandle
        init() throws {
            process=try LiveWorker.child(arguments:["--live-server"])
            let stdin=Pipe(), stdout=Pipe()
            process.standardInput=stdin;process.standardOutput=stdout
            process.standardError=FileHandle.nullDevice
            try process.run()
            try? stdin.fileHandleForReading.close()
            try? stdout.fileHandleForWriting.close()
            input=stdin.fileHandleForWriting;output=stdout.fileHandleForReading
        }
        func killChild() {
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+0.5) { [self] in
                if process.isRunning { kill(process.processIdentifier,SIGKILL) }
            }
        }
        deinit {
            try? input.close();try? output.close()
        }
    }
    private let lock=NSLock()
    private var child:Child?
    private var epoch:UInt64=0
    private var sequence=0
    private var termination:NSObjectProtocol?
    private init() {
        termination=NotificationCenter.default.addObserver(
            forName:NSApplication.willTerminateNotification,object:nil,queue:nil
        ) { [weak self] _ in self?.stop() }
    }
    deinit {
        if let termination { NotificationCenter.default.removeObserver(termination) }
        stop()
    }

    /// Called for Serato exit/session reset/stop and app termination. Does not
    /// wait on the I/O queue or block the UI for a filesystem operation.
    func stop() {
        lock.lock();epoch &+= 1
        let old=child;child=nil
        lock.unlock()
        old?.killChild()
    }
    func lifecycleToken()->UInt64 {
        lock.lock();defer { lock.unlock() }; return epoch
    }
    func stillCurrent(_ token:UInt64)->Bool {
        lock.lock();defer { lock.unlock() }
        return epoch==token
    }
    private func discard(_ current:Child) {
        lock.lock()
        if child === current { child=nil }
        lock.unlock()
        current.killChild()
    }

    func query<T:Decodable>(arguments:[String],token:UInt64,as type:T.Type) throws -> T {
        lock.lock()
        guard token==epoch else { lock.unlock();throw Failure.cancelled }
        let existing=child
        sequence=(sequence+1)%1_000_000
        let id=sequence
        lock.unlock()
        let current:Child
        if let existing,existing.process.isRunning { current=existing }
        else {
            // Process launch can take time; never hold the lifecycle lock.
            current=try Child()
            lock.lock()
            if epoch != token {
                lock.unlock(); current.killChild(); throw Failure.cancelled
            }
            child=current
            lock.unlock()
        }
        let timeout=DispatchWorkItem { [weak self,weak current] in
            if let current { self?.discard(current) }
        }
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+12,execute:timeout)
        defer { timeout.cancel() }
        do {
            guard stillCurrent(token) else { throw Failure.cancelled }
            var request=try JSONSerialization.data(withJSONObject:["id":id,"args":arguments])
            request.append(10)
            try current.input.write(contentsOf:request)
            var reply=Data()
            while reply.last != 10 {
                let chunk=current.output.availableData
                guard !chunk.isEmpty,reply.count+chunk.count<=300_000 else { throw Failure.transport }
                reply.append(chunk)
            }
            guard stillCurrent(token) else { throw Failure.cancelled }
            guard let envelope=try JSONSerialization.jsonObject(with:reply) as? [String:Any],
                  envelope["id"] as? Int==id,
                  let result=envelope["result"] as? [String:Any] else { throw Failure.transport }
            // A changed index cannot produce a stale cached result. Let the
            // existing one-shot helper retry against the new generation.
            if let state=result["state"] as? String,["cache_changed","cache_error"].contains(state) { throw Failure.transport }
            return try JSONDecoder().decode(type,from:JSONSerialization.data(withJSONObject:result))
        } catch {
            discard(current)
            guard stillCurrent(token) else { throw Failure.cancelled }
            throw error
        }
    }
}
