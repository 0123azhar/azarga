// studio command line entry point. All logic is in StudioCore (CLI.swift) so it can be tested in-process.
import Foundation
import StudioCore

let r = CLI.main(Array(CommandLine.arguments.dropFirst()))
FileHandle.standardOutput.write(Data(r.out.utf8))
exit(r.code)
