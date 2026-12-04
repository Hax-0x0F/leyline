import Foundation
import JavaScriptCore
import Testing
@testable import LeylineKit

// The web fill's rules without a GUI (ADR 0004, "Web logins"): the bound
// origin, frames, where a form submits, once per connection, plain HTTP,
// and the pause of Claude's view. The page scripts are checked in the UI
// loop (scripts/ui-web.sh).

private let bound = WebOrigin(scheme: "https", host: "panel.example.com", port: 8443)

private func clear(user: Bool = true, password: Bool = true, targets: [String] = ["https://panel.example.com:8443"],
                   origin: String = "https://panel.example.com:8443", top: Bool = true) -> PageAnalysis {
    PageAnalysis(status: .clear, hasUser: user, hasPassword: password, passwordField: password, targets: targets,
                 origin: origin, top: top)
}

private func field(_ type: String, frame: WebOrigin? = bound, main: Bool = true,
                   targets: [String] = ["https://panel.example.com:8443"]) -> FocusedField {
    FocusedField(inputType: type, targets: targets, isMainFrame: main, frameOrigin: frame)
}

@Test func autoFillsAClearFormAtTheBoundOrigin() {
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: clear(), passwordFilled: false)
        == .form(user: true, password: true))
    // A password field alone, and a user name page before the password page.
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: clear(user: false), passwordFilled: false)
        == .form(user: false, password: true))
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: clear(password: false), passwordFilled: false)
        == .form(user: true, password: false))
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: PageAnalysis(status: .none, origin: bound.description),
                              passwordFilled: false) == .nothing)
}

@Test func autoNeedsTheExactOrigin() {
    // Another port, host or scheme is another origin.
    for page in [WebOrigin(scheme: "https", host: "panel.example.com", port: 443),
                 WebOrigin(scheme: "https", host: "other.example.com", port: 8443)] {
        #expect(WebFillRules.auto(page: page, bound: bound, analysis: clear(origin: page.description), passwordFilled: false)
            == .refused(.notTheBoundOrigin))
    }
    #expect(WebFillRules.auto(page: nil, bound: bound, analysis: clear(), passwordFilled: false) == .refused(.plainHTTP))
    // The page's own report must agree with WebKit's.
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: clear(origin: "https://other.example.com"),
                              passwordFilled: false) == .refused(.notTheBoundOrigin))
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: clear(origin: "null"), passwordFilled: false)
        == .refused(.notTheBoundOrigin))
}

@Test func autoNeverFillsAFrame() {
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: clear(top: false), passwordFilled: false) == .refused(.frame))
}

@Test func autoRefusesAFormThatPostsElsewhere() {
    for target in ["https://other.example.com", "http://panel.example.com:8443", "https://panel.example.com", "null"] {
        #expect(WebFillRules.auto(page: bound, bound: bound,
                                  analysis: clear(targets: ["https://panel.example.com:8443", target]), passwordFilled: false)
            == .refused(.formSubmitsElsewhere(target)))
    }
}

@Test func anUnclearFormNeedsFillHere() {
    let unclear = PageAnalysis(status: .unclear, reason: "several password fields", passwordField: true, origin: bound.description)
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: unclear, passwordFilled: false) == .unclear)
}

@Test func aPasswordIsFilledOncePerConnection() {
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: clear(), passwordFilled: true) == .refused(.alreadyFilled))
    #expect(WebFillRules.fillHere(page: bound, bound: bound, field: field("password"), passwordFilled: true)
        == .refused(.alreadyFilled))
    // A user name page needs no password, so it may still be filled.
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: clear(password: false), passwordFilled: true)
        == .form(user: true, password: false))
}

@Test func plainHTTPIsNeverFilled() {
    let plain = WebOrigin(scheme: "http", host: "panel.example.com", port: 80)
    #expect(WebFillRules.auto(page: plain, bound: plain, analysis: clear(targets: [plain.description], origin: plain.description),
                              passwordFilled: false) == .refused(.plainHTTP))
    #expect(WebFillRules.fillHere(page: plain, bound: plain, field: field("password", frame: plain, targets: []),
                                  passwordFilled: false) == .refused(.plainHTTP))
    // A plain HTTP entry whose page moved to HTTPS is still not its origin.
    #expect(WebFillRules.auto(page: WebOrigin(scheme: "https", host: "panel.example.com", port: nil), bound: plain,
                              analysis: clear(origin: "https://panel.example.com"), passwordFilled: false) == .refused(.plainHTTP))
}

