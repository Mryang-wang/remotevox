import AppKit

// No distributed notifications are broadcast. Do not lock the real console,
// invoke Bluetooth, or change pairing state in these tests.
var locked: Bool? = true
var changes = [Bool]()
let monitor = T1ScreenLock(readSession: { locked }, changed: { changes.append($0) })
monitor.start()
precondition(monitor.paused && changes == [true])
for _ in 0..<10 { monitor.refresh() }
locked = nil
monitor.refresh()
precondition(monitor.paused && changes == [true])
locked = false
monitor.refresh()
monitor.refresh()
precondition(!monitor.paused && changes == [true, false])
for state in [true, false, true, true, false] {
    locked = state
    monitor.refresh()
}
precondition(changes == [true, false, true, false, true, false])
monitor.stop()
print("PASS 锁屏启动、后台唤醒、会话状态缺失、解锁和重复通知")

var actions = [String]()
let queue = DispatchQueue(label: "remotevox.lock.tests")
var address: String? = "paired-T1"
var connected = true
let link = T1HIDLink(queue: queue, target: {
    guard let address else { return nil }
    return .init(address: address, connected: connected, disconnect: {
        actions.append("disconnect")
        connected = false
        return 0
    }, reconnect: {
        actions.append("connect")
        connected = true
        return 0
    })
}, locked: { locked }, log: { _ in })
func pause(_ hid: Bool = false) { link.pause(knownAttached: hid); queue.sync {} }
func resume() { link.resume(); queue.sync {} }
let gate = T1ScreenLock(readSession: { locked }) { state in
    if state { pause() } else { resume() }
}
gate.start()
precondition(!gate.paused && actions.isEmpty)
locked = true
gate.refresh()
precondition(actions == ["disconnect"] && !connected)
for _ in 0..<3 { gate.refresh() }
resume() // A stale resume job must not reconnect during a new lock.
precondition(actions == ["disconnect"])
connected = true // macOS reattaches the HID while locked.
pause(true)
locked = false
gate.refresh()
resume()
precondition(connected && actions == ["disconnect", "disconnect", "connect"])
actions.removeAll()
connected = false
locked = true
gate.refresh()
locked = false
gate.refresh()
precondition(actions.isEmpty)
locked = true
pause(true) // IOHID can report an attached remote before IOBluetooth does.
address = "different-device"
locked = false
resume()
precondition(actions == ["disconnect"])
actions.removeAll()
address = nil
locked = true
pause(true)
locked = false
resume()
precondition(actions.isEmpty)
gate.stop()
print("PASS 蓝牙断开与恢复、锁屏回连、快速重锁、原本离线及设备变更")
