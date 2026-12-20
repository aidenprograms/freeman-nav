// Helper for scripts/export_voice_lists.py, compiled together with NavCore's own sources so the keys and
// text can't drift from what the app uses. Prints tab-separated lines:
//   fixed                   -> key, text   for every PhraseBank.allFixedTokens
//   streets (names on stdin) -> key, text   one line per input line (empty if it normalizes to nothing)
import Foundation

if CommandLine.arguments.last == "fixed" {
    for t in PhraseBank.allFixedTokens { print("\(t.key)\t\(t.text)") }
} else {
    while let line = readLine() {
        let name = StreetNormalizer.normalize(line)
        print(name.isEmpty ? "" : "\(PhraseToken.street(name).key)\t\(StreetNormalizer.displayCase(name))")
    }
}
