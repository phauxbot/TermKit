//
//  TerminfoParser.swift
//  TermKit
//
//  Created by TermKit on 2025-08-04.
//

import Foundation

/**
 * Parser for terminfo database files.
 * Reads binary terminfo files and extracts terminal capabilities.
 */
public class TerminfoParser {
    
    struct TerminfoEntry {
        let booleans: [Bool]
        let numbers: [Int16]
        let strings: [String?]
        let extendedBooleans: [Bool]
        let extendedNumbers: [Int32]
        let extendedStrings: [String?]
    }
    
    private static let commonTerminfoPaths = [
        "/usr/share/terminfo",
        "/usr/lib/terminfo",
        "/usr/local/share/terminfo",
        "/etc/terminfo",
        "~/.terminfo"
    ]
    
    /**
     * Parses terminfo capabilities for the given terminal type.
     * First checks TERM environment variable, then falls back to provided terminal name.
     */
    public static func parseCapabilities(for terminalType: String? = nil) -> TerminalCapability? {
        let term = terminalType ?? ProcessInfo.processInfo.environment["TERM"] ?? "xterm"
        
        // Try to find terminfo file
        guard let data = loadTerminfoFile(for: term) else {
            return nil
        }
        
        // Parse the binary data
        guard let entry = parseTerminfoData(data) else {
            return nil
        }
        
        // Convert to TerminalCapability
        return createTerminalCapability(from: entry, terminalType: term)
    }
    
    private static func loadTerminfoFile(for term: String) -> Data? {
        guard !term.isEmpty else { return nil }
        
        let firstChar = String(term.first!).lowercased()
        let hexChar = String(format: "%02x", firstChar.unicodeScalars.first!.value)
        
        // Check each terminfo path
        for basePath in commonTerminfoPaths {
            let expandedPath = NSString(string: basePath).expandingTildeInPath
            let termPath = "\(expandedPath)/\(hexChar)/\(term)"
            
            if let data = try? Data(contentsOf: URL(fileURLWithPath: termPath)) {
                return data
            }
        }
        
        return nil
    }
    
