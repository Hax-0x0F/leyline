import Testing
@testable import LeylineKit

@Suite struct MarkdownCommentTests {
    @Test func commentsAreRemoved() {
        #expect(Markdown.removingComments("a <!-- b --> c") == "a  c")
        #expect(Markdown.removingComments("a\n<!--\nsecret\n-->\nb") == "a\n\n\n\nb")
        #expect(Markdown.removingComments("<!-- only -->\ntext") == "\ntext")
    }

    @Test(arguments: [
        "`<!-- kept -->`",
        "```\n<!-- kept -->\n```",
        "\n    <!-- kept -->",
        "an <!-- unclosed comment",
    ])
    func codeAndUnclosedOpeningsStay(_ text: String) {
        #expect(Markdown.removingComments(text) == text)
    }
}
