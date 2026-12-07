import XCTest
@testable import AddressParsing

final class RemoteDesktopAddressTests: XCTestCase {
    private func vnc(_ text: String) -> (String, Int)? {
        RemoteDesktopAddress.parse(text, vnc: true).map { ($0.host, $0.port) }
    }
    private func rdp(_ text: String) -> (String, Int)? {
        RemoteDesktopAddress.parse(text, vnc: false).map { ($0.host, $0.port) }
    }
    private func assertParses(_ result: (String, Int)?, _ host: String, _ port: Int, line: UInt = #line) {
        XCTAssertEqual(result?.0, host, line: line)
        XCTAssertEqual(result?.1, port, line: line)
    }

    func testNoPortMeansDefault() {
        assertParses(vnc("10.42.0.50"), "10.42.0.50", 0)
        assertParses(vnc("  mypc.local \n"), "mypc.local", 0)
        assertParses(rdp("10.42.0.50"), "10.42.0.50", 0)
    }

    func testExplicitPort() {
        for port in 5901...5904 {
            assertParses(vnc("10.42.0.50:\(port)"), "10.42.0.50", port)
        }
        assertParses(vnc("10.42.0.50:5900"), "10.42.0.50", 5900)
        assertParses(vnc("mypc.local:100"), "mypc.local", 100)
        assertParses(vnc("mypc:65535"), "mypc", 65535)
        assertParses(rdp("10.42.0.50:3390"), "10.42.0.50", 3390)
    }

    func testVNCDisplayNumbers() {
        assertParses(vnc("10.42.0.50:0"), "10.42.0.50", 5900)
        assertParses(vnc("10.42.0.50:1"), "10.42.0.50", 5901)
        assertParses(vnc("10.42.0.50:4"), "10.42.0.50", 5904)
        assertParses(vnc("10.42.0.50:99"), "10.42.0.50", 5999)
        assertParses(vnc("[2001:db8::1]:2"), "2001:db8::1", 5902)
    }

    func testRDPHasNoDisplayNumbers() {
        assertParses(rdp("10.42.0.50:1"), "10.42.0.50", 1)
        XCTAssertNil(rdp("10.42.0.50:0"))
        XCTAssertNil(rdp("10.42.0.50::3389"))
    }

    func testVNCDoubleColonIsAlwaysAPort() {
        assertParses(vnc("10.42.0.50::5901"), "10.42.0.50", 5901)
        assertParses(vnc("10.42.0.50::22"), "10.42.0.50", 22)
        XCTAssertNil(vnc("10.42.0.50::0"))
    }

    func testIPv6() {
        assertParses(vnc("[2001:db8::1]:5901"), "2001:db8::1", 5901)
        assertParses(vnc("[2001:db8::1]"), "2001:db8::1", 0)
        assertParses(vnc("2001:db8::1"), "2001:db8::1", 0)
        assertParses(vnc("::1"), "::1", 0)
        assertParses(vnc("fe80::1%en0"), "fe80::1%en0", 0)
        assertParses(rdp("[fd00::5]:3390"), "fd00::5", 3390)
    }

    func testInvalid() {
        for text in ["", "   ", ":5901", "10.42.0.50:", "10.42.0.50:abc", "10.42.0.50:65536",
                     "10.42.0.50:123456", "10.42.0.50:-1", "10.42.0.50:+5", "10.42.0.50:5901:1",
                     "[2001:db8::1", "[notipv6]:5901", "[2001:db8::1]5901", "my pc:5901",
                     "http://10.42.0.50", "user@10.42.0.50", "10.42.0.50:５９０１"] {
            XCTAssertNil(vnc(text), "should reject \(text.debugDescription)")
        }
    }

    func testParsePort() {
        XCTAssertEqual(RemoteDesktopAddress.parsePort(""), 0)
        XCTAssertEqual(RemoteDesktopAddress.parsePort(" 5901 "), 5901)
        XCTAssertNil(RemoteDesktopAddress.parsePort("0"))
        XCTAssertNil(RemoteDesktopAddress.parsePort("70000"))
        XCTAssertNil(RemoteDesktopAddress.parsePort("x"))
    }

    func testDisplayString() {
        XCTAssertEqual(RemoteDesktopAddress.displayString(host: "10.42.0.50", port: 5901, vnc: true), "10.42.0.50:5901")
        XCTAssertEqual(RemoteDesktopAddress.displayString(host: "2001:db8::1", port: 5901, vnc: true), "[2001:db8::1]:5901")
        XCTAssertEqual(RemoteDesktopAddress.displayString(host: "mypc", port: 22, vnc: true), "mypc::22")
        XCTAssertEqual(RemoteDesktopAddress.displayString(host: "mypc", port: 22, vnc: false), "mypc:22")
    }

    func testDisplayStringRoundTrips() {
        for (host, port) in [("10.42.0.50", 5901), ("10.42.0.50", 5900), ("2001:db8::1", 5904), ("mypc", 22)] {
            assertParses(vnc(RemoteDesktopAddress.displayString(host: host, port: port, vnc: true)), host, port)
            assertParses(rdp(RemoteDesktopAddress.displayString(host: host, port: port, vnc: false)), host, port)
        }
    }
}