    private static func parseTerminfoData(_ data: Data) -> TerminfoEntry? {
        guard data.count >= 12 else { return nil }
        
        var offset = 0
        
        // Read header
        let magic = data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Int16.self) }
        offset += 2
        
        // Check magic number: 0x11a for the legacy format with 16-bit numbers,
        // 0x21e for the ncurses 6 format with 32-bit numbers.
        guard magic == 0x011a || magic == 0x021e else { return nil }
        let numberSize = magic == 0x021e ? 4 : 2
        
        let namesSize = Int(data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Int16.self) })
        offset += 2
        
        let boolCount = Int(data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Int16.self) })
        offset += 2
        
        let numCount = Int(data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Int16.self) })
        offset += 2
        
        let strCount = Int(data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Int16.self) })
        offset += 2
        
        let _ = Int(data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Int16.self) })
        offset += 2
        
        // Skip terminal names.  The booleans follow directly; only the number
        // section is aligned to an even offset.
        offset += namesSize
        
        // Read boolean capabilities
        var booleans: [Bool] = []
        for _ in 0..<boolCount {
            if offset < data.count {
                let value = data[offset]
                booleans.append(value != 0)
                offset += 1
            }
        }
        
        // Align to even boundary
        if offset % 2 != 0 {
            offset += 1
        }
        
        // Read numeric capabilities
        var numbers: [Int16] = []
        for _ in 0..<numCount {
            if offset + numberSize <= data.count {
                let value: Int
                if numberSize == 4 {
                    value = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Int32.self) })
                } else {
                    value = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Int16.self) })
                }
                numbers.append(Int16(clamping: value))
                offset += numberSize
            }
        }
        
        // Read string capability offsets
        var stringOffsets: [Int16] = []
        for _ in 0..<strCount {
            if offset + 1 < data.count {
                let value = data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Int16.self) }
                stringOffsets.append(value)
                offset += 2
            }
        }
        
        // Read string table and extract strings
        let stringTableStart = offset
        var strings: [String?] = []
        
        for stringOffset in stringOffsets {
            if stringOffset < 0 {
                // -1 is absent, -2 is cancelled
                strings.append(nil)
            } else {
                let actualOffset = stringTableStart + Int(stringOffset)
                if actualOffset < data.count {
                    // Find null terminator
                    var endOffset = actualOffset
                    while endOffset < data.count && data[endOffset] != 0 {
                        endOffset += 1
                    }
                    
                    if let string = String(data: data[actualOffset..<endOffset], encoding: .utf8) {
                        strings.append(string)
                    } else {
                        strings.append(nil)
                    }
                } else {
                    strings.append(nil)
                }
            }
        }
        
        return TerminfoEntry(
            booleans: booleans,
            numbers: numbers,
            strings: strings,
            extendedBooleans: [], // For simplicity, not parsing extended capabilities
            extendedNumbers: [],
            extendedStrings: []
        )
    }
    
    private static func createTerminalCapability(from entry: TerminfoEntry, terminalType: String) -> TerminalCapability {
        return TerminfoCapability(entry: entry, terminalType: terminalType)
    }
    
    /**
     * Extracts the number of colors supported by the terminal from terminfo.
     * Returns nil if the information is not available.
     */
    public static func getColorCount(for terminalType: String? = nil) -> Int? {
        let term = terminalType ?? ProcessInfo.processInfo.environment["TERM"] ?? "xterm"
        
        guard let data = loadTerminfoFile(for: term) else {
            return nil
        }
        
        guard let entry = parseTerminfoData(data) else {
            return nil
        }
        
        // Standard terminfo numeric capability indices (from terminfo(5)):
        // 0: columns (cols) - number of columns in a line
        // 1: init_tabs (it) - tabs initially every # spaces
        // 2: lines - number of lines on screen or page
        // 3: lines_of_memory (lm) - lines of memory if > line, 0 means varies
        // 4: magic_cookie_glitch (xmc) - number of blank characters left by smso or rmso
        // 5: padding_baud_rate (pb) - lowest baud rate where cr/nl padding is needed
        // 6: virtual_terminal (vt) - virtual terminal number (CB/unix)
        // 7: width_status_line (wsl) - number of columns in status line
        // 8: num_labels (nlab) - number of labels on screen
        // 9: label_height (lh) - rows in each label
        // 10: label_width (lw) - columns in each label
        // 11: max_attributes (ma) - maximum combined attributes terminal can handle
        // 12: maximum_windows (wnum) - maximum number of definable windows
        // 13: colors (colors) - maximum number of colors on screen
        
        // Look for the colors capability at index 13
        if entry.numbers.count > 13 {
            let colorCount = Int(entry.numbers[13])
            return colorCount >= 0 ? colorCount : nil
        }
        
        // If not found at index 13, search through all numeric capabilities
        // Some terminfo implementations might have different ordering
        for (_, number) in entry.numbers.enumerated() {
            // Colors capability should be a reasonable number (2-16777216)
            let colorCount = Int(number)
            if colorCount >= 2 && colorCount <= 16777216 && 
               (colorCount == 8 || colorCount == 16 || colorCount == 256 || colorCount == 16777216) {
                // This looks like a colors capability
                return colorCount
            }
        }
        
        return nil
    }
    
    /**
     * Processes a parametrized terminfo string by substituting parameters.
     * This implements terminfo's parameter processing language for color sequences.
     */
    public static func processParametrizedString(_ template: String, parameters: [Int]) -> String {
        return TerminfoParameterProcessor.process(template, parameters: parameters)
    }
}

/**
 * Processes terminfo parametrized strings (the language `tparm` implements): parameters,
 * `%i`, constants, arithmetic, comparisons, variables, printf-style output and
 * `%? ... %t ... %e ... %;` conditionals.  Parameters are numbers.
 */
class TerminfoParameterProcessor {
    private var stack: [Int] = []
    private var result: String = ""
    private var chars: [Character] = []
    private var index: Int = 0
    private var parameters: [Int] = []
    private var dynamicVariables: [Character: Int] = [:]
    private static var staticVariables: [Character: Int] = [:]
    
    static func process(_ template: String, parameters: [Int]) -> String {
        let processor = TerminfoParameterProcessor()
        return processor.processString(template, parameters: parameters)
    }
    
    private func pop() -> Int {
        stack.popLast() ?? 0
    }
    
