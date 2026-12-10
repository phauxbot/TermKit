//
//  Terminal.swift
//
//  Created by Miguel de Icaza on 3/27/21.
//
// TODO: add support for lowering from Unicode to plain output for old terminals on redraw
//
import Foundation
import SwiftTerm

public protocol TerminalViewDelegate: AnyObject {
    /**
     * The client code sending commands to the terminal has requested a new size for the terminal
     * Applications that support this should call the `TerminalView.getOptimalFrameSize`
     * to get the ideal frame size.
     *
     * This is needed for the rare cases where the remote client request 80 or 132 column displays,
     * it is a rare feature and you most likely can ignore this request.
     */
    func sizeChanged (source: TerminalView, newCols: Int, newRows: Int)
  
    /**
     * Request to change the title of the terminal.
     */
    func setTerminalTitle(source: TerminalView, title: String)
  
    /**
     * Invoked when the OSC command 7 for "current directory has changed" command is sent
     */
    func hostCurrentDirectoryUpdate (source: TerminalView, directory: String?)
    
    /**
     * Request that date be sent to the application running inside the terminal.
     * - Parameter source: the terminal view that is sending the data
     * - Parameter data: Slice of data that should be sent
     */
    func send (source: TerminalView, data: ArraySlice<UInt8>)
  
    /**
     * Invoked when the terminal has been scrolled and the new position is provided
     * - Parameter source: the terminal view that was scrolled
     * - Parameter position: the relative position that the code was scrolled to, a value between 0 and 1
     */
    func scrolled (source: TerminalView, position: Double)
    
    /**
     * Invoked in response to the user clicking on a link, which is most likely a url, but is not
     * mandatory, so custom implementations receive a string, and they can act on this as a way
     * of communciating with the host if desired.   The default implementation calls NSWorkspace.shared.open()
     * on the URL.
     * - Parameter source: the terminalview that called this method
     * - Parameter link: the string that was encoded as a link by the client application, typically a url,
     * but could be anything, and could be used to communicate by the embedded application and the host
     * - Parameter params: the specification allows for key/value pairs to be provided, this contains the
     * key and value pairs that were provided
     */
    func requestOpenLink (source: TerminalView, link: String, params: [String:String])
    
    /**
     * This method will be invoked when the host beeps.
     */
    func bell (source: TerminalView)
}

public protocol LocalProcessTerminalViewDelegate {
    /**
     * This method is invoked to notify that the terminal has been resized to the specified number of columns and rows
     * the user interface code might try to adjut the containing scroll view, or if it is a toplevel window, the window itself
     * - Parameter source: the sending instance
     * - Parameter newCols: the new number of columns that should be shown
     * - Parameter newRows: the new number of rows that should be shown
     */
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int)

    /**
     * This method is invoked when the title of the terminal window should be updated to the provided title
     * - Parameter source: the sending instance
     * - Parameter title: the desired title
     */
    func setTerminalTitle(source: LocalProcessTerminalView, title: String)

    /**
     * This method will be invoked when the child process started by `startProcess` has terminated.
     * - Parameter source: the local process that terminated
     * - Parameter exitCode: the exit code returned by the process, or nil if this was an error caused during the IO reading/writing
     */
    func processTerminated (source: LocalProcessTerminalView, exitCode: Int32?)
}

///
/// The terminal captures almost all input, if you want to send a command to the toolkit, you can use
/// Control-Q which will quote the next keystroke, and will instead be prcessed by TermKit.
///
open class TerminalView: View, TerminalDelegate {
    public func send(source: Terminal, data: ArraySlice<UInt8>) {
        terminalDelegate?.send (source: self, data: data)
    }
    
    var terminal: Terminal
    public weak var terminalDelegate: TerminalViewDelegate?
    
    class DummyDelegate: TerminalDelegate {
        func send(source: SwiftTerm.Terminal, data: ArraySlice<UInt8>) {
            //
        }
    }
    
    public override init ()
    {
        let terminalOptions = TerminalOptions(cols: 80, rows: 24)
        terminal = Terminal (delegate: DummyDelegate(), options: terminalOptions)
        super.init ()
        canFocus = true
        wantMousePositionReports = true
        terminal = Terminal(delegate: self, options: terminalOptions)
    }
    
    open override var frame: Rect {
        get {
            return super.frame
        }
        set {
            super.frame = newValue
            terminal.resize(cols: newValue.width, rows: newValue.height)
        }
    }
    
