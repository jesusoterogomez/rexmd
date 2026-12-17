import Foundation
import RexmdViewer

let usage = "usage: rexmd view FILE [--debug-state PATH]\n"

var arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.first == "view" else {
  FileHandle.standardError.write(Data(usage.utf8))
  exit(2)
}
arguments.removeFirst()
var file: String?
var debugStatePath: String?
while !arguments.isEmpty {
  let argument = arguments.removeFirst()
  if argument == "--debug-state", !arguments.isEmpty {
    debugStatePath = arguments.removeFirst()
  } else if file == nil, !argument.hasPrefix("--") {
    file = argument
  } else {
    FileHandle.standardError.write(Data(usage.utf8))
    exit(2)
  }
}
guard let file else {
  FileHandle.standardError.write(Data(usage.utf8))
  exit(2)
}
Viewer(file: URL(fileURLWithPath: file), debugStatePath: debugStatePath).run()