    private func processString(_ template: String, parameters: [Int]) -> String {
        result = ""
        stack = []
        chars = Array(template)
        index = 0
        self.parameters = parameters + Array(repeating: 0, count: max(0, 9 - parameters.count))
        
        while index < chars.count {
            let char = chars[index]
            index += 1
            if char == "%" && index < chars.count {
                processPercentSequence()
            } else {
                result.append(char)
            }
        }
        return result
    }
    
    /// Skips forward past the `%e` or `%;` that ends the current branch.  When `stopAtElse`
    /// is false (the then-branch ran), skips to the `%;` that closes the conditional.
    private func skipBranch(stopAtElse: Bool) {
        var depth = 0
        while index < chars.count - 1 {
            if chars[index] != "%" {
                index += 1
                continue
            }
            let cmd = chars[index + 1]
            index += 2
            switch cmd {
            case "?":
                depth += 1
            case ";":
                if depth == 0 {
                    return
                }
                depth -= 1
            case "e":
                if depth == 0 && stopAtElse {
                    return
                }
            default:
                break
            }
        }
        index = chars.count
    }
    
    private func processPercentSequence() {
        let cmd = chars[index]
        index += 1
        
        switch cmd {
        case "%":
            result.append("%")
        case "p":
            if index < chars.count, let n = chars[index].wholeNumberValue, n >= 1, n <= 9 {
                stack.append(parameters[n - 1])
            }
            index += 1
        case "i":
            if parameters.count >= 2 {
                parameters[0] += 1
                parameters[1] += 1
            }
        case "P", "g":
            if index < chars.count {
                let name = chars[index]
                index += 1
                let isStatic = name.isUppercase
                if cmd == "P" {
                    let value = pop()
                    if isStatic {
                        TerminfoParameterProcessor.staticVariables[name] = value
                    } else {
                        dynamicVariables[name] = value
                    }
                } else {
                    stack.append((isStatic ? TerminfoParameterProcessor.staticVariables[name] : dynamicVariables[name]) ?? 0)
                }
            }
        case "'":
            if index < chars.count, let scalar = chars[index].unicodeScalars.first {
                stack.append(Int(scalar.value))
            }
            index += 2 // the character and the closing quote
        case "{":
            var number = ""
            while index < chars.count && chars[index] != "}" {
                number.append(chars[index])
                index += 1
            }
            index += 1
            stack.append(Int(number) ?? 0)
        case "l":
            _ = pop()
            stack.append(0)
        case "+", "-", "*", "/", "m", "&", "|", "^", "=", ">", "<", "A", "O":
            let b = pop()
            let a = pop()
            switch cmd {
            case "+": stack.append(a + b)
            case "-": stack.append(a - b)
            case "*": stack.append(a * b)
            case "/": stack.append(b != 0 ? a / b : 0)
            case "m": stack.append(b != 0 ? a % b : 0)
            case "&": stack.append(a & b)
            case "|": stack.append(a | b)
            case "^": stack.append(a ^ b)
            case "=": stack.append(a == b ? 1 : 0)
            case ">": stack.append(a > b ? 1 : 0)
            case "<": stack.append(a < b ? 1 : 0)
            case "A": stack.append(a != 0 && b != 0 ? 1 : 0)
            default: stack.append(a != 0 || b != 0 ? 1 : 0)
            }
        case "!":
            stack.append(pop() == 0 ? 1 : 0)
        case "~":
            stack.append(~pop())
        case "c":
            if let scalar = UnicodeScalar(pop()) {
                result.append(Character(scalar))
            }
        case "?", ";":
            break
        case "t":
            if pop() == 0 {
                skipBranch(stopAtElse: true)
            }
        case "e":
            // Reached the end of a then-branch that ran
            skipBranch(stopAtElse: false)
        default:
            // printf-style output: %[[:]flags][width[.precision]][doxXs]
            var spec = "%"
            index -= 1
            if chars[index] == ":" {
                index += 1
            }
            while index < chars.count, "-+# 0123456789.".contains(chars[index]) {
                spec.append(chars[index])
                index += 1
            }
            guard index < chars.count else { return }
            let conversion = chars[index]
            index += 1
            switch conversion {
            case "d", "s":
                result.append(String(format: spec + "ld", pop()))
            case "o", "x", "X":
                result.append(String(format: spec + "l" + String(conversion), pop()))
            default:
                result.append(spec)
                result.append(conversion)
            }
        }
    }
}

