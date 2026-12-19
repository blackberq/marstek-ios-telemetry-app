import Foundation

public enum ChargingState: String, Codable, Sendable {
    case charging
    case discharging
    case idle
    case unknown

    /// Power within ±`idleThreshold` W counts as idle (standby draw, CT noise).
    public static let idleThreshold: Double = 10

    public init(batteryPowerW: Double?) {
        guard let power = batteryPowerW else {
            self = .unknown
            return
        }
        if power > Self.idleThreshold {
            self = .charging
        } else if power < -Self.idleThreshold {
            self = .discharging
        } else {
            self = .idle
        }
    }

    public var label: String {
        switch self {
        case .charging: return String(localized: "Charging", bundle: .module)
        case .discharging: return String(localized: "Discharging", bundle: .module)
        case .idle: return String(localized: "Idle", bundle: .module)
        case .unknown: return String(localized: "Unknown", bundle: .module)
        }
    }
}

/// Sign conventions. Per ha-marstek-local-api, `bat_power` > 0 means charging and
/// `ongrid_power` > 0 means power flowing from the grid into the battery's AC port.
/// The spec doesn't say, so the user can flip either sign in Settings.
public struct PowerPolarity: Codable, Sendable, Equatable {
    public var invertBatteryPower: Bool
    public var invertGridPower: Bool

    public init(invertBatteryPower: Bool = false, invertGridPower: Bool = false) {
        self.invertBatteryPower = invertBatteryPower
        self.invertGridPower = invertGridPower
    }

    public static let standard = PowerPolarity()
}

/// Everything the UI and widgets show, in physical units. All values optional: firmware varies.
public struct BatterySnapshot: Codable, Sendable, Equatable {
    /// When the data was read from the device.
    public var timestamp: Date
    /// State of charge, 0…100 %.
    public var soc: Double?
    /// Battery power in W; positive = charging, negative = discharging.
    public var batteryPowerW: Double?
    /// True when `batteryPowerW` was estimated (no `bat_power` field): from voltage × current, or
    /// from the AC ports.
    public var batteryPowerIsDerived: Bool
    /// AC power on the grid-tied port in W; positive = drawn from the grid, negative = fed to the home.
    public var gridPowerW: Double?
    /// AC power on the off-grid (backup) socket in W.
    public var offGridPowerW: Double?
    public var temperatureC: Double?
    public var remainingCapacityWh: Double?
    public var ratedCapacityWh: Double?
    /// Operating mode, e.g. `Auto`, `AI`, `Manual`, `Passive`, `UPS`.
    public var mode: String?
    public var chargeAllowed: Bool?
    public var dischargeAllowed: Bool?
    public var deviceModel: String?
    public var firmware: Int?
    /// Problems with individual requests while assembling this snapshot (shown in Debug).
    public var warnings: [String]

    // Extended telemetry (all optional; older cached snapshots decode them as nil).

    /// Pack voltage in V (undocumented `bat_voltage`).
    public var batteryVoltageV: Double?
    /// Pack current in A, positive = charging (undocumented `bat_current`).
    public var batteryCurrentA: Double?
    /// CT / energy meter connected.
    public var meterConnected: Bool?
    /// Net power at the home's grid connection in W, positive = importing.
    public var meterPowerW: Double?
    /// Per-phase power at the meter (A, B, C) in W.
    public var phasePowersW: [Double]?
    /// Lifetime energy imported/exported at the meter, Wh.
    public var meterImportWh: Double?
    public var meterExportWh: Double?
    /// Lifetime energy into / out of the battery's AC port, Wh (`total_grid_input/output_energy`).
    public var totalChargedWh: Double?
    public var totalDischargedWh: Double?
    /// Lifetime energy delivered by the off-grid socket, Wh.
    public var totalOffGridWh: Double?
    /// Solar input (Venus A/D only), W.
    public var pvPowerW: Double?
    public var wifiSSID: String?
    /// Wi‑Fi signal strength, dBm.
    public var wifiRSSI: Int?
    /// The battery this snapshot belongs to (`ConnectionSettings.targetID`), so a cache can never
    /// hand one battery's data to another.
    public var source: String?
    /// When each slow-tier group was actually read. Carried-over values keep their original time,
    /// so they expire instead of rolling forward forever.
    public var modeReadAt: Date?
    public var meterReadAt: Date?
    public var wifiReadAt: Date?
    public var countersReadAt: Date?

