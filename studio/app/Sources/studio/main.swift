// studio command line entry point. All logic is in StudioCore (CLI.swift) so it can be tested in-process.
import Foundation
import StudioCore

let r = CLI.main(Array(CommandLine.arguments.dropFirst()))
try? FileHandle.standardOutput.write(contentsOf: Data(r.out.utf8))      // the reader may be gone: `studio state | head`
exit(r.code)
