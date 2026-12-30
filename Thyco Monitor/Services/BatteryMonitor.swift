import Foundation
import IOKit
import IOKit.ps
import notify

struct BatterySnapshot {
    let percentage: Int?
    let isCharging: Bool
    let chargingPowerWatts: Int?

    nonisolated static let unavailable = BatterySnapshot(
        percentage: nil,
        isCharging: false,
        chargingPowerWatts: nil
    )

    var chargingPowerDisplay: String? {
        guard isCharging, let chargingPowerWatts else { return nil }
        return "\(chargingPowerWatts)"
    }
}

enum BatteryMonitor {
    nonisolated static func snapshot() -> BatterySnapshot {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return .unavailable
        }

        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSIsPresentKey] as? Bool == true,
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = info[kIOPSCurrentCapacityKey] as? Int
            else { continue }

            let isOnACPower = info[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let isActivelyCharging = info[kIOPSIsChargingKey] as? Bool ?? false
            let isPluggedIn = isOnACPower || isActivelyCharging

            return BatterySnapshot(
                percentage: current,
                isCharging: isPluggedIn,
                chargingPowerWatts: isPluggedIn ? readChargingPowerWatts() : nil
            )
        }

        return .unavailable
    }

    /// 优先取 SMC 的 DC-IN 功率，其次退到电池服务的遥测数据；
    /// telemetry 短暂异常时返回 0W，避免用适配器额定功率造成「虚高后骤降」的错觉。
    nonisolated private static func readChargingPowerWatts() -> Int {
        if let smcPower = SMCService.shared.dcInPower(), smcPower > 0,
           let watts = Int(exactly: smcPower.rounded()) {
            return watts
        }

        guard let service = matchingBatteryService() else { return 0 }
        defer { IOObjectRelease(service) }

        if let telemetry = registryDictionary(service, key: "PowerTelemetryData") {
            if let watts = positiveInt(telemetry["SystemPowerIn"], maxValue: 500_000).flatMap(wattsFromMilliwatts) {
                return watts
            }
            if let watts = watts(current: telemetry["SystemCurrentIn"], voltage: telemetry["SystemVoltageIn"]) {
                return watts
            }
        }

        if let charger = registryDictionary(service, key: "ChargerData"),
           let watts = watts(current: charger["ChargingCurrent"], voltage: charger["ChargingVoltage"]) {
            return watts
        }

        return 0
    }

    nonisolated private static func registryDictionary(
        _ service: io_registry_entry_t,
        key: String
    ) -> [String: Any]? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
    }

    nonisolated static func watts(current: Any?, voltage: Any?) -> Int? {
        guard let currentMilliAmps = positiveInt(current), let voltageMilliVolts = positiveInt(voltage) else {
            return nil
        }
        let (product, overflow) = currentMilliAmps.multipliedReportingOverflow(by: voltageMilliVolts)
        return overflow ? nil : wattsFromMilliwatts(product / 1000)
    }

    nonisolated private static func wattsFromMilliwatts(_ milliwatts: Int) -> Int? {
        guard milliwatts > 0 else { return nil }
        let watts = (milliwatts + 500) / 1000
        return watts > 0 ? watts : nil
    }

    nonisolated private static func matchingBatteryService() -> io_registry_entry_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("AppleSmartBattery"),
            &iterator
        ) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        let service = IOIteratorNext(iterator)
        return service == 0 ? nil : service
    }

    nonisolated private static func positiveInt(_ value: Any?, maxValue: Int = Int.max) -> Int? {
        guard let rawValue = (value as? NSNumber)?.intValue, rawValue > 0, rawValue <= maxValue else {
            return nil
        }
        return rawValue
    }
}

/// IOPS 的同一电源变更通知。使用可注销的 token，避免反复创建 RunLoopSource 时遗留 Mach 端口。
@MainActor
final class BatteryPowerSourceObserver {
    private var token: Int32?

    func start(onChange: @escaping @MainActor @Sendable () -> Void) {
        stop()
        var registration: Int32 = 0
        let status = notify_register_dispatch(kIOPSTimeRemainingNotificationKey, &registration, .main) { [weak self] id in
            MainActor.assumeIsolated {
                if self?.token == id { onChange() }
            }
        }
        if status == NOTIFY_STATUS_OK { token = registration }
    }

    func stop() {
        if let token { notify_cancel(token) }
        token = nil
    }

    deinit {
        if let token { notify_cancel(token) }
    }
}
