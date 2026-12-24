import CoreAudio
import Darwin
import Foundation
import IOKit.pwr_mgt

/// Spots calls and video, during which someone can be at the Mac without touching it.
enum MediaPresence {
    /// Apps by process id, with work done by helper processes credited to the app itself.
    struct Snapshot {
        var keepingDisplayOn: Set<pid_t> = []
        var usingMicrophone: Set<pid_t> = []

        /// True for a video or call in the front app, or a call behind it.
        func isPresent(front pid: pid_t) -> Bool {
            isPresent(frontOwner: MediaPresence.owner(of: pid))
        }

        func isPresent(frontOwner front: pid_t) -> Bool {
            keepingDisplayOn.contains(front)
                || usingMicrophone.contains(front)
                // Either sign alone is too weak for a background app: keep-awake tools hold
                // the display on, and voice assistants listen, all day long.
                || !keepingDisplayOn.isDisjoint(with: usingMicrophone)
        }
    }

    static func snapshot() -> Snapshot {
        Snapshot(keepingDisplayOn: displayHolders(), usingMicrophone: microphoneUsers())
    }

    private static func displayHolders() -> Set<pid_t> {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let byProcess = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        let types = [kIOPMAssertPreventUserIdleDisplaySleep, kIOPMAssertionTypeNoDisplaySleep]
        var pids: Set<pid_t> = []
        for (pid, assertions) in byProcess {
            for a in assertions {
                guard let type = a[kIOPMAssertionTypeKey] as? String, types.contains(type),
                      (a[kIOPMAssertionLevelKey] as? NSNumber)?.uint32Value != UInt32(kIOPMAssertionLevelOff),
                      // Run from a terminal it would be credited to that terminal.
                      a["Process Name"] as? String != "caffeinate" else { continue }
                // System services name the app they're acting for.
                let source = (a["AssertionOnBehalfOfPID"] as? NSNumber ?? pid).int32Value
                pids.insert(owner(of: source))
            }
        }
        return pids
    }

    private static func microphoneUsers() -> Set<pid_t> {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return [] }

        func value<T: FixedWidthInteger>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, as type: T.Type) -> T {
            address.mSelector = selector
            var v: T = 0
            var size = UInt32(MemoryLayout<T>.size)
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &v) == noErr ? v : 0
        }
        var pids: Set<pid_t> = []
        for p in processes where value(p, kAudioProcessPropertyIsRunningInput, as: UInt32.self) != 0 {
            let pid = value(p, kAudioProcessPropertyPID, as: pid_t.self)
            if pid > 0 { pids.insert(owner(of: pid)) }
        }
        return pids
    }

    /// The app a helper process works for (e.g. Safari for its web content processes).
    /// Not public API, so without it each process counts for itself.
    private static func owner(of pid: pid_t) -> pid_t {
        guard let responsible else { return pid }
        let owner = responsible(pid)
        return owner > 0 ? owner : pid
    }

    private static let responsible: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()
}