    public init(
        timestamp: Date = Date(),
        soc: Double? = nil,
        batteryPowerW: Double? = nil,
        batteryPowerIsDerived: Bool = false,
        gridPowerW: Double? = nil,
        offGridPowerW: Double? = nil,
        temperatureC: Double? = nil,
        remainingCapacityWh: Double? = nil,
        ratedCapacityWh: Double? = nil,
        mode: String? = nil,
        chargeAllowed: Bool? = nil,
        dischargeAllowed: Bool? = nil,
        deviceModel: String? = nil,
        firmware: Int? = nil,
        warnings: [String] = [],
        batteryVoltageV: Double? = nil,
        batteryCurrentA: Double? = nil,
        meterConnected: Bool? = nil,
        meterPowerW: Double? = nil,
        phasePowersW: [Double]? = nil,
        meterImportWh: Double? = nil,
        meterExportWh: Double? = nil,
        totalChargedWh: Double? = nil,
        totalDischargedWh: Double? = nil,
        totalOffGridWh: Double? = nil,
        pvPowerW: Double? = nil,
        wifiSSID: String? = nil,
        wifiRSSI: Int? = nil,
        source: String? = nil,
        modeReadAt: Date? = nil,
        meterReadAt: Date? = nil,
        wifiReadAt: Date? = nil,
        countersReadAt: Date? = nil
    ) {
        self.timestamp = timestamp
        self.soc = soc
        self.batteryPowerW = batteryPowerW
        self.batteryPowerIsDerived = batteryPowerIsDerived
        self.gridPowerW = gridPowerW
        self.offGridPowerW = offGridPowerW
        self.temperatureC = temperatureC
        self.remainingCapacityWh = remainingCapacityWh
        self.ratedCapacityWh = ratedCapacityWh
        self.mode = mode
        self.chargeAllowed = chargeAllowed
        self.dischargeAllowed = dischargeAllowed
        self.deviceModel = deviceModel
        self.firmware = firmware
        self.warnings = warnings
        self.batteryVoltageV = batteryVoltageV
        self.batteryCurrentA = batteryCurrentA
        self.meterConnected = meterConnected
        self.meterPowerW = meterPowerW
        self.phasePowersW = phasePowersW
        self.meterImportWh = meterImportWh
        self.meterExportWh = meterExportWh
        self.totalChargedWh = totalChargedWh
        self.totalDischargedWh = totalDischargedWh
        self.totalOffGridWh = totalOffGridWh
        self.pvPowerW = pvPowerW
        self.wifiSSID = wifiSSID
        self.wifiRSSI = wifiRSSI
        self.source = source
        self.modeReadAt = modeReadAt
        self.meterReadAt = meterReadAt
        self.wifiReadAt = wifiReadAt
        self.countersReadAt = countersReadAt
    }

    public var chargingState: ChargingState { ChargingState(batteryPowerW: batteryPowerW) }

    /// SOC as 0…1 for gauges.
    public var socFraction: Double? {
        soc.map { min(max($0 / 100, 0), 1) }
    }

    /// Whether the snapshot holds anything worth showing.
    public var hasData: Bool {
        soc != nil || batteryPowerW != nil || gridPowerW != nil
    }

    public func age(at date: Date = Date()) -> TimeInterval {
        date.timeIntervalSince(timestamp)
    }

    /// Snapshots older than this are shown as stale.
    public static let staleAfter: TimeInterval = 20 * 60

    public func isStale(at date: Date = Date()) -> Bool {
        age(at: date) > Self.staleAfter
    }

    // MARK: Derived figures

    /// Equivalent full cycles: lifetime discharged energy ÷ rated capacity.
    public var cycleEstimate: Double? {
        guard let discharged = totalDischargedWh, let rated = ratedCapacityWh, rated > 0 else { return nil }
        return discharged / rated
    }

    /// Lifetime AC-to-AC efficiency (discharged ÷ charged), once enough energy went through.
    public var roundTripEfficiency: Double? {
        guard let charged = totalChargedWh, let discharged = totalDischargedWh, charged >= 1000 else { return nil }
        let value = discharged / charged
        return (0.3...1.05).contains(value) ? min(value, 1) : nil
    }

