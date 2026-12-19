import Foundation

// Typed views over the `result` objects of the read-only methods. Every field is optional and
// read through the lenient `JSONValue` accessors, so numbers-as-strings, nulls, missing and
// unknown keys never fail decoding. Values here are RAW (unscaled); see `ScalingProfile`.

/// `Marstek.GetDevice` result.
public struct DeviceInfo: Codable, Sendable, Equatable {
    /// Model string, e.g. `VenusE` (hardware v2) or `VenusE 3.0`.
    public var model: String?
    /// Firmware version number (`ver`), e.g. 154.
    public var firmware: Int?
    public var bleMac: String?
    public var wifiMac: String?
    public var wifiName: String?
    public var ip: String?
    /// The `src` field of the response, e.g. `VenusE-24215edb178f`.
    public var source: String?

    public init(model: String? = nil, firmware: Int? = nil, bleMac: String? = nil, wifiMac: String? = nil,
                wifiName: String? = nil, ip: String? = nil, source: String? = nil) {
        self.model = model
        self.firmware = firmware
        self.bleMac = bleMac
        self.wifiMac = wifiMac
        self.wifiName = wifiName
        self.ip = ip
        self.source = source
    }

    public init(result: JSONValue, source: String? = nil) {
        model = result["device"]?.stringValue
        firmware = result["ver"]?.intValue
        bleMac = result["ble_mac"]?.stringValue
        wifiMac = result["wifi_mac"]?.stringValue
        wifiName = result["wifi_name"]?.stringValue
        ip = result["ip"]?.stringValue
        self.source = source
    }

    public var hardware: HardwareGeneration { HardwareGeneration(model: model) }

    /// Human-friendly model name, e.g. "Venus E 3.0".
    public var displayModel: String {
        guard let model else { return "Marstek battery" }
        return model.replacingOccurrences(of: "Venus", with: "Venus ")
            .replacingOccurrences(of: "  ", with: " ")
    }
}

/// `Bat.GetStatus` result (raw).
public struct BatteryStatusResponse: Sendable, Equatable {
    public var soc: Double?
    public var chargeAllowed: Bool?
    public var dischargeAllowed: Bool?
    public var temperature: Double?
    public var remainingCapacity: Double?
    public var ratedCapacity: Double?
    /// Undocumented, reported by some firmwares (centivolts).
    public var voltage: Double?
    /// Undocumented, reported by some firmwares (centiamperes).
    public var current: Double?

    public init(result: JSONValue) {
        soc = result["soc"]?.doubleValue ?? result["bat_soc"]?.doubleValue
        chargeAllowed = result["charg_flag"]?.boolValue
        dischargeAllowed = result["dischrg_flag"]?.boolValue
        temperature = result["bat_temp"]?.doubleValue
        remainingCapacity = result["bat_capacity"]?.doubleValue
        ratedCapacity = result["rated_capacity"]?.doubleValue
        // Undocumented; names differ between firmwares.
        voltage = ["bat_voltage", "bat_volt", "bat_vol", "bat_v", "battery_voltage"]
            .lazy.compactMap { result[$0]?.doubleValue }.first
        current = ["bat_current", "bat_cur", "bat_curr", "bat_i", "battery_current"]
            .lazy.compactMap { result[$0]?.doubleValue }.first
    }
}

/// `ES.GetStatus` result (raw).
public struct EnergySystemStatusResponse: Sendable, Equatable {
    public var soc: Double?
    public var totalCapacity: Double?
    public var pvPower: Double?
    public var onGridPower: Double?
    public var offGridPower: Double?
    public var batteryPower: Double?
    public var totalGridInputEnergy: Double?
    public var totalGridOutputEnergy: Double?
    public var totalLoadEnergy: Double?

    public init(result: JSONValue) {
        soc = result["bat_soc"]?.doubleValue
        totalCapacity = result["bat_cap"]?.doubleValue
        pvPower = result["pv_power"]?.doubleValue
        onGridPower = result["ongrid_power"]?.doubleValue
        offGridPower = result["offgrid_power"]?.doubleValue
        batteryPower = result["bat_power"]?.doubleValue
        totalGridInputEnergy = result["total_grid_input_energy"]?.doubleValue
        totalGridOutputEnergy = result["total_grid_output_energy"]?.doubleValue
        totalLoadEnergy = result["total_load_energy"]?.doubleValue
    }
}

/// `ES.GetMode` result (raw). In Auto/AI mode it also carries the CT meter fields.
public struct EnergySystemModeResponse: Sendable, Equatable {
    public var mode: String?
    public var onGridPower: Double?
    public var offGridPower: Double?
    public var soc: Double?
    /// CT fields (same keys as `EM.GetStatus`), valid in Auto/AI mode.
    public var meter: EnergyMeterResponse

    public init(result: JSONValue) {
        mode = result["mode"]?.stringValue
        onGridPower = result["ongrid_power"]?.doubleValue
        offGridPower = result["offgrid_power"]?.doubleValue
        soc = result["bat_soc"]?.doubleValue
        meter = EnergyMeterResponse(result: result)
    }

    public var ctConnected: Bool? { meter.ctConnected }
    public var ctTotalPower: Double? { meter.totalPower }
}

/// `EM.GetStatus` result (raw): the CT / energy meter at the home's grid connection.
public struct EnergyMeterResponse: Sendable, Equatable {
    public var ctConnected: Bool?
    public var phaseAPower: Double?
    public var phaseBPower: Double?
    public var phaseCPower: Double?
    /// Net power at the meter, W (positive = importing from the grid).
    public var totalPower: Double?
    /// Cumulative import, raw units of 0.1 Wh.
    public var inputEnergy: Double?
    /// Cumulative export, raw units of 0.1 Wh.
    public var outputEnergy: Double?

    public init(result: JSONValue) {
        ctConnected = result["ct_state"]?.boolValue
        phaseAPower = result["a_power"]?.doubleValue
        phaseBPower = result["b_power"]?.doubleValue
        phaseCPower = result["c_power"]?.doubleValue
        totalPower = result["total_power"]?.doubleValue
        inputEnergy = result["input_energy"]?.doubleValue
        outputEnergy = result["output_energy"]?.doubleValue
    }

    /// True when the response carries any meter data at all.
    public var hasData: Bool {
        ctConnected != nil || totalPower != nil || phaseAPower != nil || inputEnergy != nil
    }
}

/// `Wifi.GetStatus` result.
public struct WifiStatusResponse: Sendable, Equatable {
    public var ssid: String?
    public var rssi: Int?
    public var ip: String?
    public var gateway: String?

    public init(result: JSONValue) {
        ssid = result["ssid"]?.stringValue
        rssi = result["rssi"]?.intValue
        ip = result["sta_ip"]?.stringValue
        gateway = result["sta_gate"]?.stringValue
    }
}