    /// Sends data to the terminal emulator for interpretation.  Call this on the main thread:
    /// the view redraws from the terminal's buffer, and TermKit draws on the main thread.
    public func feed (text: String) {
        terminal.feed (text: text)
        scheduleDisplay()
    }
    
    /// Sends data to the terminal emulator for interpretation.  Call this on the main thread:
    /// the view redraws from the terminal's buffer, and TermKit draws on the main thread.
    public func feed (byteArray: ArraySlice<UInt8>) {
        terminal.feed (buffer: byteArray)
        scheduleDisplay()
    }

    /// How long to wait after output arrives before redrawing, so a burst of output
    /// redraws once rather than once per chunk.
    public var displayInterval: DispatchTimeInterval = .milliseconds(16)
    var displayScheduled = false

    /// Redraws the view soon, coalescing the requests made while one is pending.
    func scheduleDisplay () {
        if displayScheduled {
            return
        }
        displayScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + displayInterval) { [weak self] in
            guard let self else { return }
            self.displayScheduled = false
            self.setNeedsDisplay()
            Application.postProcessEvent()
        }
    }
    
    /// The 16 basic ANSI colors, in palette order.
    static let basicColors: [TermKit.Color] = [
        .black, .red, .green, .brown, .blue, .magenta, .cyan, .gray,
        .darkGray, .brightRed, .brightGreen, .brightYellow, .brightBlue, .brightMagenta, .brightCyan, .white
    ]

    /// Returns the RGB value of an xterm 256-color palette entry in the range 16...255.
    static func xterm256rgb (_ code: Int) -> (Int, Int, Int) {
        if code >= 232 {
            let level = 8 + (code - 232) * 10
            return (level, level, level)
        }
        let index = code - 16
        let levels = [0, 95, 135, 175, 215, 255]
        return (levels [(index / 36) % 6], levels [(index / 6) % 6], levels [index % 6])
    }

    func map (color: SwiftTerm.Attribute.Color, isBg: Bool) -> TermKit.Color {
        switch color {
        case .ansi256(code: let code):
            let index = Int (code)
            if index < TerminalView.basicColors.count {
                return TerminalView.basicColors [index]
            }
            let (r, g, b) = TerminalView.xterm256rgb(index)
            return .rgb(r, g, b)
        case .trueColor(red: let r, green: let g, blue: let b):
            return .rgb(Int (r), Int (g), Int (b))
        case .defaultColor:
            return isBg ? .black : .gray
        case .defaultInvertedColor:
            return isBg ? .gray : .black
        }
    }
    
    public func send (_ data: ArraySlice<UInt8>)
    {
        terminalDelegate?.send(source: self, data: data)
    }
    
    var attributeCache: [SwiftTerm.Attribute: TermKit.Attribute] = [:]

    open override func drawContent(in region: Rect, painter: Painter) {
        let driver = Application.driver
    
        // Maps from a SwiftTerm attribute to the attribute we can use on the display.
        // Results are cached: some drivers allocate a new color pair on every makeAttribute.
        func mapAttribute (attr: SwiftTerm.Attribute) -> TermKit.Attribute {
            if let cached = attributeCache [attr] {
                return cached
            }
            let result = makeAttribute (attr: attr)
            if attributeCache.count >= 4096 {
                attributeCache.removeAll()
            }
            attributeCache [attr] = result
            return result
        }
        func makeAttribute (attr: SwiftTerm.Attribute) -> TermKit.Attribute {
            let bg = map (color: attr.bg, isBg: true)
            let fg = map (color: attr.fg, isBg: false)
            var flags: CellFlags = []
            
            if attr.style.contains(.none) { flags = [] }
            if attr.style.contains (.bold) { flags = [flags, .bold]}
            if attr.style.contains (.underline) { flags = [flags, .underline]}
            if attr.style.contains (.blink) { flags = [flags, .blink]}
            if attr.style.contains (.inverse) { flags = [flags, .invert]}
            //if attr.style.contains (.invisible) { flags = [flags, ]}
            if attr.style.contains (.dim) { flags = [flags, .dim]}
            // if attr.style.contains (.italic) { flags = [flags, ]}
            if attr.style.contains (.crossedOut) { flags = [flags, .standout]}
            
            return driver.makeAttribute(fore: fg, back: bg, flags: flags)
        }
        // TODO: perhaps I need to use a different color?  Look at what the UIView/NSView are using
        painter.attribute = mapAttribute (attr: terminal.currentAttribute)

        let dim = contentFrame.size
        let maxCol = dim.width
        let maxRow = dim.height
    
        var lastAttr: SwiftTerm.Attribute? = nil
        for row in 0..<maxRow {
            painter.goto(col: 0, row: row)
            
            if row >= terminal.rows {
                continue
            }
            guard let line = terminal.getLine(row: row) else {
                continue
            }
            for col in 0..<min (maxCol, terminal.cols) {
                let cell = line [col]
                // The second cell of a wide character has width 0: the wide
                // character drawn in the previous cell already covers it.
                // Only paint it when the painter did not advance over it.
                if cell.width == 0 && painter.pos.x > col {
                    continue
                }
                if cell.attribute != lastAttr {
                    lastAttr = cell.attribute
                    painter.attribute = mapAttribute(attr: cell.attribute)
                }
                var ch = cell.getCharacter()
                if ch == "\u{0}" || cell.width == 0 {
                    ch = " "
                }
                // Keep the painter aligned with the terminal grid, even when
                // TermKit and SwiftTerm disagree on a character's width.
                painter.goto(col: col, row: row)
                // TODO: map chars here for non UTF-8 Terminals
                painter.add(ch: ch)
            }
        }
    }
    
    var quoteChar = false
    open override func processKey(event: KeyEvent) -> Bool {
        if quoteChar == false, case .controlQ = event.key  {
            quoteChar = true
            return true
        }
        if quoteChar {
            quoteChar = false
            return false
        }
        if event.isAlt {
            send ([0x1b])
        }

        switch event.key {
        case .esc:
            send([0x1b])
        case .controlSpace:
            send([0])
        case .controlA:
            send([1])
        case .controlB:
            send([2])
        case .controlC:
            send([3])
        case .controlD:
            send([4])
        case .controlE:
            send([5])
        case .controlF:
            send([6])
        case .controlG:
            send([7])
        case .controlH:
            send([8])
        case .controlI:
            send([9])
        case .controlJ:
            send([10])
        case .controlK:
            send([11])
        case .controlL:
            send([12])
        case .controlM:
            send([13])
        case .controlN:
            send([14])
        case .controlO:
            send([15])
        case .controlP:
            send([16])
        case .controlQ:
            send([17])
        case .controlR:
            send([18])
        case .controlS:
            send([19])
        case .controlT:
            send([20])
        case .controlU:
            send([21])
        case .controlV:
            send([22])
        case .controlW:
            send([23])
        case .controlX:
            send([24])
        case .controlY:
            send([25])
        case .controlZ:
            send([26])
        case .fs:
            send([28])
        case .gs:
            send([29])
        case .rs:
            send([30])
        case .us:
            send([31])
        case .delete:
            send([127])
        case .cursorUp:
            send (terminal.applicationCursor ? [ 0x1b, 0x4f, 0x41 ] : [ 0x1b, 0x5b, 0x41 ])
        case .cursorDown:
            send(terminal.applicationCursor ? [ 0x1b, 0x4f, 0x42 ] : [ 0x1b, 0x5b, 0x42 ])
        case .cursorLeft:
            send(terminal.applicationCursor ? [ 0x1b, 0x4f, 0x44 ] : [ 0x1b, 0x5b, 0x44 ])
        case .shiftCursorLeft:
            send([ 0x1b, 0x5b, 0x31, 0x3b, 0x32, 0x44 ])
        case .cursorRight:
            send(terminal.applicationCursor ? [ 0x1b, 0x4f, 0x43 ] : [ 0x1b, 0x5b, 0x43 ])
        case .shiftCursorRight:
            send([ 0x1b, 0x5b, 0x31, 0x3b, 0x32, 0x43 ])
        case .pageUp:
            send([ 0x1b, 0x5b, 0x35, 0x7e ])
        case .pageDown:
            send([ 0x1b, 0x5b, 0x36, 0x7e ])
        case .home:
            send(terminal.applicationCursor ? [ 0x1b, 0x4f, 0x48 ] : [ 0x1b, 0x5b, 0x48 ])
        case .end:
            send(terminal.applicationCursor ? [ 0x1b, 0x4f, 0x46 ] : [ 0x1b, 0x5b, 0x46 ])
        case .deleteChar:
            send([0x1b, 0x5b, 0x33, 0x7e])
        case .insertChar:
            // Mhm, how do I enter this on my mac?
            break
        case .f1:
            send([ 0x1b, 0x4f, 0x50 ])
        case .f2:
            send([ 0x1b, 0x4f, 0x51 ])
        case .f3:
            send([ 0x1b, 0x4f, 0x52 ])
        case .f4:
            send([ 0x1b, 0x4f, 0x53 ])
        case .f5:
            send([ 0x1b, 0x5b, 0x31, 0x35, 0x7e ])
        case .f6:
            send([ 0x1b, 0x5b, 0x31, 0x37, 0x7e ])
        case .f7:
            send([ 0x1b, 0x5b, 0x31, 0x38, 0x7e ])
        case .f8:
            send([ 0x1b, 0x5b, 0x31, 0x39, 0x7e ])
        case .f9:
            send([ 0x1b, 0x5b, 0x32, 0x30, 0x7e ])
        case .f10:
            send([ 0x1b, 0x5b, 0x32, 0x31, 0x7e ])
        case .backtab:
            send([ 0x1b, 0x5b, 0x5a ])
        case .letter(let x):
            send (([UInt8](x.utf8))[...])
        case .Unknown:
            return false
        }
        return true
    }
    
    open override func positionCursor() {
        let (x,y) = terminal.getCursorLocation()
        
        moveTo(col: x, row: y)
    }

    /// Focuses this view, and brings the windows that contain it to the front, the
    /// same way clicking on a window's title bar does.
    func focusFromMouse () {
        var child: View = self
        while let parent = child.superview {
            if child is Window {
                parent.bringSubviewToFront(child)
            }
            child = parent
        }
        if !hasFocus {
            superview?.setFocus(self)
        }
    }

    // Set when a button press was forwarded to the application, so the
    // click that some drivers synthesize after the release is not sent twice.
    var forwardedPress = false

    /// Converts a TermKit mouse event into an xterm button number (0, 1, 2 for the
    /// left, middle and right buttons, 4 for the wheel), and whether it is a press.
    static func mouseButton (_ flags: MouseFlags) -> (button: Int, pressed: Bool)? {
        if flags.contains (.button1Pressed) { return (0, true) }
        if flags.contains (.button2Pressed) { return (1, true) }
        if flags.contains (.button3Pressed) { return (2, true) }
        if flags.contains (.button4Pressed) { return (4, true) }
        if flags.contains (.button1Released) { return (0, false) }
        if flags.contains (.button2Released) { return (1, false) }
        if flags.contains (.button3Released) { return (2, false) }
        return nil
    }

    /// Sends the mouse event to the application running in the terminal, when it has
    /// turned on mouse reporting.  Returns false if the application does not want it.
    func forwardMouse (event: MouseEvent) -> Bool {
        let mode = terminal.mouseMode
        guard mode != .off else {
            return false
        }
        let flags = event.flags
        let x = max (0, min (event.pos.x, terminal.cols - 1))
        let y = max (0, min (event.pos.y, terminal.rows - 1))
        let shift = flags.contains (.buttonShift)
        let meta = flags.contains (.buttonAlt)
        let control = flags.contains (.buttonCtrl)

        // SwiftTerm 1.x keeps MouseMode's sendButtonTracking/sendButtonRelease
        // internal (2.x made them public), so spell out what they mean here:
        // the fork must build against both.
        let sendsTracking = mode == .buttonEventTracking || mode == .anyEvent
        let sendsRelease = mode != .off

        func encode (_ button: Int, release: Bool) -> Int {
            terminal.encodeButton(button: button, release: release, shift: shift, meta: meta, control: control)
        }

        if flags.contains (.mousePosition) {
            if let (button, _) = TerminalView.mouseButton(flags) {
                if sendsTracking {
                    terminal.sendMotion(buttonFlags: encode (button, release: false), x: x, y: y, pixelX: x, pixelY: y)
                }
            } else if mode.sendMotionEvent() {
                // Motion with no button held: xterm reports it as button 3.
                terminal.sendMotion(buttonFlags: 3, x: x, y: y, pixelX: x, pixelY: y)
            }
            return true
        }
        if flags.contains (.button1Clicked) || flags.contains (.button2Clicked) || flags.contains (.button3Clicked) {
            // Drivers that already reported the press and release synthesize a click
            // afterwards; curses reports a quick click only as a click.
            if forwardedPress {
                forwardedPress = false
                return true
            }
            let button = flags.contains (.button1Clicked) ? 0 : flags.contains (.button2Clicked) ? 1 : 2
            terminal.sendEvent(buttonFlags: encode (button, release: false), x: x, y: y)
            if sendsRelease {
                terminal.sendEvent(buttonFlags: encode (button, release: true), x: x, y: y)
            }
            return true
        }
        guard let (button, pressed) = TerminalView.mouseButton(flags) else {
            return false
        }
        if pressed {
            forwardedPress = button < 4
            terminal.sendEvent(buttonFlags: encode (button, release: false), x: x, y: y)
        } else if sendsRelease {
            terminal.sendEvent(buttonFlags: encode (button, release: true), x: x, y: y)
        }
        return true
    }

    open override func mouseEvent(event: MouseEvent) -> Bool {
        let flags = event.flags
        let isButton = !flags.contains (.mousePosition) && (
            flags.contains (.button1Pressed) || flags.contains (.button1Clicked) ||
            flags.contains (.button2Pressed) || flags.contains (.button2Clicked) ||
            flags.contains (.button3Pressed) || flags.contains (.button3Clicked))
        if isButton {
            focusFromMouse()
        }
        if forwardMouse(event: event) {
            return true
        }
        return isButton
    }
}