/**
 * TerminalCapability implementation based on parsed terminfo data.
 */
public class TerminfoCapability: TerminalCapability {
    public let providerDescription: String
    private let entry: TerminfoParser.TerminfoEntry
    
    init(entry: TerminfoParser.TerminfoEntry, terminalType: String) {
        self.entry = entry
        self.providerDescription = "Terminfo(\(terminalType))"
    }
    
    // Standard terminfo string capability indices
    // Standard terminfo string capability indices, in the order of ncurses' term.h
    // (Strings[n]); a compiled entry stores its string offsets in this order.
    public enum StringCap: Int {
        case bell = 1
        case cr = 2
        case csr = 3
        case tbc = 4
        case clear = 5
        case el = 6
        case ed = 7
        case hpa = 8
        case cmdch = 9
        case cup = 10
        case cud1 = 11
        case home = 12
        case civis = 13
        case cub1 = 14
        case cnorm = 16
        case cuf1 = 17
        case cuu1 = 19
        case cvvis = 20
        case dch1 = 21
        case dl1 = 22
        case dsl = 23
        case hd = 24
        case smacs = 25
        case blink = 26
        case bold = 27
        case smcup = 28
        case smdc = 29
        case dim = 30
        case smir = 31
        case invis = 32
        case prot = 33
        case rev = 34
        case smso = 35
        case smul = 36
        case ech = 37
        case rmacs = 38
        case sgr0 = 39
        case rmcup = 40
        case rmdc = 41
        case rmir = 42
        case rmso = 43
        case rmul = 44
        case flash = 45
        case ff = 46
        case fsl = 47
        case is1 = 48
        case is2 = 49
        case is3 = 50
        case if_ = 51
        case ich1 = 52
        case il1 = 53
        case ip = 54
        case kbs = 55
        case ktbc = 56
        case kclr = 57
        case kctab = 58
        case kdch1 = 59
        case kdl1 = 60
        case kcud1 = 61
        case krmir = 62
        case kel = 63
        case ked = 64
        case kf0 = 65
        case kf1 = 66
        case kf10 = 67
        case kf2 = 68
        case kf3 = 69
        case kf4 = 70
        case kf5 = 71
        case kf6 = 72
        case kf7 = 73
        case kf8 = 74
        case kf9 = 75
        case khome = 76
        case kich1 = 77
        case kcub1 = 79
        case kll = 80
        case knp = 81
        case kpp = 82
        case kcuf1 = 83
        case kind = 84
        case kri = 85
        case khts = 86
        case kcuu1 = 87
        case rmkx = 88
        case smkx = 89
        case lf0 = 90
        case lf1 = 91
        case lf10 = 92
        case lf2 = 93
        case lf3 = 94
        case lf4 = 95
        case lf5 = 96
        case lf6 = 97
        case lf7 = 98
        case lf8 = 99
        case lf9 = 100
        case rmm = 101
        case smm = 102
        case nel = 103
        case pad = 104
        case dch = 105
        case dl = 106
        case cud = 107
        case ich = 108
        case indn = 109
        case il = 110
        case cub = 111
        case cuf = 112
        case rin = 113
        case cuu = 114
        case pfkey = 115
        case pfloc = 116
        case pfx = 117
        case mc0 = 118
        case mc4 = 119
        case mc5 = 120
        case rep = 121
        case rs1 = 122
        case rs2 = 123
        case rs3 = 124
        case rf = 125
        case rc = 126
        case vpa = 127
        case sc = 128
        case ind = 129
        case ri = 130
        case sgr = 131
        case hts = 132
        case wind = 133
        case ht = 134
        case tsl = 135
        case uc = 136
        case hu = 137
        case iprog = 138
        case ka1 = 139
        case ka3 = 140
        case kb2 = 141
        case kc1 = 142
        case kc3 = 143
        case mc5p = 144
        case rmp = 145
        case acsc = 146
        case pln = 147
        case kcbt = 148
        case smxon = 149
        case rmxon = 150
        case smam = 151
        case rmam = 152
        case xonc = 153
        case xoffc = 154
        case enacs = 155
        case smln = 156
        case rmln = 157
        case kend = 164
        case kbeg = 158
        case kcan = 159
        case kclo = 160
        case kcmd = 161
        case kcpy = 162
        case kcrt = 163
        case kext = 166
        case kfnd = 167
        case khlp = 168
        case kmrk = 169
        case kmsg = 170
        case kmov = 171
        case knxt = 172
        case kopn = 173
        case kopt = 174
        case kprv = 175
        case kprt = 176
        case krdo = 177
        case kref = 178
        case krfr = 179
        case krpl = 180
        case krst = 181
        case kres = 182
        case ksav = 183
        case kspd = 184
        case kund = 185
        case kBEG = 186
        case kCAN = 187
        case kCMD = 188
        case kCPY = 189
        case kCRT = 190
        case kDC = 191
        case kDL = 192
        case kslt = 193
        case kEND = 194
        case kEOL = 195
        case kEXT = 196
        case kFND = 197
        case kHLP = 198
        case kHOM = 199
        case kIC = 200
        case kLFT = 201
        case kMSG = 202
        case kMOV = 203
        case kNXT = 204
        case kOPT = 205
        case kPRV = 206
        case kPRT = 207
        case kRDO = 208
        case kRPL = 209
        case kRIT = 210
        case kRES = 211
        case kSAV = 212
        case kSPD = 213
        case kUND = 214
        case rfi = 215
        case kf11 = 216
        case kf12 = 217
        case kf13 = 218
        case kf14 = 219
        case kf15 = 220
        case kf16 = 221
        case kf17 = 222
        case kf18 = 223
        case kf19 = 224
        case kf20 = 225
        case kf21 = 226
        case kf22 = 227
        case kf23 = 228
        case kf24 = 229
        case kf25 = 230
        case kf26 = 231
        case kf27 = 232
        case kf28 = 233
        case kf29 = 234
        case kf30 = 235
        case kf31 = 236
        case kf32 = 237
        case kf33 = 238
        case kf34 = 239
        case kf35 = 240
        case kf36 = 241
        case kf37 = 242
        case kf38 = 243
        case kf39 = 244
        case kf40 = 245
        case kf41 = 246
        case kf42 = 247
        case kf43 = 248
        case kf44 = 249
        case kf45 = 250
        case kf46 = 251
        case kf47 = 252
        case kf48 = 253
        case kf49 = 254
        case kf50 = 255
        case kf51 = 256
        case kf52 = 257
        case kf53 = 258
        case kf54 = 259
        case kf55 = 260
        case kf56 = 261
        case kf57 = 262
        case kf58 = 263
        case kf59 = 264
        case kf60 = 265
        case kf61 = 266
        case kf62 = 267
        case kf63 = 268
        case el1 = 269
        case mgc = 270
        case smgl = 271
        case smgr = 272
        case fln = 273
        case sclk = 274
        case dclk = 275
        case rmclk = 276
        case cwin = 277
        case wingo = 278
        case hup = 279
        case dial = 280
        case qdial = 281
        case tone = 282
        case pulse = 283
        case hook = 284
        case pause = 285
        case wait = 286
        case u0 = 287
        case u1 = 288
        case u2 = 289
        case u3 = 290
        case u4 = 291
        case u5 = 292
        case u6 = 293
        case u7 = 294
        case u8 = 295
        case u9 = 296
        case op = 297
        case oc = 298
        case initc = 299
        case initp = 300
        case scp = 301
        case setf = 302
        case setb = 303
        case cpi = 304
        case lpi = 305
        case chr = 306
        case cvr = 307
        case defc = 308
        case swidm = 309
        case sdrfq = 310
        case sitm = 311
        case slm = 312
        case smicm = 313
        case snlq = 314
        case snrmq = 315
        case sshm = 316
        case ssubm = 317
        case ssupm = 318
        case sum = 319
        case rwidm = 320
        case ritm = 321
        case rlm = 322
        case rmicm = 323
        case rshm = 324
        case rsubm = 325
        case rsupm = 326
        case rum = 327
        case mhpa = 328
        case mcud1 = 329
        case mcub1 = 330
        case mcuf1 = 331
        case mvpa = 332
        case mcuu1 = 333
        case porder = 334
        case mcud = 335
        case mcub = 336
        case mcuf = 337
        case mcuu = 338
        case smgb = 340
        case smgbp = 341
        case smglp = 342
        case smgrp = 343
        case smgt = 344
        case smgtp = 345
        case sbim = 346
        case scsd = 347
        case rbim = 348
        case rcsd = 349
        case subcs = 350
        case supcs = 351
        case docr = 352
        case zerom = 353
        case csnm = 354
        case kmous = 355
        case minfo = 356
        case reqmp = 357
        case getm = 358
        case setaf = 359  // Set ANSI foreground color
        case setab = 360  // Set ANSI background color
        case pfxl = 361
        case devt = 362
        case csin = 363
        case s0ds = 364
        case s1ds = 365
        case s2ds = 366
        case s3ds = 367
        case smglr = 368
        case smgtb = 369
        case birep = 370
        case binel = 371
        case bicr = 372
        case colornm = 373
        case defbi = 374
        case endbi = 375
        case setcolor = 376
    }
    
