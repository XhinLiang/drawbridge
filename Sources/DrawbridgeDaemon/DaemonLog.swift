import Foundation

func daemonLog(_ message: String) {
    let line = "drawbridge: \(Date()) \(message)\n"
    FileHandle.standardError.write(Data(line.utf8))
}
