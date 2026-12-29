import Foundation
import HorizonGlasses
import HorizonGuard

// Two jobs, each in a process of its own: putting back the glasses' settings, and ⌃⌥Escape with a Horizon that no longer answers.
let arguments = Array(CommandLine.arguments.dropFirst())
exit(arguments.first == "--escape" ? EscapeMain.run(Array(arguments.dropFirst())) : GuardianMain.run(arguments))
