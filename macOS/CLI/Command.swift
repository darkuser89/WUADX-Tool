import Foundation
import Darwin

@main
struct Command {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.isEmpty || args == ["-h"] || args == ["--help"] {
            print("""
            wudcompress <Datei.wud|Datei.wux> [-noverify] [-o Zieldatei]
            Ohne -o wird die neue Datei neben dem Original abgelegt.
            -noverify überspringt die abschließende Prüfung.
            """)
            return
        }
        do {
            let input = URL(fileURLWithPath: args[0])
            let info = try DiscImage(input).info
            var verify = true
            var target: URL?
            var options = args.dropFirst().makeIterator()
            while let flag = options.next() {
                switch flag.lowercased() {
                case "-noverify", "--no-verify": verify = false
                case "-o":
                    guard target == nil, let path = options.next() else {
                        throw ConversionError("Bitte genau eine Zieldatei mit -o angeben.")
                    }
                    target = URL(fileURLWithPath: path)
                default: throw ConversionError("Unbekannte Option „\(flag)“. Siehe --help.")
                }
            }
            let output = target ?? info.destination(for: input, in: input.deletingLastPathComponent())
            let converter = Converter(source: input, destination: output, verify: verify)
            let worker = Task.detached {
                var lastLine = ""
                return try converter.run(expected: info) { update in
                    let line = "\(update.phase.rawValue) \(Int(update.fraction * 100)) %"
                    if line != lastLine {
                        if isatty(STDERR_FILENO) == 1 {
                            FileHandle.standardError.write(Data("\r\(line)      ".utf8))
                        }
                        lastLine = line
                    }
                }
            }
            signal(SIGINT, SIG_IGN)
            let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
            interrupt.setEventHandler { worker.cancel() }
            interrupt.resume()
            defer { interrupt.cancel() }
            let size = try await worker.value
            if isatty(STDERR_FILENO) == 1 { FileHandle.standardError.write(Data("\n".utf8)) }
            print("\(output.path) (\(size) Byte, \(verify ? "geprüft" : "ohne Prüfung"))")
        } catch {
            let cancelled = error is CancellationError
            let message = cancelled ? "Abgebrochen." : error.localizedDescription
            FileHandle.standardError.write(Data("\n\(message)\n".utf8))
            exit(cancelled ? 130 : 1)
        }
    }
}
