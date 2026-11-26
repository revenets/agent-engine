import Foundation
import SwiftUI

@main
enum AgentEngineMain {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.count >= 2 {
            switch arguments[1] {
            case "hook": exit(HookCommand.run(arguments: Array(arguments.dropFirst(2))))
            case "statusline": exit(StatusLineCommand.run(arguments: Array(arguments.dropFirst(2))))
            default: break
            }
        }
        AgentEngineApp.main()
    }
}
