import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 3, let icon = NSImage(contentsOfFile: arguments[1]) else {
    fputs("Usage: swift set-file-icon.swift <icon.icns> <file>\n", stderr)
    exit(1)
}
guard NSWorkspace.shared.setIcon(icon, forFile: arguments[2], options: []) else {
    fputs("Could not set the Finder icon for \(arguments[2]).\n", stderr)
    exit(1)
}
