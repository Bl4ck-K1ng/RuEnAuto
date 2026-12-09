// main.swift
// Entry point. Without arguments it runs as the input method server.
//   --register   registers the installed bundle as an input source
//   --selftest   checks the dictionaries, the engine and the keyboard layouts

import Cocoa
import InputMethodKit

let arguments = CommandLine.arguments
if arguments.count > 1 {
    switch arguments[1] {
    case "--register":
        exit(Installer.register() ? 0 : 1)
    case "--selftest":
        exit(SelfTest.run() ? 0 : 1)
    default:
        print("Usage: RuEnAuto [--register | --selftest]")
        exit(2)
    }
}

let connectionName = (Bundle.main.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String)
    ?? "dev.ruenauto.inputmethod.RuEnAuto_Connection"
let server = IMKServer(name: connectionName, bundleIdentifier: Bundle.main.bundleIdentifier)
if server == nil {
    Diagnostics.shared.write("IMKServer could not be created for \(connectionName)")
}
_ = AppState.shared  // load dictionaries and layouts before the first key press

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
application.run()