    /// Estimated time until full (charging) or until the discharge reserve is reached.
    public func timeEstimate(reservePercent: Double) -> TimeEstimate? {
        guard let soc, let power = batteryPowerW, let rated = ratedCapacityWh, rated > 0,
              abs(power) >= 30 else { return nil }
        let seconds: Double
        let kind: TimeEstimate.Kind
        if power > 0 {
            guard soc < 99.5 else { return nil }
            seconds = rated * (100 - soc) / 100 / power * 3600
            kind = .untilFull
        } else {
            guard soc > reservePercent + 0.5 else { return nil }
            seconds = rated * (soc - reservePercent) / 100 / -power * 3600
            kind = .untilReserve
        }
        guard seconds.isFinite, seconds > 0, seconds < 72 * 3600 else { return nil }
        return TimeEstimate(kind: kind, seconds: seconds)
    }

    /// Keeps slow-tier values (mode, meter, Wi‑Fi, counters) from an earlier snapshot of the same
    /// battery when this refresh didn't read them — but only while each value itself is younger
    /// than `maxAge` (measured from when it was read, not from the previous snapshot).
    public func fillingSlowFields(from previous: BatterySnapshot?, maxAge: TimeInterval = 15 * 60) -> BatterySnapshot {
        guard let previous else { return self }
        if let mine = source, let theirs = previous.source, mine != theirs { return self }
        func fresh(_ readAt: Date?) -> Bool {
            // Older caches have no per-group time: fall back to the snapshot time once.
            timestamp.timeIntervalSince(readAt ?? previous.timestamp) < maxAge
        }
        var merged = self
        if mode == nil, previous.mode != nil, fresh(previous.modeReadAt) {
            merged.mode = previous.mode
            merged.modeReadAt = previous.modeReadAt ?? previous.timestamp
        }
        if meterConnected == nil, meterPowerW == nil, previous.meterConnected != nil || previous.meterPowerW != nil,
           fresh(previous.meterReadAt) {
            merged.meterConnected = previous.meterConnected
            merged.meterPowerW = previous.meterPowerW
            merged.phasePowersW = previous.phasePowersW
            merged.meterImportWh = previous.meterImportWh
            merged.meterExportWh = previous.meterExportWh
            merged.meterReadAt = previous.meterReadAt ?? previous.timestamp
        }
        if wifiSSID == nil, wifiRSSI == nil, previous.wifiSSID != nil || previous.wifiRSSI != nil, fresh(previous.wifiReadAt) {
            merged.wifiSSID = previous.wifiSSID
            merged.wifiRSSI = previous.wifiRSSI
            merged.wifiReadAt = previous.wifiReadAt ?? previous.timestamp
        }
        if totalChargedWh == nil, totalDischargedWh == nil, previous.totalChargedWh != nil, fresh(previous.countersReadAt) {
            merged.totalChargedWh = previous.totalChargedWh
            merged.totalDischargedWh = previous.totalDischargedWh
            merged.totalOffGridWh = previous.totalOffGridWh
            merged.countersReadAt = previous.countersReadAt ?? previous.timestamp
        }
        // Static device facts don't expire.
        merged.deviceModel = deviceModel ?? previous.deviceModel
        merged.firmware = firmware ?? previous.firmware
        return merged
    }
}

public struct TimeEstimate: Sendable, Equatable {
    public enum Kind: Sendable {
        case untilFull
        case untilReserve
    }

    public var kind: Kind
    public var seconds: TimeInterval
}

/// How to convert raw device values (set from user settings).
public struct ScalingOptions: Sendable, Equatable {
    public var polarity: PowerPolarity
    public var energyCounterScale: EnergyCounterScale
    public var temperatureScale: TemperatureScale

    public init(polarity: PowerPolarity = .standard, energyCounterScale: EnergyCounterScale = .automatic,
                temperatureScale: TemperatureScale = .automatic) {
        self.polarity = polarity
        self.energyCounterScale = energyCounterScale
        self.temperatureScale = temperatureScale
    }

    public static let standard = ScalingOptions()
}

