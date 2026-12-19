import XCTest
@testable import MarstekKit

final class DecodingTests: XCTestCase {
    // MARK: JSONValue

    func testLenientNumbers() throws {
        let value = try XCTUnwrap(JSONValue.parse(Data(#"{"a":"76","b":" -12.5 ","c":3,"d":"x","e":null,"f":"3,5","g":true}"#.utf8)))
        XCTAssertEqual(value["a"]?.doubleValue, 76)
        XCTAssertEqual(value["a"]?.intValue, 76)
        XCTAssertEqual(value["b"]?.doubleValue, -12.5)
        XCTAssertNil(value["b"]?.intValue, "non-integral values have no intValue")
        XCTAssertEqual(value["c"]?.intValue, 3)
        XCTAssertNil(value["d"]?.doubleValue)
        XCTAssertNil(value["e"]?.doubleValue)
        XCTAssertEqual(value["f"]?.doubleValue, 3.5)
        XCTAssertNil(value["g"]?.doubleValue, "booleans are not numbers")
        XCTAssertNil(value["missing"])
    }

    func testLenientBooleans() throws {
        let value = try XCTUnwrap(JSONValue.parse(Data(#"{"a":true,"b":0,"c":"true","d":"1","e":2,"f":"maybe"}"#.utf8)))
        XCTAssertEqual(value["a"]?.boolValue, true)
        XCTAssertEqual(value["b"]?.boolValue, false)
        XCTAssertEqual(value["c"]?.boolValue, true)
        XCTAssertEqual(value["d"]?.boolValue, true)
        XCTAssertNil(value["e"]?.boolValue)
        XCTAssertNil(value["f"]?.boolValue)
    }

    func testStringValueRendersIntegralNumbersWithoutFraction() throws {
        XCTAssertEqual(JSONValue.number(139).stringValue, "139")
        XCTAssertEqual(JSONValue.string("  ").stringValue, nil)
    }

    // MARK: Responses

    func testDeviceInfoV2() throws {
        let info = DeviceInfo(result: try Fixture.result("device_v2"))
        XCTAssertEqual(info.model, "VenusE")
        XCTAssertEqual(info.firmware, 154)
        XCTAssertEqual(info.hardware, .v2)
        XCTAssertEqual(info.wifiName, "MY_HOME")
        XCTAssertEqual(info.ip, "192.168.1.50")
        XCTAssertEqual(info.displayModel, "Venus E")
    }

    func testDeviceInfoV3WithStringFirmwareAndUnknownKeys() throws {
        let info = DeviceInfo(result: try Fixture.result("device_v3"))
        XCTAssertEqual(info.model, "VenusE 3.0")
        XCTAssertEqual(info.firmware, 139)
        XCTAssertEqual(info.hardware, .v3)
        XCTAssertEqual(info.displayModel, "Venus E 3.0")
    }

    func testEnergySystemStatusV2() throws {
        let status = EnergySystemStatusResponse(result: try Fixture.result("es_status_v2"))
        XCTAssertEqual(status.soc, 98)
        XCTAssertEqual(status.totalCapacity, 5120)
        XCTAssertEqual(status.batteryPower, -350)
        XCTAssertEqual(status.onGridPower, -340)
        XCTAssertEqual(status.offGridPower, 0)
        XCTAssertEqual(status.totalGridInputEnergy, 3273)
    }

    func testEnergySystemStatusV3StringsNullsAndUnknownKeys() throws {
        let status = EnergySystemStatusResponse(result: try Fixture.result("es_status_v3_strings"))
        XCTAssertEqual(status.soc, 76)
        XCTAssertEqual(status.totalCapacity, 5120)
        XCTAssertEqual(status.batteryPower, 812.5)
        XCTAssertEqual(status.onGridPower, 845)
        XCTAssertNil(status.pvPower)
        XCTAssertNil(status.totalLoadEnergy)
    }

    func testBatteryStatusV2() throws {
        let status = BatteryStatusResponse(result: try Fixture.result("bat_status_v2"))
        XCTAssertEqual(status.soc, 98)
        XCTAssertEqual(status.chargeAllowed, true)
        XCTAssertEqual(status.dischargeAllowed, true)
        XCTAssertEqual(status.temperature, 25)
        XCTAssertEqual(status.remainingCapacity, 5017)
        XCTAssertEqual(status.ratedCapacity, 5120)
        XCTAssertNil(status.voltage)
    }

    func testBatteryStatusV3MixedTypes() throws {
        let status = BatteryStatusResponse(result: try Fixture.result("bat_status_v3"))
        XCTAssertEqual(status.soc, 76)
        XCTAssertEqual(status.chargeAllowed, true)
        XCTAssertEqual(status.dischargeAllowed, true)
        XCTAssertEqual(status.temperature, 255)
        XCTAssertEqual(status.voltage, 5280)
        XCTAssertEqual(status.current, 1540)
    }

    func testBatteryStatusPartialDoesNotFail() throws {
        let status = BatteryStatusResponse(result: try Fixture.result("bat_status_partial"))
        XCTAssertNil(status.soc)
        XCTAssertNil(status.temperature)
        XCTAssertNil(status.ratedCapacity)
        XCTAssertNil(status.chargeAllowed)
        XCTAssertNil(status.remainingCapacity)
    }

    func testEnergySystemMode() throws {
        let mode = EnergySystemModeResponse(result: try Fixture.result("es_mode"))
        XCTAssertEqual(mode.mode, "Auto")
        XCTAssertEqual(mode.onGridPower, 100)
        XCTAssertEqual(mode.soc, 98)
        XCTAssertEqual(mode.ctConnected, false)
    }

    func testRPCErrorResponse() throws {
        let response = try XCTUnwrap(RPCResponse(data: try Fixture.data("rpc_error")))
        XCTAssertEqual(response.id, 4)
        XCTAssertEqual(response.error?.code, -32601)
        XCTAssertEqual(response.error?.message, "Method not found")
        XCTAssertNil(response.result)
    }

    func testMalformedResponseIsRejected() throws {
        XCTAssertNil(RPCResponse(data: try Fixture.data("malformed_truncated")))
        XCTAssertNil(RPCResponse(data: Data("[1,2]".utf8)), "a JSON array is not a response")
        XCTAssertNil(RPCResponse(data: Data()))
    }

    func testResultThatIsNotAnObject() throws {
        let response = try XCTUnwrap(RPCResponse(data: try Fixture.data("result_not_object")))
        XCTAssertNil(response.result?.objectValue)
    }

    func testStringIDIsAccepted() throws {
        let response = try XCTUnwrap(RPCResponse(data: try Fixture.data("string_id")))
        XCTAssertEqual(response.id, 7)
    }

    func testRequestEncodingMatchesSpecShape() throws {
        let data = RPCRequestEncoder.encode(id: 42, method: MarstekMethod.batteryStatus, params: MarstekMethod.instanceParams)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"id":42,"method":"Bat.GetStatus","params":{"id":0}}"#)

        let device = RPCRequestEncoder.encode(id: 1, method: MarstekMethod.getDevice, params: MarstekMethod.deviceParams)
        XCTAssertEqual(String(decoding: device, as: UTF8.self), #"{"id":1,"method":"Marstek.GetDevice","params":{"ble_mac":"0"}}"#)
    }

    func testSnapshotRoundTripsThroughCodable() throws {
        let snapshot = BatterySnapshot.sample(.discharging, at: Date(timeIntervalSince1970: 1_700_000_000))
        let decoded = try JSONDecoder().decode(BatterySnapshot.self, from: try JSONEncoder().encode(snapshot))
        XCTAssertEqual(decoded, snapshot)
    }
}