@Test func fillHerePutsEachValueInItsOwnField() {
    #expect(WebFillRules.fillHere(page: bound, bound: bound, field: field("password"), passwordFilled: false) == .passwordField)
    #expect(WebFillRules.fillHere(page: bound, bound: bound, field: field("text"), passwordFilled: false) == .userField)
    #expect(WebFillRules.fillHere(page: bound, bound: bound, field: field("email", targets: []), passwordFilled: false) == .userField)
    #expect(WebFillRules.fillHere(page: bound, bound: bound, field: field("search"), passwordFilled: false)
        == .refused(.notALoginField("search")))
    #expect(WebFillRules.fillHere(page: bound, bound: bound, field: field("textarea"), passwordFilled: false)
        == .refused(.notALoginField("textarea")))
}

@Test func fillHereTakesOnlyASameOriginFrame() {
    // A frame whose origin is exactly the page's and the bound one.
    #expect(WebFillRules.fillHere(page: bound, bound: bound, field: field("password", main: false), passwordFilled: false)
        == .passwordField)
    // Any other frame is refused, also one of the same host on another port.
    for other in [WebOrigin(scheme: "https", host: "other.example.com", port: nil),
                  WebOrigin(scheme: "https", host: "panel.example.com", port: 443), nil] {
        #expect(WebFillRules.fillHere(page: bound, bound: bound, field: field("password", frame: other, main: false),
                                      passwordFilled: false) == .refused(.frameOfAnotherOrigin))
    }
    // The top-level page itself must be at the bound origin.
    let elsewhere = WebOrigin(scheme: "https", host: "other.example.com", port: nil)
    #expect(WebFillRules.fillHere(page: elsewhere, bound: bound, field: field("password", frame: elsewhere),
                                  passwordFilled: false) == .refused(.notTheBoundOrigin))
    #expect(WebFillRules.fillHere(page: bound, bound: bound, field: field("password", targets: ["https://other.example.com"]),
                                  passwordFilled: false) == .refused(.formSubmitsElsewhere("https://other.example.com")))
}

@Test func aLoginFormThatAppearsAgainIsNotFilledAgain() {
    var session = WebFillSession()
    let login = PageAnalysis(status: .clear, hasUser: true, hasPassword: true, passwordField: true, origin: bound.description)
    #expect(session.seen(login, navigated: true) == .nothing, "nothing was filled yet")
    session.filledPassword()
    var filled = login
    filled.passwordHasValue = true
    // The same form, filled, waiting for the person to submit.
    #expect(session.seen(filled, navigated: false) == .nothing)
    // After submitting, the form is back with an empty password: unknown.
    #expect(session.seen(login, navigated: true) == .formAgain)
    #expect(session.passwordFilled, "still filled once on this connection")
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: clear(), passwordFilled: session.passwordFilled)
        == .refused(.alreadyFilled))
}

@Test func aPageWithoutALoginFormAfterTheFillIsAccepted() {
    var session = WebFillSession()
    session.filledPassword()
    let next = PageAnalysis(status: .none, origin: bound.description)
    #expect(session.seen(next, navigated: false) == .nothing, "a change in the same page says nothing")
    #expect(session.seen(next, navigated: true) == .accepted)
    #expect(session.seen(next, navigated: true) == .nothing, "recorded once")
}

@Test func theAnalysisIsReadFromTheScriptsResult() {
    let result: [String: Any] = ["status": "clear", "reason": "", "hasUser": true, "hasPassword": true,
                                 "passwordField": true, "passwordHasValue": false,
                                 "targets": ["https://panel.example.com:8443"], "origin": "https://panel.example.com:8443",
                                 "top": true]
    #expect(PageAnalysis(result) == clear())
    #expect(PageAnalysis(["status": "maybe", "origin": "x"]) == nil)
    #expect(PageAnalysis(nil) == nil)
}

@Test func claudesViewStaysPausedUntilThePersonResumesIt() {
    let gate = ClaudeViewGate()
    #expect(!gate.paused)
    gate.pauseBeforeFill()
    #expect(gate.paused)
    gate.pauseBeforeFill()
    #expect(gate.paused)
    gate.resumeByPerson()
    #expect(!gate.paused)
}

@Test func theScriptsNeverSubmit() {
    for script in [WebFillScript.agent, WebFillScript.analyse, WebFillScript.fill, WebFillScript.fillHere] {
        for call in [".submit(", "requestSubmit", ".click(", "KeyboardEvent", "'Enter'"] {
            #expect(!script.contains(call), "a fill script contains \(call)")
        }
    }
}

