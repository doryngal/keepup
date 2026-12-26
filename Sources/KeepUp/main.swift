import AppKit

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--helper",
    let owner = pid_t(CommandLine.arguments[3])
{
    Helper.main(path: CommandLine.arguments[2], owner: owner)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