public class LocalProcessTerminalView: TerminalView, LocalProcessDelegate, TerminalViewDelegate {
    public func bell(source: TerminalView) {
        //
    }
    
    public func scrolled(source: TerminalView, position: Double) {
        //
    }
    
    public func setTerminalTitle(source: TerminalView, title: String) {
        //
    }
    
    var process: LocalProcess
    var processDelegate: LocalProcessTerminalViewDelegate?

    class DummyProcessDelegate: LocalProcessDelegate {
        func processTerminated(_ source: SwiftTerm.LocalProcess, exitCode: Int32?) {
        }
        
        func dataReceived(slice: ArraySlice<UInt8>) {
        }
        
        func getWindowSize() -> winsize {
            return winsize(ws_row: 0, ws_col: 0, ws_xpixel: 0, ws_ypixel: 0)
        }
    }
    
    public init (delegate: LocalProcessTerminalViewDelegate? = nil)
    {
        process = LocalProcess(delegate: DummyProcessDelegate())
        super.init ()
        // Deliver the child's output on the main queue: feeding the terminal and
        // drawing it must not race with TermKit's main-thread drawing.
        process = LocalProcess (delegate: self, dispatchQueue: DispatchQueue.main)
        self.processDelegate = delegate
        self.terminalDelegate = self
    }