@Test func theScriptsParse() {
    // WebKit wraps a script for callAsyncJavaScript in an async function
    // with its arguments; JavaScriptCore checks the syntax here, without a
    // page. The agent runs as it is.
    let context = JSContext()!
    var problems: [String] = []
    context.exceptionHandler = { _, exception in problems.append(exception?.toString() ?? "?") }
    let arguments = "expected, user, password, fillUser, fillPassword, value, kind"
    for (name, body) in [("analyse", WebFillScript.analyse), ("fill", WebFillScript.fill), ("fillHere", WebFillScript.fillHere)] {
        context.evaluateScript("var \(name) = async function (\(arguments)) {\n\(body)\n};")
    }
    context.evaluateScript("var agent = function () {\n\(WebFillScript.agent)\n};")
    #expect(problems.isEmpty, "\(problems)")
}

@Test func aLoginThePersonChoseMayFillAgainAfterAFill() {
    // Review M3, S2: after one fill, Log In As… then Fill Here was refused
    // as already filled, so the person could not use the vault login again
    // on an ambiguous form. Auto, and Fill Here with auto's login, still
    // fill once.
    var session = WebFillSession()
    #expect(!session.refusesPassword(personChoseLogin: false))
    session.filledPassword()
    #expect(session.refusesPassword(personChoseLogin: false))
    #expect(!session.refusesPassword(personChoseLogin: true))
    let password = field("password")
    #expect(WebFillRules.fillHere(page: bound, bound: bound, field: password,
                                  passwordFilled: session.refusesPassword(personChoseLogin: true)) == .passwordField)
    #expect(WebFillRules.fillHere(page: bound, bound: bound, field: password,
                                  passwordFilled: session.refusesPassword(personChoseLogin: false)) == .refused(.alreadyFilled))
    #expect(WebFillRules.auto(page: bound, bound: bound, analysis: clear(),
                              passwordFilled: session.refusesPassword(personChoseLogin: false)) == .refused(.alreadyFilled))
}

@Test func aFormThatComesBackWith200IsNotAccepted() {
    // GUI #4, F1: the server answers a filled form with 200 and the login
    // form again. Its status said accepted before the page could show the
    // form again; only the page that follows judges a form.
    var session = WebFillSession()
    session.filledPassword()
    #expect(session.httpAnswered(status: 200) == .nothing, "a form's answer is the next page, not the status")
    #expect(session.awaitingResult)
    let login = PageAnalysis(status: .clear, hasUser: true, hasPassword: true, passwordField: true, origin: bound.description)
    #expect(session.seen(login, navigated: true) == .formAgain)
    #expect(!session.awaitingResult)
}

@Test func aFilledHTTPLoginIsJudgedByTheStatus() {
    var session = WebFillSession()
    #expect(session.httpAnswered(status: 200) == .nothing, "nothing was filled")
    session.filledPassword(httpLogin: true)
    #expect(session.awaitingHTTPLogin)
    #expect(session.httpAnswered(status: 401) == .nothing, "asked again: the window says rejected")
    #expect(session.httpAnswered(status: 200) == .accepted)
    #expect(session.httpAnswered(status: 200) == .nothing, "recorded once")
    #expect(!session.awaitingHTTPLogin)
    // A form filled later on the connection is not an HTTP login.
    session.filledPassword()
    #expect(!session.awaitingHTTPLogin)
    #expect(session.httpAnswered(status: 200) == .nothing)
}

@Test func aFrameThatSaidHelloStaysUntilTheNextPageCommits() {
    // GUI #4, F3: the frames were cleared when the top-level page finished,
    // which is after a same-origin frame's hello, so none was ever found.
    var frames = WebChildFrames<String>()
    frames.pageCommitted()
    frames.hello("login frame")
    // The top-level page finishes here: nothing is dropped.
    #expect(frames.last == "login frame")
    frames.pageCommitted()
    #expect(frames.last == nil, "a new page drops the old page's frames")
    for i in 0..<(WebChildFrames<String>.limit + 2) { frames.hello("f\(i)") }
    #expect(frames.frames.count == WebChildFrames<String>.limit)
    #expect(frames.last == "f\(WebChildFrames<String>.limit + 1)")
}

@Test func aPlanSaysWhichValuesGoIn() {
    // GUI #4, F4: a password page whose user name field is hidden was
    // logged as filling the user name; the fill itself did not.
    #expect(WebFillPlan.form(user: false, password: true).user == false)
    #expect(WebFillPlan.form(user: true, password: true).user)
    #expect(WebFillPlan.form(user: true, password: false).user)
    #expect(WebFillPlan.userField.user && !WebFillPlan.userField.password)
    #expect(!WebFillPlan.passwordField.user && WebFillPlan.passwordField.password)
    #expect(!WebFillPlan.unclear.user && !WebFillPlan.nothing.user)
}
