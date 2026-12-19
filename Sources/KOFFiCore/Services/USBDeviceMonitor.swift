import Foundation
import IOKit

/// Событийный мониторинг подключения/отключения Apple USB-устройств (Vendor ID 0x05ac) через IOKit.
/// Исключает постоянный фоновый запуск Python (pymobiledevice3) каждые 3.5 секунды:
/// в простое потребляет ~0% CPU и мгновенно реагирует на кабель.
final class USBDeviceMonitor: @unchecked Sendable {
    private final class CallbackBox {
        weak var monitor: USBDeviceMonitor?
        init(_ monitor: USBDeviceMonitor) { self.monitor = monitor }
    }

    private static let queueKey = DispatchSpecificKey<Void>()
    private let queue: DispatchQueue = {
        let q = DispatchQueue(label: "com.koffi.usb.monitor", qos: .utility)
        q.setSpecific(key: USBDeviceMonitor.queueKey, value: ())
        return q
    }()
    private var notifyPort: IONotificationPortRef?
    private var addedIterator: io_iterator_t = 0
    private var removedIterator: io_iterator_t = 0
    private var retainedBox: Unmanaged<CallbackBox>?
    private var debounceWorkItem: DispatchWorkItem?
    private var followUpWorkItem: DispatchWorkItem?
    private var onChange: (@Sendable () -> Void)?

    static let appleVendorID: Int = 0x05ac

    func start(onChange: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue()
            self.onChange = onChange

            guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
            self.notifyPort = port
            IONotificationPortSetDispatchQueue(port, self.queue)

            let box = Unmanaged.passRetained(CallbackBox(self))
            self.retainedBox = box
            let refcon = box.toOpaque()

            if let matchAdd = Self.makeAppleUSBMatchingDict() {
                let kr = IOServiceAddMatchingNotification(
                    port,
                    kIOFirstMatchNotification,
                    matchAdd,
                    Self.deviceAddedCallback,
                    refcon,
                    &self.addedIterator
                )
                if kr == KERN_SUCCESS {
                    Self.drainIterator(self.addedIterator)
                }
            }

            if let matchRemove = Self.makeAppleUSBMatchingDict() {
                let kr = IOServiceAddMatchingNotification(
                    port,
                    kIOTerminatedNotification,
                    matchRemove,
                    Self.deviceRemovedCallback,
                    refcon,
                    &self.removedIterator
                )
                if kr == KERN_SUCCESS {
                    Self.drainIterator(self.removedIterator)
                }
            }
        }
    }

    func stop() {
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            stopOnQueue()
        } else {
            queue.sync {
                stopOnQueue()
            }
        }
    }

    private func stopOnQueue() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        followUpWorkItem?.cancel()
        followUpWorkItem = nil
        onChange = nil

        if addedIterator != 0 {
            IOObjectRelease(addedIterator)
            addedIterator = 0
        }
        if removedIterator != 0 {
            IOObjectRelease(removedIterator)
            removedIterator = 0
        }
        if let port = notifyPort {
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
        if let box = retainedBox {
            retainedBox = nil
            // Отпускаем box после того, как очередь отработает любые уже поставленные IOKit-уведомления.
            queue.async {
                box.release()
            }
        }
    }

    deinit {
        stop()
    }

    static func makeAppleUSBMatchingDict() -> CFMutableDictionary? {
        guard let dict = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { return nil }
        dict[kIOPropertyMatchKey] = ["idVendor": NSNumber(value: appleVendorID)]
        return dict
    }

    private static func drainIterator(_ iterator: io_iterator_t) {
        var obj = IOIteratorNext(iterator)
        while obj != 0 {
            IOObjectRelease(obj)
            obj = IOIteratorNext(iterator)
        }
    }

    private func scheduleNotification(isAttach: Bool) {
        debounceWorkItem?.cancel()
        followUpWorkItem?.cancel()

        // Даём usbmuxd ~650 мс после USB-события для завершения рукопожатия
        let primary = DispatchWorkItem { [weak self] in
            self?.onChange?()
        }
        debounceWorkItem = primary
        queue.asyncAfter(deadline: .now() + .milliseconds(isAttach ? 650 : 300), execute: primary)

        // При подключении iPhone иногда появляется в usbmuxd через 1.5–2 с
        if isAttach {
            let followUp = DispatchWorkItem { [weak self] in
                self?.onChange?()
            }
            followUpWorkItem = followUp
            queue.asyncAfter(deadline: .now() + .milliseconds(2100), execute: followUp)
        }
    }

    private static let deviceAddedCallback: IOServiceMatchingCallback = { refcon, iterator in
        drainIterator(iterator)
        guard let refcon else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(refcon).takeUnretainedValue()
        box.monitor?.scheduleNotification(isAttach: true)
    }

    private static let deviceRemovedCallback: IOServiceMatchingCallback = { refcon, iterator in
        drainIterator(iterator)
        guard let refcon else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(refcon).takeUnretainedValue()
        box.monitor?.scheduleNotification(isAttach: false)
    }
}