    public func getString(_ cap: StringCap) -> String {
        let index = cap.rawValue
        if index < entry.strings.count, let value = entry.strings[index] {
            return processEscapeSequences(value)
        }
        return ""
    }
    
    private func processEscapeSequences(_ str: String) -> String {
        var result = str
        
        // Convert common terminfo sequences to actual escape codes
        result = result.replacingOccurrences(of: "\\E", with: "\u{1b}")
        result = result.replacingOccurrences(of: "^G", with: "\u{07}")
        result = result.replacingOccurrences(of: "^H", with: "\u{08}")
        result = result.replacingOccurrences(of: "^I", with: "\u{09}")
        result = result.replacingOccurrences(of: "^J", with: "\u{0a}")
        result = result.replacingOccurrences(of: "^M", with: "\u{0d}")
        
        return result
    }
    
    // MARK: - TerminalCapability implementation
    
    public var cursorUp: String { getString(.cuu1) }
    public var cursorDown: String { getString(.cud1) }
    public var cursorForward: String { getString(.cuf1) }
    public var cursorBackward: String { getString(.cub1) }
    public var cursorPosition: String { getString(.cup) }
    public var cursorHome: String { getString(.home) }
    public var saveCursorPosition: String { getString(.sc) }
    public var restoreCursorPosition: String { getString(.rc) }
    