    /**
     * Launches a child process inside a pseudo-terminal.
     * - Parameter executable: The executable to launch inside the pseudo terminal, defaults to /bin/bash
     * - Parameter args: an array of strings that is passed as the arguments to the underlying process
     * - Parameter environment: an array of environment variables to pass to the child process, if this is null, this picks a good set of defaults from `Terminal.getEnvironmentVariables`.
     * - Parameter execName: optional name to use for the executable in argv[0]
     */
    public func startProcess(executable: String = "/bin/bash", args: [String] = [], environment: [String]? = nil, execName: String? = nil)
    {
        process.startProcess(executable: executable, args: args, environment: environment, execName: execName)
    }
    
    /**
     * This method is invoked when input from the user needs to be sent to the client
     */
    public func send(source: TerminalView, data: ArraySlice<UInt8>)
    {
        process.send (data: data)
    }

    // Protocol methods
    public func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        processDelegate?.processTerminated(source: self, exitCode: exitCode)
    }
    
    public func dataReceived(slice: ArraySlice<UInt8>) {
        feed (byteArray: slice)
    }
    
    open override var frame: Rect {
        get {
            return super.frame
        }
        set {
            super.frame = newValue
            var size = getWindowSize()
            
            let _ = PseudoTerminalHelpers.setWinSize(masterPtyDescriptor: process.childfd, windowSize: &size)
            
            processDelegate?.sizeChanged (source: self, newCols: newValue.width, newRows: newValue.height)
        }
    }

    public func getWindowSize() -> winsize {
        let size = bounds.size
        var w = winsize()
        w.ws_col = UInt16 (size.width)
        w.ws_row = UInt16 (size.height)
        w.ws_xpixel = UInt16 (size.width)
        w.ws_ypixel = UInt16 (size.height)
        return w
    }
    
    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        // TODO: pending an update
//        guard process.running else {
//            return
//        }
        var size = getWindowSize()
        let _ = PseudoTerminalHelpers.setWinSize(masterPtyDescriptor: process.childfd, windowSize: &size)
        
        processDelegate?.sizeChanged (source: self, newCols: newCols, newRows: newRows)
    }
    
    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        // TODO
    }
    
    public func requestOpenLink(source: TerminalView, link: String, params: [String : String]) {
        // TODO
    }
}
