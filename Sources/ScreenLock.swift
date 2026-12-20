import AppKit
import IOBluetooth

// Only an unlocked, active console session may start a Bluetooth connection.
// A display wake (including DarkWake) is not an unlock.
final class T1ScreenLock: NSObject {
    private(set) var paused = true
    private var initialized = false
    private let readSession: () -> Bool?
    private let changed: (Bool) -> Void

    static func sessionLocked() -> Bool? {
        guard let state = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        return (state["CGSSessionScreenIsLocked"] as? Bool == true)
            || (state["kCGSSessionOnConsoleKey"] as? Bool == false)
            || (state["kCGSessionLoginDoneKey"] as? Bool == false)
    }

    init(readSession: @escaping () -> Bool? = T1ScreenLock.sessionLocked,
         changed: @escaping (Bool) -> Void) {
        self.readSession = readSession
        self.changed = changed
    }

    func start() {
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(lock), name: .init("com.apple.screenIsLocked"),
                                object: nil, suspensionBehavior: .deliverImmediately)
        distributed.addObserver(self, selector: #selector(recheck), name: .init("com.apple.screenIsUnlocked"),
                                object: nil, suspensionBehavior: .deliverImmediately)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(lock), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        for name in [NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(self, selector: #selector(recheck), name: name, object: nil)
        }
        refresh()
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func lock(_ note: Notification) { update(true) }
    @objc private func recheck(_ note: Notification) { refresh() }

    // Also called by the existing connection timer if a notification was missed.
    func refresh() {
        guard let locked = readSession() else { return }
        update(locked)
    }

    private func update(_ locked: Bool) {
        guard !initialized || paused != locked else { return }
        let first = !initialized
        paused = locked
        initialized = true
        if locked || !first { changed(locked) }
    }
}

// The system owns the HID connection independently of the app's GATT connection.
// Close only the uniquely identified paired T1. Never change global Bluetooth power,
// forget a pairing, or open a device which this instance did not suspend.
final class T1HIDLink {
    private let queue: DispatchQueue
    struct Device {
        let address: String
        let connected: Bool
        let disconnect: () -> IOReturn
        let reconnect: () -> IOReturn
    }
    private var suspendedAddress: String?
    private let target: () -> Device?
    private let locked: () -> Bool?
    private let log: (String) -> Void

    init(queue: DispatchQueue = DispatchQueue(label: "local.codex.t1.hid-link", qos: .userInitiated),
         target: @escaping () -> Device? = T1HIDLink.pairedRemote,
         locked: @escaping () -> Bool? = T1ScreenLock.sessionLocked,
         log: @escaping (String) -> Void) {
        self.queue = queue
        self.target = target
        self.locked = locked
        self.log = log
    }

    private static func pairedRemote() -> Device? {
        let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
            .filter { $0.name == "T1-Remote" && $0.isPaired() }
        guard devices.count == 1, let device = devices.first,
              let address = device.addressString else { return nil }
        return Device(address: address, connected: device.isConnected(),
                      disconnect: device.closeConnection, reconnect: device.openConnection)
    }

    func pause(knownAttached: Bool) {
        queue.async { [self] in
            guard let device = target(), knownAttached || device.connected,
                  locked() != false else { return }
            suspendedAddress = device.address
            let status = device.disconnect()
            report(status == 0 ? "已请求系统断开 T1 蓝牙" : "系统断开 T1 返回 \(status)，保持暂停语音连接")
        }
    }

    func resume() {
        queue.async { [self] in
            guard let address = suspendedAddress, locked() == false else { return }
            suspendedAddress = nil
            guard let device = target(), device.address == address, !device.connected else { return }
            let status = device.reconnect()
            report(status == 0 ? "已请求系统恢复 T1 蓝牙" : "系统恢复 T1 返回 \(status)，等待蓝牙连接")
        }
    }

    private func report(_ message: String) {
        DispatchQueue.main.async { [log] in log(message) }
    }
}
