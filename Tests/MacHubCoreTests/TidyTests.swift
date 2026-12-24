import Testing
@testable import MacHubCore

@Test(arguments: [
    "git add -A\ngit commit -m x\ngit push",
    "def f(a):\n    b = a\n\n    return b",
    "John Smith\n42 Long Meadow Road",
    "cat <<'EOF'\nhello\nEOF",
    "👨‍👩‍👧 می‌خوام",
])
func tidyKeeps(text: String) {
    #expect(ClipboardFormatter().tidy(text) == text)
}

@Test func tidyRemovesTerminalJunk() {
    #expect(ClipboardFormatter().tidy("me@mac ~ %\n\u{1B}[32mok\u{1B}[0m   \n│ done\u{200B}") == "ok\ndone")
}