    public var clearScreen: String { getString(.clear) }
    public var clearToEndOfScreen: String { getString(.ed) }
    public var clearToBeginningOfScreen: String { "\u{1b}[1J" }
    public var clearLine: String { "\u{1b}[2K" }
    public var clearToEndOfLine: String { getString(.el) }
    public var clearToBeginningOfLine: String { getString(.el1) }
    
    public var reset: String { getString(.sgr0) }
    public var bold: String { getString(.bold) }
    public var dim: String { getString(.dim) }
    public var underline: String { getString(.smul) }
    public var blink: String { getString(.blink) }
    public var reverse: String { getString(.rev) }
    public var hidden: String { getString(.invis) }
    public var strikethrough: String { "\u{1b}[9m" }
    
    public var noBold: String { "\u{1b}[22m" }
    public var noUnderline: String { getString(.rmul) }
    public var noBlink: String { "\u{1b}[25m" }
    public var noReverse: String { "\u{1b}[27m" }
    
    public var foregroundBlack: String { "\u{1b}[30m" }
    public var foregroundRed: String { "\u{1b}[31m" }
    public var foregroundGreen: String { "\u{1b}[32m" }
    public var foregroundYellow: String { "\u{1b}[33m" }
    public var foregroundBlue: String { "\u{1b}[34m" }
    public var foregroundMagenta: String { "\u{1b}[35m" }
    public var foregroundCyan: String { "\u{1b}[36m" }
    public var foregroundWhite: String { "\u{1b}[37m" }
    public var foregroundDefault: String { "\u{1b}[39m" }
    
    public var backgroundBlack: String { "\u{1b}[40m" }
    public var backgroundRed: String { "\u{1b}[41m" }
    public var backgroundGreen: String { "\u{1b}[42m" }
    public var backgroundYellow: String { "\u{1b}[43m" }
    public var backgroundBlue: String { "\u{1b}[44m" }
    public var backgroundMagenta: String { "\u{1b}[45m" }
    public var backgroundCyan: String { "\u{1b}[46m" }
    public var backgroundWhite: String { "\u{1b}[47m" }
    public var backgroundDefault: String { "\u{1b}[49m" }
    
