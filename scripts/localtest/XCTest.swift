@_exported import Foundation
public var failures: [String] = []
open class XCTestCase { public init() {} }
struct Unwrap: Error { let msg: String }
func fail(_ m: String, _ file: StaticString, _ line: UInt) { failures.append("\(file):\(line): \(m)") }
public func XCTFail(_ m: String = "", file: StaticString = #filePath, line: UInt = #line) { fail("XCTFail \(m)", file, line) }
public func XCTAssertTrue(_ e: @autoclosure () throws -> Bool, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    if (try? e()) != true { fail("not true \(m())", file, line) } }
public func XCTAssertFalse(_ e: @autoclosure () throws -> Bool, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    if (try? e()) != false { fail("not false \(m())", file, line) } }
public func XCTAssertEqual<T: Equatable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do { let x = try a(), y = try b(); if x != y { fail("\(x) != \(y) \(m())", file, line) } } catch { fail("threw \(error)", file, line) } }
public func XCTAssertEqual<T: FloatingPoint>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, accuracy: T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do { let x = try a(), y = try b(); if abs(x - y) > accuracy { fail("\(x) !~ \(y) \(m())", file, line) } } catch { fail("threw \(error)", file, line) } }
public func XCTAssertNil(_ a: @autoclosure () throws -> Any?, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do { if let v = try a() { fail("not nil: \(v) \(m())", file, line) } } catch { fail("threw \(error)", file, line) } }
public func XCTAssertNotNil(_ a: @autoclosure () throws -> Any?, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do { if try a() == nil { fail("nil \(m())", file, line) } } catch { fail("threw \(error)", file, line) } }
public func XCTAssertGreaterThan<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do { let x = try a(), y = try b(); if !(x > y) { fail("\(x) !> \(y) \(m())", file, line) } } catch { fail("threw \(error)", file, line) } }
public func XCTAssertGreaterThanOrEqual<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do { let x = try a(), y = try b(); if !(x >= y) { fail("\(x) !>= \(y) \(m())", file, line) } } catch { fail("threw \(error)", file, line) } }
public func XCTAssertLessThan<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do { let x = try a(), y = try b(); if !(x < y) { fail("\(x) !< \(y) \(m())", file, line) } } catch { fail("threw \(error)", file, line) } }
public func XCTAssertLessThanOrEqual<T: Comparable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do { let x = try a(), y = try b(); if !(x <= y) { fail("\(x) !<= \(y) \(m())", file, line) } } catch { fail("threw \(error)", file, line) } }
public func XCTAssertThrowsError<T>(_ e: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line, _ h: (Error) -> Void = { _ in }) {
    do { _ = try e(); fail("did not throw \(m())", file, line) } catch { h(error) } }
public func XCTUnwrap<T>(_ e: @autoclosure () throws -> T?, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) throws -> T {
    guard let v = try e() else { fail("unwrap nil \(m())", file, line); throw Unwrap(msg: m()) }; return v }
public func XCTAssertNotEqual<T: Equatable>(_ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do { let x = try a(), y = try b(); if x == y { fail("\(x) == \(y) \(m())", file, line) } } catch { fail("threw \(error)", file, line) } }
public func XCTAssertNoThrow<T>(_ e: @autoclosure () throws -> T, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    do { _ = try e() } catch { fail("threw \(error) \(m())", file, line) } }
public func XCTAssert(_ e: @autoclosure () throws -> Bool, _ m: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
    if (try? e()) != true { fail("not true \(m())", file, line) } }
public struct XCTSkip: Error { public init(_ m: String = "") { msg = m }; public let msg: String }
