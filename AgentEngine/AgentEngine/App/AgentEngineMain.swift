import Foundation
import SwiftUI

@main
enum AgentEngineMain {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.count >= 2, arguments[1] == "hook" {
            exit(HookCommand.run(arguments: Array(arguments.dropFirst(2))))
        }
        AgentEngineApp.main()
    }
}