    public var foregroundBrightBlack: String { "\u{1b}[90m" }
    public var foregroundBrightRed: String { "\u{1b}[91m" }
    public var foregroundBrightGreen: String { "\u{1b}[92m" }
    public var foregroundBrightYellow: String { "\u{1b}[93m" }
    public var foregroundBrightBlue: String { "\u{1b}[94m" }
    public var foregroundBrightMagenta: String { "\u{1b}[95m" }
    public var foregroundBrightCyan: String { "\u{1b}[96m" }
    public var foregroundBrightWhite: String { "\u{1b}[97m" }
    
    public var backgroundBrightBlack: String { "\u{1b}[100m" }
    public var backgroundBrightRed: String { "\u{1b}[101m" }
    public var backgroundBrightGreen: String { "\u{1b}[102m" }
    public var backgroundBrightYellow: String { "\u{1b}[103m" }
    public var backgroundBrightBlue: String { "\u{1b}[104m" }
    public var backgroundBrightMagenta: String { "\u{1b}[105m" }
    public var backgroundBrightCyan: String { "\u{1b}[106m" }
    public var backgroundBrightWhite: String { "\u{1b}[107m" }
    
    public func foregroundRGB(_ r: Int, _ g: Int, _ b: Int) -> String {
        return "\u{1b}[38;2;\(r);\(g);\(b)m"
    }
    
    public func backgroundRGB(_ r: Int, _ g: Int, _ b: Int) -> String {
        return "\u{1b}[48;2;\(r);\(g);\(b)m"
    }
    
    public var alternateScreenBuffer: String { getString(.smcup) }
    public var normalScreenBuffer: String { getString(.rmcup) }
    public var hideCursor: String { getString(.civis) }
    public var showCursor: String { getString(.cnorm) }
    public var enableLineWrap: String { getString(.smam) }
    public var disableLineWrap: String { getString(.rmam) }
    
    public var enableMouseTracking: String { "\u{1b}[?1000h" }
    public var disableMouseTracking: String { "\u{1b}[?1000l" }
    public var enableMouseMotionTracking: String { "\u{1b}[?1003h" }
    public var disableMouseMotionTracking: String { "\u{1b}[?1003l" }
    public var enableSGRMouse: String { "\u{1b}[?1006h" }
    public var disableSGRMouse: String { "\u{1b}[?1006l" }
    
    public var keyUp: String { getString(.kcuu1) }
    public var keyDown: String { getString(.kcud1) }
    public var keyRight: String { getString(.kcuf1) }
    public var keyLeft: String { getString(.kcub1) }
    public var keyHome: String { getString(.khome) }
    public var keyEnd: String { getString(.kend) }
    public var keyPageUp: String { getString(.kpp) }
    public var keyPageDown: String { getString(.knp) }
    public var keyInsert: String { getString(.kich1) }
    public var keyDelete: String { getString(.kdch1) }
    public var keyF1: String { getString(.kf1) }
    public var keyF2: String { getString(.kf2) }
    public var keyF3: String { getString(.kf3) }
    public var keyF4: String { getString(.kf4) }
    public var keyF5: String { getString(.kf5) }
    public var keyF6: String { getString(.kf6) }
    public var keyF7: String { getString(.kf7) }
    public var keyF8: String { getString(.kf8) }
    public var keyF9: String { getString(.kf9) }
    public var keyF10: String { getString(.kf10) }
    
    public var queryTerminalSize: String { "\u{1b}[18t" }
    public var queryCursorPosition: String { "\u{1b}[6n" }
    
    // Color support methods
    public func setForegroundColor(_ colorIndex: Int) -> String {
        let setafTemplate = getString(.setaf)
        if !setafTemplate.isEmpty {
            return TerminfoParser.processParametrizedString(setafTemplate, parameters: [colorIndex])
        }
        return ""
    }
    
    public func setBackgroundColor(_ colorIndex: Int) -> String {
        let setabTemplate = getString(.setab)
        if !setabTemplate.isEmpty {
            return TerminfoParser.processParametrizedString(setabTemplate, parameters: [colorIndex])
        }
        return ""
    }
}