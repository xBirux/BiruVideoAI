/// Reads the value after a flag in the hidden command-line modes (`SelfTest`,
/// `UIDemo`): `--start 13.5` → "13.5".
func option(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
