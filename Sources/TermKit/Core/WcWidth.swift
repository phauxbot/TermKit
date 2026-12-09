//
//  WcWidth.swift
//  TermKit
//
//  Cross-platform wcwidth implementation
//

import Foundation

#if canImport(Darwin)
import Darwin
#else
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// Direct access to wcwidth using @_silgen_name.  wchar_t is a 32-bit int on some
// platforms (Linux x86_64, musl x86_64) and unsigned on others (Linux arm64), so
// declare it with an Int32 parameter, which has the same calling convention.
@_silgen_name("wcwidth")
fileprivate func wcwidth_linux(_ c: Int32) -> Int32
#endif

/// Cross-platform wcwidth wrapper
/// Returns the number of columns needed to display a character
public func termKitWcWidth(_ char: Int32) -> Int32 {
    #if canImport(Darwin)
    return wcwidth(char)
    #else
    return wcwidth_linux(char)
    #endif
}

/// Cross-platform wcwidth wrapper for UInt32 (UnicodeScalar value, or wchar_t on platforms
/// where it is unsigned)
public func termKitWcWidth(_ char: UInt32) -> Int32 {
    return termKitWcWidth(Int32(bitPattern: char))
}

/// Extension for Character to get display width
extension Character {
    /// Returns the display width of this character in terminal columns
    public var displayWidth: Int {
        var totalWidth = 0
        for scalar in self.unicodeScalars {
            let width = termKitWcWidth(scalar.value)
            if width > 0 {
                totalWidth += Int(width)
            }
        }
        return totalWidth > 0 ? totalWidth : 1
    }
}

/// Extension for String to get display width
extension String {
    /// Returns the display width of this string in terminal columns
    public var displayWidth: Int {
        var totalWidth = 0
        for char in self {
            totalWidth += char.displayWidth
        }
        return totalWidth
    }
}