/// Combines the raw responses into a `BatterySnapshot`. Pure and deterministic → unit-tested.
public enum SnapshotAssembler {
    public static func assemble(
        device: DeviceInfo?,
        energySystem: EnergySystemStatusResponse?,
        battery: BatteryStatusResponse?,
        mode: EnergySystemModeResponse?,
        meter: EnergyMeterResponse? = nil,
        wifi: WifiStatusResponse? = nil,
        polarity: PowerPolarity = .standard,
        energyCounterScale: EnergyCounterScale = .automatic,
        temperatureScale: TemperatureScale = .automatic,
        timestamp: Date = Date(),
        warnings: [String] = []
    ) -> BatterySnapshot {
        let profile = ScalingProfile(device: device)

        let soc = [energySystem?.soc, battery?.soc, mode?.soc]
            .compactMap { $0 }
            .first(where: { (0...100).contains($0) })

        var grid = energySystem?.onGridPower ?? mode?.onGridPower
        if polarity.invertGridPower, let value = grid { grid = -value }
        let offGrid = energySystem?.offGridPower ?? mode?.offGridPower
        let portPower = grid.map { $0 - (offGrid ?? 0) + (energySystem?.pvPower ?? 0) }

        var power = profile.batteryPower(energySystem?.batteryPower)
        // The battery's power (reported, else from the AC ports) tells which current unit is right.
        let electrical = profile.electrical(voltageRaw: battery?.voltage, currentRaw: battery?.current,
                                            measuredPowerW: power, estimatedPowerW: portPower)
        let voltage = electrical.volts
        var current = electrical.amps

        var derived = false
        if power == nil, let volts = voltage, let amps = current, (-6000...6000).contains(volts * amps) {
            power = volts * amps
            derived = true
        }
        if polarity.invertBatteryPower {
            if let value = power { power = -value }
            if let value = current { current = -value }
        }
        // Some firmwares (e.g. Venus E 3.0) report neither `bat_power` nor voltage/current. The
        // battery is AC-coupled: what it takes or gives passes its grid and off-grid ports (plus PV
        // on models that have it), so its power follows from them. `grid` already has the user's
        // sign correction, so the battery-sign switch doesn't apply here.
        // Only when the firmware doesn't send `bat_power` at all: an implausible value is a
        // scaling problem to surface, not to paper over.
        if power == nil, energySystem?.batteryPower == nil, let portPower {
            power = portPower
            derived = true
        }

        let rated = [battery?.ratedCapacity, energySystem?.totalCapacity]
            .compactMap { $0 }
            .first(where: { $0 > 0 && $0 < 100_000 })

        // Meter: EM.GetStatus, else the CT fields of ES.GetMode.
        let meterSource = (meter?.hasData == true ? meter : nil) ?? (mode?.meter.hasData == true ? mode?.meter : nil)
        let phases = [meterSource?.phaseAPower, meterSource?.phaseBPower, meterSource?.phaseCPower].compactMap { $0 }

        return BatterySnapshot(
            timestamp: timestamp,
            soc: soc,
            batteryPowerW: power,
            batteryPowerIsDerived: derived,
            gridPowerW: grid,
            offGridPowerW: offGrid,
            temperatureC: profile.temperature(battery?.temperature, unit: temperatureScale),
            remainingCapacityWh: profile.remainingCapacity(battery?.remainingCapacity, soc: soc, rated: rated)
                ?? estimatedRemaining(soc: soc, rated: rated),
            ratedCapacityWh: rated,
            mode: mode?.mode,
            chargeAllowed: battery?.chargeAllowed,
            dischargeAllowed: battery?.dischargeAllowed,
            deviceModel: device?.model,
            firmware: device?.firmware,
            warnings: warnings,
            batteryVoltageV: voltage,
            batteryCurrentA: current,
            meterConnected: meterSource?.ctConnected,
            meterPowerW: meterSource?.totalPower,
            phasePowersW: phases.count == 3 ? phases : nil,
            meterImportWh: ScalingProfile.meterEnergy(meterSource?.inputEnergy),
            meterExportWh: ScalingProfile.meterEnergy(meterSource?.outputEnergy),
            totalChargedWh: profile.energyCounter(energySystem?.totalGridInputEnergy, unit: energyCounterScale),
            totalDischargedWh: profile.energyCounter(energySystem?.totalGridOutputEnergy, unit: energyCounterScale),
            totalOffGridWh: profile.energyCounter(energySystem?.totalLoadEnergy, unit: energyCounterScale),
            pvPowerW: energySystem?.pvPower,
            wifiSSID: wifi?.ssid,
            wifiRSSI: wifi?.rssi,
            modeReadAt: mode == nil ? nil : timestamp,
            meterReadAt: meterSource == nil ? nil : timestamp,
            wifiReadAt: wifi == nil ? nil : timestamp,
            countersReadAt: energySystem?.totalGridInputEnergy == nil ? nil : timestamp
        )
    }

    private static func estimatedRemaining(soc: Double?, rated: Double?) -> Double? {
        guard let soc, let rated else { return nil }
        return soc / 100 * rated
    }
}
