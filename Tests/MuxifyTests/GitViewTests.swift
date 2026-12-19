import AppKit
import MuxifyTestSupport
import SwiftUI
import XCTest
@testable import MuxifyCore

final class GitViewConfigTests: XCTestCase {
    private let root = "/cfg/muxify/config.yaml"

    private func load(_ text: String) throws -> Config {
        try Config.load(path: root, fontFamilies: { [] }) { $0 == self.root ? text : nil }.get()
    }

    func testDisplayAndSizeAcceptPercentagesOrBareNumbers() throws {
        let config = try load("""
        git_view:
          display: fullscreen
          width: 90%
          height: 65
        """)
        XCTAssertEqual(config.gitView, GitViewConfig(display: .fullscreen, width: 0.9, height: 0.65))
        XCTAssertEqual(config.problems, [])
    }

    func testInvalidValuesKeepTheirDefaultsAndAreProblems() throws {
        let config = try load("""
        git_view:
          display: sideways
          width: 5%
          height: 120%
          theme: dark
        """)
        XCTAssertEqual(config.gitView, GitViewConfig())
        XCTAssertEqual(config.problems.map(\.line), [2, 3, 4, 5])
        XCTAssertEqual(config.problems.first?.message, "git_view.display: expected popup or fullscreen")
        XCTAssertEqual(config.problems.last?.message, "unknown key \"git_view.theme\"")
    }

    func testTheEditorCommandNamesTheFileAndMayNameTheLine() throws {
        let config = try load("git_view:\n  editor: hx {file}:{line}")
        XCTAssertEqual(config.gitView.editor, "hx {file}:{line}")
        XCTAssertEqual(config.problems, [])
        XCTAssertNil(try load("").gitView.editor)
        let invalid = try load("git_view:\n  editor: nvim +{line}\n  display: popup")
        XCTAssertNil(invalid.gitView.editor)
        XCTAssertEqual(invalid.problems.map(\.line), [2])
        XCTAssertEqual(invalid.problems.first?.message, "git_view.editor: expected a command with {file}, and {line} if it takes one")
        XCTAssertNotNil(try load("git_view:\n  editor: \"\"").problems.first)
    }

    func testTheEditorRunsInAWindowUnlessEditorInWindowIsFalse() throws {
        XCTAssertTrue(try load("").gitView.editorInWindow)
        let background = try load("git_view:\n  editor: nvim --remote {file}\n  editor_in_window: false")
        XCTAssertFalse(background.gitView.editorInWindow)
        XCTAssertEqual(background.problems, [])
        let invalid = try load("git_view:\n  editor_in_window: never\n  display: fullscreen")
        XCTAssertTrue(invalid.gitView.editorInWindow)
        XCTAssertEqual(invalid.gitView.display, .fullscreen)
        XCTAssertEqual(invalid.problems.map(\.line), [2])
        XCTAssertEqual(invalid.problems.first?.message, "git_view.editor_in_window: expected a boolean")
    }

    func testOpenEditorRunsTheCommandInTheFolderItTakes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let command = GitViewConfig(editor: "printf '%s %s %s' \"$PWD\" {file} {line} > out").editorCommand(file: "/r/a b", line: 4)
        try GitWriter().run(.openEditor(root: folder.path, command: command))
        let out = try String(contentsOf: folder.appendingPathComponent("out"), encoding: .utf8)
        XCTAssertEqual(out, "\(folder.path) /r/a b 4")
        XCTAssertThrowsError(try GitWriter().run(.openEditor(root: "/no/such/folder", command: command)))
    }

    func testTheEditorCommandQuotesTheFileAndFillsTheLine() {
        let custom = GitViewConfig(editor: "nvim +{line} {file} # {line}")
        XCTAssertEqual(custom.editorCommand(file: "/r/a b.swift", line: 12), "nvim +12 '/r/a b.swift' # 12")
        // A file name is data: neither its quotes nor a placeholder in it is read again.
        XCTAssertEqual(custom.editorCommand(file: "/r/it's {line}", line: 3), "nvim +3 '/r/it'\"'\"'s {line}' # 3")
        XCTAssertEqual(GitViewConfig(editor: "hx {file}:{line} {other}").editorCommand(file: "/r/a", line: 0), "hx '/r/a':1 {other}")
        XCTAssertEqual(GitViewConfig().editorCommand(file: "/r/a b", line: 7), "${VISUAL:-${EDITOR:-vi}} +7 '/r/a b'")
        XCTAssertEqual(GitViewConfig(editor: "code -g {file}:{line}").editorShellCommand(file: "/r/a", line: 2),
                       "sh -c 'code -g '\"'\"'/r/a'\"'\"':2'")
    }

    // MARK: services

    func testServicesMapAGitHostToAProviderAndWebDomainInOrder() throws {
        let config = try load("""
        git_view:
          services:
            github.mycompany.com: github:github.mycompany.com
            github-work: github:github.com
            git.internal: github:git.internal:8443
        """)
        XCTAssertEqual(config.gitView.services, [
            GitHosting.Service(host: "github.mycompany.com", provider: .github, webDomain: "github.mycompany.com"),
            GitHosting.Service(host: "github-work", provider: .github, webDomain: "github.com"),
            GitHosting.Service(host: "git.internal", provider: .github, webDomain: "git.internal:8443"),
        ])
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(try load("").gitView.services, [])
    }

    func testAServiceWithNoColonOrAnUnknownProviderIsAProblemAndSkipped() throws {
        let config = try load("""
        git_view:
          services:
            a.example: github
            b.example: svn:b.example
            c.example: github:c.example
            d.example: "github:"
            e.example: "github:bad domain/x"
        """)
        XCTAssertEqual(config.gitView.services.map(\.host), ["c.example"])
        XCTAssertEqual(config.problems.map(\.line), [3, 4, 6, 7])
        XCTAssertEqual(config.problems[0].message, "git_view.services.a.example: expected <provider>:<web domain>, with a provider of github, gitlab, bitbucket, bitbucketServer, azuredevops, gitea, codeberg")
        XCTAssertEqual(config.problems[1].message, "git_view.services.b.example: unknown provider \"svn\", expected github, gitlab, bitbucket, bitbucketServer, azuredevops, gitea, codeberg")
        XCTAssertNotNil(try load("git_view:\n  services: github").problems.first)
    }
}

final class GitHostingTests: XCTestCase {
    private func link(_ remote: String, branch: String = "feature/x", services: [GitHosting.Service] = []) -> String? {
        try? GitHosting.pullRequestURL(remoteURL: remote, upstreamBranch: branch, services: services).get().absoluteString
    }

    private func failure(_ remote: String, services: [GitHosting.Service] = []) -> GitHosting.Failure? {
        if case .failure(let failure) = GitHosting.pullRequestURL(remoteURL: remote, upstreamBranch: "b", services: services) { return failure }
        return nil
    }

    func testBothDefaultPatternsReadOwnerAndRepo() {
        let expected = "https://github.com/owner/repo/compare/feature%2Fx?expand=1"
        XCTAssertEqual(link("git@github.com:owner/repo.git"), expected)
        XCTAssertEqual(link("git@github.com:owner/repo"), expected)
        XCTAssertEqual(link("ssh://git@github.com/owner/repo.git"), expected)
        XCTAssertEqual(link("ssh://git@github.com:22/owner/repo.git"), expected)
        XCTAssertEqual(link("https://github.com/owner/repo.git"), expected)
        XCTAssertEqual(link("https://user:token@github.com:443/owner/repo"), expected)
        XCTAssertEqual(link("github.com:owner/repo.git"), expected)
    }

    func testOwnerIsGreedyAndARepoKeepsItsInnerDots() {
        XCTAssertEqual(link("https://github.com/group/sub/repo.git", branch: "b"), "https://github.com/group/sub/repo/compare/b?expand=1")
        XCTAssertEqual(link("git@github.com:o/my.repo.git", branch: "b"), "https://github.com/o/my.repo/compare/b?expand=1")
    }

    func testTheBranchIsQueryEscapedAsGoDoes() {
        XCTAssertEqual(GitHosting.queryEscape("feature/x"), "feature%2Fx")
        XCTAssertEqual(GitHosting.queryEscape("a b&c=d?#é"), "a+b%26c%3Dd%3F%23%C3%A9")
        XCTAssertEqual(GitHosting.queryEscape("A-z_0.9~"), "A-z_0.9~")
    }

    func testHostsMatchExactly() {
        XCTAssertNil(link("git@github.company.com:o/r.git"))
        XCTAssertEqual(failure("git@github.company.com:o/r.git"), .unsupportedService)
        XCTAssertEqual(failure("https://notgithub.com/o/r"), .unsupportedService)
        XCTAssertEqual(failure("https://example.com/github.com/r"), .unsupportedService)
        XCTAssertEqual(failure("https://gitlab.company.com/o/r"), .unsupportedService)
        XCTAssertEqual(failure("https://my.dev.azure.com/o/p/_git/r"), .unsupportedService)
        XCTAssertEqual(failure("git@gitea.io:owner/repo.git"), .unsupportedService)
        XCTAssertEqual(failure("git@gitlab.company.com:owner/repo.git"), .unsupportedService)
        XCTAssertEqual(failure("git@mybitbucket.org:owner/repo.git"), .unsupportedService)
        XCTAssertEqual(failure("origin"), .unsupportedService)
    }

    func testYourEntriesComeBeforeTheBuiltInHosts() {
        let work = GitHosting.Service(host: "github.company.com", provider: .github, webDomain: "github.company.com")
        XCTAssertEqual(link("git@github.company.com:o/r.git", branch: "b", services: [work]), "https://github.company.com/o/r/compare/b?expand=1")
        let alias = GitHosting.Service(host: "github-work", provider: .github, webDomain: "github.com")
        XCTAssertEqual(link("git@github-work:o/r.git", branch: "b", services: [alias]), "https://github.com/o/r/compare/b?expand=1")
        let port = GitHosting.Service(host: "git.internal", provider: .github, webDomain: "git.internal:8443")
        XCTAssertEqual(link("ssh://git@git.internal:2222/team/repo.git", branch: "b", services: [port]), "https://git.internal:8443/team/repo/compare/b?expand=1")
        let override = GitHosting.Service(host: "github.com", provider: .github, webDomain: "ghe.example")
        XCTAssertEqual(link("git@github.com:o/r.git", branch: "b", services: [override]), "https://ghe.example/o/r/compare/b?expand=1")
        let mine = GitHosting.Service(host: "gitlab.com", provider: .gitea, webDomain: "mine.test")
        XCTAssertEqual(link("git@gitlab.com:owner/repo.git", services: [mine]), "https://mine.test/owner/repo/compare/feature%2Fx")
        let first = GitHosting.Service(host: "h.test", provider: .github, webDomain: "one.test")
        let second = GitHosting.Service(host: "h.test", provider: .github, webDomain: "two.test")
        XCTAssertEqual(link("git@h.test:o/r", branch: "b", services: [first, second]), "https://one.test/o/r/compare/b?expand=1")
    }

    func testAUrlThatDoesNotParseFailsAfterItsHostIsClaimed() {
        let service = GitHosting.Service(host: "h.test", provider: .github, webDomain: "h.test")
        XCTAssertEqual(failure("git@h.test", services: [service]), .unparsableURL)
        XCTAssertEqual(failure("git@github.com"), .unparsableURL)
    }

    func testACommitLinkIsTheFullHashOnTheCommitPage() {
        let hash = "0123456789abcdef0123456789abcdef01234567"
        func commit(_ remote: String, services: [GitHosting.Service] = []) -> String? {
            try? GitHosting.commitURL(remoteURL: remote, hash: hash, services: services).get().absoluteString
        }
        let expected = "https://github.com/owner/repo/commit/\(hash)"
        XCTAssertEqual(commit("git@github.com:owner/repo.git"), expected)
        XCTAssertEqual(commit("https://github.com/owner/repo\n"), expected)
        XCTAssertEqual(commit("git@git.internal:team/repo.git", services: [GitHosting.Service(host: "git.internal", provider: .github, webDomain: "git.internal:8443")]),
                       "https://git.internal:8443/team/repo/commit/\(hash)")
        XCTAssertNil(commit("git@github.company.com:o/r.git"))
        if case .failure(let failure) = GitHosting.commitURL(remoteURL: "git@github.company.com:o/r.git", hash: hash, services: []) {
            XCTAssertEqual(failure, .unsupportedService)
        } else { XCTFail("an unclaimed host opened") }
        if case .failure(let failure) = GitHosting.commitURL(remoteURL: "git@github.com", hash: hash, services: []) {
            XCTAssertEqual(failure, .unparsableURL)
        } else { XCTFail("a URL that does not parse opened") }
    }

    // MARK: the other providers, with lazygit's test cases

    private func pull(_ remote: String, services: [GitHosting.Service] = []) -> String? {
        try? GitHosting.pullRequestURL(remoteURL: remote, upstreamBranch: "feature/x", services: services).get().absoluteString
    }

    private func commit(_ remote: String, services: [GitHosting.Service] = []) -> String? {
        try? GitHosting.commitURL(remoteURL: remote, hash: "0123abc", services: services).get().absoluteString
    }

    func testGitlabKeepsItsSubgroupsAndUsesMergeRequests() {
        let pull = "https://gitlab.com/group/sub/repo/-/merge_requests/new?merge_request%5Bsource_branch%5D=feature%2Fx"
        XCTAssertEqual(self.pull("git@gitlab.com:group/sub/repo.git"), pull)
        XCTAssertEqual(self.pull("https://gitlab.com/group/sub/repo.git"), pull)
        XCTAssertEqual(self.pull("ssh://git@gitlab.com:2222/group/sub/repo"), pull)
        XCTAssertEqual(self.pull("git@gitlab.com:owner/repo.git"),
                       "https://gitlab.com/owner/repo/-/merge_requests/new?merge_request%5Bsource_branch%5D=feature%2Fx")
        XCTAssertEqual(commit("git@gitlab.com:group/sub/repo.git"), "https://gitlab.com/group/sub/repo/-/commit/0123abc")
        let selfHosted = GitHosting.Service(host: "git.internal", provider: .gitlab, webDomain: "git.internal:8443")
        XCTAssertEqual(commit("ssh://git@git.internal:2222/team/repo.git", services: [selfHosted]), "https://git.internal:8443/team/repo/-/commit/0123abc")
    }

    func testBitbucketReadsItsTwoPatterns() {
        let pull = "https://bitbucket.org/owner/repo/pull-requests/new?source=feature%2Fx&t=1"
        XCTAssertEqual(self.pull("git@bitbucket.org:owner/repo.git"), pull)
        XCTAssertEqual(self.pull("ssh://git@bitbucket.org/owner/repo.git"), pull)
        XCTAssertEqual(self.pull("https://bitbucket.org/owner/repo.git"), pull)
        XCTAssertEqual(self.pull("https://user@bitbucket.org/owner/repo"), pull)
        XCTAssertEqual(commit("git@bitbucket.org:owner/repo.git"), "https://bitbucket.org/owner/repo/commits/0123abc")
        XCTAssertNil(commit("git@bitbucket.org"))
        XCTAssertNil(commit("https://bitbucket.org/owner"))
    }

    func testBitbucketServerNeedsAnEntryAndReadsProjectAndRepo() {
        let service = GitHosting.Service(host: "mycompany.bitbucket.org", provider: .bitbucketServer, webDomain: "mycompany.bitbucket.org")
        XCTAssertNil(pull("ssh://git@mycompany.bitbucket.org/project/repo.git"))
        let pull = "https://mycompany.bitbucket.org/projects/project/repos/repo/pull-requests?create&sourceBranch=feature%2Fx"
        XCTAssertEqual(self.pull("ssh://git@mycompany.bitbucket.org/project/repo.git", services: [service]), pull)
        XCTAssertEqual(self.pull("ssh://git@mycompany.bitbucket.org:7999/project/repo.git", services: [service]), pull)
        XCTAssertEqual(self.pull("https://mycompany.bitbucket.org/scm/project/repo.git", services: [service]), pull)
        XCTAssertEqual(self.pull("https://user@mycompany.bitbucket.org/scm/project/repo", services: [service]), pull)
        XCTAssertEqual(commit("https://mycompany.bitbucket.org/scm/project/repo.git", services: [service]),
                       "https://mycompany.bitbucket.org/projects/project/repos/repo/commits/0123abc")
        // The scp-like form has no pattern, and an https URL needs its /scm/.
        XCTAssertNil(self.pull("git@mycompany.bitbucket.org:project/repo.git", services: [service]))
        XCTAssertNil(self.pull("https://mycompany.bitbucket.org/project/repo.git", services: [service]))
    }

    func testAzureDevOpsReadsSshHttpsAndVsSsh() {
        let pull = "https://dev.azure.com/org/project/_git/repo/pullrequestcreate?sourceRef=feature%2Fx"
        XCTAssertEqual(self.pull("git@ssh.dev.azure.com:v3/org/project/repo"), pull)
        XCTAssertEqual(self.pull("https://org@dev.azure.com/org/project/_git/repo"), pull)
        XCTAssertEqual(self.pull("https://dev.azure.com/org/project/_git/repo"), pull)
        XCTAssertEqual(self.pull("https://org@dev.azure.com/org/project/_git/repo.git"), pull)
        XCTAssertEqual(commit("git@ssh.dev.azure.com:v3/org/project/repo"), "https://dev.azure.com/org/project/_git/repo/commit/0123abc")
        let vs = GitHosting.Service(host: "vs-ssh.visualstudio.com", provider: .azuredevops, webDomain: "dev.azure.com")
        XCTAssertEqual(self.pull("org@vs-ssh.visualstudio.com:v3/org/project/repo", services: [vs]), pull)
        XCTAssertEqual(self.pull("org@vs-ssh.visualstudio.com/org/project/repo", services: [vs]), pull)
        XCTAssertEqual(commit("org@vs-ssh.visualstudio.com:v3/org/project/repo", services: [vs]), "https://dev.azure.com/org/project/_git/repo/commit/0123abc")
    }

    func testGiteaAndCodebergUseTheDefaultPatterns() {
        XCTAssertEqual(pull("git@try.gitea.io:owner/repo.git"), "https://try.gitea.io/owner/repo/compare/feature%2Fx")
        XCTAssertEqual(pull("https://try.gitea.io/owner/repo.git"), "https://try.gitea.io/owner/repo/compare/feature%2Fx")
        XCTAssertEqual(commit("git@try.gitea.io:owner/repo.git"), "https://try.gitea.io/owner/repo/commit/0123abc")
        XCTAssertEqual(pull("git@codeberg.org:owner/repo.git"), "https://codeberg.org/owner/repo/compare/feature%2Fx")
        XCTAssertEqual(pull("ssh://git@codeberg.org/owner/repo"), "https://codeberg.org/owner/repo/compare/feature%2Fx")
        XCTAssertEqual(commit("https://codeberg.org/owner/repo.git"), "https://codeberg.org/owner/repo/commit/0123abc")
    }

    func testEveryProviderNameIsAllowed() {
        XCTAssertEqual(GitHosting.Provider.allCases.map(\.rawValue),
                       ["github", "gitlab", "bitbucket", "bitbucketServer", "azuredevops", "gitea", "codeberg"])
        for provider in GitHosting.Provider.allCases {
            XCTAssertEqual(try? GitHosting.service(host: "h.test", value: "\(provider.rawValue):w.test").get(),
                           GitHosting.Service(host: "h.test", provider: provider, webDomain: "w.test"))
        }
    }

    func testTheHostIsTheRemotesWithoutUserOrPort() {
        XCTAssertEqual(GitHosting.host(of: "git@github-work:org/repo.git"), "github-work")
        XCTAssertEqual(GitHosting.host(of: "ssh://git@git.internal:2222/team/repo.git"), "git.internal")
        XCTAssertEqual(GitHosting.host(of: "https://user:p@ss@host.test/o/r"), "host.test")
        XCTAssertEqual(GitHosting.host(of: "host.test:o/r"), "host.test")
        XCTAssertNil(GitHosting.host(of: ""))
    }
}

final class GitRepositoryParsingTests: XCTestCase {
    func testStatusReadsTheUpstreamAndRenames() {
        let output = ["## main...origin/main [ahead 2, behind 1]", "M  staged.swift", " M unstaged.swift",
                      "R  new.swift", "old.swift", "?? notes.txt", ""].joined(separator: "\0")
        let status = GitReads.parseStatus(output)
        XCTAssertEqual(status.upstream, "origin/main")
        XCTAssertEqual(status.ahead, 2)
        XCTAssertEqual(status.behind, 1)
        XCTAssertEqual(status.changes, [
            GitChange(index: "M", worktree: " ", path: "staged.swift"),
            GitChange(index: " ", worktree: "M", path: "unstaged.swift"),
            GitChange(index: "R", worktree: " ", path: "new.swift", originalPath: "old.swift"),
            GitChange(index: "?", worktree: "?", path: "notes.txt"),
        ])
        XCTAssertTrue(status.changes[3].isUntracked)
        XCTAssertEqual(status.changes[3].groups, [.untracked])
    }

    func testStatusWithoutCommitsOrUpstream() {
        let status = GitReads.parseStatus("## No commits yet on main\0")
        XCTAssertNil(status.upstream)
        XCTAssertEqual(status.changes, [])
    }

    func testCommitsAreColoredByWhereTheyAre() {
        let line = { (sha: String, refs: String, parents: String) in
            [sha, "Yauhen Karatkou", "1700000000", refs, parents, "Subject"].joined(separator: "\0")
        }
        let output = [line("aaaaaaaa1", "HEAD -> refs/heads/feature", "p1"),
                      line("bbbbbbbb2", "tag: refs/tags/v1, refs/remotes/origin/feature, refs/remotes/origin/HEAD", "p1 p2"),
                      line("cccccccc3", "", "p1")].joined(separator: "\n")
        let commits = GitReads.parseCommits(output, unpushed: ["aaaaaaaa1"], unmerged: ["aaaaaaaa1", "bbbbbbbb2"])
        XCTAssertEqual(commits.map(\.status), [.unpushed, .pushed, .merged])
        XCTAssertEqual(commits[0].refs, ["feature"])
        XCTAssertEqual(commits[1].tags, ["v1"])
        XCTAssertEqual(commits[1].remotes, ["origin/feature"])
        XCTAssertEqual(commits[1].parents, ["p1", "p2"])
        XCTAssertTrue(commits[1].isMerge)
        XCTAssertEqual(commits[0].initials, "YK")
        XCTAssertEqual(commits[0].shortSHA, "aaaaaaaa")
        // Without an upstream, everything not in the main branch is unpushed.
        let local = GitReads.parseCommits(output, unpushed: nil, unmerged: ["aaaaaaaa1"])
        XCTAssertEqual(local.map(\.status), [.unpushed, .merged, .merged])
    }

    func testAChangeHasLazygitsLettersAndBothSidesLineCounts() {
        let changes = [GitChange(index: "M", worktree: "M", path: "a.swift"), GitChange(index: "R", worktree: " ", path: "new.swift", originalPath: "old.swift"),
                       GitChange(index: "U", worktree: "U", path: "both.swift"), GitChange(index: "?", worktree: "?", path: "c.txt"),
                       GitChange(index: " ", worktree: "M", path: "img.png")]
        let counted = GitReads.counted(changes, staged: ["a.swift": (1, 1), "new.swift": (0, 0)],
                                            unstaged: ["a.swift": (2, 0), "both.swift": (5, 3), "img.png": (nil, nil)], untracked: ["c.txt": 7])
        XCTAssertEqual(counted.map { "\($0.status) \($0.path) +\($0.additions ?? -1) -\($0.deletions ?? -1)" }, [
            "MM a.swift +3 -1", "R  new.swift +0 -0", "UU both.swift +5 -3", "?? c.txt +7 -0", " M img.png +-1 --1",
        ])
        XCTAssertEqual(counted.map(\.groups), [[.unstaged, .staged], [.staged], [.unstaged], [.untracked], [.unstaged]])
        XCTAssertEqual(counted.map(\.isStaged), [false, true, false, false, false])
        XCTAssertTrue(counted[2].isConflict)
        XCTAssertEqual(counted[1].originalPath, "old.swift")
        XCTAssertEqual(counted[0].id, "a.swift")
    }

    func testAChangesOutputIsSplitByGroup() {
        let parts = GitReads.parseParts("\n\u{1E}unstaged\ndiff --git a/a b/a\n\n\u{1E}staged\n\n\u{1E}bogus\nx")
        XCTAssertEqual(parts.map(\.group), [.unstaged, .staged])
        XCTAssertEqual(parts[0].patch, "diff --git a/a b/a\n")
        XCTAssertEqual(parts[1].patch, "")
    }

    func testNumstatReadsRenamesAndBinaries() {
        let counts = GitReads.parseNumstat("1\t2\ta.swift\0-\t-\timg.png\03\t0\t\0old.swift\0new.swift\0")
        XCTAssertEqual(counts["a.swift"]?.0, 1)
        XCTAssertEqual(counts["a.swift"]?.1, 2)
        XCTAssertNotNil(counts["img.png"])
        XCTAssertNil(counts["img.png"]?.0)
        XCTAssertEqual(counts["new.swift"]?.0, 3)
        XCTAssertNil(counts["old.swift"])
        XCTAssertEqual(GitReads.parseLineCounts("      25 Sources/A.swift\n       3 b c.txt\n      28 total\n"),
                       ["Sources/A.swift": 25, "b c.txt": 3])
    }

    func testBranchesAreComparedWithHEAD() {
        let divergence = GitReads.parseDivergence("master 2 14\nfeature 0\t3\n")
        XCTAssertEqual(divergence["master"]?.0, 2)
        XCTAssertEqual(divergence["feature"]?.1, 3)
        XCTAssertEqual(GitReads.parseComparison("origin/master 1\t0\n"), GitComparison(base: "origin/master", ahead: 1, behind: 0))
        XCTAssertNil(GitReads.parseComparison(""))
    }

    func testAgesUseLazygitUnits() {
        let now = Date(timeIntervalSince1970: 100_000_000)
        let seconds: [Double] = [5, 180, 7_200, 432_000, 1_209_600, 10_368_000, 94_608_000]
        let ages = seconds.map { GitRepository.age(of: now.addingTimeInterval(-$0), now: now) }
        XCTAssertEqual(ages, ["5s", "3m", "2h", "5d", "2w", "4M", "3y"])
    }

    func testAHeadReadThatFailedOrPrintedNothingKnowsNothing() {
        XCTAssertEqual(GitHeadRead(.failure(GitViewError(message: "Not connected to Home."))), .unknown)
        XCTAssertEqual(GitHeadRead(.success("")), .unknown)
        XCTAssertEqual(GitHeadRead(.success("Last login: today\n")), .unknown)
        XCTAssertNil(GitHeadRead.unknown.isRepository)
        XCTAssertEqual(GitHeadRead(.success("\u{1E}head\n\n")), .repository(head: nil))
    }
}

final class GitPatchTests: XCTestCase {
    private let diff = """
    diff --git a/Sources/Keys.swift b/Sources/Keys.swift
    index 54c5023..f121f3f 100644
    --- a/Sources/Keys.swift
    +++ b/Sources/Keys.swift
    @@ -16,4 +16,5 @@ enum ConfigAction: String {
         case toggleSidebar = "toggle_sidebar"
    -    case toggleBrowser = "browser"
    +    case toggleBrowser = "toggle_browser"
    +    case toggleGitView = "toggle_git_view"
         case focusTerminal = "focus_terminal"
    @@ -40 +41 @@
    -old
    +new
    \\ No newline at end of file
    diff --git a/docs/old name.md b/docs/new name.md
    similarity index 90%
    rename from docs/old name.md
    rename to docs/new name.md
    diff --git a/icon.png b/icon.png
    new file mode 100644
    Binary files /dev/null and b/icon.png differ
    """

    func testARemovedLineOpensAtTheNewLineBesideIt() throws {
        let file = try XCTUnwrap(GitPatch.parse(diff).files.first)
        // context 16, removed, added 17, added 18, context 19
        XCTAssertEqual(file.hunks[0].newLine(at: 0), 16)
        XCTAssertEqual(file.hunks[0].newLine(at: 1), 17)
        XCTAssertEqual(file.hunks[0].newLine(at: 3), 18)
        XCTAssertEqual(file.firstChangedLine, 17)
        // A run of removed lines at the end of a hunk takes the last line before it.
        let tail = try XCTUnwrap(GitPatch.parse("diff --git a/t b/t\n--- a/t\n+++ b/t\n@@ -5,3 +5,1 @@\n keep\n-gone\n-gone too\n").files.first)
        XCTAssertEqual(tail.hunks[0].newLine(at: 2), 5)
        XCTAssertEqual(tail.firstChangedLine, 5)
        // All removed: the hunk's start.
        let removed = try XCTUnwrap(GitPatch.parse("diff --git a/t b/t\n--- a/t\n+++ b/t\n@@ -1,2 +0,0 @@\n-a\n-b\n").files.first)
        XCTAssertEqual(removed.firstChangedLine, 1)
        XCTAssertEqual(GitPatch.parse(diff).files[2].firstChangedLine, 1)
    }

    func testFilesHunksAndLineNumbers() throws {
        let patch = GitPatch.parse(diff)
        XCTAssertEqual(patch.files.map(\.path), ["Sources/Keys.swift", "docs/new name.md", "icon.png"])
        let file = patch.files[0]
        XCTAssertEqual(file.change, .modified)
        XCTAssertEqual(file.additions, 3)
        XCTAssertEqual(file.deletions, 2)
        XCTAssertEqual(file.hunks.map(\.header), ["@@ -16,4 +16,5 @@", "@@ -40 +41 @@"])
        XCTAssertEqual(file.hunks[0].context, "enum ConfigAction: String {")
        let lines = file.hunks[0].lines
        XCTAssertEqual(lines.map(\.kind), [.context, .removed, .added, .added, .context])
        XCTAssertEqual(lines.map(\.old), [16, 17, nil, nil, 18])
        XCTAssertEqual(lines.map(\.new), [16, nil, 17, 18, 19])
        XCTAssertEqual(lines[2].text, "    case toggleBrowser = \"toggle_browser\"")
        XCTAssertEqual(file.hunks[1].lines.map(\.kind), [.removed, .added, .note])
        XCTAssertEqual(patch.files[1].change, .renamed)
        XCTAssertEqual(patch.files[1].oldPath, "docs/old name.md")
        XCTAssertTrue(patch.files[2].isBinary)
        XCTAssertEqual(patch.files[2].change, .added)
        XCTAssertEqual(patch.additions, 3)
    }

    func testTabsAreShownAsSpacesAndCopiedAsTabs() {
        let line = GitDiffLine(kind: .added, old: nil, new: 1, text: "\tlet a\t= 1")
        XCTAssertEqual(line.shown, "    let a   = 1")
        XCTAssertEqual(line.text(in: 4..<9), "let a")
        XCTAssertEqual(line.text(in: 0..<10), "\tlet a\t")
        XCTAssertEqual(GitDiffLine(kind: .context, old: 1, new: 1, text: "plain").text(in: 1..<3), "la")
    }

    func testSplitPairsRemovedLinesWithTheAddedOnesAfterThem() {
        let hunk = GitPatch.parse(diff).files[0].hunks[0]
        let pairs = hunk.pairs.map { ($0.old?.text.trimmingCharacters(in: .whitespaces), $0.new?.text.trimmingCharacters(in: .whitespaces)) }
        XCTAssertEqual(pairs.map(\.0), ["case toggleSidebar = \"toggle_sidebar\"", "case toggleBrowser = \"browser\"", nil,
                                        "case focusTerminal = \"focus_terminal\""])
        XCTAssertEqual(pairs.map(\.1), ["case toggleSidebar = \"toggle_sidebar\"", "case toggleBrowser = \"toggle_browser\"",
                                        "case toggleGitView = \"toggle_git_view\"", "case focusTerminal = \"focus_terminal\""])
    }

    func testCombinedDiffsUseTheLastColumnForNewLines() {
        let patch = GitPatch.parse("diff --cc a.swift\nindex 1,2..3\n@@@ -1,2 -1,2 +1,3 @@@\n  a\n+ b\n -c\n")
        XCTAssertEqual(patch.files.first?.hunks.first?.lines.map(\.kind), [.context, .added, .removed])
        XCTAssertEqual(patch.files.first?.hunks.first?.lines.map(\.new), [1, 2, nil])
    }

    func testAPatchOfPickedLinesLeavesTheRestAsTheyAre() throws {
        let file = try XCTUnwrap(GitPatch.parse("""
        diff --git a/f b/f
        --- a/f
        +++ b/f
        @@ -1,4 +1,4 @@
         a
        -b
        +B
         c
        -d
        +D
        @@ -10,3 +10,4 @@
         j
        +x
         k
         l
        """).files.first)
        let header = "diff --git a/f b/f\n--- a/f\n+++ b/f\n"
        // Forward: a removed line not picked stays, an added one isn't added.
        XCTAssertEqual(file.patch(picking: [0: [1, 2]], reversed: false), header + "@@ -1,4 +1,4 @@\n a\n-b\n+B\n c\n d\n")
        // Reversed: an added line not picked stays, a removed one isn't put back.
        XCTAssertEqual(file.patch(picking: [0: [2]], reversed: true), header + "@@ -1,3 +1,4 @@\n a\n+B\n c\n D\n")
        // A later hunk's other side moves with the ones before it.
        XCTAssertEqual(file.patch(picking: [0: [5], 1: [1]], reversed: false),
                       header + "@@ -1,4 +1,5 @@\n a\n b\n c\n d\n+D\n@@ -10,3 +11,4 @@\n j\n+x\n k\n l\n")
        XCTAssertNil(file.patch(picking: [0: [0, 3]], reversed: false))
        XCTAssertEqual(file.changedLines(picking: [0: [0, 1, 2], 1: [1]]), 3)
        // Some lines of a new file.
        let new = try XCTUnwrap(GitPatch.parse("diff --git a/n b/n\nnew file mode 100644\n--- /dev/null\n+++ b/n\n@@ -0,0 +1,2 @@\n+hello\n+world\n").files.first)
        XCTAssertEqual(new.patch(picking: [0: [0]], reversed: false), "diff --git a/n b/n\n--- a/n\n+++ b/n\n@@ -0,0 +1,1 @@\n+hello\n")
        XCTAssertEqual(new.patch(picking: [0: [0]], reversed: true), "diff --git a/n b/n\n--- a/n\n+++ b/n\n@@ -1,1 +1,2 @@\n+hello\n world\n")
    }

    @MainActor
    func testPickedLinesAreStagedWholeOnlyWhenAllOfAFileIs() throws {
        var patch = GitPatch.joined([
            (.unstaged, GitPatch.parse("diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -1,2 +1,2 @@\n-a\n+A\n b\n")),
            (.staged, GitPatch.parse("diff --git a/g b/g\n--- a/g\n+++ b/g\n@@ -1,2 +1,3 @@\n a\n+x\n+y\n")),
        ])
        var renamed = GitChange(index: "R", worktree: " ", path: "g")
        renamed.originalPath = "old-g"
        let changes = [GitChange(index: " ", worktree: "M", path: "f"), renamed]
        let all = GitView.lineWrite(picking: [0: [0: [0, 1]], 1: [0: [1]]], of: patch, in: [.unstaged], reversed: false, changes: changes)
        XCTAssertEqual(all.paths, ["f"])
        XCTAssertEqual(all.patch, "")
        XCTAssertEqual(all.lines, 2)
        let some = GitView.lineWrite(picking: [0: [0: [0, 1]], 1: [0: [1]]], of: patch, in: [.staged], reversed: true, changes: changes)
        XCTAssertEqual(some.paths, [])
        XCTAssertEqual(some.patch, "diff --git a/g b/g\n--- a/g\n+++ b/g\n@@ -1,2 +1,3 @@\n a\n+x\n y\n")
        let renaming = GitView.lineWrite(picking: [1: [0: [1, 2]]], of: patch, in: [.staged], reversed: true, changes: changes)
        XCTAssertEqual(renaming.paths, ["g", "old-g"])
        // A diff cut short isn't all of the file, and a conflict's lines are staged whole.
        patch.omittedLines = 1
        XCTAssertEqual(GitView.lineWrite(picking: [0: [0: [0, 1]]], of: patch, in: [.unstaged], reversed: false, changes: changes).paths, [])
        let conflicted = GitView.lineWrite(picking: [0: [0: [0, 1]]], of: patch, in: [.unstaged], reversed: false,
                                           changes: [GitChange(index: "U", worktree: "U", path: "f")])
        XCTAssertTrue(conflicted.isEmpty)
        XCTAssertTrue(conflicted.hasConflicts)
    }

    @MainActor
    func testDiffRowsForAChangeAndForACommit() {
        let patch = GitPatch.parse(diff)
        let change = GitChange(index: " ", worktree: "M", path: "Sources/Keys.swift")
        let single = GitView.Content(id: "a", header: .change(change), output: diff, patch: GitPatch(files: [patch.files[0]]), theme: nil)
        let kinds = GitView.diffRows(for: single, layout: .unified).map { String(describing: $0.kind).prefix(5) }
        XCTAssertEqual(kinds, ["hunk(", "line(", "line(", "line(", "line(", "line(", "hunk(", "line(", "line(", "line(", "whole", "endOf"])
        XCTAssertEqual(GitView.diffRows(for: single, layout: .split).count, 2 + 4 + 2 + 2)
        XCTAssertEqual(GitView.diffRows(for: single, layout: .unified, wholeFile: true).count, 11)
        let commit = GitCommit(sha: "abc", author: "A", date: Date(), tags: [], subject: "S")
        let multiple = GitView.Content(id: "b", header: .commit(commit, nil), output: diff, patch: patch, theme: nil)
        let rows = GitView.diffRows(for: multiple, layout: .unified)
        XCTAssertEqual(String(describing: rows[0].kind), "card")
        XCTAssertEqual(rows.filter { if case .file = $0.kind { true } else { false } }.count, 3)
        XCTAssertEqual(rows.map(\.id), Array(rows.indices))
        // Not "No newline at end of file".
        XCTAssertEqual(rows.filter(\.isLine).count, 7)
        XCTAssertEqual(rows.filter(\.isChange).count, 5)
    }

    @MainActor
    func testDiffFilesShowOneFileOrAFolderOfTheCommit() {
        let commit = GitCommit(sha: "abc", author: "A", date: Date(), tags: [], subject: "S")
        let content = GitView.Content(id: "b", header: .commit(commit, nil), output: diff, patch: GitPatch.parse(diff), theme: nil)
        let file = GitView.diffRows(for: content, layout: .unified, scope: .file("Sources/Keys.swift"))
        XCTAssertEqual(file.map { String(describing: $0.kind).prefix(5) }.first, "hunk(")
        XCTAssertEqual(String(describing: file.last!.kind), "endOfFile")
        XCTAssertFalse(file.contains { if case .wholeFile = $0.kind { true } else { false } })
        let folder = GitView.diffRows(for: content, layout: .unified, scope: .folder("docs"))
        XCTAssertEqual(folder.map { String(describing: $0.kind) }, ["file(1)"])
    }

    @MainActor
    func testAChangeWithStagedAndUnstagedLinesShowsBothParts() {
        let one = GitPatch.parse("diff --git a/a.swift b/a.swift\n@@ -1 +1 @@\n-a\n+b\n")
        let patch = GitPatch.joined([(.unstaged, one), (.staged, one)])
        XCTAssertEqual(patch.files.map(\.id), [0, 1])
        XCTAssertEqual(patch.files.map(\.group), [.unstaged, .staged])
        let change = GitChange(index: "M", worktree: "M", path: "a.swift")
        let content = GitView.Content(id: "a", header: .change(change), output: "", patch: patch, theme: nil)
        let kinds = GitView.diffRows(for: content, layout: .unified).map { String(describing: $0.kind).prefix(5) }
        XCTAssertEqual(kinds, ["part(", "hunk(", "line(", "line(", "part(", "hunk(", "line(", "line(", "whole", "endOf"])
    }
}

final class GitTreeAndGraphTests: XCTestCase {
    func testTheTreeListsFoldersFirstAndJoinsSingleFolders() {
        let paths = ["README.md", "Sources/Muxify/Git/GitView.swift", "Sources/Muxify/Git/GitTree.swift", "Sources/Muxify/UI/Panel.swift", "docs/a.md"]
        let nodes = GitTree.nodes(paths)
        XCTAssertEqual(nodes.map { "\(String(repeating: " ", count: $0.depth))\($0.name)" }, [
            "Sources/Muxify", " Git", "  GitTree.swift", "  GitView.swift", " UI", "  Panel.swift", "docs", " a.md", "README.md",
        ])
        XCTAssertEqual(nodes[0].path, "Sources/Muxify")
        XCTAssertNil(nodes[0].file)
        XCTAssertEqual(nodes[2].file, 2)
        let folded = GitTree.nodes(paths, collapsed: ["Sources/Muxify/Git"])
        XCTAssertEqual(folded.map(\.name), ["Sources/Muxify", "Git", "UI", "Panel.swift", "docs", "a.md", "README.md"])
    }

    func testTheRootHoldsTheTreeOnlyWhenMoreThanOneRowIsOnTop() {
        let paths = ["src/deep/x.swift", "README.md"]
        let nodes = GitTree.nodes(paths, withRoot: true)
        XCTAssertEqual(nodes.map { "\(String(repeating: " ", count: $0.depth))\($0.name)" }, ["/", " src/deep", "  x.swift", " README.md"])
        XCTAssertEqual(nodes[0].path, GitTree.root)
        XCTAssertNil(nodes[0].file)
        XCTAssertEqual(GitTree.nodes(paths, collapsed: [GitTree.root], withRoot: true).map(\.name), ["/"])
        // As in lazygit, one file or one folder on top has no root.
        XCTAssertEqual(GitTree.nodes(["README.md"], withRoot: true).map(\.name), ["README.md"])
        XCTAssertEqual(GitTree.nodes(["src/deep/x.swift", "src/deep/y.swift"], withRoot: true).map(\.name), ["src/deep", "x.swift", "y.swift"])
        XCTAssertEqual(GitTree.nodes(paths).map(\.name), ["src/deep", "x.swift", "README.md"])
        XCTAssertTrue(GitTree.path("README.md", isIn: GitTree.root))
        XCTAssertTrue(GitTree.path("src/deep/x.swift", isIn: GitTree.root))
    }

    private func commit(_ sha: String, _ parents: [String]) -> GitCommit {
        GitCommit(sha: sha, author: "A", date: Date(), tags: [], parents: parents, subject: sha)
    }

    func testTheGraphForksAndMergesLanes() {
        // M merges B into A; both come from C.
        let rows = GitGraphRow.layout([commit("M", ["A", "B"]), commit("A", ["C"]), commit("B", ["C"]), commit("C", [])])
        typealias Edge = GitGraphRow.Edge
        XCTAssertEqual(rows[0], GitGraphRow(lane: 0, color: 0, edges: [Edge(kind: .out, lane: 0, color: 0), Edge(kind: .out, lane: 1, color: 1)]))
        XCTAssertEqual(rows[1], GitGraphRow(lane: 0, color: 0, edges: [Edge(kind: .into, lane: 0, color: 0), Edge(kind: .through, lane: 1, color: 1),
                                                                         Edge(kind: .out, lane: 0, color: 0)]))
        // B joins A's lane where they meet at C.
        XCTAssertEqual(rows[2], GitGraphRow(lane: 1, color: 1, edges: [Edge(kind: .through, lane: 0, color: 0), Edge(kind: .into, lane: 1, color: 1),
                                                                         Edge(kind: .out, lane: 0, color: 0)]))
        XCTAssertEqual(rows[3], GitGraphRow(lane: 0, color: 0, edges: [Edge(kind: .into, lane: 0, color: 0)]))
        XCTAssertEqual(rows.map(\.width), [2, 2, 2, 1])
    }

    func testABranchTipStartsANewLane() {
        let rows = GitGraphRow.layout([commit("X", ["Y"]), commit("Z", ["Y"]), commit("Y", [])])
        XCTAssertEqual(rows[1].lane, 1)
        XCTAssertEqual(rows[1].color, 1)
        // Z curves into X's lane right away, as `git log --graph` draws `|/`.
        XCTAssertEqual(rows[1].edges, [GitGraphRow.Edge(kind: .through, lane: 0, color: 0), GitGraphRow.Edge(kind: .out, lane: 0, color: 0)])
        XCTAssertEqual(rows[2].edges.map(\.lane), [0])
    }

    func testTheLeftLaneGoesOnWhereTwoLanesMeet() {
        // B was merged into M; A, on the left, and B both come from C.
        let rows = GitGraphRow.layout([commit("M", ["A", "B"]), commit("B", ["C"]), commit("A", ["C"]), commit("C", [])])
        XCTAssertEqual(rows.map(\.lane), [0, 1, 0, 0])
        XCTAssertEqual(rows[3].edges.map(\.kind), [.into, .into])
        XCTAssertEqual(rows[3].edges.map(\.lane), [0, 1])
    }
}

final class GitHighlighterTests: XCTestCase {
    private let colors = GitColors(nil)

    func testSwiftTokens() {
        var state = SyntaxState()
        let line = Array("    let name = \"Muxify\" // greet".utf16)
        let tokens = SyntaxLanguage.swift.tokens(in: line, state: &state).map(\.token)
        XCTAssertEqual(tokens, [.keyword, .string, .comment])
    }

    func testBlockCommentsCarryOverLines() {
        var state = SyntaxState()
        _ = SyntaxLanguage.swift.tokens(in: Array("/* open".utf16), state: &state)
        let tokens = SyntaxLanguage.swift.tokens(in: Array("still */ return".utf16), state: &state)
        XCTAssertEqual(tokens.map(\.token), [.comment, .keyword])
        XCTAssertEqual(state, SyntaxState())
    }

    func testYAMLKeys() {
        var state = SyntaxState()
        let tokens = SyntaxLanguage.yaml.tokens(in: Array("  font-size: 12 # points".utf16), state: &state)
        XCTAssertEqual(tokens.map(\.token), [.key, .number, .comment])
    }

    func testPatchLinesGetTheThemesColors() throws {
        var patch = GitPatch.parse("diff --git a/a.swift b/a.swift\n--- a/a.swift\n+++ b/a.swift\n@@ -1 +1 @@ struct App\n-let old = 1\n+let new = \"two\"\n")
        GitHighlighter(colors: colors, fontSize: 12).highlight(&patch)
        let hunk = try XCTUnwrap(patch.files.first?.hunks.first)
        let added = try XCTUnwrap(hunk.lines[1].styled)
        XCTAssertEqual(added[try XCTUnwrap(added.range(of: "let"))].foregroundColor, Color(nsColor: colors.magenta))
        XCTAssertEqual(added[try XCTUnwrap(added.range(of: "\"two\""))].foregroundColor, Color(nsColor: colors.green))
        let context = try XCTUnwrap(hunk.styledContext)
        XCTAssertEqual(context[try XCTUnwrap(context.range(of: "App"))].foregroundColor, Color(nsColor: colors.yellow))
    }

    func testVeryLongPatchesAreCut() {
        let lines = (0..<(GitPatch.lineLimit + 5)).map { "+line \($0)" }.joined(separator: "\n")
        let patch = GitPatch.parse("diff --git a/a b/a\n@@ -0,0 +1,20005 @@\n" + lines)
        XCTAssertEqual(patch.omittedLines, 5)
        XCTAssertEqual(patch.additions, GitPatch.lineLimit)
    }
}

final class GitWordDiffTests: XCTestCase {
    private func hunk(_ body: String) throws -> GitHunk {
        var hunk = try XCTUnwrap(GitPatch.parse("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,9 +1,9 @@\n" + body).files.first?.hunks.first)
        GitWordDiff.mark(&hunk.lines)
        return hunk
    }

    func testAPartOfAHunkMarksTheBlocksItHoldsWholeAsTheWholeHunkDoes() throws {
        let whole = try hunk(" one\n-let a = 1\n-let b = 2\n+let a = 10\n+let b = 20\n two\n-x = old\n+x = new\n")
        var parsed = try XCTUnwrap(GitPatch.parse("diff --git a/a.txt b/a.txt\n@@ -1,9 +1,9 @@\n one\n-let a = 1\n-let b = 2\n+let a = 10\n+let b = 20\n two\n-x = old\n+x = new\n").files.first?.hunks.first)
        // A part that starts in the added run of the first block marks that block whole, and the next one it reaches.
        GitWordDiff.mark(&parsed.lines, in: 4..<7)
        XCTAssertEqual(parsed.lines.map(\.marks), whole.lines.map(\.marks))
        // A part of context lines only marks nothing.
        var context = try XCTUnwrap(GitPatch.parse("diff --git a/a.txt b/a.txt\n@@ -1,9 +1,9 @@\n one\n-let a = 1\n+let a = 10\n").files.first?.hunks.first)
        GitWordDiff.mark(&context.lines, in: 0..<1)
        XCTAssertEqual(context.lines.map(\.marks), [[], [], []])
    }

    func testTokensAreWordsSpacesAndSingleCharacters() {
        let tokens = GitWordDiff.tokens("foo_bar1  (x)->é")
        XCTAssertEqual(tokens.map(\.text), ["foo_bar1", "  ", "(", "x", ")", "-", ">", "é"])
        XCTAssertEqual(tokens.map(\.kind), [.word, .space, .other, .word, .other, .other, .other, .word])
        XCTAssertEqual(tokens.map(\.columns), [0..<8, 8..<10, 10..<11, 11..<12, 12..<13, 13..<14, 14..<15, 15..<16])
    }

    func testAOneWordChangeMarksOnlyThatWordOnBothLines() throws {
        let hunk = try hunk(" one\n-the quick brown fox\n+the quick red fox\n two\n")
        XCTAssertEqual(hunk.lines.map(\.marks), [[], [10..<15], [10..<13], []])
        // Split shows the same lines side by side.
        let pair = try XCTUnwrap(hunk.pairs.first { $0.old?.kind == .removed })
        XCTAssertEqual(pair.old?.marks, [10..<15])
        XCTAssertEqual(pair.new?.marks, [10..<13])
    }

    func testLinesPairInOrderAndLeftoversGetNoMarks() throws {
        let hunk = try hunk("-let a = 1\n-let b = 2\n-let c = 3\n+let a = 10\n+let b = 20\n context\n+let d = 4\n")
        XCTAssertEqual(hunk.lines.map(\.marks), [[8..<9], [8..<9], [], [8..<10], [8..<10], [], []])
    }

    func testAnAddedRunBeforeARemovedOneIsNotABlock() throws {
        let hunk = try hunk("+let a = 1\n-let a = 2\n")
        XCTAssertEqual(hunk.lines.map(\.marks), [[], []])
    }

    func testPairsSharingLessThanHalfTheirCodeGetNoMarks() throws {
        // Half their code in common tokens, whitespace aside, is enough.
        XCTAssertNotNil(GitWordDiff.marks(old: "aa bb", new: "aa cc"))
        XCTAssertNil(GitWordDiff.marks(old: "aa bbb", new: "aa ccc"))
        // A changed value keeps its marks; a line that only keeps its keyword is a rewrite.
        XCTAssertEqual(GitWordDiff.marks(old: "    timeout: 30,", new: "    timeout: 45,")?.new, [13..<15])
        XCTAssertNil(GitWordDiff.marks(old: "let a = 1", new: "let total = count"))
        // Shared indentation doesn't make two lines alike.
        XCTAssertNil(GitWordDiff.marks(old: "        return nil", new: "        throw error"))
        let hunk = try hunk("-let a = 1\n+let total = count\n")
        XCTAssertEqual(hunk.lines.map(\.marks), [[], []])
    }

    func testMarksAreJoinedAcrossASpaceBetweenChangedWords() {
        XCTAssertEqual(GitWordDiff.marks(old: "the old brown fox jumps", new: "the old red cat jumps")?.old, [8..<17])
        XCTAssertEqual(GitWordDiff.marks(old: "f(a, b)", new: "f(a, c)")?.new, [5..<6])
    }

    func testMarksAreInShownColumnsWithTabsExpanded() throws {
        let hunk = try hunk("-\tname\t= old\n+\tname\t= new\n")
        // `    name    = old`: the tab after `name` reaches column 12.
        XCTAssertEqual(hunk.lines.map(\.marks), [[14..<17], [14..<17]])
        XCTAssertEqual(hunk.lines[1].text(in: 14..<17), "new")
        // A tab after a longer word reaches further.
        let mixed = try XCTUnwrap(GitWordDiff.marks(old: "id\tfirst_name = value + old", new: "ident\tfirst_name = value + new"))
        XCTAssertEqual(mixed.old, [0..<2, 25..<28])
        XCTAssertEqual(mixed.new, [0..<5, 29..<32])
    }

    func testVeryLongLinesAndVeryLargeBlocksGetNoMarks() throws {
        let long = String(repeating: "a ", count: GitWordDiff.lineLimit / 2 - 1)
        XCTAssertNotNil(GitWordDiff.marks(old: long + "bb", new: long + "cc"))
        XCTAssertNil(GitWordDiff.marks(old: long + "bbb", new: long + "ccc"))
        func block(_ size: Int) throws -> GitHunk {
            try hunk((0..<size).map { "-line \($0) old\n" }.joined() + (0..<size).map { "+line \($0) new\n" }.joined())
        }
        XCTAssertTrue(try block(GitWordDiff.blockLimit).lines.allSatisfy { !$0.marks.isEmpty })
        XCTAssertTrue(try block(GitWordDiff.blockLimit + 1).lines.allSatisfy(\.marks.isEmpty))
    }

    func testMarksColorTheChangedWordsUnderTheSyntaxColors() throws {
        let colors = GitColors(nil)
        var patch = GitPatch.parse("diff --git a/a.swift b/a.swift\n--- a/a.swift\n+++ b/a.swift\n@@ -1 +1 @@\n-\tlet name = \"old\"\n+\tlet name = \"new\"\n")
        GitHighlighter(colors: colors, fontSize: 12).highlight(&patch)
        let lines = try XCTUnwrap(patch.files.first?.hunks.first?.lines)
        let removed = try XCTUnwrap(lines[0].styled)
        let added = try XCTUnwrap(lines[1].styled)
        XCTAssertEqual(added[try XCTUnwrap(added.range(of: "new"))].backgroundColor, Color(nsColor: colors.addedWord))
        XCTAssertEqual(added[try XCTUnwrap(added.range(of: "new"))].foregroundColor, Color(nsColor: colors.green))
        XCTAssertEqual(removed[try XCTUnwrap(removed.range(of: "old"))].backgroundColor, Color(nsColor: colors.removedWord))
        XCTAssertNil(added[try XCTUnwrap(added.range(of: "let name"))].backgroundColor)
        XCTAssertNil(added[try XCTUnwrap(added.range(of: "\""))].backgroundColor)
        // A wrap is a slice of `styled` by column, so the mark stays on its characters.
        let characters = added.characters
        let wrap = AttributedString(added[characters.index(characters.startIndex, offsetBy: 16)..<characters.endIndex])
        XCTAssertEqual(String(wrap.characters), "new\"")
        XCTAssertEqual(wrap.runs.map { String(wrap[$0.range].characters) }.first, "new")
        XCTAssertEqual(wrap[try XCTUnwrap(wrap.range(of: "new"))].backgroundColor, Color(nsColor: colors.addedWord))
    }
}

/// Runs the Git View's scripts against real repositories, with a private
/// HOME so the user's git config can't change the output.
final class GitScriptTests: XCTestCase {
    private var directory: TestDirectory!
    private var environment: [String: String] = [:]

    override func setUpWithError() throws {
        directory = try TestDirectory()
        environment = [
            "HOME": directory.url.path, "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "Yauhen Karatkou", "GIT_AUTHOR_EMAIL": "y@example.com",
            "GIT_COMMITTER_NAME": "Yauhen Karatkou", "GIT_COMMITTER_EMAIL": "y@example.com",
        ]
        try run("""
        cd "$1"
        git init -q -b master repo && cd repo
        printf 'let a = 1\\n' > a.swift
        git add a.swift && git commit -q -m First -m 'The body.'
        git tag v1
        git checkout -q -b feature
        printf 'let b = 2\\n' > b.swift
        git add b.swift && git commit -q -m 'Add b'
        git checkout -q master
        printf 'stashed\\n' >> a.swift && git stash push -q -m wip
        printf 'let a = 2\\n' > a.swift && git add a.swift && printf '// more\\n' >> a.swift
        printf 'hello\\nworld\\n' > c.txt
        git worktree add -q -b other ../linked
        """, directory.url.path)
    }

    @discardableResult
    private func run(_ script: String, _ arguments: String...) throws -> String {
        try run(script, arguments)
    }

    @discardableResult
    private func run(_ script: String, _ arguments: [String]) throws -> String {
        try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", script, "muxify"] + arguments),
                                environment: environment)
    }

    private var repository: String { directory.url.appendingPathComponent("repo").path }

    func testThePullRequestLinkScriptPrintsTheUpstreamRemotesUrlAndTheUpstreamBranch() throws {
        try run("""
        cd "$1"
        git remote add fork git@github.com:me/repo.git
        git config branch.feature.remote fork
        git config branch.feature.merge refs/heads/topic/feature
        git config url.https://github.com/.insteadOf git@github.com:
        """, repository)
        XCTAssertEqual(try run(GitReads.pullRequestLinkScript, repository, "feature"),
                       "https://github.com/me/repo.git\ntopic/feature\n")
    }

    func testTheCommitLinkScriptReadsOriginOrTheOnlyRemote() throws {
        // No remote.
        XCTAssertThrowsError(try run(GitReads.commitLinkScript, repository)) { error in
            XCTAssertTrue(String(describing: error).contains("There is no 'origin' remote"), "\(error)")
        }
        try run("cd \"$1\" && git remote add fork git@github.com:me/repo.git", repository)
        XCTAssertEqual(try run(GitReads.commitLinkScript, repository), "git@github.com:me/repo.git\n", "the only remote")
        try run("cd \"$1\" && git remote add upstream git@github.com:team/repo.git", repository)
        XCTAssertThrowsError(try run(GitReads.commitLinkScript, repository), "several remotes and none called origin") { error in
            XCTAssertTrue(String(describing: error).contains("There is no 'origin' remote"), "\(error)")
        }
        try run("cd \"$1\" && git remote add origin git@github.com:owner/repo.git && git config url.https://github.com/.insteadOf git@github.com:", repository)
        XCTAssertEqual(try run(GitReads.commitLinkScript, repository), "https://github.com/owner/repo.git\n", "origin, with insteadOf applied")
    }

    func testThePullRequestLinkScriptRefusesABranchWithNoUpstreamOrOnTheRemoteDot() throws {
        for setup in ["true", "git config branch.feature.remote . && git config branch.feature.merge refs/heads/master"] {
            try run("cd \"$1\" && \(setup)", repository)
            XCTAssertThrowsError(try run(GitReads.pullRequestLinkScript, repository, "feature")) { error in
                XCTAssertTrue(String(describing: error).contains("Cannot open a pull request for a branch with no upstream"), "\(error)")
            }
        }
    }

    func testTheSnapshotListsEverySection() throws {
        let snapshot = try GitReads.parseSnapshot(run(GitReads.snapshotScript, repository)).get()
        XCTAssertEqual(snapshot.repositoryName, "repo")
        XCTAssertNil(snapshot.worktreeName)
        XCTAssertEqual(snapshot.head, "master")
        XCTAssertEqual(snapshot.mainBranch, "master")
        XCTAssertEqual(snapshot.changes.map { "\($0.status) \($0.path) +\($0.additions ?? -1) -\($0.deletions ?? -1)" },
                       ["MM a.swift +2 -1", "?? c.txt +2 -0"])
        XCTAssertNil(snapshot.comparison)
        XCTAssertEqual(snapshot.branches.first?.name, "master")
        XCTAssertEqual(snapshot.branches.first?.isHead, true)
        XCTAssertEqual(Set(snapshot.branches.map(\.name)), ["master", "feature", "other"])
        let feature = try XCTUnwrap(snapshot.branches.first { $0.name == "feature" })
        XCTAssertEqual(feature.ahead, 1)
        XCTAssertEqual(feature.behind, 0)
        XCTAssertNotNil(snapshot.branches.first { $0.name == "other" }?.worktreePath)
        XCTAssertEqual(snapshot.commits.map(\.subject), ["First"])
        XCTAssertEqual(snapshot.commits.first?.tags, ["v1"])
        XCTAssertEqual(snapshot.commits.first?.refs, ["master", "other"])
        XCTAssertEqual(snapshot.graph, [GitGraphRow(lane: 0, color: 0)])
        XCTAssertEqual(snapshot.stashes.map(\.message), ["On master: wip"])
        XCTAssertEqual(snapshot.stashes.first?.ref, "stash@{0}")
    }

    func testASnapshotOfADetachedHeadReadsAsDetachedAtItsShortCommit() throws {
        try run("cd \"$1\" && git checkout -q --detach", repository)
        let snapshot = try GitReads.parseSnapshot(run(GitReads.snapshotScript, repository)).get()
        XCTAssertTrue(snapshot.isDetached)
        XCTAssertEqual(snapshot.head, try git("rev-parse --short HEAD").trimmingCharacters(in: .whitespacesAndNewlines))
        // A detached HEAD has no upstream, and the toolbar does not say "no upstream" for it. History starts at HEAD.
        XCTAssertNil(snapshot.upstream)
        let history = try XCTUnwrap(GitReader().run(.history(folder: repository)).log)
        XCTAssertEqual(history.commits.first?.sha, try git("rev-parse HEAD").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func testALinkedWorktreeIsNamedAfterItsFolderAndComparedWithMain() throws {
        let linked = directory.url.appendingPathComponent("linked").path
        let snapshot = try GitReads.parseSnapshot(run(GitReads.snapshotScript, linked)).get()
        XCTAssertEqual(snapshot.repositoryName, "repo")
        XCTAssertEqual(snapshot.worktreeName, "linked")
        XCTAssertEqual(snapshot.head, "other")
        XCTAssertEqual(snapshot.comparison, GitComparison(base: "master", ahead: 0, behind: 0))
    }

    /// A bare repository's HEAD names a branch, yet it has no files: git checks that branch out in a Worktree all the
    /// same, and so must the Git View. git names a bare repository in a `.git` folder by the folder above it.
    func testABranchOnlyABareRepositorysHeadNamesIsCheckedOutNowhere() throws {
        for (bare, worktree) in [("bare.git", "bare-main"), ("dotgit/.git", "dotgit-main")] {
            let path = directory.url.appendingPathComponent(worktree).path
            try run("""
            cd "$1"
            mkdir -p "$(dirname "$2")" && git clone -q --bare repo "$2"
            git -C "$2" worktree add -q "$3" master
            git -C "$3" checkout -q -b abc
            """, directory.url.path, bare, path)
            let snapshot = try GitReads.parseSnapshot(run(GitReads.snapshotScript, path)).get()
            XCTAssertEqual(snapshot.head, "abc", bare)
            XCTAssertNil(snapshot.branches.first { $0.name == "master" }?.worktreePath, bare)
            XCTAssertNotNil(snapshot.branches.first { $0.name == "abc" }?.worktreePath, bare)
        }
    }

    func testAFolderOutsideARepositoryIsNotAnError() throws {
        let result = GitReads.parseSnapshot(try run(GitReads.snapshotScript, directory.url.path))
        XCTAssertEqual(result, .failure(GitViewError(message: "Not a git repository: \(directory.url.path)")))
    }

    func testTheHeadReadTellsARepositoryFromAFolderInNone() throws {
        XCTAssertEqual(GitHeadRead(.success(try run(GitHeadRead.script, repository))), .repository(head: "master"))
        XCTAssertEqual(GitHeadRead(.success(try run(GitHeadRead.script, directory.url.path))), .notRepository)
        let gone = directory.url.appendingPathComponent("gone").path
        XCTAssertEqual(GitHeadRead(.success(try run(GitHeadRead.script, gone))), .unknown,
                       "a folder that is gone is not known to be outside a repository")
        let commit = try run("cd \"$1\" && git checkout -q --detach && git rev-parse --short HEAD", repository)
        XCTAssertEqual(GitHeadRead(.success(try run(GitHeadRead.script, repository))),
                       .repository(head: commit.trimmingCharacters(in: .whitespacesAndNewlines)), "a detached HEAD reads as its short commit")
    }

    private func change(_ path: String, _ groups: String) throws -> GitPatch {
        let parts = GitReads.parseParts(try run(GitReads.changeScript, repository, path, "", "3", groups))
        return GitPatch.joined(parts.map { ($0.group, GitPatch.parse($0.patch)) })
    }

    func testAChangesUnstagedAndStagedDiffs() throws {
        let patch = try change("a.swift", "unstaged staged")
        XCTAssertEqual(patch.files.map(\.group), [.unstaged, .staged])
        XCTAssertEqual(patch.files[0].hunks.first?.lines.filter { $0.kind == .added }.map(\.text), ["// more"])
        XCTAssertEqual(patch.files[1].hunks.first?.lines.map(\.text), ["let a = 1", "let a = 2"])
        let untracked = try change("c.txt", "untracked")
        XCTAssertEqual(untracked.files.first?.change, .added)
        XCTAssertEqual(untracked.files.first?.additions, 2)
    }

    func testAFoldersChangesIncludeEachUntrackedFile() throws {
        try run("cd \"$1\" && mkdir -p sub/deep && printf 'd\\n' > sub/d.txt && printf 'e\\n' > sub/deep/e.txt", repository)
        let patch = try change("sub", "unstaged untracked")
        XCTAssertEqual(patch.files.map(\.path), ["sub/d.txt", "sub/deep/e.txt"])
        XCTAssertEqual(patch.files.map(\.group), [.untracked, .untracked])
        XCTAssertEqual(try change("nothing", "untracked").files, [])
    }

    func testABranchHasItsOwnHistory() throws {
        let log = GitReads.parseLog(try run(GitReads.logScript, repository, "feature"))
        XCTAssertEqual(log.commits.map(\.subject), ["Add b", "First"])
        XCTAssertEqual(log.commits.first?.refs, ["feature"])
        // No upstream: what isn't in master yet is unpushed.
        XCTAssertEqual(log.commits.map(\.status), [.unpushed, .merged])
        XCTAssertEqual(log.graph.count, 2)
        let snapshot = try GitReads.parseSnapshot(run(GitReads.snapshotScript, repository)).get()
        XCTAssertEqual(snapshot.branches.first { $0.name == "feature" }?.sha, log.commits.first?.sha)
    }

    func testACommitHasItsMessageAndParents() throws {
        let root = GitReads.parseCommitDetail(try run(GitReads.commitScript, repository, "v1"))
        XCTAssertEqual(root.detail?.title, "First")
        XCTAssertEqual(root.detail?.body, "The body.")
        XCTAssertEqual(root.detail?.parents, [])
        XCTAssertEqual(GitPatch.parse(root.patch).files.first?.hunks.first?.lines.map(\.text), ["let a = 1"])
        let child = GitReads.parseCommitDetail(try run(GitReads.commitScript, repository, "feature"))
        XCTAssertEqual(child.detail?.parents.count, 1)
        XCTAssertEqual(child.detail?.author, "Yauhen Karatkou")
    }

    @MainActor
    func testAComparisonIsTheDiffFromTheBaseWithRenamesFound() throws {
        try run("""
        cd "$1" && git worktree add -q -b moved ../moved feature && cd ../moved
        git mv a.swift renamed.swift && printf 'let c = 3\\n' > c.swift && git add c.swift
        # A minute after feature, so moved sorts above it, as it does when the clock ticks between commits.
        GIT_COMMITTER_DATE="$(($(git log -1 --format=%ct feature) + 60)) +0000" git commit -q -m Move
        """, repository)
        let gitView = GitView(windowID: "@1")
        gitView.apply(try GitReads.parseSnapshot(run(GitReads.snapshotScript, repository)).get())
        gitView.perform(.tab(.branches))
        select("feature", in: gitView)
        gitView.perform(.mark)
        select("moved", in: gitView)
        let read = try XCTUnwrap(gitView.request()?.read)
        guard case .range = read else { return XCTFail("a comparison reads \(read)") }
        let patch = GitPatch.parse(try XCTUnwrap(GitReader().run(read).text))
        XCTAssertEqual(patch.files.map(\.path), ["c.swift", "renamed.swift"])
        XCTAssertEqual(patch.files.map(\.change), [.added, .renamed])
        XCTAssertEqual(patch.additions, 1)
    }

    /// Branches sort newest commit first, so a row can be above or below the
    /// selection. This walks the whole list once and fails when no row has the name.
    @MainActor
    private func select(_ name: String, in gitView: GitView) {
        gitView.perform(.top)
        var seen: Set<String> = []
        while let selected = gitView.selectedItem?.name, selected != name, seen.insert(selected).inserted {
            gitView.perform(.down)
        }
        XCTAssertEqual(gitView.selectedItem?.name, name, "no row named \(name) in \(seen.sorted())")
    }

    private func status() throws -> [String] {
        try run("cd \"$1\" && git status --porcelain --untracked-files=all", repository).split(separator: "\n").map(String.init)
    }

    private func git(_ arguments: String) throws -> String {
        try run("cd \"$1\" && git \(arguments)", repository)
    }

    /// What a failed script said.
    private func stderr(of error: Error) -> String {
        if case TmuxError.failed(_, let stderr) = error { return stderr }
        return String(describing: error)
    }

    /// A clean master, and `diverged`, a branch whose a.swift differs from it.
    private func prepareCheckout() throws {
        try run("""
        cd "$1" && git reset -q --hard && git stash clear && rm -f c.txt
        git checkout -q -b diverged && printf 'let a = 9\\n' > a.swift && git commit -q -am diverge && git checkout -q master
        """, repository)
    }

    /// Runs a write's script as `GitWriter` runs it, with the private HOME.
    @discardableResult
    private func write(_ write: GitWrite) throws -> String {
        try run(write.script.text, write.script.arguments)
    }

    /// A clean master, a bare remote `origin` that has it, and a second clone `other` that pushes to it.
    private func prepareRemote() throws {
        try prepareCheckout()
        try run("""
        cd "$1" && git init -q --bare origin.git && cd repo && git remote add origin ../origin.git && git push -q origin master
        cd "$1" && git clone -q -b master origin.git other
        """, directory.url.path)
    }

    /// A commit that `other` pushes to the remote's master, changing `file`.
    private func pushFromOther(_ file: String, _ text: String) throws {
        try run("""
        cd "$1/other" && printf '%s\\n' "$3" > "$2" && git add "$2" && git commit -q -m "other $2"
        git pull -q --rebase origin master && git push -q origin master
        """, directory.url.path, file, text)
    }

    func testAPushWithNoUpstreamPushesTheBranchAndSetsItAsTheUpstream() throws {
        try prepareRemote()
        try run("cd \"$1\" && git checkout -q -b topic && git commit -q --allow-empty -m topic", repository)
        XCTAssertThrowsError(try git("rev-parse --abbrev-ref topic@{upstream}"))
        try run(GitNetwork.pushScript, repository, "upstream", "origin", "topic")
        XCTAssertEqual(try git("rev-parse --abbrev-ref topic@{upstream}"), "origin/topic\n")
        XCTAssertEqual(try run("git -C \"$1/origin.git\" rev-parse topic", directory.url.path),
                       try git("rev-parse topic"))
        // To another name: the remote branch has it, and the upstream follows.
        try run(GitNetwork.pushScript, repository, "upstream", "origin", "renamed")
        XCTAssertEqual(try git("rev-parse --abbrev-ref topic@{upstream}"), "origin/renamed\n")
    }

    func testAPlainPushSendsNewCommitsAndAForcePushNeedsTheLeaseToHold() throws {
        try prepareRemote()
        try run("cd \"$1\" && git branch -q --set-upstream-to=origin/master && git commit -q --allow-empty -m mine", repository)
        try run(GitNetwork.pushScript, repository, "plain", "", "")
        XCTAssertEqual(try run("git -C \"$1/origin.git\" rev-parse master", directory.url.path), try git("rev-parse HEAD"))
        // The remote moved on: a plain push is rejected, with git's message.
        try pushFromOther("o.txt", "o")
        try run("cd \"$1\" && git commit -q --allow-empty -m more", repository)
        XCTAssertThrowsError(try run(GitNetwork.pushScript, repository, "plain", "", "")) { error in
            XCTAssertTrue(stderr(of: error).contains("rejected"), stderr(of: error))
        }
        // The lease is on what the last fetch saw: a remote that moved since is not overwritten.
        XCTAssertThrowsError(try run(GitNetwork.pushScript, repository, "force", "", "")) { error in
            XCTAssertTrue(stderr(of: error).contains("stale info") || stderr(of: error).contains("rejected"), stderr(of: error))
        }
        XCTAssertNotEqual(try run("git -C \"$1/origin.git\" rev-parse master", directory.url.path), try git("rev-parse HEAD"))
        // After a fetch the lease holds, and the force push wins.
        try run("cd \"$1\" && git fetch -q", repository)
        try run(GitNetwork.pushScript, repository, "force", "", "")
        XCTAssertEqual(try run("git -C \"$1/origin.git\" rev-parse master", directory.url.path), try git("rev-parse HEAD"))
    }

    func testAPullFollowsTheUsersGitConfigAndSetsAnUpstreamItWasGiven() throws {
        try prepareRemote()
        try pushFromOther("o.txt", "o")
        // No upstream: the one given is pulled from, and becomes the upstream.
        XCTAssertThrowsError(try run(GitNetwork.pullScript, repository, "plain", "", ""))
        try run(GitNetwork.pullScript, repository, "upstream", "origin", "master")
        XCTAssertEqual(try git("show -s --format=%s HEAD"), "other o.txt\n")
        XCTAssertEqual(try git("rev-parse --abbrev-ref master@{upstream}"), "origin/master\n")
        // With `pull.rebase`, the local commit goes on top of the remote's, as it does for git.
        try run("cd \"$1\" && git commit -q --allow-empty -m mine && git config pull.rebase true", repository)
        try pushFromOther("p.txt", "p")
        try run(GitNetwork.pullScript, repository, "plain", "", "")
        XCTAssertEqual(try git("log --format=%s -3"), "mine\nother p.txt\nother o.txt\n")
    }

    func testAPullThatConflictsLeavesTheMergeInProgressAndSaysSo() throws {
        try prepareRemote()
        try run("cd \"$1\" && git branch -q --set-upstream-to=origin/master && git config pull.rebase false", repository)
        try pushFromOther("a.swift", "let a = 7")
        try run("cd \"$1\" && printf 'let a = 8\\n' > a.swift && git commit -q -am mine", repository)
        XCTAssertThrowsError(try run(GitNetwork.pullScript, repository, "plain", "", "")) { error in
            XCTAssertTrue(stderr(of: error).contains("merge is in progress"), stderr(of: error))
        }
        XCTAssertTrue(try status().contains("UU a.swift"))
        // A rebase says so too.
        try run("cd \"$1\" && git merge --abort && git config pull.rebase true", repository)
        XCTAssertThrowsError(try run(GitNetwork.pullScript, repository, "plain", "", "")) { error in
            XCTAssertTrue(stderr(of: error).contains("rebase is in progress"), stderr(of: error))
        }
        XCTAssertTrue(try status().contains("UU a.swift"))
    }

    /// The changed lines of a file's diff with these texts, by hunk.
    private func pick(_ file: GitPatchFile, _ texts: Set<String>) -> [Int: Set<Int>] {
        var picked: [Int: Set<Int>] = [:]
        for (index, hunk) in file.hunks.enumerated() {
            for (line, diffLine) in hunk.lines.enumerated() where diffLine.kind != .context && texts.contains(diffLine.text) {
                picked[index, default: []].insert(line)
            }
        }
        return picked
    }

    /// Reversed to unstage or discard them.
    @MainActor
    private func lines(_ texts: Set<String>, of path: String, in group: GitChange.Group,
                       reversed: Bool = false) throws -> GitView.LineWrite {
        let patch = try change(path, group.rawValue)
        let file = try XCTUnwrap(patch.files.first)
        return GitView.lineWrite(picking: [file.id: pick(file, texts)], of: patch, in: [group], reversed: reversed, changes: [])
    }

    @MainActor
    func testLinesAreStagedAndUnstagedOneByOne() throws {
        try run("""
        cd "$1" && printf '1\\n2\\n3\\n4\\n5\\n6\\n7\\n8\\n9\\n10\\n11\\n12\\n' > n.txt && git add n.txt && git commit -qm n
        sed -e 's/^2$/two/' -e 's/^11$/eleven/' n.txt > n.new && mv n.new n.txt
        """, repository)
        let two = try lines(["2", "two"], of: "n.txt", in: .unstaged)
        XCTAssertEqual(two.lines, 2)
        XCTAssertEqual(two.paths, [])
        try write(.applyPatch(root: repository, mode: .stage, patch: two.patch, newFiles: []))
        XCTAssertEqual(try run("cd \"$1\" && git diff --cached --no-color -U0 n.txt | grep '^[-+][^-+]'", repository), "-2\n+two\n")
        // The rest of it is all of what's unstaged: the file is staged whole.
        let rest = try lines(["11", "eleven"], of: "n.txt", in: .unstaged)
        XCTAssertEqual(rest.paths, ["n.txt"])
        try write(.stage(root: repository, paths: ["n.txt"]))
        // Unstaging takes them back out of what's staged.
        let eleven = try lines(["eleven"], of: "n.txt", in: .staged, reversed: true)
        try write(.applyPatch(root: repository, mode: .unstage, patch: eleven.patch, newFiles: []))
        XCTAssertEqual(try run("cd \"$1\" && git diff --cached --no-color -U0 n.txt | grep '^[-+][^-+]'", repository), "-2\n+two\n-11\n")
        XCTAssertEqual(try run("cd \"$1\" && git diff --no-color -U0 n.txt | grep '^[-+][^-+]'", repository), "+eleven\n")
    }

    @MainActor
    func testLinesAreDiscardedAndANewFilesLinesStaged() throws {
        try run("""
        cd "$1" && printf '1\\n2\\n3\\n4\\n5\\n6\\n7\\n8\\n9\\n10\\n11\\n12\\n' > n.txt && git add n.txt && git commit -qm n
        sed -e 's/^2$/two/' -e 's/^11$/eleven/' n.txt > n.new && mv n.new n.txt
        """, repository)
        let eleven = try lines(["11", "eleven"], of: "n.txt", in: .unstaged, reversed: true)
        try write(.applyPatch(root: repository, mode: .discard, patch: eleven.patch, newFiles: []))
        XCTAssertEqual(try run("sed -n '2p;11p' \"$1/n.txt\"", repository), "two\n11\n")
        // A new file's lines: git is told it's coming, then they're staged.
        let hello = try lines(["hello"], of: "c.txt", in: .untracked)
        XCTAssertEqual(hello.newFiles, ["c.txt"])
        try write(.applyPatch(root: repository, mode: .stage, patch: hello.patch, newFiles: hello.newFiles))
        XCTAssertEqual(try run("cd \"$1\" && git show :c.txt", repository), "hello\n")
        XCTAssertTrue(try status().contains("AM c.txt"))
        // A patch that doesn't apply leaves the new file untracked.
        try run("cd \"$1\" && git rm -q -f --cached c.txt", repository)
        XCTAssertThrowsError(try write(.applyPatch(root: repository, mode: .stage, patch: "not a patch", newFiles: hello.newFiles)))
        XCTAssertTrue(try status().contains("?? c.txt"))
    }

    func testAStashIsShownWithGit() throws {
        let stash = try run(GitReads.gitScript, repository, "stash", "show", "--patch", "--no-color", "stash@{0}")
        XCTAssertEqual(GitPatch.parse(stash).files.first?.hunks.first?.lines.last?.text, "stashed")
    }

    /// A Local read that a new selection stops ends its git at once: a change's diff, whose script runs git without
    /// `exec`, here through a textconv that would run for 30 s.
    func testCancellingALocalReadEndsItsGit() async throws {
        let pid = directory.url.appendingPathComponent("textconv.pid").path
        let textconv = directory.url.appendingPathComponent("slow")
        try "#!/bin/sh\necho $$ > '\(pid)'\nexec sleep 30\n".write(to: textconv, atomically: true, encoding: .utf8)
        XCTAssertEqual(chmod(textconv.path, 0o755), 0)
        try run("""
        cd "$1" && printf 'slow.txt diff=slow\\n' > .gitattributes && git config diff.slow.textconv "$2"
        printf 'one\\n' > slow.txt && git add .gitattributes slow.txt && git commit -q -m slow && printf 'two\\n' >> slow.txt
        """, repository, textconv.path)

        let read = Task { try await EnvironmentLinks.readGit(.change(root: repository, path: "slow.txt", from: nil, context: 3,
                                                                      groups: [.unstaged])) }
        var sleeper: Int32?
        await eventually("git did not run the textconv") {
            sleeper = (try? String(contentsOfFile: pid, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return sleeper != nil
        }
        read.cancel()
        do {
            let answer = try await read.value
            XCTFail("the cancelled read answered \(answer)")
        } catch {}
        await eventually("the cancelled read's git ran on") { kill(sleeper ?? 0, 0) != 0 }
    }
}

@MainActor
final class GitViewKeysTests: XCTestCase {
    private func command(_ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = []) throws -> GitView.Command? {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                                   windowNumber: 0, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        return KeyTrigger(event).flatMap { GitView.commands[$0] }
    }

    func testLazygitKeys() throws {
        XCTAssertEqual(try command("j", keyCode: 0x26), .down)
        XCTAssertEqual(try command("J", keyCode: 0x26, flags: .shift), .scroll(lines: 3))
        XCTAssertEqual(try command("<", keyCode: 0x2B, flags: .shift), .top)
        XCTAssertEqual(try command("1", keyCode: 0x12), .tab(.changes))
        XCTAssertEqual(try command("2", keyCode: 0x13), .tab(.history))
        XCTAssertEqual(try command("3", keyCode: 0x14), .tab(.branches))
        XCTAssertNil(try command("5", keyCode: 0x17))
        XCTAssertEqual(try command("\u{4}", keyCode: 0x02, flags: .control), .halfPage(1))
        XCTAssertEqual(try command("\t", keyCode: 0x30), .nextTab)
        XCTAssertEqual(try command("\u{19}", keyCode: 0x30, flags: .shift), .previousTab)
        XCTAssertEqual(try command("v", keyCode: 0x09), .range)
        XCTAssertEqual(try command("c", keyCode: 0x08, flags: .command), .copy)
        XCTAssertEqual(try command("-", keyCode: 0x1B), .collapseAll)
        XCTAssertEqual(try command("\u{1B}", keyCode: 0x35), .back)
        XCTAssertEqual(try command("\u{F701}", keyCode: 0x7D, flags: .option), .nextHunk)
        XCTAssertEqual(try command("]", keyCode: 0x1E), .nextFile)
        XCTAssertEqual(try command("/", keyCode: 0x2C), .filter)
        XCTAssertEqual(try command(" ", keyCode: 0x31), .toggle)
        XCTAssertEqual(try command("c", keyCode: 0x08), .commit)
        XCTAssertEqual(try command("d", keyCode: 0x02), .discard)
        XCTAssertEqual(try command("D", keyCode: 0x02, flags: .shift), .resetOptions)
        // ⌘G goes on to toggle_git_view, ⌘B to the Browser.
        XCTAssertNil(try command("g", keyCode: 0x05, flags: .command))
        XCTAssertNil(try command("b", keyCode: 0x0B, flags: .command))
    }

    private func commit(_ sha: String, _ parents: [String] = []) -> GitCommit {
        GitCommit(sha: sha, author: "A", date: Date(), tags: [], parents: parents, subject: "Subject \(sha)")
    }

    private func branch(_ name: String, at sha: String, isHead: Bool = false, worktreePath: String? = nil) -> GitBranch {
        GitBranch(name: name, sha: sha, isHead: isHead, upstream: nil, track: "", date: nil, worktreePath: worktreePath)
    }

    private var snapshot: GitSnapshot {
        var snapshot = GitSnapshot(root: "/repo", repositoryName: "repo", head: "master")
        snapshot.commits = [commit("c2", ["c1"]), commit("c1")]
        snapshot.graph = GitGraphRow.layout(snapshot.commits)
        snapshot.branches = [branch("master", at: "c2", isHead: true), branch("feature", at: "f1")]
        snapshot.stashes = [GitStash(ref: "stash@{0}", sha: "s1", date: Date(), message: "On master: wip")]
        return snapshot
    }

    /// An Agent at the snapshot's root, which the Agent guard names as "Codex in work".
    private func workingAgent(_ status: AgentStatus = .working) -> Agent {
        Agent(paneID: "%1", kind: .codex, status: status, unread: false, windowID: "@1", sessionID: "$1", sessionName: "work",
              windowIndex: 0, windowTitle: "w", label: "", path: snapshot.root)
    }

    func testABranchGoesIntoItsCommitsAndACommitIntoItsFiles() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        // Nothing changed: Changes all the same, clean.
        XCTAssertEqual(gitView.tab, .changes)
        XCTAssertEqual(gitView.rows.map(\.text), ["Working tree clean"])
        gitView.perform(.tab(.history))
        XCTAssertEqual(gitView.tab, .history)
        XCTAssertEqual(gitView.level.selection, "commit:c2")
        gitView.perform(.tab(.branches))
        XCTAssertEqual(gitView.level.selection, "branch:master")
        XCTAssertEqual(gitView.request()?.id, "branch:master:c2")
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .branch)
        XCTAssertEqual(gitView.level.owner?.id, "branch:master")
        XCTAssertEqual(gitView.level.selection, "commit:c2")
        gitView.perform(.down)
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .files)
        XCTAssertEqual(gitView.level.owner?.id, "commit:c1")
        XCTAssertEqual(gitView.parentLevel?.selection, "commit:c1")
        // The commits stay above their files.
        XCTAssertEqual(gitView.listLevel.list, .branch)
        XCTAssertEqual(gitView.filesLevel?.owner?.id, "commit:c1")
        // A click on the other commit comes back out to it.
        gitView.select(.commit(commit("c2", ["c1"])), in: gitView.listLevel)
        XCTAssertEqual(gitView.list, .branch)
        XCTAssertEqual(gitView.level.selection, "commit:c2")
        XCTAssertEqual(gitView.filesLevel?.owner?.id, "commit:c2")
        XCTAssertNil(gitView.filesLevel?.selection)
        gitView.perform(.down)
        gitView.perform(.enter)
        // Each tab is kept as it was left.
        gitView.perform(.tab(.history))
        XCTAssertEqual(gitView.list, .history)
        gitView.perform(.nextTab)
        XCTAssertEqual(gitView.list, .files)
        gitView.perform(.back)
        XCTAssertEqual(gitView.list, .branch)
        XCTAssertEqual(gitView.level.selection, "commit:c1")
        gitView.perform(.focusList)
        XCTAssertEqual(gitView.list, .branches)
        XCTAssertEqual(gitView.level.selection, "branch:master")
        XCTAssertNil(gitView.filesLevel)
        // The branch's back button leaves its files too.
        gitView.perform(.enter)
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .files)
        gitView.goBack(from: .branch)
        XCTAssertEqual(gitView.list, .branches)
        // The tab shown goes back to its own list.
        gitView.perform(.enter)
        gitView.perform(.tab(.branches))
        XCTAssertEqual(gitView.list, .branches)
    }

    func testAnotherBranchsCommitsAreReadAndEachListHasItsOwnFilter() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        // Not read yet: its card and its commits wait for its history.
        XCTAssertEqual(gitView.request()?.id, "branch:feature:reading")
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .branch)
        XCTAssertEqual(gitView.rows.map(\.text), ["Reading…"])
        gitView.perform(.back)
        gitView.perform(.tab(.history))
        gitView.filter = "c1"
        XCTAssertEqual(gitView.level.selection, "commit:c1")
        XCTAssertEqual(gitView.count(for: gitView.level), 1)
        gitView.perform(.tab(.stashes))
        XCTAssertEqual(gitView.filter, "")
        XCTAssertEqual(gitView.count(for: gitView.level), 1)
    }

    func testWMarksTheBaseAndTheSelectionIsComparedWithIt() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        XCTAssertEqual(GitView.commands[try! KeyTrigger("shift+w")], .mark)
        // Changes have no base to be.
        gitView.perform(.mark)
        XCTAssertNil(gitView.base)
        gitView.perform(.tab(.branches))
        gitView.perform(.mark)
        XCTAssertEqual(gitView.base?.id, "branch:master")
        XCTAssertNil(gitView.compared)
        // The base itself shows a note, with no Diff files to go into.
        XCTAssertEqual(gitView.request()?.id, "base:branch:master@c2")
        XCTAssertNil(gitView.filesLevel)
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .branch, "↩ on the base still goes into its commits")
        gitView.perform(.back)
        // Another branch: base to it, with its Diff files under it.
        gitView.perform(.down)
        XCTAssertEqual(gitView.compared?.id, "branch:feature")
        let request = gitView.request()
        XCTAssertEqual(request?.id, "compare:branch:master@c2 branch:feature@f1")
        XCTAssertEqual(request?.read, .range(root: "/repo", from: "c2", to: "f1"))
        XCTAssertEqual(request?.isFixed, true)
        XCTAssertEqual(gitView.filesLevel?.owner?.id, "branch:feature")
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .files)
        XCTAssertEqual(gitView.contentItem?.id, "branch:feature")
        // Across tabs: a commit in History is compared with the branch.
        gitView.perform(.tab(.history))
        gitView.perform(.down)
        XCTAssertEqual(gitView.request()?.id, "compare:branch:master@c2 commit:c1@c1")
        XCTAssertEqual(gitView.filesLevel?.owner?.id, "commit:c1")
        // The toolbar and the card name both ends by these names: "master → c1".
        XCTAssertEqual(gitView.base?.name, "master")
        XCTAssertEqual(gitView.compared?.name, "c1")
        // Changes are not affected.
        gitView.perform(.tab(.changes))
        XCTAssertNil(gitView.compared)
        XCTAssertNil(gitView.request())
        // A change shows its own diff, not one from the base.
        var changed = snapshot
        changed.changes = [GitChange(index: " ", worktree: "M", path: "a.txt")]
        gitView.apply(changed)
        XCTAssertEqual(gitView.base?.id, "branch:master")
        XCTAssertEqual(gitView.level.selection, "change:a.txt")
        XCTAssertNil(gitView.compared)
        guard case .change(_, let path, let from, _, _)? = gitView.request()?.read else {
            return XCTFail("a change with a base marked reads \(String(describing: gitView.request()?.read))")
        }
        XCTAssertEqual(path, "a.txt")
        XCTAssertNil(from)
        gitView.apply(snapshot)
        // W on another commit moves the base there.
        gitView.perform(.tab(.stashes))
        XCTAssertEqual(gitView.request()?.id, "compare:branch:master@c2 stash:s1@s1")
        gitView.perform(.tab(.history))
        gitView.perform(.mark)
        XCTAssertEqual(gitView.base?.id, "commit:c1")
        XCTAssertEqual(gitView.request()?.id, "base:commit:c1@c1")
    }

    func testTheComparisonFollowsABranchThatMoved() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.mark)
        gitView.perform(.tab(.history))
        XCTAssertEqual(gitView.request()?.read, .range(root: "/repo", from: "f1", to: "c2"))
        var moved = snapshot
        moved.branches[1] = branch("feature", at: "f2")
        gitView.apply(moved)
        XCTAssertEqual(gitView.base?.sha, "f2")
        XCTAssertEqual(gitView.request()?.id, "compare:branch:feature@f2 commit:c2@c2")
    }

    func testWOnTheBaseOrEscapeEndsTheComparison() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        gitView.perform(.tab(.history))
        gitView.perform(.mark)
        gitView.perform(.mark)
        XCTAssertNil(gitView.base, "W on the base ends it")
        gitView.perform(.mark)
        // In a branch's Diff files, ⎋ comes back out first, then ends the
        // comparison; the Diff files only a comparison had close with it.
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .files)
        gitView.perform(.back)
        XCTAssertEqual(gitView.list, .branches)
        gitView.perform(.enter)
        gitView.perform(.tab(.history))
        gitView.perform(.back)
        XCTAssertNil(gitView.base, "⎋ where it would close the Git View ends the comparison")
        XCTAssertEqual(gitView.request()?.id, "commit:c2")
        gitView.perform(.tab(.branches))
        XCTAssertEqual(gitView.list, .branches, "a branch's Diff files closed with the comparison")
        XCTAssertNil(gitView.filesLevel)
        // W in the Diff files of what becomes the base leaves them.
        gitView.perform(.tab(.history))
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .files)
        gitView.perform(.mark)
        XCTAssertEqual(gitView.list, .history)
        XCTAssertEqual(gitView.base?.id, "commit:c2")
    }

    func testAComparisonsCardNamesBothEnds() {
        func cards(_ content: GitView.Content) -> [Bool] {
            GitView.diffRows(for: content, layout: .unified).map { if case .card = $0.kind { true } else { false } }
        }
        let base = GitView.Item.branch(branch("master", at: "c2", isHead: true))
        let target = GitView.Item.commit(commit("c1abcdef9"))
        let content = GitView.Content(id: "x", header: .comparison(base: base, target: target), output: "",
                                      patch: GitPatch.parse(""), theme: nil)
        XCTAssertEqual(cards(content), [true, false])
        let note = GitView.Content(id: "y", header: .comparison(base: base, target: nil), output: "", patch: GitPatch.parse(""), theme: nil)
        XCTAssertEqual(cards(note), [true], "the base shows only its note")
        XCTAssertEqual(target.name, "c1abcde")
        XCTAssertEqual(GitView.Item.stash(snapshot.stashes[0]).name, "stash@{0}")
    }

    func testChangesAreOnTheirFirstFileOnceThereAreSome() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        XCTAssertNil(gitView.level.selection)
        var changed = snapshot
        changed.changes = [GitChange(index: " ", worktree: "M", path: "Sources/b.swift"),
                           GitChange(index: "?", worktree: "?", path: "a.txt")]
        gitView.apply(changed)
        XCTAssertEqual(gitView.tab, .changes)
        XCTAssertEqual(gitView.level.selection, "change:Sources/b.swift")
    }

    @MainActor private final class Told { var readers: Set<String> = [] }

    /// A list's rows are built once per change of what they show, never for a key that moves the selection: every
    /// reader of the key press shares them, and only the rows the selection leaves and reaches are told of it, not the
    /// filter, the list shown, nor another tab's list.
    func testJAndKBuildNoRowsAndTellOnlyTheRowsTheSelectionLeavesAndReaches() {
        let counted = BodyCount.isOn
        BodyCount.isOn = true
        defer { BodyCount.isOn = counted }
        let gitView = GitView(windowID: "@1")
        var changed = snapshot
        changed.changes = ["a", "b", "c"].map { GitChange(index: " ", worktree: "M", path: "\($0).swift") }
        gitView.apply(changed)
        let history = gitView.level(in: .history)
        // The root folder, then a.swift, selected, b.swift and c.swift.
        let marks = gitView.rows.map { gitView.level.mark($0.id) }
        XCTAssertEqual(marks.map(\.isSelected), [false, true, false, false])
        let told = Told()

        /// The readers told of the key's change, as views that read them are; and the rows built for what the key
        /// press reads.
        func pressed(_ key: GitView.Command) -> (told: Set<String>, built: Int) {
            told.readers = []
            func watch(_ name: String, _ read: @escaping () -> Void) {
                withObservationTracking(read) { MainActor.assumeIsolated { _ = told.readers.insert(name) } }
            }
            for (index, mark) in marks.enumerated() { watch("row \(index)") { _ = mark.isSelected } }
            watch("rows") { _ = gitView.rows(for: gitView.level) }
            watch("filter") { _ = (gitView.filter, gitView.list) }
            watch("history") { _ = (gitView.rows(for: history), gitView.count(for: history)) }
            BodyCount.reset()
            gitView.perform(key)
            // What a key press reads: the rows, the selection and the files beside it, its Diff files and its diff.
            _ = (gitView.rows, gitView.items, gitView.selectedItem, gitView.count(for: gitView.level), gitView.filesLevel,
                 gitView.neighbor(forward: true), gitView.neighbor(forward: false), gitView.request())
            return (told.readers, BodyCount.counts["GitListRows", default: 0])
        }

        XCTAssertTrue(pressed(.down) == (["row 1", "row 2"], 0), "j told other readers or built rows")
        XCTAssertTrue(pressed(.down) == (["row 2", "row 3"], 0))
        XCTAssertTrue(pressed(.up) == (["row 2", "row 3"], 0))
        XCTAssertEqual(marks.map(\.isSelected), [false, false, true, false])
        // In History, j builds at most the newly selected commit's Diff files.
        gitView.perform(.tab(.history))
        _ = gitView.filesLevel.map(gitView.rows(for:))
        BodyCount.reset()
        gitView.perform(.down)
        XCTAssertEqual(gitView.filesLevel?.owner?.id, "commit:c1")
        _ = (gitView.rows, gitView.selectedItem, gitView.filesLevel.map(gitView.rows(for:)), gitView.filesLevel.map(gitView.count(for:)))
        XCTAssertEqual(BodyCount.counts["GitListRows", default: 0], 1, "j in History built more than the commit's Diff files")
    }

    func testSpaceStagesUntilAllOfItIsStaged() {
        let unstaged = GitChange(index: " ", worktree: "M", path: "src/a.swift")
        let staged = GitChange(index: "M", worktree: " ", path: "src/b.swift")
        var renamed = GitChange(index: "R", worktree: " ", path: "src/new.swift")
        renamed.originalPath = "old.swift"
        XCTAssertTrue(GitView.staging([unstaged, staged], path: "src") == (true, ["src"]))
        XCTAssertTrue(GitView.staging([GitChange(index: "M", worktree: "M", path: "src/a.swift")], path: "src/a.swift").stage)
        XCTAssertTrue(GitView.staging([staged, renamed], path: "src") == (false, ["src", "old.swift"]))
    }

    func testTheRootRowHoldsChangesAndSpaceAndDActOnAllOfThem() {
        let gitView = GitView(windowID: "@1")
        var changed = snapshot
        changed.changes = [GitChange(index: "M", worktree: " ", path: "src/a.swift"), GitChange(index: "?", worktree: "?", path: "notes.txt")]
        gitView.apply(changed)
        XCTAssertEqual(gitView.rows.map(\.id), ["folder:changes:.", "folder:changes:src", "change:src/a.swift", "change:notes.txt"])
        XCTAssertEqual(gitView.rows.map(\.text)[0], "/")
        XCTAssertEqual(gitView.rows.map(\.depth), [0, 1, 2, 1])
        XCTAssertEqual(gitView.rows[0].isStaged, false, "the root is green only when everything is staged")
        XCTAssertEqual(gitView.level.selection, "change:src/a.swift", "Changes open on their first file, not on the root")
        gitView.perform(.top)
        XCTAssertEqual(gitView.selectedItem, .folder(.changes, GitTree.root))
        // Space stages everything, as a does.
        gitView.perform(.toggle)
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "."]])
        // d discards everything, from the Discard changes menu of the root.
        gitView.perform(.discard)
        XCTAssertEqual(gitView.menu?.id, "discard")
        XCTAssertEqual(gitView.menu?.subject, .folder(GitTree.root, files: 2))
        XCTAssertTrue(gitView.chooseMenu(key: "x"))
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "."], ["/repo", "."]])
        // - folds the root too, and the selection goes to it.
        gitView.perform(.down)
        gitView.perform(.collapseAll)
        XCTAssertEqual(gitView.rows.map(\.id), ["folder:changes:."])
        XCTAssertEqual(gitView.level.selection, "folder:changes:.")
        gitView.perform(.expandAll)
        XCTAssertEqual(gitView.rows.count, 4)
        // With one file on top, there is no root.
        changed.changes = [GitChange(index: "M", worktree: " ", path: "notes.txt")]
        gitView.apply(changed)
        XCTAssertEqual(gitView.rows.map(\.id), ["change:notes.txt"])
    }

    func testSpaceGAndDOnAStashAskBeforeApplyingPoppingAndDropping() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        // In Changes, d still discards and g and space keep their meanings.
        gitView.perform(.pop)
        XCTAssertNil(gitView.menu)
        gitView.perform(.tab(.stashes))
        for (command, verb, title, question) in [
            (GitView.Command.toggle, "apply", "Apply stash", "Are you sure you want to apply this stash entry?"),
            (.pop, "pop", "Pop stash", "Are you sure you want to pop this stash entry?"),
            (.discard, "drop", "Drop stash", "Are you sure you want to drop the selected stash entry?"),
        ] {
            gitView.perform(command)
            XCTAssertEqual(gitView.menu?.id, "stash-" + verb)
            XCTAssertEqual(gitView.menu?.title, title)
            XCTAssertEqual(gitView.menu?.subject, .text("stash@{0} On master: wip"))
            XCTAssertEqual(gitView.menu?.choices.map(\.key), ["y"])
            XCTAssertTrue(gitView.menu?.choices.first?.note?.hasPrefix(question) == true)
            XCTAssertEqual(gitView.menu?.choices.first?.isDestructive, command == .discard)
            gitView.closeMenu()
            XCTAssertEqual(gitView.queuedWriteArguments, [], "\(verb): asking or ⎋ runs nothing")
        }
        // y runs it on the stash asked about.
        for (command, verb) in [(GitView.Command.toggle, "apply"), (.pop, "pop"), (.discard, "drop")] {
            gitView.perform(command)
            XCTAssertTrue(gitView.chooseMenu(key: "y"), verb)
            XCTAssertNil(gitView.menu, verb)
            XCTAssertEqual(gitView.queuedWriteArguments.last, ["/repo", verb, "stash@{0}", "s1"], verb)
        }
        // In the stash's files, space folds a folder and d and g do nothing.
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .files)
        gitView.perform(.pop)
        gitView.perform(.discard)
        XCTAssertNil(gitView.menu)
        gitView.perform(.back)
        // Nowhere else do they ask about a stash; g resets in History, which has its own test.
        gitView.perform(.tab(.history))
        gitView.perform(.discard)
        XCTAssertNil(gitView.menu)
    }

    func testSpaceChecksOutABranchACommitAndNothingOnTheCurrentBranch() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        // The current branch: nothing.
        gitView.perform(.tab(.branches))
        gitView.perform(.toggle)
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        // Another branch: checked out at once, with no Agent working there.
        gitView.perform(.down)
        XCTAssertEqual(gitView.level.selection, "branch:feature")
        gitView.perform(.toggle)
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "branch", "feature", "0"]])
        // A commit in History, and in a branch's commits: detached.
        gitView.perform(.tab(.history))
        gitView.perform(.toggle)
        XCTAssertEqual(gitView.queuedWriteArguments.last, ["/repo", "commit", "c2", "0"])
        gitView.perform(.tab(.branches))
        gitView.perform(.up)
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .branch)
        gitView.perform(.down)
        gitView.perform(.toggle)
        XCTAssertEqual(gitView.queuedWriteArguments.last, ["/repo", "commit", "c1", "0"])
        // In the commit's files, space still folds, and checks nothing out.
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .files)
        let queued = gitView.queuedWriteArguments.count
        gitView.perform(.toggle)
        XCTAssertEqual(gitView.queuedWriteArguments.count, queued)
        XCTAssertNil(gitView.menu)
    }

    private var snapshotWithRemotes: GitSnapshot {
        var snapshot = snapshot
        snapshot.remoteBranches = ["origin/master", "origin/feature", "origin/remote-only"]
        snapshot.previousBranch = "feature"
        return snapshot
    }

    func testNAsksForANameAndChecksOutANewBranchOffTheSelectedOne() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        // Only in Branches.
        gitView.perform(.newBranch)
        XCTAssertNil(gitView.prompt)
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.newBranch)
        XCTAssertEqual(gitView.prompt?.title, "New branch name (branch is off of 'feature')")
        XCTAssertEqual(gitView.promptText, "")
        XCTAssertEqual(gitView.prompt?.allowsEmpty, false)
        gitView.submitPrompt()
        XCTAssertNotNil(gitView.prompt, "an empty name submits nothing")
        gitView.promptText = "my  topic"
        gitView.submitPrompt()
        XCTAssertNil(gitView.prompt)
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "new", "my-topic", "0", "feature"]])
    }

    func testRRenamesTheSelectedBranchFromItsCurrentNameAndRefreshesElsewhere() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        // Outside Branches R still refreshes, and asks nothing.
        gitView.perform(.refresh)
        XCTAssertNil(gitView.prompt)
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.refresh)
        XCTAssertEqual(gitView.prompt?.id, "rename-branch")
        XCTAssertEqual(gitView.prompt?.title, "Rename branch")
        XCTAssertEqual(gitView.promptText, "feature")
        // The same name changes nothing.
        gitView.submitPrompt()
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        gitView.perform(.refresh)
        gitView.promptText = "better"
        gitView.submitPrompt()
        XCTAssertEqual(gitView.queuedGitWrites, [.renameBranch(root: "/repo", branch: "feature", name: "better")])
    }

    private func topicRecord(_ id: String, title: String?, settled: Bool = false, repository: String = "/repo",
                             branch: String) -> TopicRecord {
        var record = TopicRecord(id: id, title: title)
        record.settledAt = settled ? "2026-01-01T00:00:00Z" : nil
        record.sessions = [.object(["id": .string("s"), "repository_path": .string(repository),
                                    "worktree_path": .string("/worktrees/\(id)"), "branch": .string(branch)])]
        return record
    }

    func testDInBranchesOpensTheDeleteMenuAndDeletesTheLocalBranchOnConfirm() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        // Elsewhere d keeps its meaning.
        gitView.perform(.discard)
        XCTAssertNil(gitView.menu)
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.discard)
        XCTAssertEqual(gitView.menu?.id, "delete-branch")
        XCTAssertEqual(gitView.menu?.title, "Delete branch")
        XCTAssertEqual(gitView.menu?.subject, .text("feature"))
        XCTAssertEqual(gitView.menu?.choices.map(\.title), ["Delete local branch"])
        XCTAssertEqual(gitView.menu?.choices.map(\.isEnabled), [true])
        XCTAssertEqual(gitView.menu?.highlightedChoice?.key, "c", "the only choice is not highlighted, so ↩ does not run it")
        XCTAssertNil(gitView.menu?.footnote)
        XCTAssertEqual(gitView.queuedWriteArguments, [], "opening the menu deletes nothing")
        gitView.handleMenuKey(try! KeyTrigger("c"))
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.queuedGitWrites, [.deleteBranch(root: "/repo", branch: "feature", force: false)])
    }

    func testTheCurrentBranchHasNothingToDeleteAndSaysWhy() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        gitView.perform(.tab(.branches))
        gitView.perform(.discard)
        XCTAssertEqual(gitView.menu?.choices.map(\.isEnabled), [false])
        XCTAssertEqual(gitView.menu?.choices.first?.note, "You cannot delete the checked out branch!")
        gitView.handleMenuKey(try! KeyTrigger("c"))
        gitView.perform(.enter)
        XCTAssertEqual(gitView.queuedWriteArguments, [])
    }

    func testAnUnmergedBranchAsksForForceAndIsForceDeletedOnlyOnConfirm() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        let feature = gitView.snapshot!.branches[1]
        let refusal = TmuxError.failed(status: 1, stderr: GitWrites.branchNotMergedMarker)
        gitView.finishDeleteBranch(feature, .failure(refusal))
        XCTAssertEqual(gitView.menu?.id, "force-delete-branch")
        XCTAssertEqual(gitView.menu?.title, "Force delete branch")
        XCTAssertEqual(gitView.menu?.choices.first?.note, "'feature' is not fully merged. Are you sure you want to delete it?")
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        gitView.closeMenu()
        XCTAssertEqual(gitView.queuedWriteArguments, [], "cancelling deletes nothing")
        gitView.finishDeleteBranch(feature, .failure(refusal))
        gitView.handleMenuKey(try! KeyTrigger("y"))
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "feature", "1"]])
    }

    func testAnotherFailureOfTheDeleteShowsGitsMessage() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        let message = "error: Cannot delete branch 'other' checked out at '/linked'"
        gitView.finishDeleteBranch(gitView.snapshot!.branches[1], .failure(TmuxError.failed(status: 1, stderr: message)))
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.writeError, message)
    }

    func testTheDeleteConfirmationNamesEveryTopicThatRemembersTheBranch() {
        let gitView = GitView(windowID: "@1")
        var snapshot = snapshot
        snapshot.repositoryFolder = "/repo"
        gitView.apply(snapshot)
        gitView.topicRecordsForTesting = [
            topicRecord("a", title: "Fix payments", branch: "feature"),
            topicRecord("b", title: "Old work", settled: true, branch: "feature"),
            topicRecord("c", title: "Other branch", branch: "master"),
            topicRecord("d", title: "Other repository", repository: "/elsewhere", branch: "feature"),
        ]
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.discard)
        XCTAssertEqual(gitView.menu?.footnote, "Topic 'Fix payments' remembers this branch; Reopen will start it again from its base. "
                       + "Topic 'Old work' remembers this branch; Reopen will start it again from its base.")
        // The confirmation to force names them too.
        gitView.finishDeleteBranch(snapshot.branches[1], .failure(TmuxError.failed(status: 1, stderr: GitWrites.branchNotMergedMarker)))
        XCTAssertTrue(gitView.menu?.footnote?.hasPrefix("Topic 'Fix payments' remembers this branch;") == true)
    }

    func testMinusChecksOutThePreviousBranchInBranchesAndStillFoldsElsewhere() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshotWithRemotes)
        gitView.perform(.tab(.branches))
        gitView.perform(.collapseAll)
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "branch", "feature", "0"]])
        // A previous commit, which is no branch of the repository, is git's to go back to.
        var detached = snapshot
        detached.previousBranch = nil
        gitView.apply(detached)
        gitView.perform(.collapseAll)
        XCTAssertEqual(gitView.queuedWriteArguments.last, ["/repo", "previous", "-", "0"])
        // In a branch's commits there is nothing to go back to: the key keeps its folding meaning.
        let queued = gitView.queuedWriteArguments.count
        gitView.perform(.tab(.history))
        gitView.perform(.collapseAll)
        XCTAssertEqual(gitView.queuedWriteArguments.count, queued)
    }

    func testCInBranchesChecksOutTheTypedOrChosenNameAndMakesTrackingBranchesOfRemoteOnes() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshotWithRemotes)
        gitView.perform(.tab(.branches))
        gitView.perform(.commit)
        XCTAssertEqual(gitView.prompt?.id, "checkout-by-name")
        // Nothing typed: every branch, local then remote.
        XCTAssertEqual(gitView.promptSuggestions, ["master", "feature", "origin/master", "origin/feature", "origin/remote-only"])
        gitView.promptText = "REM"
        XCTAssertEqual(gitView.promptSuggestions, ["origin/remote-only"])
        // ↓ chooses, ↩ takes the choice and not what was typed.
        XCTAssertNil(gitView.promptSuggestion)
        gitView.moveSuggestion(by: 1)
        XCTAssertEqual(gitView.promptSuggestion, "origin/remote-only")
        gitView.moveSuggestion(by: 1)
        XCTAssertEqual(gitView.promptSuggestion, "origin/remote-only", "the last stays chosen")
        gitView.submitPrompt()
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "remote", "origin/remote-only", "0"]])
        // Typed in full, with no choice: the name as typed. ↑ from the first goes back to the typed text.
        gitView.perform(.commit)
        gitView.promptText = "feat"
        XCTAssertEqual(gitView.promptSuggestions, ["feature", "origin/feature"])
        gitView.moveSuggestion(by: 1)
        gitView.moveSuggestion(by: -1)
        XCTAssertNil(gitView.promptSuggestion)
        gitView.promptText = "feature"
        gitView.submitPrompt()
        XCTAssertEqual(gitView.queuedWriteArguments.last, ["/repo", "branch", "feature", "0"])
        // A remote branch whose local branch exists checks out that one; a name that matches nothing is git's to judge.
        XCTAssertEqual(gitView.checkoutTarget(named: "origin/feature"), .branch("feature"))
        XCTAssertEqual(gitView.checkoutTarget(named: "origin/remote-only"), .remote("origin/remote-only"))
        XCTAssertEqual(gitView.checkoutTarget(named: "v1.0"), .branch("v1.0"))
    }

    func testCCommitsOnlyInChangesAndDoesNothingInHistoryAndStashes() {
        let gitView = GitView(windowID: "@1")
        var changed = snapshotWithRemotes
        changed.changes = [GitChange(index: "M", worktree: " ", path: "a.swift")]
        gitView.apply(changed)
        gitView.perform(.commit)
        XCTAssertTrue(gitView.isCommitOpen)
        gitView.closeCommit()
        for tab in [GitTab.history, .stashes] {
            gitView.perform(.tab(tab))
            gitView.perform(.commit)
            XCTAssertFalse(gitView.isCommitOpen, "c in \(tab)")
            XCTAssertNil(gitView.prompt)
            XCTAssertNil(gitView.menu)
        }
        gitView.perform(.tab(.branches))
        gitView.perform(.commit)
        XCTAssertFalse(gitView.isCommitOpen)
        XCTAssertEqual(gitView.prompt?.id, "checkout-by-name")
    }

    /// Each write that changes files names the Agents working in the Worktree in its menu, and queues nothing until it is
    /// confirmed. Dropping a stash changes no files, so its menu names none.
    func testEveryWriteThatChangesFilesGoesThroughTheAgentGuard() {
        var unstaged = snapshot
        unstaged.changes = [GitChange(index: " ", worktree: "M", path: "a.swift")]
        var rebasing = snapshot
        rebasing.operation = .rebase(branch: "feature", step: 1, steps: 2)
        let agents = ["Codex in work"]
        // The commands, and the message typed into the prompt they open, if any.
        let writes: [(name: String, snapshot: GitSnapshot, commands: [GitView.Command], message: String?, menu: String,
                      agents: [String], confirm: (key: String, writes: [[String]])?)] = [
            ("check out a branch", snapshot, [.tab(.branches), .down, .toggle], nil, "Check out", agents,
             ("y", [["/repo", "branch", "feature", "0"]])),
            ("check out a commit", snapshot, [.tab(.history), .toggle], nil, "Check out", agents, ("y", [["/repo", "commit", "c2", "0"]])),
            ("apply a stash", snapshot, [.tab(.stashes), .toggle], nil, "Apply stash", agents, nil),
            ("pop a stash", snapshot, [.tab(.stashes), .pop], nil, "Pop stash", agents, nil),
            ("drop a stash", snapshot, [.tab(.stashes), .discard], nil, "Drop stash", [], nil),
            ("stash, after its message", unstaged, [.stash], "wip", "Stash changes", agents, nil),
            ("reset options, folded into their menu", changedSnapshot, [.resetOptions], nil, "Reset options", agents, ("x", [["/repo", "nuke"]])),
            ("merge", snapshot, [.tab(.branches), .down, .merge], nil, "Merge 'feature' into 'master'", agents, nil),
            ("rebase", snapshot, [.tab(.branches), .down, .rebase], nil, "Rebase 'master'", agents, nil),
            ("continue, skip or abort", rebasing, [.operation], nil, "Rebase options", agents, nil),
        ]
        for (name, snapshot, commands, message, menu, agents, confirm) in writes {
            let gitView = GitView(windowID: "@1")
            gitView.apply(snapshot)
            gitView.agentsForTesting = [workingAgent()]
            for command in commands { gitView.perform(command) }
            if let message {
                gitView.promptText = message
                gitView.submitPrompt()
            }
            XCTAssertNil(gitView.prompt, name)
            XCTAssertEqual(gitView.menu?.title, menu, name)
            XCTAssertEqual(gitView.menu?.agents, agents, name)
            XCTAssertEqual(gitView.queuedWriteArguments, [], name)
            if let confirm {
                XCTAssertTrue(gitView.chooseMenu(key: confirm.key), name)
                XCTAssertEqual(gitView.queuedWriteArguments, confirm.writes, name)
            } else {
                gitView.closeMenu()
                XCTAssertNil(gitView.menu, name)
                XCTAssertEqual(gitView.queuedWriteArguments, [], name)
            }
        }
    }

    private var changedSnapshot: GitSnapshot {
        var snapshot = snapshot
        snapshot.changes = [GitChange(index: "M", worktree: " ", path: "a.swift"), GitChange(index: " ", worktree: "M", path: "b.swift"),
                            GitChange(index: "?", worktree: "?", path: "notes.txt")]
        return snapshot
    }

    func testGOnACommitOrABranchOpensTheResetMenuAndElsewhereKeepsItsMeaning() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        // In Changes it does nothing.
        gitView.perform(.pop)
        XCTAssertNil(gitView.menu)
        gitView.perform(.tab(.history))
        gitView.perform(.down)
        gitView.perform(.pop)
        XCTAssertEqual(gitView.menu?.id, "reset")
        XCTAssertEqual(gitView.menu?.title, "Reset to c1")
        XCTAssertEqual(gitView.menu?.subject, .text("master → c1"))
        XCTAssertEqual(gitView.menu?.choices.map(\.key), ["s", "m", "h"])
        XCTAssertEqual(gitView.menu?.choices.map(\.title), ["Soft reset", "Mixed reset", "Hard reset"])
        XCTAssertEqual(gitView.menu?.choices.map(\.isDestructive), [false, false, true])
        XCTAssertTrue(gitView.menu?.choices.allSatisfy { $0.note != nil } == true)
        XCTAssertEqual(gitView.queuedWriteArguments, [], "opening the menu resets nothing")
        gitView.closeMenu()
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.pop)
        XCTAssertEqual(gitView.menu?.title, "Reset to feature")
        gitView.closeMenu()
        // A branch's commits.
        gitView.perform(.up)
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .branch)
        gitView.perform(.pop)
        XCTAssertEqual(gitView.menu?.id, "reset")
        gitView.closeMenu()
        // In Stashes it is still pop.
        gitView.perform(.tab(.stashes))
        gitView.perform(.pop)
        XCTAssertEqual(gitView.menu?.id, "stash-pop")
        XCTAssertEqual(gitView.queuedWriteArguments, [])
    }

    func testSoftAndMixedResetRunAtOnceEvenWithAnAgentWorking() {
        for (key, kind) in [("s", "soft"), ("m", "mixed")] {
            let gitView = GitView(windowID: "@1")
            gitView.apply(changedSnapshot)
            gitView.agentsForTesting = [workingAgent()]
            gitView.perform(.tab(.history))
            gitView.perform(.down)
            gitView.perform(.pop)
            XCTAssertEqual(gitView.menu?.agents, [], "the first menu does not name the Agents")
            XCTAssertTrue(gitView.chooseMenu(key: key))
            XCTAssertNil(gitView.menu)
            XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", kind, "c1"]])
        }
    }

    func testAHardResetWithChangesAsksAgainNamingTheFilesAndNamesTheAgents() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(changedSnapshot)
        gitView.agentsForTesting = [workingAgent()]
        gitView.perform(.tab(.history))
        gitView.perform(.down)
        gitView.perform(.pop)
        XCTAssertTrue(gitView.chooseMenu(key: "h"))
        XCTAssertEqual(gitView.queuedWriteArguments, [], "h alone resets nothing")
        XCTAssertEqual(gitView.menu?.id, "reset-hard")
        XCTAssertEqual(gitView.menu?.title, "Hard reset")
        // The untracked file is not discarded, so two files.
        XCTAssertEqual(gitView.menu?.choices.map(\.title), ["Discard 2 files and reset"])
        XCTAssertEqual(gitView.menu?.agents, ["Codex in work"])
        gitView.closeMenu()
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        gitView.perform(.pop)
        gitView.chooseMenu(key: "h")
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "hard", "c1"]])
    }

    func testAHardResetWithNoChangesStillGoesThroughTheGuardAndElseRunsAtOnce() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        gitView.perform(.tab(.history))
        gitView.perform(.down)
        gitView.perform(.pop)
        XCTAssertTrue(gitView.chooseMenu(key: "h"))
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "hard", "c1"]])
        let guarded = GitView(windowID: "@1")
        guarded.apply(snapshot)
        guarded.agentsForTesting = [workingAgent()]
        guarded.perform(.tab(.history))
        guarded.perform(.down)
        guarded.perform(.pop)
        guarded.chooseMenu(key: "h")
        XCTAssertEqual(guarded.menu?.agents, ["Codex in work"])
        XCTAssertEqual(guarded.queuedWriteArguments, [])
        XCTAssertTrue(guarded.chooseMenu(key: "y"))
        XCTAssertEqual(guarded.queuedWriteArguments, [["/repo", "hard", "c1"]])
    }

    func testCTogglesTheCommitSelectedInHistoryAndABranchsCommitsAndNowhereElse() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        gitView.perform(.copyCommit)
        XCTAssertEqual(gitView.copiedCommits, [], "C does nothing in Changes")
        gitView.perform(.tab(.history))
        gitView.perform(.down)
        let commit = snapshot.commits[1]
        XCTAssertFalse(gitView.isCopied(commit))
        gitView.perform(.copyCommit)
        XCTAssertEqual(gitView.copiedCommits, [commit.sha])
        XCTAssertTrue(gitView.isCopied(commit))
        gitView.perform(.copyCommit)
        XCTAssertEqual(gitView.copiedCommits, [])
        gitView.perform(.copyCommit)
        gitView.perform(.tab(.branches))
        gitView.perform(.copyCommit)
        gitView.perform(.tab(.stashes))
        gitView.perform(.copyCommit)
        XCTAssertEqual(gitView.copiedCommits, [commit.sha], "C copies only commits")
        // A branch's commits.
        gitView.perform(.tab(.branches))
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .branch)
        gitView.perform(.copyCommit)
        XCTAssertEqual(gitView.copiedCommits.count, 2)
    }

    func testCopiedCommitsAreSharedByEveryGitViewOfTheRepositoryAndNotByOtherRepositories() {
        let shared = CopiedCommits()
        var main = snapshot
        main.commonDirectory = "/repo/.git"
        var linked = snapshot
        linked.root = "/repo-linked"
        linked.commonDirectory = "/repo/.git"
        var other = snapshot
        other.root = "/other"
        other.commonDirectory = "/other/.git"
        let views = [("@1", main), ("@2", linked), ("@3", other)].map { id, snapshot in
            let view = GitView(windowID: id)
            view.copiedStore = shared
            view.apply(snapshot)
            view.perform(.tab(.history))
            return view
        }
        views[0].perform(.down)
        views[0].perform(.copyCommit)
        XCTAssertEqual(views[1].copiedCommits, views[0].copiedCommits, "another Worktree of the repository sees the copy")
        XCTAssertEqual(views[1].copiedCommits.count, 1)
        XCTAssertTrue(views[1].isCopied(snapshot.commits[1]))
        XCTAssertEqual(views[2].copiedCommits, [], "another repository does not")
        // Taking it out in the second Worktree takes it out of the first; ⌃r clears it for both.
        views[1].perform(.down)
        views[1].perform(.copyCommit)
        XCTAssertEqual(views[0].copiedCommits, [])
        views[0].perform(.copyCommit)
        views[2].perform(.clearCopied)
        XCTAssertEqual(views[1].copiedCommits.count, 1, "clearing in another repository leaves it")
        views[1].perform(.clearCopied)
        XCTAssertEqual(views[0].copiedCommits, [])
    }

    @MainActor
    func testTheGitViewsOfTwoWindowsOfAStoreShareTheCopiedCommitsOfTheirRepository() {
        let link = FakeEnvironmentLink()
        let store = store(on: link)
        var main = snapshot
        main.commonDirectory = "/repo/.git"
        var linked = snapshot
        linked.root = "/repo-linked"
        linked.commonDirectory = "/repo/.git"
        let views = [("@1", main), ("@2", linked)].map { id, snapshot in
            let view = store.gitView(for: id)
            view.apply(snapshot)
            view.perform(.tab(.history))
            return view
        }
        views[0].perform(.copyCommit)
        XCTAssertEqual(views[1].copiedCommits, ["c2"], "the other Window's Git View, in another Worktree, does not see the copy")
    }

    func testVAsksToCherryPickThroughTheGuardAndRunsTheCopiesOnlyAfterTheAnswer() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        gitView.perform(.tab(.history))
        gitView.perform(.pasteCommits)
        XCTAssertNil(gitView.menu, "nothing is copied")
        XCTAssertNotNil(gitView.writeError)
        gitView.perform(.copyCommit)
        gitView.perform(.down)
        gitView.perform(.copyCommit)
        gitView.agentsForTesting = [workingAgent()]
        // Only in History.
        gitView.perform(.tab(.branches))
        gitView.perform(.pasteCommits)
        XCTAssertNil(gitView.menu)
        gitView.perform(.tab(.history))
        gitView.perform(.pasteCommits)
        XCTAssertEqual(gitView.menu?.id, "cherry-pick")
        XCTAssertEqual(gitView.menu?.choices.first?.note, "Are you sure you want to cherry-pick the 2 copied commits onto this branch?")
        XCTAssertEqual(gitView.menu?.agents, ["Codex in work"])
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo"] + gitView.copiedCommits])
        XCTAssertEqual(gitView.copiedCommits.count, 2, "they stay until the paste has succeeded")
    }

    private func trackedSnapshot(ahead: Int = 0, behind: Int = 0) -> GitSnapshot {
        var snapshot = snapshot
        snapshot.upstream = "origin/master"
        snapshot.ahead = ahead
        snapshot.behind = behind
        return snapshot
    }

    func testPPushesTheBranchAndAsksForAnUpstreamWhenThereIsNone() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(trackedSnapshot(ahead: 1))
        // In every tab, a branch with an upstream pushes at once.
        for tab in [GitTab.changes, .history, .branches, .stashes] {
            gitView.perform(.tab(tab))
            gitView.perform(.push)
        }
        XCTAssertEqual(gitView.networkArguments, Array(repeating: ["/repo", "plain", "", ""], count: 4))
        XCTAssertNil(gitView.menu)
        XCTAssertNil(gitView.prompt)
        // Without one, a prompt starts at origin and the branch, and its answer is pushed and set.
        gitView.apply(snapshot)
        gitView.perform(.push)
        XCTAssertEqual(gitView.prompt?.title, "Enter upstream as '<remote> <branch>'")
        XCTAssertEqual(gitView.promptText, "origin master")
        gitView.submitPrompt()
        XCTAssertEqual(gitView.networkArguments.last, ["/repo", "upstream", "origin", "master"])
        gitView.perform(.push)
        gitView.promptText = "fork  topic"
        gitView.submitPrompt()
        XCTAssertEqual(gitView.networkArguments.last, ["/repo", "upstream", "fork", "topic"])
        // ⎋ changes nothing; an answer that isn't two words says how to write it.
        let count = gitView.networkArguments.count
        gitView.perform(.push)
        gitView.closePrompt()
        gitView.perform(.push)
        gitView.promptText = "origin"
        gitView.submitPrompt()
        XCTAssertEqual(gitView.networkArguments.count, count)
        XCTAssertEqual(gitView.writeError, "Enter the upstream as '<remote> <branch>', such as 'origin master'.")
    }

    func testPOnADivergedBranchAsksBeforeAForcePushAndEscapeChangesNothing() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(trackedSnapshot(ahead: 1, behind: 2))
        gitView.perform(.push)
        XCTAssertEqual(gitView.menu?.id, "force-push")
        XCTAssertEqual(gitView.menu?.title, "Force push?")
        XCTAssertEqual(gitView.menu?.choices.map(\.key), ["y"])
        XCTAssertEqual(gitView.menu?.choices.first?.note,
                       "Your branch has diverged from the remote branch. Press ⎋ to cancel, or ↩ to force push.")
        XCTAssertEqual(gitView.networkArguments, [])
        gitView.closeMenu()
        XCTAssertEqual(gitView.networkArguments, [])
        gitView.perform(.push)
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        XCTAssertEqual(gitView.networkArguments, [["/repo", "force", "", ""]])
        // Only behind the upstream asks; ahead alone pushes plainly.
        gitView.apply(trackedSnapshot(ahead: 3))
        gitView.perform(.push)
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.networkArguments.last, ["/repo", "plain", "", ""])
    }

    func testPAndPSayWhyADetachedHeadCannotPushOrPull() {
        let gitView = GitView(windowID: "@1")
        var detached = snapshot
        detached.isDetached = true
        detached.head = "1a2b3c4"
        gitView.apply(detached)
        gitView.perform(.push)
        XCTAssertEqual(gitView.writeError, "A detached HEAD has no branch to push. Check out a branch first.")
        gitView.dismissWriteError()
        gitView.perform(.pull)
        XCTAssertEqual(gitView.writeError, "A detached HEAD has no branch to pull. Check out a branch first.")
        XCTAssertNil(gitView.prompt)
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.networkArguments, [])
        XCTAssertEqual(gitView.queuedWriteArguments, [])
    }

    func testPPullsInTheWriteQueueAndAsksForAnUpstreamWhenThereIsNone() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(trackedSnapshot(behind: 1))
        for tab in [GitTab.changes, .history, .branches, .stashes] {
            gitView.perform(.tab(tab))
            gitView.perform(.pull)
        }
        XCTAssertEqual(gitView.queuedWriteArguments, Array(repeating: ["/repo", "plain", "", ""], count: 4))
        XCTAssertEqual(gitView.networkArguments, [], "a pull waits in the write queue")
        gitView.apply(snapshot)
        gitView.perform(.pull)
        XCTAssertEqual(gitView.prompt?.id, "upstream")
        XCTAssertEqual(gitView.promptText, "origin master")
        gitView.submitPrompt()
        XCTAssertEqual(gitView.queuedWriteArguments.last, ["/repo", "upstream", "origin", "master"])
    }

    func testPullGoesThroughTheAgentGuardAfterTheUpstreamIsTyped() {
        let gitView = GitView(windowID: "@1")
        gitView.agentsForTesting = [workingAgent()]
        gitView.apply(trackedSnapshot(behind: 1))
        gitView.perform(.pull)
        XCTAssertEqual(gitView.menu?.title, "Pull")
        XCTAssertEqual(gitView.menu?.agents, ["Codex in work"])
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        gitView.closeMenu()
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        gitView.perform(.pull)
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "plain", "", ""]])
        // Without an upstream, the prompt comes first and the guard after it.
        gitView.apply(snapshot)
        gitView.perform(.pull)
        XCTAssertNil(gitView.menu)
        gitView.submitPrompt()
        XCTAssertEqual(gitView.menu?.title, "Pull")
        XCTAssertEqual(gitView.queuedWriteArguments.count, 1)
        // A push changes no files here, so the guard does not ask.
        gitView.closeMenu()
        gitView.apply(trackedSnapshot(ahead: 1))
        gitView.perform(.push)
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.networkArguments.last, ["/repo", "plain", "", ""])
    }

    func testABranchCheckedOutByAnotherWorktreeAsksToGoThereAndEscapeChangesNothing() {
        let gitView = GitView(windowID: "@1")
        var snapshot = snapshot
        snapshot.branches = [branch("master", at: "c2", isHead: true, worktreePath: "/repo"),
                             branch("feature", at: "f1", worktreePath: "/work/repo-feature"), branch("other", at: "o1")]
        gitView.apply(snapshot)
        var visited: [String] = []
        gitView.worktreeVisitForTesting = { visited.append($0) }
        // An Agent working here doesn't matter: nothing changes files.
        gitView.agentsForTesting = [workingAgent()]
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        XCTAssertEqual(gitView.level.selection, "branch:feature")
        gitView.perform(.toggle)
        XCTAssertEqual(gitView.menu?.id, "other-worktree")
        XCTAssertEqual(gitView.menu?.choices.first?.note, "Branch feature is checked out by Worktree repo-feature. Go to that Worktree?")
        XCTAssertEqual(gitView.menu?.agents, [])
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        // ⎋ changes nothing, and nothing is checked out or visited.
        gitView.closeMenu()
        XCTAssertEqual(visited, [])
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        XCTAssertNil(gitView.writeError)
        // y goes to that Worktree and checks nothing out.
        gitView.perform(.toggle)
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        XCTAssertEqual(visited, ["/work/repo-feature"])
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        XCTAssertNil(gitView.menu)
        // A branch no Worktree has still checks out, through the Agent guard.
        gitView.perform(.down)
        gitView.perform(.toggle)
        XCTAssertEqual(gitView.menu?.title, "Check out")
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "branch", "other", "0"]])
    }

    func testAChangeInTheWayOfACheckoutAsksToAutostashAndEscapeChangesNothing() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        let target = GitView.CheckoutTarget.branch("feature")
        gitView.finishCheckout(target, .failure(TmuxError.failed(status: 1, stderr: "\(GitWrites.checkoutBlockedMarker)\nerror: Your local changes would be overwritten by checkout")))
        XCTAssertEqual(gitView.menu?.id, "autostash")
        XCTAssertEqual(gitView.menu?.title, "Autostash?")
        XCTAssertEqual(gitView.menu?.choices.first?.note, "You must stash and pop your changes to bring them across. Do this automatically?")
        XCTAssertNil(gitView.writeError)
        gitView.closeMenu()
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        gitView.finishCheckout(target, .failure(TmuxError.failed(status: 1, stderr: "\(GitWrites.checkoutBlockedMarker)\nerror")))
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "branch", "feature", "1"]])
        // Another failure shows git's message.
        gitView.finishCheckout(target, .failure(TmuxError.failed(status: 1, stderr: "fatal: 'feature' is already used by worktree at '/x'")))
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.writeError, "fatal: 'feature' is already used by worktree at '/x'")
    }

    func testAListWhoseStashIsGoneCloses() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        gitView.perform(.tab(.stashes))
        gitView.perform(.enter)
        XCTAssertEqual(gitView.list, .files)
        var dropped = snapshot
        dropped.stashes = []
        gitView.apply(dropped)
        XCTAssertEqual(gitView.list, .stashes)
        XCTAssertNil(gitView.level.selection)
        XCTAssertEqual(gitView.rows.map(\.text), ["No stashes"])
    }

    func testDiscardAsksAsLazygitDoes() {
        let mixed = GitChange(index: "M", worktree: "M", path: "src/a.swift")
        var renamed = GitChange(index: "R", worktree: " ", path: "src/new.swift")
        renamed.originalPath = "old.swift"
        let untracked = GitChange(index: "?", worktree: "?", path: "src/c.txt")
        XCTAssertTrue(GitView.Discard(path: mixed.path, isFolder: false, changes: [mixed]).canDiscardUnstaged)
        XCTAssertFalse(GitView.Discard(path: untracked.path, isFolder: false, changes: [untracked]).canDiscardUnstaged)
        let folder = GitView.Discard(path: "src", isFolder: true, changes: [renamed, untracked])
        XCTAssertTrue(folder.canDiscardUnstaged)
        XCTAssertEqual(folder.paths(.all), ["src", "old.swift"])
        XCTAssertEqual(folder.paths(.unstaged), ["src"])
        // d asks about the selected change, and only in Changes.
        let gitView = GitView(windowID: "@1")
        var changed = snapshot
        changed.changes = [mixed, untracked]
        gitView.apply(changed)
        gitView.perform(.discard)
        XCTAssertEqual(gitView.menu?.id, "discard")
        XCTAssertEqual(gitView.menu?.subject, .file("src/a.swift"))
        gitView.closeMenu()
        gitView.perform(.tab(.history))
        gitView.perform(.discard)
        XCTAssertNil(gitView.menu)
    }

    func testTheDiscardMenuOffersWhatLazygitDoes() throws {
        let gitView = GitView(windowID: "@1")
        let mixed = GitChange(index: "M", worktree: "M", path: "src/a.swift")
        let untracked = GitChange(index: "?", worktree: "?", path: "src/c.txt")
        let file = gitView.discardMenu(GitView.Discard(path: mixed.path, isFolder: false, changes: [mixed]))
        XCTAssertEqual(file.title, "Discard changes")
        XCTAssertEqual(file.choices.map(\.key), ["x", "u"])
        XCTAssertEqual(file.choices.map(\.title), ["Discard all changes", "Discard unstaged changes"])
        XCTAssertEqual(file.choices.map(\.isEnabled), [true, true])
        XCTAssertEqual(file.highlightedChoice?.key, "x")
        let new = gitView.discardMenu(GitView.Discard(path: untracked.path, isFolder: false, changes: [untracked]))
        XCTAssertEqual(new.choices.map(\.isEnabled), [true, false])
        let folder = gitView.discardMenu(GitView.Discard(path: "src", isFolder: true, changes: [mixed, untracked]))
        XCTAssertEqual(folder.subject, .folder("src", files: 2))
        var lines = GitView.LineWrite()
        lines.lines = 3
        lines.paths = ["src/a.swift"]
        let picked = gitView.discardMenu(GitView.Discard(path: mixed.path, isFolder: false, changes: [mixed], lines: lines))
        XCTAssertEqual(picked.title, "Discard lines")
        XCTAssertEqual(picked.choices.map(\.title), ["Discard 3 lines"])
        // While d's menu is open in Changes, a tab's key is not the menu's and leaves the tab, and ⎋ closes the menu
        // in the same tab and discards nothing.
        var changed = snapshot
        changed.changes = [untracked]
        gitView.apply(changed)
        gitView.perform(.discard)
        XCTAssertEqual(gitView.menu?.id, "discard")
        XCTAssertFalse(gitView.handleMenuKey(try KeyTrigger("2")))
        XCTAssertEqual(gitView.menu?.id, "discard", "2 closed the menu")
        XCTAssertEqual(gitView.tab, .changes, "2 changed the tab under the menu")
        XCTAssertTrue(gitView.handleMenuKey(try KeyTrigger("escape")))
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.tab, .changes)
        XCTAssertEqual(gitView.queuedWriteArguments, [], "escape discarded")
        // x discards all of the untracked file, which deletes it.
        gitView.perform(.discard)
        XCTAssertTrue(gitView.handleMenuKey(try KeyTrigger("x")))
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.queuedGitWrites, [.discard(root: "/repo", paths: ["src/c.txt"])])
        // On a file with staged and unstaged changes, j goes to u, and ↩ discards only what is not staged.
        changed.changes = [mixed]
        gitView.apply(changed)
        gitView.perform(.discard)
        XCTAssertTrue(gitView.handleMenuKey(try KeyTrigger("j")))
        XCTAssertEqual(gitView.menu?.highlightedChoice?.key, "u")
        XCTAssertTrue(gitView.handleMenuKey(try KeyTrigger("enter")))
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.queuedGitWrites.last, .discardUnstaged(root: "/repo", paths: ["src/a.swift"]))
    }

    func testDiscardNamesTheAgentsWorkingInTheWorktreeInItsOwnMenu() {
        let gitView = GitView(windowID: "@1")
        let mixed = GitChange(index: "M", worktree: "M", path: "src/a.swift")
        var changed = snapshot
        changed.changes = [mixed]
        gitView.apply(changed)
        func agent(_ id: String, _ status: AgentStatus?, at path: String) -> Agent {
            Agent(paneID: id, kind: .claude, status: status, unread: false, windowID: "@1", sessionID: "$1", sessionName: "work",
                  windowIndex: 0, windowTitle: "w", label: "", path: path)
        }
        let inside = changed.root + "/src"
        // A working or blocked Agent inside the Worktree, also in its .git folder, is named in the same menu, and ⎋
        // discards nothing.
        gitView.agentsForTesting = [agent("%1", .working, at: inside), agent("%2", .blocked, at: changed.root), agent("%3", .done, at: inside),
                                    agent("%4", .working, at: changed.root + "/.git")]
        gitView.perform(.discard)
        XCTAssertEqual(gitView.menu?.id, "discard", "the guard folds into the discard menu instead of asking twice")
        XCTAssertEqual(gitView.menu?.agents, ["Claude Code in work", "Claude Code in work", "Claude Code in work"])
        gitView.closeMenu()
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.queuedGitWrites, [])
        // x in the menu that names them still discards.
        gitView.perform(.discard)
        XCTAssertTrue(gitView.chooseMenu(key: "x"))
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.queuedGitWrites, [.discard(root: "/repo", paths: ["src/a.swift"])])
    }

    func testDOpensLazygitsResetOptionsAndEachRunsAtOnce() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(changedSnapshot)
        gitView.perform(.resetOptions)
        XCTAssertEqual(gitView.menu?.id, "reset-options")
        XCTAssertEqual(gitView.menu?.title, "Reset options")
        XCTAssertEqual(gitView.menu?.subject, .folder(GitTree.root, files: 3))
        XCTAssertEqual(gitView.menu?.choices.map(\.key), ["x", "u", "c", "shift+s", "s", "m", "h"])
        XCTAssertEqual(gitView.menu?.choices.map(\.title), ["Nuke working tree", "Discard unstaged changes", "Discard untracked files",
                                                            "Discard staged changes", "Soft reset", "Mixed reset", "Hard reset"])
        XCTAssertEqual(gitView.menu?.choices.map(\.isEnabled), Array(repeating: true, count: 7))
        XCTAssertEqual(gitView.menu?.choices.map(\.isDestructive), [true, true, true, true, false, false, true])
        XCTAssertEqual(gitView.menu?.highlightedChoice?.key, "x")
        XCTAssertEqual(gitView.queuedWriteArguments, [], "opening the menu resets nothing")
        for (key, reset) in [("x", "nuke"), ("u", "unstaged"), ("c", "untracked"), ("shift+s", "staged"), ("s", "soft"), ("m", "mixed"), ("h", "hard")] {
            gitView.perform(.resetOptions)
            XCTAssertTrue(gitView.chooseMenu(key: key), key)
            XCTAssertNil(gitView.menu, key)
            XCTAssertEqual(gitView.queuedWriteArguments.last, ["/repo", reset], key)
        }
        // Elsewhere D does nothing.
        gitView.perform(.tab(.history))
        gitView.perform(.resetOptions)
        XCTAssertNil(gitView.menu)
    }

    func testAResetOptionWithNothingToDoIsDimmedAndACleanTreeOpensNothing() {
        let gitView = GitView(windowID: "@1")
        var changed = snapshot
        changed.changes = [GitChange(index: "?", worktree: "?", path: "notes.txt")]
        gitView.apply(changed)
        gitView.perform(.resetOptions)
        XCTAssertEqual(gitView.menu?.choices.map(\.isEnabled), [true, false, true, false, true, false, false])
        XCTAssertEqual(gitView.menu?.choices[1].note, "No tracked file has unstaged changes.")
        XCTAssertEqual(gitView.menu?.choices[3].note, "Nothing is staged.")
        XCTAssertEqual(gitView.menu?.choices[6].note, "Only untracked files, which a hard reset keeps.")
        XCTAssertFalse(gitView.chooseMenu(key: "h"))
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        gitView.closeMenu()
        // Before the first commit only what needs no HEAD is offered.
        changed.commits = []
        changed.changes = [GitChange(index: "A", worktree: "M", path: "a.swift"), GitChange(index: "?", worktree: "?", path: "notes.txt")]
        gitView.apply(changed)
        gitView.perform(.resetOptions)
        XCTAssertEqual(gitView.menu?.choices.map(\.isEnabled), [false, true, true, false, false, false, false])
        XCTAssertEqual(gitView.menu?.choices[0].note, "There is no commit yet.")
        gitView.closeMenu()
        changed.changes = []
        gitView.apply(changed)
        gitView.perform(.resetOptions)
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.writeError, "Nothing to reset: the working tree is clean.")
    }

    func testTheAgentGuardAsksOnceForAnOperationWithNoMenuOfItsOwn() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        var ran = 0
        gitView.guardFiles("Pop stash", symbol: "tray.and.arrow.up", confirm: "Pop it") { ran += 1 }
        XCTAssertEqual(ran, 1, "no Agent is working: it runs at once")
        XCTAssertNil(gitView.menu)
        gitView.agentsForTesting = [workingAgent(.blocked)]
        gitView.guardFiles("Pop stash", symbol: "tray.and.arrow.up", confirm: "Pop it") { ran += 1 }
        XCTAssertEqual(ran, 1, "an Agent is blocked there: it asks first")
        XCTAssertEqual(gitView.menu?.title, "Pop stash")
        XCTAssertEqual(gitView.menu?.agents, ["Codex in work"])
        gitView.closeMenu()
        XCTAssertEqual(ran, 1)
        gitView.guardFiles("Pop stash", symbol: "tray.and.arrow.up", confirm: "Pop it") { ran += 1 }
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        XCTAssertEqual(ran, 2)
    }

    func testAGitViewMenuMovesRunsAndClosesOnItsKeys() throws {
        let gitView = GitView(windowID: "@1")
        var ran: [String] = []
        func open() {
            gitView.open(GitMenu(id: "test", title: "Test", symbol: "circle", choices: [
                GitMenu.Choice(key: "a", title: "A") { ran.append("a") },
                GitMenu.Choice(key: "b", title: "B", isEnabled: false) { ran.append("b") },
                GitMenu.Choice(key: "shift+c", title: "C", note: "The last.") { ran.append("c") },
            ]))
        }
        func key(_ name: String) throws -> Bool { gitView.handleMenuKey(try KeyTrigger(name)) }
        open()
        XCTAssertEqual(gitView.menu?.highlightedChoice?.key, "a")
        // j and ↓ skip what's disabled, and stop at the ends.
        XCTAssertTrue(try key("j"))
        XCTAssertEqual(gitView.menu?.highlightedChoice?.key, "shift+c")
        XCTAssertTrue(try key("down"))
        XCTAssertEqual(gitView.menu?.highlightedChoice?.key, "shift+c")
        XCTAssertTrue(try key("k"))
        XCTAssertTrue(try key("up"))
        XCTAssertEqual(gitView.menu?.highlightedChoice?.key, "a")
        XCTAssertTrue(try key("j"))
        XCTAssertTrue(try key("enter"))
        XCTAssertEqual(ran, ["c"])
        XCTAssertNil(gitView.menu)
        // A choice's own key runs it; a disabled one's does nothing, and goes no further.
        open()
        XCTAssertTrue(try key("b"))
        XCTAssertNotNil(gitView.menu)
        XCTAssertTrue(try key("a"))
        XCTAssertEqual(ran, ["c", "a"])
        // ⎋ and q close it and run nothing; other keys aren't the Git View's while it's open.
        for name in ["escape", "q"] {
            open()
            XCTAssertTrue(try key(name))
            XCTAssertNil(gitView.menu)
        }
        open()
        XCTAssertFalse(try key("d"))
        XCTAssertFalse(try key("cmd+b"))
        XCTAssertNotNil(gitView.menu)
        XCTAssertTrue(gitView.chooseMenu(key: "shift+c"))
        XCTAssertFalse(gitView.chooseMenu(key: "a"))
        XCTAssertEqual(ran, ["c", "a", "c"])
    }

    func testAPromptStartsWithItsTextAndSubmitsOrCancelsWithNoChange() {
        let gitView = GitView(windowID: "@1")
        var submitted: [String] = []
        func open(allowsEmpty: Bool = true) {
            gitView.open(GitPrompt(id: "test", title: "Test", symbol: "circle", initialText: "start", isSecret: true,
                                   allowsEmpty: allowsEmpty) { submitted.append($0) })
        }
        open()
        XCTAssertEqual(gitView.promptText, "start")
        XCTAssertEqual(gitView.prompt?.isSecret, true)
        gitView.closePrompt()
        XCTAssertNil(gitView.prompt)
        XCTAssertEqual(submitted, [], "cancelling submits nothing")
        open()
        gitView.promptText = "typed"
        gitView.submitPrompt()
        XCTAssertNil(gitView.prompt)
        XCTAssertEqual(submitted, ["typed"])
        gitView.submitPrompt()
        XCTAssertEqual(submitted, ["typed"], "a closed prompt submits nothing more")
        // An empty value is submitted unless the prompt wants one.
        open()
        gitView.promptText = ""
        gitView.submitPrompt()
        XCTAssertEqual(submitted, ["typed", ""])
        open(allowsEmpty: false)
        gitView.promptText = "  "
        gitView.submitPrompt()
        XCTAssertNotNil(gitView.prompt, "↩ on an empty value the prompt doesn't take leaves it open")
        XCTAssertEqual(submitted, ["typed", ""])
    }

    func testSAsksForTheStashMessageAndSOpensTheStashOptions() throws {
        let gitView = GitView(windowID: "@1")
        var changed = snapshot
        // Nothing changed: it says so and opens nothing.
        gitView.apply(changed)
        gitView.perform(.stash)
        XCTAssertNil(gitView.prompt)
        XCTAssertEqual(gitView.writeError, "Nothing to stash: the working tree is clean.")
        gitView.perform(.stashOptions)
        XCTAssertNil(gitView.menu)
        // Only an untracked file: s has nothing to take, but S can.
        changed.changes = [GitChange(index: "?", worktree: "?", path: "new.txt")]
        gitView.apply(changed)
        gitView.perform(.stash)
        XCTAssertNil(gitView.prompt)
        XCTAssertEqual(gitView.writeError, "Nothing to stash but untracked files. S stashes them too.")
        gitView.perform(.stashOptions)
        XCTAssertEqual(gitView.menu?.choices.map(\.isEnabled), [false, true, false, false, false])
        gitView.closeMenu()
        // A staged and an unstaged change: all five, in lazygit's keys.
        changed.changes = [GitChange(index: "M", worktree: "M", path: "a.swift"), GitChange(index: "?", worktree: "?", path: "new.txt")]
        gitView.apply(changed)
        gitView.perform(.stashOptions)
        XCTAssertEqual(gitView.menu?.id, "stash")
        XCTAssertEqual(gitView.menu?.choices.map(\.title), [
            "Stash all changes", "Stash all changes including untracked files", "Stash staged changes",
            "Stash unstaged changes", "Stash all changes and keep index",
        ])
        XCTAssertEqual(gitView.menu?.choices.map(\.key), ["a", "shift+u", "s", "u", "i"])
        XCTAssertEqual(gitView.menu?.choices.map(\.isEnabled), [true, true, true, true, true])
        // A choice asks for the message.
        XCTAssertTrue(gitView.chooseMenu(key: "shift+u"))
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.prompt?.id, "stash")
        XCTAssertEqual(gitView.prompt?.subject, .text("Stash all changes including untracked files"))
        XCTAssertEqual(gitView.prompt?.allowsEmpty, true)
        gitView.closePrompt()
        XCTAssertEqual(gitView.queuedWriteArguments, [], "cancelling the message stashes nothing")
        // Each choice stashes its kind, with the message typed.
        for (key, kind) in [("a", "all"), ("shift+u", "untracked"), ("s", "staged"), ("u", "unstaged"), ("i", "keepindex")] {
            gitView.perform(.stashOptions)
            XCTAssertTrue(gitView.chooseMenu(key: key), key)
            gitView.promptText = "by \(key)"
            gitView.submitPrompt()
            XCTAssertEqual(gitView.queuedWriteArguments.last, ["/repo", kind, "by \(key)"], key)
        }
        // s asks for the message of a stash of all changes, in Changes only.
        gitView.perform(.stash)
        XCTAssertEqual(gitView.prompt?.title, "Stash changes")
        XCTAssertEqual(gitView.prompt?.subject, .text("Stash all changes"))
        gitView.promptText = "my note"
        gitView.submitPrompt()
        XCTAssertNil(gitView.prompt)
        XCTAssertEqual(gitView.queuedGitWrites.last, .stash(root: "/repo", kind: .all, message: "my note"))
        gitView.perform(.tab(.history))
        gitView.perform(.stash)
        gitView.perform(.stashOptions)
        XCTAssertNil(gitView.prompt)
        XCTAssertNil(gitView.menu)
        // Only staged or only unstaged changes disable the other's option.
        gitView.perform(.tab(.changes))
        changed.changes = [GitChange(index: "A", worktree: " ", path: "a.swift")]
        gitView.apply(changed)
        gitView.perform(.stashOptions)
        XCTAssertEqual(gitView.menu?.choices.map(\.isEnabled), [true, true, true, false, true])
        gitView.closeMenu()
        changed.changes = [GitChange(index: " ", worktree: "M", path: "a.swift")]
        gitView.apply(changed)
        gitView.perform(.stashOptions)
        XCTAssertEqual(gitView.menu?.choices.map(\.isEnabled), [true, true, false, true, true])
    }

    func testCommittingWaitsForARebaseAndConcludesAMerge() {
        let gitView = GitView(windowID: "@1")
        var rebasing = snapshot
        rebasing.operation = .rebase(branch: "master", step: 1, steps: 2)
        rebasing.changes = [GitChange(index: "M", worktree: " ", path: "a.swift")]
        gitView.apply(rebasing)
        gitView.perform(.commit)
        XCTAssertFalse(gitView.isCommitOpen)
        XCTAssertEqual(gitView.writeError, GitOperation.rebase(branch: nil, step: nil, steps: nil).commitBlock)
        // Each operation that m concludes says so, and sends no one to the terminal.
        for operation in [GitOperation.rebase(branch: nil, step: nil, steps: nil), .applying(step: nil, steps: nil), .cherryPick("abc"), .revert("abc")] {
            rebasing.operation = operation
            gitView.apply(rebasing)
            gitView.perform(.commit)
            XCTAssertFalse(gitView.isCommitOpen, "\(operation)")
            XCTAssertTrue(gitView.writeError?.contains("continue it with m") == true, "\(operation): \(gitView.writeError ?? "")")
        }
        // A merge: once its conflicts are resolved, with nothing more staged.
        var merging = snapshot
        merging.operation = .merge(["f1"])
        merging.mergeMessage = "Merge branch 'feature'\n\nThe body."
        merging.changes = [GitChange(index: "U", worktree: "U", path: "a.swift")]
        gitView.apply(merging)
        gitView.perform(.commit)
        XCTAssertFalse(gitView.isCommitOpen)
        merging.changes = []
        gitView.apply(merging)
        XCTAssertEqual(merging.operationTitle, "Merging feature")
        gitView.perform(.commit)
        XCTAssertTrue(gitView.isCommitOpen)
        XCTAssertEqual(gitView.commitSummary, "Merge branch 'feature'")
        XCTAssertEqual(gitView.commitDescription, "The body.")
        // A message already written stays.
        gitView.closeCommit()
        gitView.commitSummary = "Mine"
        gitView.perform(.commit)
        XCTAssertEqual(gitView.commitSummary, "Mine")
    }

    func testAAmendsAfterAskingAndSaysWhyItCant() {
        let gitView = GitView(windowID: "@1")
        var changed = snapshot
        changed.changes = [GitChange(index: " ", worktree: "M", path: "a.swift")]
        gitView.apply(changed)
        gitView.perform(.amend)
        XCTAssertNil(gitView.menu)
        XCTAssertTrue(gitView.writeError?.contains("Nothing is staged") == true)
        changed.changes = [GitChange(index: "M", worktree: " ", path: "a.swift")]
        gitView.apply(changed)
        gitView.perform(.tab(.history))
        gitView.perform(.amend)
        XCTAssertNil(gitView.menu)
        gitView.perform(.tab(.changes))
        gitView.perform(.amend)
        XCTAssertEqual(gitView.menu?.id, "amend")
        XCTAssertEqual(gitView.menu?.title, "Amend last commit")
        XCTAssertEqual(gitView.menu?.choices.first?.note, "Are you sure you want to amend the last commit?")
        XCTAssertEqual(gitView.queuedWriteArguments, [])
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        XCTAssertEqual(gitView.queuedGitWrites, [.amend(root: changed.root)])
        // No commit, or something in progress.
        gitView.closeMenu()
        var unborn = changed
        unborn.commits = []
        gitView.apply(unborn)
        gitView.perform(.amend)
        XCTAssertNil(gitView.menu)
        XCTAssertEqual(gitView.writeError, "There is no commit to amend yet.")
        // A merge is concluded with c; the others point at m, not at the terminal.
        let busyOperations: [(GitOperation, String)] = [
            (.merge(["f1"]), "conclude it with c"), (.rebase(branch: nil, step: nil, steps: nil), "with m"),
            (.applying(step: nil, steps: nil), "with m"), (.cherryPick("abc"), "with m"), (.revert("abc"), "with m"),
        ]
        for (operation, says) in busyOperations {
            var busy = changed
            busy.operation = operation
            gitView.apply(busy)
            gitView.perform(.amend)
            XCTAssertNil(gitView.menu, "\(operation)")
            XCTAssertTrue(gitView.writeError?.contains(says) == true, "\(operation): \(gitView.writeError ?? "")")
            XCTAssertFalse(gitView.writeError?.contains("terminal") == true, "\(operation)")
        }
    }

    func testMOffersContinueSkipAndAbortWhereGitHasThem() {
        let operations: [(GitOperation, String, [String])] = [
            (.merge(["f1"]), "merge", ["c", "a"]),
            (.rebase(branch: "feature", step: 1, steps: 2), "rebase", ["c", "s", "a"]),
            (.applying(step: 1, steps: 2), "am", ["c", "s", "a"]),
            (.cherryPick("abc1234"), "cherry-pick", ["c", "s", "a"]),
            (.revert("abc1234"), "revert", ["c", "s", "a"]),
        ]
        for (operation, command, keys) in operations {
            for tab in GitTab.allCases {
                let gitView = GitView(windowID: "@1")
                var busy = snapshot
                busy.operation = operation
                gitView.apply(busy)
                gitView.perform(.tab(tab))
                gitView.perform(.operation)
                XCTAssertEqual(gitView.menu?.id, "operation", "\(operation) \(tab)")
                XCTAssertEqual(gitView.menu?.choices.map(\.key), keys, "\(operation)")
                XCTAssertEqual(gitView.menu?.choices.last?.isDestructive, true)
                XCTAssertEqual(gitView.queuedWriteArguments, [])
            }
            for (key, verb) in [("c", "continue"), ("s", "skip"), ("a", "abort")] where keys.contains(key) {
                let gitView = GitView(windowID: "@1")
                var busy = snapshot
                busy.operation = operation
                gitView.apply(busy)
                gitView.perform(.operation)
                XCTAssertTrue(gitView.chooseMenu(key: key))
                XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", command, verb]], "\(operation) \(key)")
            }
        }
    }

    func testMInBranchesOffersLazygitsFourMergesAndEachRunsTheScript() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        // Elsewhere M does nothing.
        gitView.perform(.merge)
        XCTAssertNil(gitView.menu)
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.merge)
        XCTAssertEqual(gitView.menu?.id, "merge")
        XCTAssertEqual(gitView.menu?.title, "Merge 'feature' into 'master'")
        XCTAssertEqual(gitView.menu?.choices.map(\.key), ["f", "n", "s", "u"])
        XCTAssertEqual(gitView.menu?.choices.map(\.title), [
            "Regular merge (fast-forward)", "Regular merge (with merge commit)", "Squash merge and commit",
            "Squash merge and leave uncommitted",
        ])
        XCTAssertEqual(gitView.queuedWriteArguments, [], "opening the menu merges nothing")
        gitView.closeMenu()
        for (key, kind) in [("f", "ff"), ("n", "no-ff"), ("s", "squash"), ("u", "squash-leave")] {
            gitView.perform(.merge)
            XCTAssertTrue(gitView.chooseMenu(key: key), key)
            XCTAssertEqual(gitView.queuedWriteArguments.last, ["/repo", "feature", kind, "master"], key)
        }
    }

    /// A key that cannot run now opens no menu, queues nothing, and says why.
    func testAKeyThatCannotRunNowSaysWhyAndOpensNothing() {
        let keys: [(name: String, operation: GitOperation?, commands: [GitView.Command], says: String)] = [
            ("v while a cherry-pick is in progress", .cherryPick("abc"), [.tab(.history), .copyCommit, .pasteCommits],
             "continue or abort it with m"),
            ("m with nothing in progress", nil, [.operation], "Nothing is in progress"),
            ("m during a bisect", .bisect, [.operation], "bisect"),
            ("M on the current branch", nil, [.tab(.branches), .merge], "cannot merge a branch into itself"),
            ("M while a merge is in progress", .merge(["f1"]), [.tab(.branches), .down, .merge], "in progress"),
            ("r on the current branch", nil, [.tab(.branches), .rebase], "cannot rebase a branch onto itself"),
            ("r while a rebase is in progress", .rebase(branch: "feature", step: 1, steps: 2), [.tab(.branches), .down, .rebase],
             "in progress"),
        ]
        for (name, operation, commands, says) in keys {
            var busy = snapshot
            busy.operation = operation
            let gitView = GitView(windowID: "@1")
            gitView.apply(busy)
            for command in commands { gitView.perform(command) }
            XCTAssertNil(gitView.menu, name)
            XCTAssertTrue(gitView.writeError?.contains(says) == true, "\(name): \(gitView.writeError ?? "nothing said")")
            XCTAssertEqual(gitView.queuedWriteArguments, [], name)
        }
    }

    func testRInBranchesOffersTheSimpleRebaseAndRunsTheScriptOnlyAfterTheChoice() {
        let gitView = GitView(windowID: "@1")
        gitView.apply(snapshot)
        // Elsewhere r does nothing.
        gitView.perform(.rebase)
        XCTAssertNil(gitView.menu)
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.rebase)
        XCTAssertEqual(gitView.menu?.id, "rebase")
        XCTAssertEqual(gitView.menu?.title, "Rebase 'master'")
        XCTAssertEqual(gitView.menu?.choices.map(\.key), ["s"])
        XCTAssertEqual(gitView.menu?.choices.map(\.title), ["Simple rebase onto 'feature'"])
        XCTAssertEqual(gitView.queuedWriteArguments, [], "opening the menu rebases nothing")
        XCTAssertTrue(gitView.chooseMenu(key: "s"))
        XCTAssertEqual(gitView.queuedWriteArguments, [["/repo", "feature", "master"]])
    }

    func testStagingTheLastConflictedFileAsksToContinueTheOperation() {
        var conflicted = snapshot
        conflicted.operation = .rebase(branch: "feature", step: 1, steps: 2)
        conflicted.changes = [GitChange(index: "U", worktree: "U", path: "a.swift"), GitChange(index: "U", worktree: "U", path: "b.swift")]
        let gitView = GitView(windowID: "@1")
        gitView.apply(conflicted)
        gitView.perform(.toggle)
        XCTAssertEqual(gitView.queuedWriteArguments.count, 1)
        // One file of two is staged: the other still conflicts.
        var next = conflicted
        next.changes = [GitChange(index: "M", worktree: " ", path: "a.swift"), GitChange(index: "U", worktree: "U", path: "b.swift")]
        gitView.apply(next)
        XCTAssertNil(gitView.menu)
        // The read after the last one shows no conflict.
        gitView.perform(.down)
        gitView.perform(.toggle)
        next.changes = [GitChange(index: "M", worktree: " ", path: "a.swift"), GitChange(index: "M", worktree: " ", path: "b.swift")]
        gitView.apply(next)
        XCTAssertEqual(gitView.menu?.id, "continue")
        XCTAssertEqual(gitView.menu?.choices.first?.note, "All merge conflicts resolved. Continue the rebase?")
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        XCTAssertEqual(gitView.queuedWriteArguments.last, ["/repo", "rebase", "continue"])
        // Reading again asks nothing more; ⎋ leaves it for later.
        gitView.apply(next)
        XCTAssertNil(gitView.menu)
    }

    func testTheContinuePromptIsAskedOnlyAfterStagingAndNamesTheOperation() {
        var conflicted = snapshot
        conflicted.operation = .cherryPick("abc1234")
        conflicted.changes = [GitChange(index: "U", worktree: "U", path: "a.swift")]
        let gitView = GitView(windowID: "@1")
        gitView.apply(conflicted)
        var resolved = conflicted
        resolved.changes = [GitChange(index: "M", worktree: " ", path: "a.swift")]
        // Resolved outside the Git View: nothing was staged here, so nothing asks.
        gitView.apply(resolved)
        XCTAssertNil(gitView.menu)
        gitView.apply(conflicted)
        gitView.perform(.toggle)
        gitView.apply(resolved)
        XCTAssertEqual(gitView.menu?.title, "Continue the cherry-pick?")
        gitView.closeMenu()
        XCTAssertEqual(gitView.queuedWriteArguments.count, 1)
    }

    func testTheMessageIsDroppedInAnotherRepository() {
        let gitView = GitView(windowID: "@1")
        var changed = snapshot
        changed.changes = [GitChange(index: "M", worktree: " ", path: "a.swift")]
        gitView.apply(changed)
        gitView.commitSummary = "Half written"
        gitView.apply(changed)
        XCTAssertEqual(gitView.commitSummary, "Half written")
        changed.root = "/other"
        gitView.apply(changed)
        XCTAssertEqual(gitView.commitSummary, "")
    }

    func testAFailedHeadReadDoesNotMarkAFolderOutsideARepository() {
        let store = WorkspaceStore(configStore: ConfigStore(path: "/nonexistent/muxify/config.yaml"), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: .app())
        let folder = store.homeDirectory + "/notes"
        XCTAssertNil(store.isRepository(folder))
        store.recordHeadRead(.unknown, of: folder)
        XCTAssertNil(store.isRepository(folder), "a failed or timed-out read leaves the folder unknown")
        XCTAssertNil(store.gitViewRefusal(in: folder, open: false), "an unknown folder keeps the Git button")

        store.recordHeadRead(.notRepository, of: folder)
        XCTAssertEqual(store.isRepository(folder), false)
        XCTAssertEqual(store.gitViewRefusal(in: folder, open: false), "~/notes")
        XCTAssertNil(store.gitViewRefusal(in: folder, open: true), "an open Git View can still close")
        store.recordHeadRead(.unknown, of: folder)
        XCTAssertEqual(store.isRepository(folder), false, "a failed read keeps what the folder showed")

        store.recordHeadRead(.repository(head: "main"), of: folder)
        XCTAssertEqual(store.isRepository(folder), true)
        XCTAssertNil(store.gitViewRefusal(in: folder, open: false))
        store.recordHeadRead(.unknown, of: folder)
        XCTAssertEqual(store.isRepository(folder), true)
        XCTAssertNil(store.isRepository(store.homeDirectory), "each folder has its own fact")
    }

    func testToggleGitViewWithNoWindowOpensNothingAndSaysNothing() {
        let store = WorkspaceStore(configStore: ConfigStore(path: "/nonexistent/muxify/config.yaml"), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: .app())
        store.toggleGitView()
        XCTAssertNil(store.currentGitView)
        XCTAssertNil(store.pills.shown)
        XCTAssertNil(store.gitViewRefusal)
    }

    func testEachWindowKeepsItsOwnGitView() {
        let store = WorkspaceStore(configStore: ConfigStore(path: "/nonexistent/muxify/config.yaml"), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: .app())
        let first = store.gitView(for: "@1")
        XCTAssertTrue(store.gitView(for: "@1") === first)
        XCTAssertFalse(store.gitView(for: "@2") === first)
        first.apply(snapshot)
        first.perform(.tab(.stashes))
        first.perform(.enter)
        // Another Window selected and this one again: as it was left.
        first.suspend()
        first.resume()
        XCTAssertEqual(first.tab, .stashes)
        XCTAssertEqual(first.list, .files)
        XCTAssertEqual(first.level.owner?.id, "stash:s1")
        XCTAssertEqual(store.gitView(for: "@2").tab, .changes)
    }
}

/// The Git View reads its repository again when its watcher says it changed (ADR "The Git View watches a local
/// repository and probes a remote one"), driven here through a fake watcher and a fake read.
@MainActor
final class GitViewWatchingTests: XCTestCase {
    private final class FakeWatcher: GitWatcher {
        private(set) var watched: GitWatchedRepository?
        /// What the Git View gave it to call, kept after a stop to report late.
        private(set) var report: ((RepositoryEvent.Place?) -> Void)?
        private(set) var isRunning = false

        func start(_ repository: GitWatchedRepository, changed: @escaping (RepositoryEvent.Place?) -> Void) {
            watched = repository
            report = changed
            isRunning = true
        }

        func stop() {
            watched = nil
            isRunning = false
        }

        func change(_ place: RepositoryEvent.Place? = nil) { if isRunning { report?(place) } }
    }

    private let watcher = FakeWatcher()
    private var reads = 0
    /// The parts each read read.
    private var readParts: [Set<GitView.Part>] = []
    /// When each read started, by system uptime.
    private var readStarts: [TimeInterval] = []
    /// The read running, ended by calling it.
    private var finishRead: (() -> Void)?
    /// Kept, as the store keeps its Git Views: the watcher holds it weakly.
    private var gitView: GitView?

    private var snapshot: GitSnapshot {
        var snapshot = GitSnapshot(root: "/repo", repositoryName: "repo", head: "main")
        snapshot.commonDirectory = "/repo/.git"
        return snapshot
    }

    /// A Git View as open and current: watching its repository, with reads counted and held until finished.
    private func watchingGitView() -> GitView {
        let gitView = GitView(windowID: "@1")
        gitView.watcher = watcher
        gitView.changeTiming = (settle: 0.05, spacing: 0.3)
        gitView.readAfterChange = { [unowned self] parts, done in
            reads += 1
            readParts.append(parts)
            readStarts.append(ProcessInfo.processInfo.systemUptime)
            finishRead = done
        }
        gitView.apply(snapshot)
        gitView.startWatching()
        self.gitView = gitView
        return gitView
    }

    func testItWatchesTheTopFolderAndAnOutsideCommonGitDirectory() {
        XCTAssertEqual(GitWatchedRepository(snapshot).folders, ["/repo"])
        XCTAssertEqual(GitWatchedRepository(root: "/work/linked", commonDirectory: "/repo/.git").folders,
                       ["/work/linked", "/repo/.git"])
        let gitView = watchingGitView()
        XCTAssertEqual(watcher.watched, GitWatchedRepository(root: "/repo", commonDirectory: "/repo/.git"))
        // Another repository read is watched instead.
        var linked = snapshot
        linked.root = "/work/linked"
        gitView.apply(linked)
        XCTAssertEqual(watcher.watched?.root, "/work/linked")
    }

    func testABurstOfChangesReadsOnce() {
        _ = watchingGitView()
        // Back to back, so no settle can end inside the burst on a slow machine; each change still restarts it.
        for _ in 0..<5 { watcher.change() }
        XCTAssertEqual(reads, 0, "it read before the burst settled")
        eventually("the burst started no read") { reads > 0 }
        XCTAssertEqual(reads, 1)
        finishRead?()
        // absence: the burst, read once, reads no more after the read ends.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(reads, 1)
    }

    func testOneReadRunsAtATimeAndChangesDuringItReadOnceAfterTheSpacing() {
        let spacing = 0.8
        watchingGitView().changeTiming = (settle: 0.05, spacing: spacing)
        watcher.change()
        eventually("a change started no read") { reads > 0 }
        XCTAssertEqual(reads, 1)
        watcher.change()
        watcher.change()
        // absence: the changes during the read start no second read while it runs.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(reads, 1, "a second read started while the first ran")
        finishRead?()
        eventually("the changes during the read were not read after it") { reads > 1 }
        XCTAssertEqual(reads, 2, "the changes during the read were not read after it")
        // By the times the reads started, not a spin, which a slow machine overruns past the spacing.
        XCTAssertGreaterThanOrEqual(readStarts[1] - readStarts[0], spacing - 0.001,
                                    "the next read started before the spacing since the last")
        finishRead?()
        // absence: the changes during the first read are read once, not again after the second read.
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertEqual(reads, 2)
    }

    func testTheFileWatcherReportsAFileWrittenInTheRepositoryUntilStopped() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-watch-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fileWatcher = GitFileWatcher()
        var changes = 0
        fileWatcher.start(GitWatchedRepository(root: folder.path, commonDirectory: folder.path + "/.git")) { _ in changes += 1 }
        try "one\n".write(to: folder.appendingPathComponent("a.txt"), atomically: false, encoding: .utf8)
        eventually("FSEvents reported no change") { changes > 0 }
        // Events come on the main queue, where the stop runs, so none comes after it.
        fileWatcher.stop()
        let seen = changes
        try "two\n".write(to: folder.appendingPathComponent("b.txt"), atomically: false, encoding: .utf8)
        // absence: a stopped watcher reports nothing for a write.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(changes, seen, "a stopped watcher reported a change")
    }

    /// The Git View read the repository before it subscribed, so a file written while the subscription's first probe
    /// runs, which the first event's state already holds, must still come as a change after it.
    func testTheLocalSubscriptionReportsAFileWrittenWhileItsProbeRuns() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-watch-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["init", "-q", folder.path]
        try git.run()
        git.waitUntilExit()
        XCTAssertEqual(git.terminationStatus, 0)
        var events: [RepositoryEvent] = []
        let watch = LocalRepositoryWatch(path: folder.path) { events.append($0) }
        watch.start()
        defer { watch.stop() }
        // On the main thread before the probe's result can come back to it.
        try "new\n".write(to: folder.appendingPathComponent("a.txt"), atomically: false, encoding: .utf8)
        // The first event, the probe's whole state, comes first; only a change after it reports the file. FSEvents can
        // take its time on a busy machine, so the wait is the shared one, not a short spin.
        eventually("the subscription sent no first event") { !events.isEmpty }
        XCTAssertEqual(events.first?.changed, false, "the first event is not the whole state: \(events)")
        eventually("the file written during the probe came as no change: \(events)") {
            events.dropFirst().contains(where: \.changed)
        }
    }

    /// FSEvents gives the folders whose entries changed: a change is only in the working tree when each folder is in the
    /// top folder and outside every git directory.
    func testAChangeIsOnlyInTheWorkingTreeWhenEachFolderIsOutsideEveryGitDirectory() {
        let main = GitWatchedRepository(root: "/repo", commonDirectory: "/repo/.git")
        XCTAssertEqual(main.place(of: ["/repo/", "/repo/src/"]), .workingTree)
        XCTAssertEqual(main.place(of: ["/repo/src/", "/repo/.git/"]), .gitDirectory, "the index or HEAD")
        XCTAssertEqual(main.place(of: ["/repo/.git/refs/heads/"]), .gitDirectory)
        XCTAssertEqual(main.place(of: ["/repo/vendor/lib/.git/"]), .gitDirectory, "a nested repository's git directory")
        let linked = GitWatchedRepository(root: "/work/linked", commonDirectory: "/repo/bare.git")
        XCTAssertEqual(linked.place(of: ["/work/linked/src"]), .workingTree)
        XCTAssertEqual(linked.place(of: ["/repo/bare.git/worktrees/linked/"]), .gitDirectory, "a Worktree's own git directory")
        XCTAssertEqual(linked.place(of: ["/elsewhere/"]), .gitDirectory, "a folder outside the top folder")
    }

    /// A change only in the working tree reads Changes (ADR 0122). One in a git directory, or one that does not say where,
    /// as a Host's, reads every part, and changes not yet read add up.
    func testAChangeOnlyInTheWorkingTreeReadsChangesAndAnyOtherEveryPart() {
        _ = watchingGitView()
        watcher.change(.workingTree)
        eventually("a change in the working tree started no read") { reads == 1 }
        XCTAssertEqual(readParts, [[.changes]])
        finishRead?()
        watcher.change(.workingTree)
        watcher.change(.gitDirectory)
        eventually("the changes started no read") { reads == 2 }
        XCTAssertEqual(readParts.last, GitView.Part.every, "a change in a git directory read only Changes")
        finishRead?()
        watcher.change(nil)
        eventually("a change that does not say where started no read") { reads == 3 }
        XCTAssertEqual(readParts.last, GitView.Part.every)
    }

    /// The Local subscription says where a change was, from the folders FSEvents gives: a file written in the working
    /// tree only there, and `git add`, which writes the index, in the git directory.
    func testTheLocalSubscriptionSaysWhetherAChangeWasOnlyInTheWorkingTree() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-watch-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func git(_ arguments: String...) throws {
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["-C", folder.path] + arguments
            try git.run()
            git.waitUntilExit()
            XCTAssertEqual(git.terminationStatus, 0, arguments.joined(separator: " "))
        }
        try git("init", "-q")
        var events: [RepositoryEvent] = []
        let watch = LocalRepositoryWatch(path: folder.path) { events.append($0) }
        watch.start()
        defer { watch.stop() }
        eventually("the subscription sent no first event") { !events.isEmpty }
        try "new\n".write(to: folder.appendingPathComponent("a.txt"), atomically: false, encoding: .utf8)
        eventually("a file written in the working tree came as no change only there: \(events)") {
            events.contains { $0.changed && $0.changedIn == .workingTree }
        }
        let seen = events.count
        try git("add", "a.txt")
        eventually("git add came as no change in the git directory: \(events)") {
            events.dropFirst(seen).contains { $0.changed && $0.changedIn == .gitDirectory }
        }
    }

    func testASuspendedOrClosedGitViewWatchesNothingAndIgnoresChanges() {
        let gitView = watchingGitView()
        let report = try? XCTUnwrap(watcher.report)
        watcher.change()
        gitView.suspend()
        XCTAssertFalse(watcher.isRunning, "a suspended Git View still watches")
        // A report that comes late, after the stop, reads nothing either.
        report?(nil)
        // absence: a change, and a late report after the suspend, start no read.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(reads, 0, "a change read after the suspend")
        // Resumed, it watches again; stopped, as on close, it ignores changes again.
        gitView.startWatching()
        XCTAssertTrue(watcher.isRunning)
        gitView.stopWatching()
        XCTAssertFalse(watcher.isRunning)
        report?(nil)
        // absence: a late report after the stop starts no read.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(reads, 0)
        // A Git View that never opened watches nothing.
        let other = FakeWatcher()
        let closed = GitView(windowID: "@2")
        closed.watcher = other
        closed.apply(snapshot)
        XCTAssertFalse(other.isRunning, "a Git View that never opened watches")
    }
}

/// The Git View's watcher in every Environment: the `repository` subscription through the store's link, driven by
/// fake events.
@MainActor
final class RepositoryWatcherTests: XCTestCase {
    /// The subscriptions made, each with its folder, its event handler and whether it was cancelled.
    private final class Subscription {
        let path: String
        let onEvent: (RepositoryEvent) -> Void
        var cancelled = false

        init(path: String, onEvent: @escaping (RepositoryEvent) -> Void) {
            self.path = path
            self.onEvent = onEvent
        }
    }

    private var subscriptions: [Subscription] = []
    private var changes = 0
    private var reads = 0
    /// The parts each read read.
    private var readParts: [Set<GitView.Part>] = []
    private var gitView: GitView?

    private func makeWatcher() -> RepositoryWatcher {
        RepositoryWatcher { [unowned self] path, onEvent in
            let subscription = Subscription(path: path, onEvent: onEvent)
            subscriptions.append(subscription)
            return EnvironmentSubscription { subscription.cancelled = true }
        }
    }

    private let repository = GitWatchedRepository(root: "/repo", commonDirectory: "/repo/.git")

    /// A Host's events do not say where a change was, so each reads every part; an event only in the working tree, as the
    /// Local subscription sends, reads Changes.
    func testAnEventThatDoesNotSayWhereReadsEveryPartAndOneOnlyInTheWorkingTreeReadsChanges() {
        let gitView = GitView(windowID: "@1")
        self.gitView = gitView
        gitView.watcher = makeWatcher()
        gitView.changeTiming = (settle: 0.01, spacing: 0.01)
        gitView.readAfterChange = { [unowned self] parts, done in
            reads += 1
            readParts.append(parts)
            done()
        }
        var snapshot = GitSnapshot(root: "/repo", repositoryName: "repo", head: "main")
        snapshot.commonDirectory = "/repo/.git"
        gitView.apply(snapshot)
        gitView.startWatching()
        subscriptions[0].onEvent(RepositoryEvent(head: "main", repository: true, changed: false))
        subscriptions[0].onEvent(RepositoryEvent(head: "main", repository: true, changed: true))
        eventually("a Host's change started no read") { reads == 1 }
        XCTAssertEqual(readParts, [GitView.Part.every])
        subscriptions[0].onEvent(RepositoryEvent(head: "main", repository: true, changed: true, changedIn: .workingTree))
        eventually("a change in the working tree started no read") { reads == 2 }
        XCTAssertEqual(readParts.last, [.changes])
        subscriptions[0].onEvent(RepositoryEvent(head: "main", repository: true, changed: true, changedIn: .gitDirectory))
        eventually("a change in the git directory started no read") { reads == 3 }
        XCTAssertEqual(readParts.last, GitView.Part.every)
    }

    /// The first event is the subscription's own probe, which comes after the Git View's read: it reports a change that
    /// can be anywhere.
    func testTheFirstEventReportsAChangeAnywhereAndEachChangeReports() {
        let watcher = makeWatcher()
        var places: [RepositoryEvent.Place?] = []
        watcher.start(repository) { places.append($0) }
        XCTAssertEqual(subscriptions.map(\.path), ["/repo"], "it does not subscribe to the repository's top folder")
        subscriptions[0].onEvent(RepositoryEvent(head: "main", repository: true, changed: false, changedIn: .workingTree))
        XCTAssertEqual(places, [nil], "the first event reported no change that can be anywhere")
        subscriptions[0].onEvent(RepositoryEvent(head: "main", repository: true, changed: true, changedIn: .workingTree))
        subscriptions[0].onEvent(RepositoryEvent(head: "feature", repository: true, changed: true))
        XCTAssertEqual(places, [nil, .workingTree, nil])
        // The same repository again keeps its subscription; another one replaces it.
        watcher.start(repository) { _ in self.changes += 1 }
        XCTAssertEqual(subscriptions.count, 1)
        watcher.start(GitWatchedRepository(root: "/other", commonDirectory: "/other/.git")) { _ in self.changes += 1 }
        XCTAssertEqual(subscriptions.map(\.path), ["/repo", "/other"])
        XCTAssertTrue(subscriptions[0].cancelled)
        watcher.stop()
        XCTAssertTrue(subscriptions[1].cancelled, "a stopped watcher keeps its subscription")
        subscriptions[1].onEvent(RepositoryEvent(head: "main", repository: true, changed: true))
        XCTAssertEqual(changes, 0, "a stopped watcher reported a change")
    }

    /// The Git View subscribes after it read the repository. A file written between that read and the subscription's
    /// first probe is in the probe, so no event tells of it. The Git View must still read it, through the Host Server's
    /// watch and through the Local Environment's alike.
    func testAFileWrittenBetweenTheReadAndTheFirstProbeIsRead() throws {
        // The Host Server's watch, whose 2-second probe and git directory watch do not see a new untracked file before
        // the test's wait ends: only its first probe can.
        let host: RepositoryWatcher.Watch = { path, onEvent in
            let watch = MuxifyCore.RepositoryWatch(path: path, probeInterval: 600) { event in
                DispatchQueue.main.async { onEvent(event) }
            }
            watch.start()
            return EnvironmentSubscription { watch.stop() }
        }
        let local: RepositoryWatcher.Watch = { path, onEvent in
            let watch = LocalRepositoryWatch(path: path, onEvent: onEvent)
            watch.start()
            return EnvironmentSubscription { watch.stop() }
        }
        for (name, watch) in [("Host", host), ("Local", local)] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-watch-" + UUID().uuidString)
                .resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["init", "-q", folder.path]
            try git.run()
            git.waitUntilExit()
            XCTAssertEqual(git.terminationStatus, 0)

            let gitView = GitView(windowID: "@1")
            self.gitView = gitView
            gitView.watcher = RepositoryWatcher(watch)
            gitView.changeTiming = (settle: 0.01, spacing: 0.01)
            var parts: [Set<GitView.Part>] = []
            gitView.readAfterChange = { read, done in
                parts.append(read)
                done()
            }
            var snapshot = GitSnapshot(root: folder.path, repositoryName: folder.lastPathComponent, head: "main")
            snapshot.commonDirectory = folder.path + "/.git"
            gitView.apply(snapshot)
            try "new\n".write(to: folder.appendingPathComponent("a.txt"), atomically: false, encoding: .utf8)
            gitView.startWatching()
            eventually("\(name): the file written before the first probe started no read") { !parts.isEmpty }
            XCTAssertEqual(parts.first, GitView.Part.every, name)
            gitView.stopWatching()
        }
    }

    func testAnOpenGitViewReadsWhenTheRepositoryChangesAndASuspendedOneSubscribesToNothing() {
        let gitView = GitView(windowID: "@1")
        self.gitView = gitView
        gitView.watcher = makeWatcher()
        gitView.changeTiming = (settle: 0.01, spacing: 0.01)
        gitView.readAfterChange = { [unowned self] parts, done in
            reads += 1
            readParts.append(parts)
            done()
        }
        // Closed, it subscribes to nothing.
        var snapshot = GitSnapshot(root: "/repo", repositoryName: "repo", head: "main")
        snapshot.commonDirectory = "/repo/.git"
        gitView.apply(snapshot)
        XCTAssertTrue(subscriptions.isEmpty, "a Git View that never opened subscribes")
        gitView.startWatching()
        XCTAssertEqual(subscriptions.count, 1)
        // The first event, the subscription's own probe, reads once: a change before it gives no event.
        subscriptions[0].onEvent(RepositoryEvent(head: "main", repository: true, changed: false))
        eventually("the first event started no read") { reads > 0 }
        XCTAssertEqual(reads, 1, "the first event started no read")
        subscriptions[0].onEvent(RepositoryEvent(head: "main", repository: true, changed: true))
        eventually("a change started no read") { reads > 1 }
        XCTAssertEqual(reads, 2, "a change started no read")
        gitView.suspend()
        XCTAssertTrue(subscriptions[0].cancelled, "a suspended Git View keeps its subscription")
    }
}

extension GitView {
    /// The writes waiting or running, by the arguments their scripts take.
    var queuedWriteArguments: [[String]] {
        queuedWrites.map { command in
            switch command {
            case .git(let write): write.script.arguments
            case .network(let network, _, _): network.script.arguments
            }
        }
    }

    /// The git writes waiting or running. Two writes can take the same arguments, such as a discard of everything and of
    /// only the unstaged changes, so a test that must tell them apart compares these.
    var queuedGitWrites: [GitWrite] {
        queuedWrites.compactMap { command in
            if case .git(let write) = command { write } else { nil }
        }
    }

    /// The network commands started, by the arguments their scripts take.
    var networkArguments: [[String]] { networkCommands.map(\.script.arguments) }
}

/// The Git View reads its repository in parts (ADR 0122): its frame draws before any read answers, each pane fills as
/// its part arrives, and a part that fails says so in its own pane. Driven through the store and a fake Host link whose
/// reads wait until the test answers them.
@MainActor
final class GitViewPartsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        // A read the store applies asks whether the app is active.
        _ = NSApplication.shared
    }

    override func tearDown() {
        endHeldReads()
        super.tearDown()
    }

    /// A read the test left waiting ends, as the link's would when its App Window closes.
    private func endHeldReads() {
        held.values.forEach { $0.resume(throwing: TmuxError.notReady) }
        held = [:]
        pulling?.resume(throwing: TmuxError.notReady)
        pulling = nil
    }

    /// A pull that waits until the test ends it.
    private var pulling: CheckedContinuation<String, Error>?
    /// What a read after `openAndRead` answers, by the read's case name. A read not named here answers as at the open.
    private var later: [String: Result<GitAnswer, Error>] = [:]

    /// The reads waiting for an answer, by their case's name.
    private var held: [String: CheckedContinuation<GitAnswer, Error>] = [:]
    /// When the Git View opened, by system uptime.
    private var opened: TimeInterval = 0
    /// What the link's repository probe answers; nil, as a Host's link, which does not probe.
    private var probe: RepositoryProbe?

    private let changes = GitChangesPart(root: "/repo", repositoryName: "repo", commonDirectory: "/repo/.git", head: "feature",
                                         changes: [GitChange(index: " ", worktree: "M", path: "a.txt", additions: 1, deletions: 0)])
    private let branches = GitBranchesPart(
        branches: [GitBranch(name: "feature", sha: "f1", isHead: true, upstream: "origin/feature", track: "ahead 1", date: nil, worktreePath: nil),
                   GitBranch(name: "main", sha: "m1", isHead: false, upstream: nil, track: "", date: nil, worktreePath: nil)],
        mainBranch: "main", comparison: GitComparison(base: "origin/feature", ahead: 1, behind: 0))
    private let history = GitLog(commits: [GitCommit(sha: "f1f1f1f1", author: "Me", date: Date(timeIntervalSince1970: 0), tags: [],
                                                     subject: "Feature")])
    private let stashes = GitStashesPart(stashes: [GitStash(ref: "stash@{0}", sha: "s1s1s1s1", date: Date(timeIntervalSince1970: 0),
                                                            message: "On feature: wip")])

    /// What `status` reads, for a server without `git-parts`: the four parts, with another change than the Changes part's,
    /// as a read of another moment would have.
    private var status: GitSnapshot {
        var snapshot = GitSnapshot(changes)
        snapshot.changes = [GitChange(index: "?", worktree: "?", path: "b.txt", additions: 2, deletions: 0)]
        snapshot.branchesPart = branches
        snapshot.log = history
        snapshot.stashesPart = stashes
        return snapshot
    }

    /// The answer of each part's read, by the read's case name.
    private var answers: [String: GitAnswer] {
        ["changes": .changes(changes), "branches": .branches(branches), "history": .log(history), "stashes": .stashes(stashes)]
    }

    /// A Git View opened on `/repo`, whose header last read HEAD `main`, with its reads held. `config` is the text of its
    /// Config file; nil is no file.
    private func openGitView(features: EnvironmentFeatures = .all, config: String? = nil) -> (WorkspaceStore, FakeEnvironmentLink, GitView) {
        let link = FakeEnvironmentLink(isOnThisMac: false, features: features)
        link.gitAnswer = { [unowned self] read in
            try await withCheckedThrowingContinuation { self.held[read.name] = $0 }
        }
        link.probeAnswer = { [unowned self] _ in self.probe }
        var path = "/nonexistent/muxify/config.yaml"
        if let config {
            path = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-git-view-\(UUID().uuidString).yaml").path
            try? config.write(toFile: path, atomically: true, encoding: .utf8)
            addTeardownBlock { [path] in try? FileManager.default.removeItem(atPath: path) }
        }
        let store = WorkspaceStore(configStore: ConfigStore(path: path), defaults: isolatedDefaults(),
                                   visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        let tty = "/dev/ttys042"
        link.send(.snapshot(TmuxSnapshot(windows: [.fixture(path: "/repo")], clients: [TmuxClient(tty: tty, sessionID: "$1", windowID: "@1")],
                                         panes: [], serverRunning: true, serverID: "test", ownClientTTY: tty)))
        store.recordHeadRead(.repository(head: "main"), of: "/repo")
        let gitView = store.gitView(for: "@1")
        opened = ProcessInfo.processInfo.systemUptime
        gitView.open()
        return (store, link, gitView)
    }

    private func answer(_ name: String, with result: Result<GitAnswer, Error>) async {
        await eventually("no \(name) read waits") { self.held[name] != nil }
        held.removeValue(forKey: name)?.resume(with: result)
    }

    /// A Git View opened with its four parts read, HEAD tracking `origin/feature` one commit ahead, whose reads after that
    /// answer at once: by `later`, else as at the open. The open's diff read still waits.
    private func openAndRead() async -> (WorkspaceStore, FakeEnvironmentLink, GitView) {
        let (store, link, gitView) = openGitView()
        var tracked = changes
        tracked.upstream = "origin/feature"
        tracked.ahead = 1
        let opened = answers.merging(["changes": .changes(tracked), "log": .log(history), "divergence": .divergence(GitDivergence())]) { $1 }
        for name in ["changes", "branches", "history", "stashes"] { await answer(name, with: .success(opened[name]!)) }
        await eventually("the parts did not show") { [GitList.changes, .branches, .history, .stashes].allSatisfy(gitView.isRead) }
        link.gitAnswer = { [unowned self] read in try (self.later[read.name] ?? .success(opened[read.name] ?? .text(""))).get() }
        return (store, link, gitView)
    }

    /// The Branches part with the toolbar's ↑ and ↓ counts against the upstream.
    private func countedBranches(ahead: Int, behind: Int) -> GitBranchesPart {
        var part = branches
        part.comparison = GitComparison(base: "origin/feature", ahead: ahead, behind: behind)
        return part
    }

    private func texts(_ gitView: GitView, _ list: GitList) -> [String] {
        gitView.rows(for: GitView.Level(list: list)).map(\.id)
    }

    /// The rows each tab shows once its part is read.
    private let shown: [GitList: [String]] = [.changes: ["change:a.txt"], .branches: ["branch:feature", "branch:main"],
                                              .history: ["commit:f1f1f1f1"], .stashes: ["stash:s1s1s1s1"]]
    private let lists: [String: GitList] = ["changes": .changes, "branches": .branches, "history": .history, "stashes": .stashes]

    func testTheFrameDrawsBeforeAnyReadAnswersAndAWaitingPaneSaysReadingOnlyAfter200ms() async {
        let (store, link, gitView) = openGitView()
        defer { withExtendedLifetime(store) {} }
        XCTAssertTrue(gitView.isOpen)
        XCTAssertNil(gitView.error, "the Git View shows its frame, not a placeholder")
        XCTAssertNil(gitView.snapshot, "no read has answered")
        XCTAssertEqual(gitView.head, "main", "the toolbar shows the header's last HEAD of the folder")
        XCTAssertEqual(texts(gitView, .changes), [], "a waiting pane is blank")
        XCTAssertEqual(texts(gitView, .branches), [])

        await eventually("a waiting pane never said Reading…") { self.texts(gitView, .changes) == ["note:Reading…"] }
        XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - opened, 0.2, "Reading… showed before 200 ms")
        XCTAssertEqual(texts(gitView, .branches), ["note:Reading…"])
        await eventually("the parts were not read side by side") { self.held.keys.sorted() == ["branches", "changes", "history", "stashes"] }
        XCTAssertEqual(link.gitReads, [.changes(folder: "/repo"), .branches(folder: "/repo"), .history(folder: "/repo"), .stashes(folder: "/repo")])
        XCTAssertFalse(link.gitReads.contains(.status(folder: "/repo")), "a server with git-parts was sent status")

        // Changes arrives first: its pane, and HEAD, are the Changes part's; the other panes still wait.
        await answer("changes", with: .success(.changes(changes)))
        await eventually("Changes did not show its part") { self.texts(gitView, .changes).contains("change:a.txt") }
        XCTAssertEqual(gitView.head, "feature")
        XCTAssertEqual(texts(gitView, .branches), ["note:Reading…"])
        XCTAssertTrue(gitView.isReading, "the toolbar stopped saying Reading… while parts still read")
        for name in ["branches", "history", "stashes"] { await answer(name, with: .success(answers[name]!)) }
        await eventually("Branches did not show its part") { self.texts(gitView, .branches) == ["branch:feature", "branch:main"] }
        XCTAssertFalse(gitView.isReading)
    }

    /// Each tab draws from its own part as it arrives, in whatever order the parts answer, and the snapshot that the
    /// toolbar and the writes read holds every part once all are read.
    func testThePartsArriveInAnyOrderAndEachTabDrawsFromItsOwn() async {
        for order in [["stashes", "history", "branches", "changes"], ["history", "changes", "stashes", "branches"],
                      ["branches", "stashes", "changes", "history"]] {
            let (store, _, gitView) = openGitView()
            defer { withExtendedLifetime(store) {} }
            var arrived: [String] = []
            for name in order {
                await answer(name, with: .success(answers[name]!))
                arrived.append(name)
                let list = lists[name]!
                await eventually("\(name) did not draw after \(arrived)") { self.texts(gitView, list) == self.shown[list] }
                for (other, otherList) in lists where !arrived.contains(other) {
                    XCTAssertFalse(gitView.isRead(otherList), "\(other) shows before its part arrived, after \(arrived)")
                    XCTAssertFalse(texts(gitView, otherList).contains { $0.hasPrefix("change:") || $0.hasPrefix("branch:") ||
                                       $0.hasPrefix("commit:") || $0.hasPrefix("stash:") }, "\(other) after \(arrived)")
                }
                XCTAssertEqual(gitView.branchesPart.value?.comparison != nil, arrived.contains("branches"),
                               "the toolbar's comparison does not follow the Branches part, after \(arrived)")
                XCTAssertEqual(gitView.snapshot != nil, arrived.contains("changes"), "the snapshot waits for the Changes part's root")
            }
            XCTAssertEqual(gitView.snapshot, status.withChanges(changes.changes), "the snapshot does not hold every part, in \(order)")
            XCTAssertNil(gitView.error)
            gitView.close()
            endHeldReads()
        }
    }

    func testAFailedPartSaysWhyInItsOwnPaneAndTheOthersStillShow() async {
        let (store, _, gitView) = openGitView()
        defer { withExtendedLifetime(store) {} }
        await answer("changes", with: .failure(TmuxError.timedOut))
        for name in ["branches", "history", "stashes"] { await answer(name, with: .success(answers[name]!)) }
        await eventually("Branches did not show its part") { self.texts(gitView, .branches) == ["branch:feature", "branch:main"] }
        XCTAssertEqual(texts(gitView, .history), ["commit:f1f1f1f1"])
        XCTAssertEqual(texts(gitView, .changes), ["note:git took too long to answer."])
        XCTAssertNil(gitView.error, "one part failed, yet the Git View shows only the failure")
        XCTAssertFalse(gitView.isRead(.changes))
        XCTAssertNil(gitView.snapshot, "a snapshot without the Changes part's root")
    }

    func testAFolderInNoRepositorySaysSoAsItDidBefore() async {
        let (store, _, gitView) = openGitView()
        defer { withExtendedLifetime(store) {} }
        let message = "Not a git repository: /repo"
        for name in ["changes", "branches", "history"] { await answer(name, with: .failure(GitViewError(message: message))) }
        await eventually("Changes did not say why") { self.texts(gitView, .changes) == ["note:" + message] }
        XCTAssertNil(gitView.error, "the Git View gave up while Stashes still read")
        await answer("stashes", with: .failure(GitViewError(message: message)))
        await eventually("the Git View did not say the folder is in no repository") { gitView.error == message }
    }

    func testChangesAndItsDiffComeFromTheChangesReadAndTheOtherPartsNeverReadItAgain() async {
        let (store, link, gitView) = openGitView()
        defer { withExtendedLifetime(store) {} }
        await answer("changes", with: .success(.changes(changes)))
        await answer("change", with: .success(.text("\n\u{1E}unstaged\ndiff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1,2 @@\n one\n+two\n")))
        await eventually("the first diff did not show") { gitView.content?.id == gitView.request()?.id && gitView.content != nil }
        XCTAssertEqual(gitView.level.selection, "change:a.txt", "Changes opens on the Changes part's first change")

        for name in ["branches", "history", "stashes"] { await answer(name, with: .success(answers[name]!)) }
        await eventually("Branches did not show its part") { self.texts(gitView, .branches) == ["branch:feature", "branch:main"] }
        XCTAssertEqual(texts(gitView, .changes).filter { $0.hasPrefix("change:") }, ["change:a.txt"])
        XCTAssertEqual(gitView.snapshot?.changes.map(\.path), ["a.txt"])
        XCTAssertEqual(gitView.snapshot?.branches.map(\.name), ["feature", "main"])
        let diffs = await settled("the diff's reads did not settle") { link.gitReads.filter { $0.name == "change" } }
        XCTAssertEqual(diffs.count, 1, "another part read the diff again")
    }

    /// History can arrive before the Changes part's root: its commit's diff is read once the root is known.
    func testACommitsDiffWaitsForTheRootThatTheChangesPartReads() async {
        let (store, link, gitView) = openGitView()
        defer { withExtendedLifetime(store) {} }
        gitView.perform(.tab(.history))
        await answer("history", with: .success(.log(history)))
        await eventually("History did not draw") { self.texts(gitView, .history) == ["commit:f1f1f1f1"] }
        XCTAssertNil(gitView.request(), "a diff read before the root is known")
        await answer("changes", with: .success(.changes(changes)))
        await eventually("the commit's diff was not read once the root was known") { link.gitReads.contains(.commit(root: "/repo", sha: "f1f1f1f1")) }
    }

    func testAHostServerWithoutGitPartsIsSentStatusAloneAndEveryPartComesFromIt() async {
        let (store, link, gitView) = openGitView(features: [.topics, .git, .worktrees])
        defer { withExtendedLifetime(store) {} }
        var read = status
        read.branches[1].behind = 2
        await answer("status", with: .success(.snapshot(read)))
        await eventually("Changes did not show status's changes") { self.texts(gitView, .changes).contains("change:b.txt") }
        XCTAssertEqual(texts(gitView, .branches), ["branch:feature", "branch:main"])
        XCTAssertEqual(texts(gitView, .history), ["commit:f1f1f1f1"])
        XCTAssertEqual(texts(gitView, .stashes), ["stash:s1s1s1s1"])
        XCTAssertEqual(link.gitReads.first, .status(folder: "/repo"))
        XCTAssertEqual(gitView.head, "feature")
        XCTAssertEqual(gitView.snapshot, read)
        XCTAssertFalse(gitView.isReading)
        // status answers the later reads too: the untracked file's lines, and in Branches each branch against HEAD.
        XCTAssertEqual(lineCounts(gitView), ["b.txt": "2"])
        gitView.perform(.tab(.branches))
        XCTAssertEqual(aheadBehind(gitView), ["feature": "0 0", "main": "0 2"])
        let reads = await settled("the reads did not settle") { link.gitReads }
        XCTAssertFalse(reads.contains { $0.capability == .gitParts }, "a server without git-parts was sent a part or a later read")
    }

    /// The line counts of each file the list shows, `-` for none.
    private func lineCounts(_ gitView: GitView) -> [String: String] {
        Dictionary(uniqueKeysWithValues: gitView.rows(for: GitView.Level(list: .changes)).compactMap { row in
            guard case .change(let change)? = row.item else { return nil }
            return (change.path, change.additions.map(String.init) ?? "-")
        })
    }

    /// Each branch's ahead and behind HEAD as Branches lists it: `0 2`.
    private func aheadBehind(_ gitView: GitView) -> [String: String] {
        Dictionary(uniqueKeysWithValues: gitView.rows(for: GitView.Level(list: .branches)).compactMap { row in
            guard case .branch(let branch)? = row.item else { return nil }
            return (branch.name, "\(branch.ahead) \(branch.behind)")
        })
    }

    /// Untracked files list at once without their line counts, which a later read sent once Changes has drawn answers.
    /// A Changes part read again keeps the last counts of the untracked files it still lists until the next counts answer;
    /// a tracked file's counts are always its Changes part's.
    func testUntrackedLineCountsFollowChangesAndAReadAgainKeepsTheLastOnesOfTheFilesStillListed() async {
        let (store, link, gitView) = openGitView()
        defer { withExtendedLifetime(store) {} }
        func untracked(_ path: String) -> GitChange { GitChange(index: "?", worktree: "?", path: path, deletions: 0) }
        var listed = changes
        listed.changes += [untracked("b.txt"), untracked("c.txt")]
        await eventually("the parts were not read") { self.held.keys.sorted() == ["branches", "changes", "history", "stashes"] }
        await answer("changes", with: .success(.changes(listed)))
        await eventually("Changes did not draw its untracked files at once") {
            self.lineCounts(gitView) == ["a.txt": "1", "b.txt": "-", "c.txt": "-"]
        }
        await eventually("the counts were not read once Changes drew") { self.held["untracked"] != nil }
        XCTAssertEqual(link.gitReads.filter { $0.name == "untracked" }, [.untracked(folder: "/repo")])
        XCTAssertEqual(lineCounts(gitView), ["a.txt": "1", "b.txt": "-", "c.txt": "-"], "counts showed before their read answered")
        await answer("untracked", with: .success(.untracked(GitUntrackedLines(lines: ["b.txt": 3, "c.txt": 5]))))
        await eventually("the counts did not show") { self.lineCounts(gitView) == ["a.txt": "1", "b.txt": "3", "c.txt": "5"] }
        XCTAssertEqual(gitView.snapshot?.changes.map(\.additions), [1, 3, 5], "the snapshot does not hold the counts")

        // Read again: c.txt is gone, d.txt is new, and a.txt has another count, from its Changes part.
        for name in ["branches", "history", "stashes", "change"] {
            await answer(name, with: .success(answers[name] ?? .text("")))
        }
        gitView.refresh()
        var again = listed
        again.changes = [GitChange(index: " ", worktree: "M", path: "a.txt", additions: 4, deletions: 0), untracked("b.txt"),
                         untracked("d.txt")]
        await answer("changes", with: .success(.changes(again)))
        await eventually("Changes read again did not keep b.txt's last count") {
            self.lineCounts(gitView) == ["a.txt": "4", "b.txt": "3", "d.txt": "-"]
        }
        await answer("untracked", with: .success(.untracked(GitUntrackedLines(lines: ["b.txt": 6, "d.txt": 2]))))
        await eventually("the next counts did not show") { self.lineCounts(gitView) == ["a.txt": "4", "b.txt": "6", "d.txt": "2"] }
        XCTAssertEqual(link.gitReads.filter { $0.name == "untracked" }.count, 2)
    }

    /// Each branch's ahead and behind HEAD is a later read, sent only while Branches is shown: when it is selected, and
    /// when its part is read again while it shows. A Branches part read again keeps the last ones until it answers.
    /// Each write in the Git View's command set names the parts it reads again (ADR 0122).
    func testEachWriteNamesThePartsItReadsAgain() {
        let changes: Set<GitView.Part> = [.changes], committed: Set<GitView.Part> = [.changes, .history, .branches]
        let stashed: Set<GitView.Part> = [.changes, .stashes], every = GitView.Part.every
        let writes: [(GitWrite, Set<GitView.Part>)] = [
            (.stage(root: "/r", paths: ["a"]), changes), (.unstage(root: "/r", paths: ["a"]), changes),
            (.discard(root: "/r", paths: ["a"]), changes), (.discardUnstaged(root: "/r", paths: ["a"]), changes),
            (.applyPatch(root: "/r", mode: .discard, patch: "", newFiles: []), changes),
            (.commit(root: "/r", message: "m"), committed), (.amend(root: "/r"), committed),
            (.stash(root: "/r", kind: .all, message: ""), stashed),
            (.stashEntry(root: "/r", action: .pop, ref: "stash@{0}", sha: "s"), stashed),
            (.merge(root: "/r", branch: "b", kind: .fastForward, into: "main"), every), (.rebase(root: "/r", onto: "b", head: "main"), every),
            (.operation(root: "/r", command: .merge, step: .abort), every), (.cherryPick(root: "/r", commits: ["c"]), every),
            (.reset(root: "/r", kind: .hard, target: "c"), every), (.resetWorkingTree(root: "/r", option: .nuke), every),
            (.renameBranch(root: "/r", branch: "b", name: "n"), every), (.deleteBranch(root: "/r", branch: "b", force: false), every),
            (.checkout(root: "/r", kind: .branch, target: "b", autostash: false, base: nil), every),
            (.openEditor(root: "/r", command: "vi"), every),
        ]
        for (write, parts) in writes { XCTAssertEqual(GitView.WriteCommand.git(write).parts, parts, write.action) }
        for network in [GitNetwork.fetch(root: "/r"), .push(root: "/r", mode: .plain, remote: "", branch: ""),
                        .pull(root: "/r", mode: .plain, remote: "", branch: ""), .deleteRemoteBranch(root: "/r", branch: "b")] {
            XCTAssertEqual(GitView.WriteCommand.network(network, activity: "", cancelled: "").parts, every, network.action)
        }
    }

    /// After a write, the Git View reads again only the parts it can change: unstaging Changes; amending Changes, History
    /// and Branches; applying a stash Changes and Stashes; a checkout every part.
    func testAWriteReadsAgainOnlyThePartsItCanChange() async {
        let (store, link, gitView) = openGitView()
        defer { withExtendedLifetime(store) {} }
        var staged = changes
        staged.changes = [GitChange(index: "M", worktree: " ", path: "a.txt", additions: 1, deletions: 0)]
        let answers = self.answers.merging(["changes": .changes(staged)]) { $1 }
        for name in ["changes", "branches", "history", "stashes"] { await answer(name, with: .success(answers[name]!)) }
        await answer("change", with: .success(.text("")))
        link.gitAnswer = { read in answers[read.name] ?? .text("") }
        link.gitWriteAnswer = { _ in "" }
        func partsRead(after write: () -> Void) async -> [String] {
            let before = link.gitReads.count
            write()
            let reads = await settled("the reads after the write did not settle") { link.gitReads }
            return reads.dropFirst(before).map(\.name).filter { self.lists.keys.contains($0) }.sorted()
        }
        // Space on a staged file unstages it.
        let unstaged = await partsRead { gitView.perform(.toggle) }
        XCTAssertEqual(link.gitWrites, [.unstage(root: "/repo", paths: ["a.txt"])])
        XCTAssertEqual(unstaged, ["changes"])
        let amended = await partsRead {
            gitView.perform(.amend)
            XCTAssertTrue(gitView.chooseMenu(key: "y"))
        }
        XCTAssertEqual(link.gitWrites.last, .amend(root: "/repo"))
        XCTAssertEqual(amended, ["branches", "changes", "history"])
        let applied = await partsRead {
            gitView.perform(.tab(.stashes))
            gitView.perform(.toggle)
            XCTAssertTrue(gitView.chooseMenu(key: "y"))
        }
        XCTAssertEqual(link.gitWrites.last, .stashEntry(root: "/repo", action: .apply, ref: "stash@{0}", sha: "s1s1s1s1"))
        XCTAssertEqual(applied, ["changes", "stashes"])
        let checkedOut = await partsRead {
            gitView.perform(.tab(.branches))
            gitView.perform(.down)
            gitView.perform(.toggle)
        }
        XCTAssertEqual(link.gitWrites.last, .checkout(root: "/repo", kind: .branch, target: "main", autostash: false, base: nil))
        XCTAssertEqual(checkedOut, ["branches", "changes", "history", "stashes"])
    }

    /// With `editor_in_window: false`, `e` runs the editor command in the repository with the file and its first changed
    /// line, and opens no Window: the Git View stays open, with no error.
    func testEWithEditorInWindowOffRunsTheEditorWithTheFileAndLineAndOpensNoWindow() async {
        let (store, link, gitView) = openGitView(config: "git_view:\n  editor: 'ed {file} {line}'\n  editor_in_window: false\n")
        defer { withExtendedLifetime(store) {} }
        for name in ["changes", "branches", "history", "stashes"] { await answer(name, with: .success(answers[name]!)) }
        link.gitWriteAnswer = { _ in "" }
        await answer("change", with: .success(.text("\n\u{1E}unstaged\ndiff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,2 @@\n one\n-two\n+TWO\n")))
        await eventually("the diff did not show") { gitView.editorTarget?.line == 2 }
        let commands = link.commands
        gitView.perform(.edit)
        await answer("fileExists", with: .success(.text("present")))
        await eventually("e ran no editor") { !link.gitWrites.isEmpty }
        XCTAssertEqual(link.gitWrites, [.openEditor(root: "/repo", command: "ed '/repo/a.txt' 2")])
        XCTAssertEqual(link.commands, commands, "e sent tmux a command, as a new Window")
        XCTAssertTrue(gitView.isOpen)
        XCTAssertNil(gitView.writeError)
    }

    func testABranchThatGitRefusesToDeleteAsNotMergedAsksToForceAndYForceDeletesIt() async {
        let (store, link, gitView) = await openAndRead()
        defer { withExtendedLifetime(store) {} }
        link.gitWriteAnswer = { write in
            // As GitWriter reports git's refusal of a branch that is not merged.
            if case .deleteBranch(_, _, false) = write { throw TmuxError.failed(status: 1, stderr: GitWrites.branchNotMergedMarker) }
            return ""
        }
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.discard)
        XCTAssertTrue(gitView.chooseMenu(key: "c"))
        await eventually("git's refusal did not ask to force the delete") { gitView.menu?.id == "force-delete-branch" }
        XCTAssertEqual(link.gitWrites, [.deleteBranch(root: "/repo", branch: "main", force: false)])
        XCTAssertNil(gitView.writeError)
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        await eventually("y did not force the delete") { link.gitWrites.count == 2 }
        XCTAssertEqual(link.gitWrites.last, .deleteBranch(root: "/repo", branch: "main", force: true))
    }

    func testAMergeThatSucceedsShowsAPillThatNamesTheBranch() async {
        let (store, link, gitView) = await openAndRead()
        defer { withExtendedLifetime(store) {} }
        link.gitWriteAnswer = { _ in "" }
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.merge)
        XCTAssertTrue(gitView.chooseMenu(key: "f"))
        await eventually("the merge showed no Pill") { store.pills.shown != nil }
        XCTAssertEqual(link.gitWrites, [.merge(root: "/repo", branch: "main", kind: .fastForward, into: "feature")])
        XCTAssertEqual(store.pills.shown?.kind, .confirmation)
        XCTAssertEqual(store.pills.shown?.title, "Merged")
        XCTAssertEqual(store.pills.shown?.value, "main")
    }

    func testACherryPickThatSucceedsForgetsTheCopiedCommits() async {
        let (store, link, gitView) = await openAndRead()
        defer { withExtendedLifetime(store) {} }
        link.gitWriteAnswer = { _ in "" }
        gitView.perform(.tab(.history))
        gitView.perform(.copyCommit)
        XCTAssertEqual(gitView.copiedCommits, ["f1f1f1f1"])
        gitView.perform(.pasteCommits)
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        await eventually("the paste did not forget the copied commits") { gitView.copiedCommits.isEmpty }
        XCTAssertEqual(link.gitWrites, [.cherryPick(root: "/repo", commits: ["f1f1f1f1"])])
        XCTAssertNil(gitView.writeError)
    }

    /// The toolbar's ↑ and ↓ counts are the Branches part's comparison, which a push or a fetch reads again.
    func testAPushOrAFetchReadsTheBranchesAgainAndTheCountsFollow() async {
        let (store, link, gitView) = await openAndRead()
        defer { withExtendedLifetime(store) {} }
        link.gitNetworkAnswer = { _, _ in "" }
        XCTAssertEqual(gitView.branchesPart.value?.comparison, GitComparison(base: "origin/feature", ahead: 1, behind: 0))
        // P pushes the commit that was ahead.
        later["branches"] = .success(.branches(countedBranches(ahead: 0, behind: 0)))
        gitView.perform(.push)
        await eventually("the counts did not follow the push") {
            gitView.branchesPart.value?.comparison == GitComparison(base: "origin/feature", ahead: 0, behind: 0)
        }
        XCTAssertEqual(gitView.networkCommands, [.push(root: "/repo", mode: .plain, remote: "", branch: "")])
        XCTAssertEqual(gitView.networkActivity, [])
        // f in Changes fetches a commit that the remote has.
        later["branches"] = .success(.branches(countedBranches(ahead: 0, behind: 1)))
        gitView.perform(.fetch)
        await eventually("the counts did not follow the fetch") {
            gitView.branchesPart.value?.comparison == GitComparison(base: "origin/feature", ahead: 0, behind: 1)
        }
        XCTAssertEqual(gitView.networkCommands.last, .fetch(root: "/repo"))
        XCTAssertNil(gitView.writeError)
    }

    func testAPullHoldsTheWritesBehindItInTheQueueWhileTheToolbarSaysPulling() async {
        let (store, link, gitView) = await openAndRead()
        defer { withExtendedLifetime(store) {} }
        link.gitWriteAnswer = { _ in "" }
        link.gitNetworkAnswer = { [unowned self] _, _ in try await withCheckedThrowingContinuation { self.pulling = $0 } }
        gitView.perform(.pull)
        await eventually("the pull did not start") { self.pulling != nil }
        XCTAssertEqual(gitView.networkCommands, [.pull(root: "/repo", mode: .plain, remote: "", branch: "")])
        XCTAssertEqual(gitView.networkActivity, [GitView.pulling])
        // Space stages a.txt, which waits behind the pull.
        gitView.perform(.toggle)
        XCTAssertEqual(gitView.queuedGitWrites, [.stage(root: "/repo", paths: ["a.txt"])])
        XCTAssertEqual(link.gitWrites, [])
        pulling?.resume(returning: "")
        pulling = nil
        await eventually("the staging did not run after the pull") { link.gitWrites == [.stage(root: "/repo", paths: ["a.txt"])] }
        XCTAssertEqual(gitView.networkActivity, [])
    }

    func testOOnABranchSaysWhyItOpensNoPageAndOOnACommitOpensItsPageAndClosesThePopup() async {
        let (store, _, gitView) = await openAndRead()
        defer { withExtendedLifetime(store) {} }
        let browser = store.browser(for: "@1")
        gitView.perform(.tab(.branches))
        let failures: [(answer: Result<GitAnswer, Error>, says: String)] = [
            // The upstream read refuses a branch with no upstream.
            (.failure(TmuxError.failed(status: 1, stderr: GitHosting.Failure.noUpstream.message)),
             "Cannot open a pull request for a branch with no upstream"),
            (.success(.remote(GitRemote(url: "git@git.nobody.test:owner/repo.git", branch: "feature"))), "Unsupported git service"),
            (.success(.remote(GitRemote(url: "git@github.com", branch: "feature"))), "Failed to parse repo information from url"),
        ]
        for (answer, says) in failures {
            later["upstream"] = answer
            gitView.perform(.openPage)
            await eventually("o did not say: \(says)") { gitView.writeError == says }
        }
        XCTAssertEqual(browser.stored.tabURLs, [], "o opened a page")
        XCTAssertTrue(gitView.isOpen, "o closed the Git View")
        // In History, the commit's page on origin.
        gitView.perform(.tab(.history))
        later["origin"] = .success(.remote(GitRemote(url: "git@github.com:owner/repo.git")))
        gitView.perform(.openPage)
        await eventually("o did not open the commit's page") { browser.stored.tabURLs == ["https://github.com/owner/repo/commit/f1f1f1f1"] }
        XCTAssertFalse(gitView.isOpen, "the popup Git View stays over the page")
    }

    /// d on `main`, which tracks `origin/main`, after R reads the branches again. The menu offers the remote choices, and
    /// the choice `key` asks before it deletes anything.
    private func askToDeleteTheRemoteOfMain(_ key: String, choices: [String]) async -> (WorkspaceStore, FakeEnvironmentLink, GitView) {
        let (store, link, gitView) = await openAndRead()
        link.gitWriteAnswer = { _ in "" }
        link.gitNetworkAnswer = { _, _ in "" }
        var tracked = branches
        tracked.branches[1] = GitBranch(name: "main", sha: "m1", isHead: false, upstream: "origin/main", track: "", date: nil,
                                        worktreePath: nil)
        later["branches"] = .success(.branches(tracked))
        gitView.perform(.refresh)
        await eventually("R did not read the upstream of main") { gitView.branchesPart.value?.branches.last?.upstream == "origin/main" }
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        gitView.perform(.discard)
        XCTAssertEqual(gitView.menu?.id, "delete-branch")
        XCTAssertEqual(gitView.menu?.choices.map(\.key), choices)
        XCTAssertTrue(gitView.chooseMenu(key: key))
        XCTAssertEqual(gitView.menu?.id, "delete-remote-branch", "\(key) did not ask before the remote delete")
        XCTAssertEqual(gitView.menu?.choices.map(\.key), ["y"])
        XCTAssertEqual(gitView.networkCommands, [], "the confirmation deleted the remote branch before y")
        return (store, link, gitView)
    }

    func testRDeletesTheRemoteBranchAfterAskingAndKeepsTheLocalOne() async {
        let (store, link, gitView) = await askToDeleteTheRemoteOfMain("r", choices: ["c", "r", "b"])
        defer { withExtendedLifetime(store) {} }
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        await eventually("y did not delete the remote branch") { !gitView.networkCommands.isEmpty }
        XCTAssertEqual(gitView.networkCommands, [.deleteRemoteBranch(root: "/repo", branch: "main")])
        await eventually("the remote delete did not finish") { gitView.networkActivity.isEmpty }
        XCTAssertEqual(link.gitWrites, [], "r deleted the local branch")
        XCTAssertNil(gitView.writeError)
    }

    func testBDeletesTheRemoteBranchAndThenTheLocalOne() async {
        let (store, link, gitView) = await askToDeleteTheRemoteOfMain("b", choices: ["c", "r", "b"])
        defer { withExtendedLifetime(store) {} }
        XCTAssertTrue(gitView.chooseMenu(key: "y"))
        await eventually("y did not delete the local branch after the remote one") { !link.gitWrites.isEmpty }
        XCTAssertEqual(gitView.networkCommands, [.deleteRemoteBranch(root: "/repo", branch: "main")])
        XCTAssertEqual(link.gitWrites, [.deleteBranch(root: "/repo", branch: "main", force: false)])
        XCTAssertNil(gitView.writeError)
    }

    func testEOnAFileThatIsGoneSaysSoAndOpensNothing() async {
        let (store, link, gitView) = await openAndRead()
        defer { withExtendedLifetime(store) {} }
        link.gitWriteAnswer = { _ in "" }
        await answer("change", with: .success(.text("")))
        later["fileExists"] = .success(.text("missing"))
        let commands = link.commands
        gitView.perform(.edit)
        await eventually("e did not say the file is gone") { gitView.writeError != nil }
        XCTAssertEqual(gitView.writeError, "a.txt is no longer in the working tree.")
        XCTAssertEqual(link.commands, commands, "e opened a Window for a missing file")
        XCTAssertEqual(link.gitWrites, [], "e ran the editor on a missing file")
    }

    func testEWithEditorInWindowOffSaysWhatTheFailedEditorCommandWrote() async {
        let (store, link, gitView) = openGitView(config: "git_view:\n  editor: 'ed {file}'\n  editor_in_window: false\n")
        defer { withExtendedLifetime(store) {} }
        for name in ["changes", "branches", "history", "stashes"] { await answer(name, with: .success(answers[name]!)) }
        link.gitWriteAnswer = { _ in throw TmuxError.failed(status: 3, stderr: "no editor /repo/a.txt") }
        await answer("change", with: .success(.text("")))
        gitView.perform(.edit)
        await answer("fileExists", with: .success(.text("present")))
        await eventually("the Git View did not say the editor failed") { gitView.writeError != nil }
        XCTAssertEqual(gitView.writeError, "no editor /repo/a.txt")
        XCTAssertTrue(gitView.isOpen)
    }

    func testODoesNothingInChanges() async {
        let (store, link, gitView) = await openAndRead()
        defer { withExtendedLifetime(store) {} }
        let browser = store.browser(for: "@1")
        later["upstream"] = .success(.remote(GitRemote(url: "git@github.com:owner/repo.git", branch: "feature")))
        let reads = link.gitReads.count
        gitView.perform(.openPage)
        let after = await settled("the reads after o did not settle") { link.gitReads }
        XCTAssertEqual(after.dropFirst(reads).map(\.name), [], "o read for a page in Changes")
        XCTAssertEqual(browser.stored.tabURLs, [], "o opened a page in Changes")
        XCTAssertNil(gitView.writeError)
        XCTAssertTrue(gitView.isOpen)
    }

    /// The 10-second timer and app activation run the repository probe, and read every part only when it differs from the
    /// last probe, which ran beside the open's read (ADR 0122).
    func testTheTimerReadsAgainOnlyWhenTheRepositoryProbeChanged() async {
        probe = RepositoryProbe(head: .repository(head: "feature"), fingerprint: "1")
        let (store, link, gitView) = openGitView()
        defer { withExtendedLifetime(store) {} }
        for name in ["changes", "branches", "history", "stashes", "change"] {
            await answer(name, with: .success(answers[name] ?? .text("")))
        }
        await eventually("the open did not probe its folder") { link.probedRepositories == ["/repo"] }
        let read = await settled("the open's reads did not settle") { link.gitReads }.count
        gitView.readIfProbeChanged()
        await eventually("the timer did not probe") { link.probedRepositories.count == 2 }
        let unchanged = await settled("the reads did not settle") { link.gitReads }
        XCTAssertEqual(unchanged.count, read, "an unchanged repository was read again: \(unchanged.dropFirst(read))")
        probe?.fingerprint = "2"
        gitView.readIfProbeChanged()
        await eventually("a changed repository was not read again") {
            self.held.keys.sorted() == ["branches", "changes", "history", "stashes"]
        }
    }

    /// On a Host the server's `repository` subscription probes every 2 s, so the timer and app activation send nothing.
    func testOnAHostTheTimerSendsNothing() async {
        let (store, link, gitView) = openGitView()
        defer { withExtendedLifetime(store) {} }
        for name in ["changes", "branches", "history", "stashes", "change"] {
            await answer(name, with: .success(answers[name] ?? .text("")))
        }
        let read = await settled("the open's reads did not settle") { link.gitReads }.count
        gitView.readIfProbeChanged()
        let after = await settled("the reads did not settle") { link.gitReads }
        XCTAssertEqual(after.count, read, "the timer read a Host's repository: \(after.dropFirst(read))")
    }

    func testEachBranchAgainstHEADIsReadOnlyWhileBranchesIsShown() async {
        let (store, link, gitView) = openGitView()
        defer { withExtendedLifetime(store) {} }
        for name in ["changes", "branches", "history", "stashes", "change"] {
            await answer(name, with: .success(answers[name] ?? .text("")))
        }
        // Branches read again while Changes is shown.
        gitView.refresh()
        for name in ["changes", "branches", "history", "stashes"] { await answer(name, with: .success(answers[name]!)) }
        await eventually("Branches did not show its part") { self.aheadBehind(gitView) == ["feature": "0 0", "main": "0 0"] }
        let whileChanges = await settled("the reads did not settle") { link.gitReads.filter { $0.name == "divergence" } }
        XCTAssertEqual(whileChanges, [], "each branch against HEAD was read while Changes was shown")

        gitView.perform(.tab(.branches))
        await eventually("selecting Branches did not read each branch against HEAD") { self.held["divergence"] != nil }
        XCTAssertEqual(aheadBehind(gitView), ["feature": "0 0", "main": "0 0"])
        await answer("divergence", with: .success(.divergence(GitDivergence(branches: ["main": .init(ahead: 0, behind: 2)]))))
        await eventually("the ↑↓ tags did not show") { self.aheadBehind(gitView) == ["feature": "0 0", "main": "0 2"] }

        gitView.refresh()
        await answer("branches", with: .success(.branches(branches)))
        await eventually("the Branches part read again while shown did not read each branch against HEAD") {
            self.held["divergence"] != nil
        }
        XCTAssertEqual(aheadBehind(gitView), ["feature": "0 0", "main": "0 2"], "the tags went while they were read again")
        await answer("divergence", with: .success(.divergence(GitDivergence(branches: ["main": .init(ahead: 1, behind: 2)]))))
        await eventually("the next tags did not show") { self.aheadBehind(gitView) == ["feature": "0 0", "main": "1 2"] }
        XCTAssertEqual(link.gitReads.filter { $0.name == "divergence" }, [.divergence(folder: "/repo"), .divergence(folder: "/repo")])
    }
}

/// The Git Views of one Environment share what they read (ADR 0122): one opens on what any Git View of its repository last
/// read, in another Window or App Window, then reads every part again. Driven through stores that share the app's reads,
/// each with a fake Host link that answers at once, or holds its reads while `holds` is set.
@MainActor
final class GitViewSharedReadsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        // A read the store applies asks whether the app is active.
        _ = NSApplication.shared
    }

    override func tearDown() {
        holds = false
        release()
        super.tearDown()
    }

    /// What every App Window's Git Views read, as the app makes it once.
    private let caches = GitReadCaches()
    /// Reads wait for `release` while set; else they answer at once.
    private var holds = false
    private var held: [(link: FakeEnvironmentLink, read: GitRead, continuation: CheckedContinuation<GitAnswer, Error>)] = []

    private static func changes(_ root: String, _ path: String) -> GitChangesPart {
        GitChangesPart(root: root, repositoryName: "repo", commonDirectory: "/repo/.git", head: "feature",
                       changes: [GitChange(index: " ", worktree: "M", path: path, additions: 1, deletions: 0)])
    }

    /// Two Worktrees of one repository, `/repo` and `/wt`, with a change each; `/other` is another repository.
    private var changesByFolder = ["/repo": changes("/repo", "a.txt"), "/wt": changes("/wt", "b.txt"),
                                   "/other": GitChangesPart(root: "/other", repositoryName: "other", commonDirectory: "/other/.git",
                                                            head: "main")]
    private var branches = GitBranchesPart(branches: [
        GitBranch(name: "feature", sha: "f1", isHead: true, upstream: nil, track: "", date: nil, worktreePath: nil),
        GitBranch(name: "main", sha: "m1", isHead: false, upstream: nil, track: "", date: nil, worktreePath: nil),
    ], mainBranch: "main")
    private let history = GitLog(commits: [GitCommit(sha: "f1f1f1f1", author: "Me", date: Date(timeIntervalSince1970: 0), tags: [],
                                                     subject: "Feature")])
    private let stashes = GitStashesPart(stashes: [GitStash(ref: "stash@{0}", sha: "s1s1s1s1", date: Date(timeIntervalSince1970: 0),
                                                            message: "On feature: wip")])

    private func answer(_ read: GitRead) -> GitAnswer {
        switch read {
        case .changes(let folder): .changes(changesByFolder[folder]!)
        case .branches: .branches(branches)
        case .history: .log(history)
        case .stashes: .stashes(stashes)
        default: .text("")
        }
    }

    /// Answers the reads held, every link's or one link's, with what the test now answers.
    private func release(_ link: FakeEnvironmentLink? = nil) {
        let waiting = held.filter { link == nil || $0.link === link }
        held.removeAll { link == nil || $0.link === link }
        for (_, read, continuation) in waiting { continuation.resume(returning: answer(read)) }
    }

    /// A branch the first reads lack.
    private let fix = GitBranch(name: "fix", sha: "x1", isHead: false, upstream: nil, track: "", date: nil, worktreePath: nil)

    private let windows: [TmuxWindow] = [.fixture(id: "@1", path: "/repo"), .fixture(id: "@2", index: 1, path: "/repo"),
                                         .fixture(id: "@3", index: 2, path: "/wt"), .fixture(id: "@4", index: 3, path: "/other")]

    /// An App Window on the Window, whose Git Views use the app's reads.
    private func appWindow(on window: String) -> (WorkspaceStore, FakeEnvironmentLink) {
        let link = FakeEnvironmentLink(isOnThisMac: false)
        link.gitAnswer = { [unowned self, unowned link] read in
            guard self.holds else { return self.answer(read) }
            return try await withCheckedThrowingContinuation { self.held.append((link, read, $0)) }
        }
        let store = WorkspaceStore(configStore: ConfigStore(path: "/nonexistent/muxify/config.yaml"), defaults: isolatedDefaults(),
                                   visitStore: isolatedVisits(), gitReads: caches, links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        sendClient(on: window, link)
        return (store, link)
    }

    /// The link's snapshot, with the App Window's client on the Window.
    private func sendClient(on window: String, _ link: FakeEnvironmentLink) {
        let tty = "/dev/ttys042"
        link.send(.snapshot(TmuxSnapshot(windows: windows, clients: [TmuxClient(tty: tty, sessionID: "$1", windowID: window)],
                                         panes: [], serverRunning: true, serverID: "test", ownClientTTY: tty)))
    }

    private func select(_ window: String, in store: WorkspaceStore, _ link: FakeEnvironmentLink) async {
        sendClient(on: window, link)
        await eventually("\(window) did not become the Location") { store.selectedWindowID == window }
    }

    private func texts(_ gitView: GitView, _ list: GitList) -> [String] {
        gitView.rows(for: GitView.Level(list: list)).map(\.id)
    }

    /// A Git View opened, and every part it read shown.
    private func openRead(_ window: String, in store: WorkspaceStore) async -> GitView {
        let gitView = store.gitView(for: window)
        gitView.open()
        await eventually("\(window)'s Git View did not read its parts") {
            gitView.changesPart.value != nil && gitView.branchesPart.value != nil && gitView.historyPart.value != nil
                && gitView.stashesPart.value != nil
        }
        return gitView
    }

    private func partReads(_ link: FakeEnvironmentLink) -> [String] {
        link.gitReads.map(\.name).filter { ["changes", "branches", "history", "stashes"].contains($0) }
    }

    func testASecondGitViewOfTheRepositoryOpensOnTheFirstOnesPartsThenReadsEveryPartAgain() async {
        let (store, link) = appWindow(on: "@1")
        _ = await openRead("@1", in: store)

        // Another Window of the same repository: its parts show before any of its reads answers.
        holds = true
        await select("@2", in: store, link)
        let readsBefore = partReads(link).count
        let second = store.gitView(for: "@2")
        second.open()
        XCTAssertEqual(texts(second, .changes), ["change:a.txt"], "Changes did not show the first Git View's part at once")
        XCTAssertEqual(texts(second, .branches), ["branch:feature", "branch:main"])
        XCTAssertEqual(texts(second, .history), ["commit:f1f1f1f1"])
        XCTAssertEqual(texts(second, .stashes), ["stash:s1s1s1s1"])
        XCTAssertEqual(second.head, "feature")
        await eventually("the second Git View did not read every part again") { self.partReads(link).count == readsBefore + 4 }
        XCTAssertEqual(Set(partReads(link).suffix(4)), ["changes", "branches", "history", "stashes"])

        // Another App Window of the same Environment, on the same repository.
        let (otherStore, otherLink) = appWindow(on: "@1")
        let third = otherStore.gitView(for: "@1")
        third.open()
        XCTAssertEqual(texts(third, .changes), ["change:a.txt"], "another App Window did not open on the shared parts")
        XCTAssertEqual(texts(third, .branches), ["branch:feature", "branch:main"])
        XCTAssertEqual(texts(third, .stashes), ["stash:s1s1s1s1"])
        await eventually("the other App Window did not read every part again") { self.partReads(otherLink).count == 4 }

        // A newer read replaces the part, and the other Git View open on the Worktree shows it while its own read waits.
        branches.branches.insert(fix, at: 1)
        release(link)
        await eventually("the newer Branches did not show in the Git View open on the Worktree") {
            self.texts(third, .branches) == ["branch:feature", "branch:fix", "branch:main"]
        }
        withExtendedLifetime((store, otherStore)) {}
    }

    func testTheWorktreesOfARepositoryShareBranchesAndEachKeepsItsOwnChanges() async {
        let (store, link) = appWindow(on: "@1")
        let first = await openRead("@1", in: store)
        await select("@3", in: store, link)
        let second = await openRead("@3", in: store)
        XCTAssertEqual(texts(second, .changes), ["change:b.txt"])

        // The first Worktree reads a new branch.
        holds = true
        await select("@1", in: store, link)
        XCTAssertEqual(texts(first, .changes), ["change:a.txt"], "a Worktree showed another one's Changes")
        await eventually("the first Worktree did not read again") { self.held.filter { $0.read.name == "branches" }.count == 1 }
        branches.branches.insert(fix, at: 1)
        release()
        await eventually("the first Worktree did not read the new branch") {
            self.texts(first, .branches) == ["branch:feature", "branch:fix", "branch:main"]
        }

        // The second shows it before its own reads answer, with its own Changes.
        await select("@3", in: store, link)
        XCTAssertEqual(texts(second, .branches), ["branch:feature", "branch:fix", "branch:main"], "Branches is not shared by the Worktrees")
        XCTAssertEqual(texts(second, .changes), ["change:b.txt"], "a Worktree showed another one's Changes")
        XCTAssertEqual(second.snapshot?.root, "/wt")
        withExtendedLifetime(store) {}
    }

    func testAnAppWindowsReadsGoWhenItsLinkIsMadeAgainAndAnotherOnesStay() async {
        let (store, _) = appWindow(on: "@1")
        let gitView = await openRead("@1", in: store)
        await eventually("the first diff was not kept") { gitView.content != nil }
        let (otherStore, _) = appWindow(on: "@4")
        _ = await openRead("@4", in: otherStore)
        let reads = caches.cache(for: nil)
        let repository = GitReadCache.Location(changesByFolder["/repo"]!), other = GitReadCache.Location(changesByFolder["/other"]!)
        let diff = "/repo\n\(gitView.request()?.id ?? "")"
        XCTAssertEqual(reads.location(of: "/repo"), repository)
        XCTAssertNotNil(reads.parts(at: repository).branches)
        XCTAssertNotNil(reads.diff(diff), "the change's diff was not kept")

        store.reattach()
        XCTAssertNil(reads.location(of: "/repo"), "the App Window's reads stayed when its link was made again")
        let parts = reads.parts(at: repository)
        XCTAssertNil(parts.changes)
        XCTAssertNil(parts.branches)
        XCTAssertNil(parts.history)
        XCTAssertNil(parts.stashes)
        XCTAssertNil(reads.diff(diff))
        XCTAssertEqual(reads.location(of: "/other"), other, "another App Window's reads went")
        XCTAssertEqual(reads.parts(at: other).changes?.root, "/other")
        withExtendedLifetime((store, otherStore)) {}
    }

    func testTheReadsKeepEightRepositoriesAndAboutAHundredDiffsTheLeastRecentlyUsedGoingFirst() {
        let reads = GitReadCache(), gitView = GitView(windowID: "@1")
        func location(_ index: Int) -> GitReadCache.Location {
            GitReadCache.Location(GitChangesPart(root: "/r\(index)", repositoryName: "r\(index)", commonDirectory: "/r\(index)/.git",
                                                 head: "main"))
        }
        func keep(_ index: Int) {
            reads.keep(.init(changes: GitChangesPart(root: "/r\(index)", repositoryName: "r\(index)", head: "main"),
                             branches: GitBranchesPart()), at: location(index), for: "/r\(index)", from: gitView)
        }
        func content(_ id: String) -> GitView.Content {
            GitView.Content(id: id, header: .stash(stashes.stashes[0]), output: "", patch: GitPatch.parse(""), theme: nil)
        }
        for index in 1...8 { keep(index) }
        reads.keep(content("stash:s1"), as: "r1 diff", in: "/r1/.git", from: nil)
        reads.keep(GitLog(commits: []), of: branches.branches[1], in: "/r1/.git", from: gitView)
        XCTAssertNotNil(reads.parts(at: location(1)).changes, "used: the second repository is now the least recently used")
        keep(9)
        XCTAssertNil(reads.parts(at: location(2)).changes, "nine repositories were kept")
        XCTAssertNil(reads.location(of: "/r2"))
        for index in [1] + Array(3...9) {
            XCTAssertNotNil(reads.location(of: "/r\(index)"), "repository \(index) went before the least recently used")
        }
        keep(10)
        XCTAssertNil(reads.location(of: "/r3"))
        for index in 4...8 { _ = reads.parts(at: location(index)) }
        keep(11)
        XCTAssertNil(reads.parts(at: location(1)).changes, "the least recently used repository stayed")
        XCTAssertNil(reads.diff("r1 diff"), "a repository's diffs stayed after it went")
        XCTAssertNil(reads.branchLog(of: "main", in: "/r1/.git"), "a repository's branches' histories stayed after it went")

        for index in 0..<GitReadCache.diffLimit { reads.keep(content("commit:\(index)"), as: "diff \(index)", in: "/r9/.git", from: nil) }
        XCTAssertNotNil(reads.diff("diff 0"), "used: the second diff is now the least recently used")
        reads.keep(content("commit:new"), as: "diff new", in: "/r9/.git", from: nil)
        XCTAssertNil(reads.diff("diff 1"), "more diffs were kept than the limit")
        XCTAssertEqual(reads.diff("diff 0")?.id, "commit:0")
        XCTAssertEqual(reads.diff("diff new")?.id, "commit:new")
        for index in 2..<GitReadCache.diffLimit { XCTAssertNotNil(reads.diff("diff \(index)"), "diff \(index) went first") }
    }
}

/// Moving between items never waits on a timer or a stale read: a move reads its diff at once and stops the read of the
/// last one, and a diff its Environment's Git Views keep shows at once.
@MainActor
final class GitViewNavigationTests: XCTestCase {
    override func setUp() {
        super.setUp()
        // A read the store applies asks whether the app is active.
        _ = NSApplication.shared
    }

    override func tearDown() {
        // A read the test left waiting ends, as the link's would when its App Window closes.
        for waiting in held { waiting.continuation.resume(throwing: TmuxError.notReady) }
        held = []
        for part in styling { part.resume() }
        styling = []
        super.tearDown()
    }

    /// The reads waiting for an answer, in the order they were sent.
    private var held: [(read: GitRead, continuation: CheckedContinuation<GitAnswer, Error>)] = []
    /// The reads whose task was cancelled, in order.
    private var stopped: [GitRead] = []
    /// The parts of a diff past its first screen waiting to be highlighted, after `holdStyling`.
    private var styling: [CheckedContinuation<Void, Never>] = []
    /// How many times the highlighting of a diff was stopped while a part waited.
    private var stylingStops = 0

    private let changes = GitChangesPart(root: "/repo", repositoryName: "repo", commonDirectory: "/repo/.git", head: "feature",
                                         changes: [GitChange(index: " ", worktree: "M", path: "a.txt", additions: 1, deletions: 0),
                                                   GitChange(index: " ", worktree: "M", path: "b.txt", additions: 1, deletions: 0)])
    private let branches = GitBranchesPart(branches: [
        GitBranch(name: "feature", sha: "f1", isHead: true, upstream: nil, track: "", date: nil, worktreePath: nil),
        GitBranch(name: "main", sha: "m1", isHead: false, upstream: nil, track: "", date: nil, worktreePath: nil),
    ], mainBranch: "main")
    private let history = GitLog(commits: [GitCommit(sha: "f1f1f1f1", author: "Me", date: Date(timeIntervalSince1970: 0), tags: [],
                                                     subject: "Feature")])

    private func diff(of path: String) -> GitRead {
        .change(root: "/repo", path: path, from: nil, context: 3, groups: [.unstaged])
    }

    /// What git prints for a change's diff that adds `lines` after a line `one`.
    private func patch(_ path: String, adding lines: [String]) -> String {
        "\n\u{1E}unstaged\ndiff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n@@ -1 +1,\(lines.count + 1) @@\n one\n"
            + lines.map { "+\($0)\n" }.joined()
    }

    /// A Git View opened on `/repo` with its four parts read; every other read waits.
    private func openGitView() async -> (WorkspaceStore, FakeEnvironmentLink, GitView) {
        let link = FakeEnvironmentLink(isOnThisMac: false)
        link.gitAnswer = { [unowned self] read in
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { self.held.append((read, $0)) }
            } onCancel: { [unowned self] in
                // The Git View cancels on the main thread.
                MainActor.assumeIsolated { self.stopped.append(read) }
            }
        }
        let store = WorkspaceStore(configStore: ConfigStore(path: "/nonexistent/muxify/config.yaml"), defaults: isolatedDefaults(),
                                   visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        let tty = "/dev/ttys042"
        link.send(.snapshot(TmuxSnapshot(windows: [.fixture(path: "/repo")], clients: [TmuxClient(tty: tty, sessionID: "$1", windowID: "@1")],
                                         panes: [], serverRunning: true, serverID: "test", ownClientTTY: tty)))
        let gitView = store.gitView(for: "@1")
        gitView.open()
        await answer(.changes(folder: "/repo"), with: .changes(changes))
        await answer(.branches(folder: "/repo"), with: .branches(branches))
        await answer(.history(folder: "/repo"), with: .log(history))
        await answer(.stashes(folder: "/repo"), with: .stashes(GitStashesPart()))
        await eventually("the parts did not show") {
            gitView.changesPart.value != nil && gitView.branchesPart.value != nil && gitView.historyPart.value != nil
                && gitView.stashesPart.value != nil
        }
        return (store, link, gitView)
    }

    /// Answers the first read held that is `read`, once it waits.
    private func answer(_ read: GitRead, with answer: GitAnswer) async {
        await eventually("no \(read) waits") { self.held.contains { $0.read == read } }
        guard let index = held.firstIndex(where: { $0.read == read }) else { return }
        held.remove(at: index).continuation.resume(returning: answer)
    }

    /// Runs what waits for the main actor, and no timer: a read sent in the same turn as a key is sent by then.
    private func yields(until done: () -> Bool) async {
        for _ in 0..<50 where !done() { await Task.yield() }
    }

    /// What git prints for a change's diff of `hunks` hunks, each of a line `one` and 50 added lines, with `extra` added
    /// to the last.
    private func bigPatch(_ path: String, hunks: Int, extra: [String] = []) -> String {
        "\n\u{1E}unstaged\ndiff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n" + (0..<hunks).map { hunk in
            let lines = (0..<50).map { "line \(hunk).\($0)" } + (hunk == hunks - 1 ? extra : [])
            return "@@ -\(hunk * 100 + 1) +\(hunk * 100 + 1),\(lines.count + 1) @@\n one\n" + lines.map { "+\($0)\n" }.joined()
        }.joined()
    }

    /// Whether each line of the diff shown is highlighted, from the top; `hunk` picks one hunk's.
    private func styledLines(_ gitView: GitView, hunk: Int? = nil) -> [Bool] {
        gitView.diffRows.compactMap { row in
            guard hunk == nil || row.hunk == hunk, case .line(let line) = row.kind else { return nil }
            return line.styled != nil
        }
    }

    /// Each row of the diff shown: its id, and its line's numbers and text as shown, which set its height and wrapping.
    private func rowsShown(_ gitView: GitView) -> [String] {
        gitView.diffRows.map { row in
            guard case .line(let line) = row.kind else { return "\(row.id)" }
            return "\(row.id) \(line.old ?? 0) \(line.new ?? 0) \(line.shown)"
        }
    }

    /// Holds each part of a diff past its first screen until `styleNextPart`, and counts the stops of one held.
    private func holdStyling(_ gitView: GitView) {
        gitView.beforeStyling = { [unowned self] in
            await withTaskCancellationHandler {
                await withCheckedContinuation { self.styling.append($0) }
            } onCancel: { [unowned self] in
                // The Git View stops it on the main thread.
                MainActor.assumeIsolated { self.stylingStops += 1 }
            }
        }
    }

    /// Lets the next part of the diff be highlighted, once it waits.
    private func styleNextPart() async {
        await eventually("no part of the diff waits to be highlighted") { !self.styling.isEmpty }
        styling.removeFirst().resume()
    }

    func testABigDiffShowsOnceItsFirstScreenIsHighlightedThenTheRestInOrderAndTheStoreKeepsItWhole() async throws {
        let (store, _, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        holdStyling(gitView)
        let big = bigPatch("a.txt", hunks: 60)
        await answer(diff(of: "a.txt"), with: .text(big))
        await eventually("the big diff did not show") { gitView.content?.output == big }
        let key = "/repo\n" + (gitView.request()?.id ?? "")

        // The rows of the first screen, and of a screen below, are highlighted; the rest show plain.
        var styled = styledLines(gitView)
        XCTAssertEqual(styled.count, 60 * 51)
        let first = styled.prefix { $0 }.count
        XCTAssertGreaterThan(first, 0, "the first screen was not highlighted before the diff showed")
        XCTAssertLessThan(first, 200, "more than the first screen was highlighted before the diff showed")
        XCTAssertFalse(styled.dropFirst(first).contains(true), "a line past the first screen was highlighted before the diff showed")
        XCTAssertNil(gitView.sharedReads.diff(key), "the store kept a diff not yet fully highlighted")
        let plain = rowsShown(gitView)

        // Each part highlights the next lines from the top.
        var parts = 0
        while styled.contains(false) {
            await styleNextPart()
            let before = styled.prefix { $0 }.count
            await eventually("the next part was not highlighted") { self.styledLines(gitView).prefix { $0 }.count > before }
            styled = styledLines(gitView)
            XCTAssertFalse(styled.drop { $0 }.contains(true), "a part was highlighted out of order")
            parts += 1
        }
        XCTAssertGreaterThan(parts, 1, "the rest was highlighted in one part")
        XCTAssertEqual(rowsShown(gitView), plain, "a row's id, numbers or text changed when its colors arrived")
        let kept = try XCTUnwrap(gitView.sharedReads.diff(key), "the store did not keep the fully highlighted diff")
        XCTAssertTrue(kept.patch.files.allSatisfy { $0.hunks.allSatisfy { $0.styledContext != nil && $0.lines.allSatisfy { $0.styled != nil } } },
                      "the store kept a diff not fully highlighted")
    }

    func testADiffReadAgainHighlightsFirstTheScreenWhereItKeptItsPlace() async {
        let (store, _, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        let big = bigPatch("a.txt", hunks: 60)
        await answer(diff(of: "a.txt"), with: .text(big))
        await eventually("the big diff was not highlighted") { gitView.content?.output == big && !self.styledLines(gitView).contains(false) }

        // Down at the 41st hunk, the change is read again, and git prints one more line.
        let place = gitView.diffRows.first { $0.isHunk && $0.hunk == 40 }?.id
        gitView.scrollRow = place
        holdStyling(gitView)
        gitView.refresh([.changes])
        await answer(.changes(folder: "/repo"), with: .changes(changes))
        let newer = bigPatch("a.txt", hunks: 60, extra: ["more"])
        await answer(diff(of: "a.txt"), with: .text(newer))
        await eventually("the diff read again did not show") { gitView.content?.output == newer }
        XCTAssertEqual(gitView.scrollRow, place, "the diff read again did not keep its place")
        XCTAssertTrue(styledLines(gitView, hunk: 40).prefix(10).allSatisfy { $0 }, "the screen at the kept place was not highlighted first")
        XCTAssertFalse(styledLines(gitView, hunk: 0).contains(true), "the top of the diff was highlighted before the kept place")
    }

    func testANewReadOrAnotherSelectionsDiffStopsTheHighlightingOfTheDiffItReplaces() async {
        let (store, _, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        holdStyling(gitView)
        let big = bigPatch("a.txt", hunks: 60)
        await answer(diff(of: "a.txt"), with: .text(big))
        await eventually("the rest of the diff did not wait to be highlighted") { gitView.content?.output == big && !self.styling.isEmpty }

        // git prints another diff for the change: the first one's highlighting stops.
        gitView.refresh([.changes])
        await answer(.changes(folder: "/repo"), with: .changes(changes))
        let newer = bigPatch("a.txt", hunks: 60, extra: ["more"])
        await answer(diff(of: "a.txt"), with: .text(newer))
        await eventually("the new read did not stop the highlighting of the diff it replaced") { self.stylingStops == 1 }
        await eventually("the new diff's rest did not wait to be highlighted") { gitView.content?.output == newer && self.styling.count == 2 }

        // Another selection's diff stops the new diff's.
        gitView.perform(.down)
        let small = patch("b.txt", adding: ["two"])
        await answer(diff(of: "b.txt"), with: .text(small))
        await eventually("another selection's diff did not stop the highlighting of the diff it replaced") { self.stylingStops == 2 }
        await eventually("b.txt's diff did not show") { gitView.content?.output == small }
        XCTAssertTrue(styledLines(gitView).allSatisfy { $0 }, "b.txt's diff was not highlighted")
    }

    func testAMoveReadsItsDiffAtOnceAndStopsTheReadOfTheLastOneWhoseAnswerNeverShows() async {
        let (store, link, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        XCTAssertEqual(gitView.level.selection, "change:a.txt")
        await eventually("the first change's diff was not read") { self.held.contains { $0.read == self.diff(of: "a.txt") } }

        gitView.perform(.down)
        XCTAssertEqual(gitView.level.selection, "change:b.txt")
        await yields { link.gitReads.last == diff(of: "b.txt") }
        XCTAssertEqual(link.gitReads.last, diff(of: "b.txt"), "the move's diff was not read in the same turn as the key")
        XCTAssertEqual(stopped, [diff(of: "a.txt")], "the move did not stop the read of the last selection")

        // The stopped read answers anyway: it neither shows nor is kept.
        await answer(diff(of: "a.txt"), with: .text(patch("a.txt", adding: ["stale"])))
        await answer(diff(of: "b.txt"), with: .text(patch("b.txt", adding: ["two"])))
        await eventually("the move's diff did not show") { gitView.content?.output == self.patch("b.txt", adding: ["two"]) }
        gitView.perform(.up)
        XCTAssertEqual(gitView.content?.output, patch("b.txt", adding: ["two"]), "the stopped read's answer was kept")
        await yields { link.gitReads.last == diff(of: "a.txt") }
        XCTAssertEqual(link.gitReads.filter { $0 == diff(of: "a.txt") }.count, 2, "the change was not read again")

        // A branch's history is read in the same turn as the key, and a move off it stops the read.
        gitView.perform(.tab(.branches))
        XCTAssertEqual(gitView.level.selection, "branch:feature")
        gitView.perform(.down)
        XCTAssertEqual(gitView.level.selection, "branch:main")
        let log = GitRead.log(root: "/repo", branch: "main")
        await yields { link.gitReads.last == log }
        XCTAssertEqual(link.gitReads.last, log, "the branch's history was not read in the same turn as the key")
        gitView.perform(.up)
        await yields { stopped.last == log }
        XCTAssertEqual(stopped.last, log, "a move off the branch did not stop the read of its history")
    }

    func testACommitAndABranchsHistoryTheStoreKeepsShowWithNoRead() async {
        let (store, link, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        let commit = GitRead.commit(root: "/repo", sha: "f1f1f1f1"), log = GitRead.log(root: "/repo", branch: "main")
        gitView.perform(.tab(.history))
        await answer(commit, with: .text(""))
        await eventually("the commit's diff did not show") { gitView.content?.id == "commit:f1f1f1f1" }
        gitView.perform(.tab(.branches))
        gitView.perform(.down)
        await answer(log, with: .log(history))
        await eventually("the branch's card did not show its history") { gitView.request()?.id == "branch:main:f1f1f1f1" }

        gitView.perform(.tab(.history))
        XCTAssertEqual(gitView.content?.id, "commit:f1f1f1f1", "the kept commit did not show at once")
        gitView.perform(.tab(.branches))
        XCTAssertEqual(gitView.level.selection, "branch:main")
        XCTAssertEqual(gitView.request()?.id, "branch:main:f1f1f1f1", "the kept history did not show at once")
        let reads = await settled("the reads did not settle") { link.gitReads }
        XCTAssertEqual(reads.filter { $0 == commit }.count, 1, "a kept commit was read again")
        XCTAssertEqual(reads.filter { $0 == log }.count, 1, "a kept branch's history was read again")
    }

    func testAChangeTheStoreKeepsShowsAtOnceThenIsReplacedOnlyWhenGitsOutputDiffersKeepingThePosition() async {
        let (store, link, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        let first = patch("a.txt", adding: ["two"])
        await answer(diff(of: "a.txt"), with: .text(first))
        await eventually("the first diff did not show") { gitView.content?.output == first }

        /// Moves to b.txt and back: a.txt shows what was kept at once, and git is asked again.
        func moveAwayAndBack() async {
            gitView.perform(.down)
            await answer(diff(of: "b.txt"), with: .text(patch("b.txt", adding: ["b"])))
            await eventually("b.txt's diff did not show") { gitView.content?.id == gitView.request()?.id }
            let reads = link.gitReads.count
            gitView.perform(.up)
            XCTAssertEqual(gitView.content?.output, first, "the kept change did not show at once")
            await yields { link.gitReads.count > reads }
            XCTAssertEqual(link.gitReads.last, diff(of: "a.txt"), "the kept change was not read again")
            // The cursor on the added line, to see that it stays.
            gitView.perform(.focusDiff)
            gitView.perform(.down)
            gitView.perform(.focusList)
        }

        await moveAwayAndBack()
        let cursor = gitView.cursor, top = gitView.scrollRow
        XCTAssertNotNil(cursor)
        await answer(diff(of: "a.txt"), with: .text(first))
        // absence: git's same output again changes nothing.
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(gitView.content?.output, first)
        XCTAssertEqual(gitView.cursor, cursor, "the same output moved the cursor")
        XCTAssertEqual(gitView.scrollRow, top, "the same output scrolled the diff")

        await moveAwayAndBack()
        let newer = patch("a.txt", adding: ["two", "three"])
        await answer(diff(of: "a.txt"), with: .text(newer))
        await eventually("git's newer output did not replace the kept diff") { gitView.content?.output == newer }
        XCTAssertEqual(gitView.cursor, cursor, "the newer output moved the cursor")
        XCTAssertEqual(gitView.scrollRow, top, "the newer output scrolled the diff")
    }

    @MainActor private final class Told { var rows: Set<Int> = [] }

    func testMovingTheCursorTellsOnlyTheRowsWhoseSelectionChanged() async {
        let (store, _, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        let output = patch("a.txt", adding: ["two", "three", "four", "five"])
        await answer(diff(of: "a.txt"), with: .text(output))
        await eventually("the diff did not show") { gitView.content?.output == output }
        // Rows: the hunk header, ` one`, `+two` … `+five`, then the whole-file and end-of-file bars.
        let rows = gitView.diffRows.map { gitView.rowSelection($0.id) }
        let told = Told()

        /// The rows told that their part of the selection changed, as their views are; each one's part did change.
        func rowsTold(by change: () -> Void) -> Set<Int> {
            told.rows = []
            for (row, selection) in rows.enumerated() {
                withObservationTracking { _ = (selection.part, selection.side) } onChange: {
                    MainActor.assumeIsolated { _ = told.rows.insert(row) }
                }
            }
            let before = rows.map(\.part)
            change()
            let after = rows.map(\.part)
            XCTAssertEqual(told.rows, Set(rows.indices.filter { before[$0] != after[$0] }), "a row was told of no change")
            return told.rows
        }

        XCTAssertEqual(rowsTold { gitView.perform(.focusDiff) }, [2], "the cursor did not go to the first change alone")
        XCTAssertEqual(rowsTold { gitView.perform(.down) }, [2, 3])
        XCTAssertEqual(rowsTold { gitView.perform(.extend(1)) }, [4], "extending told the rows already selected")
        XCTAssertEqual(rows.map(\.part), [nil, nil, nil, .whole, .whole, nil, nil, nil])
        XCTAssertEqual(rowsTold { gitView.perform(.focusList) }, [3, 4])
        XCTAssertEqual(rowsTold { gitView.perform(.focusDiff) }, [3, 4])
        XCTAssertEqual(rowsTold { gitView.perform(.bottom) }, [3, 4, 5])
        XCTAssertEqual(rows.map(\.part), [nil, nil, nil, nil, nil, .whole, nil, nil])
    }

    func testEnterGivesAChangesDiffTheKeysSoJMovesItsCursorAndNotTheListsSelection() async {
        let (store, _, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        let output = patch("a.txt", adding: ["two", "three"])
        await answer(diff(of: "a.txt"), with: .text(output))
        await eventually("the diff did not show") { gitView.content?.output == output }
        gitView.perform(.enter)
        XCTAssertEqual(gitView.focus, .diff)
        // Rows: the hunk header, ` one`, `+two`, `+three`: the cursor starts on the first change.
        XCTAssertEqual(gitView.cursor?.row, 2)
        gitView.perform(.down)
        XCTAssertEqual(gitView.cursor?.row, 3, "j did not move the diff's cursor")
        XCTAssertEqual(gitView.level.selection, "change:a.txt", "j moved the list's selection")
    }

    func testDInAChangesDiffAsksToDiscardTheCursorsLineAndXDiscardsOnlyThatLine() async {
        let (store, link, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        link.gitWriteAnswer = { _ in "" }
        let output = patch("a.txt", adding: ["two", "three"])
        await answer(diff(of: "a.txt"), with: .text(output))
        await eventually("the diff did not show") { gitView.content?.output == output }
        gitView.perform(.enter)
        gitView.perform(.discard)
        XCTAssertEqual(gitView.menu?.title, "Discard lines")
        XCTAssertEqual(gitView.menu?.subject, .file("a.txt"))
        XCTAssertEqual(gitView.menu?.choices.map(\.title), ["Discard the line"], "lines offer only x")
        XCTAssertTrue(gitView.chooseMenu(key: "x"))
        await eventually("x did not discard") { !link.gitWrites.isEmpty }
        guard case .applyPatch(let root, let mode, let patch, _)? = link.gitWrites.first else {
            return XCTFail("x wrote \(link.gitWrites)")
        }
        XCTAssertEqual(root, "/repo")
        XCTAssertEqual(mode, .discard)
        let changed = patch.split(separator: "\n").filter {
            ($0.hasPrefix("+") || $0.hasPrefix("-")) && !$0.hasPrefix("+++") && !$0.hasPrefix("---")
        }
        XCTAssertEqual(changed.map { String($0.dropFirst()) }, ["two"], "the patch does not take the cursor's line alone: \(patch)")
    }

    func testClosingTheGitViewEndsTheComparison() async {
        let (store, _, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        gitView.perform(.tab(.history))
        gitView.perform(.mark)
        XCTAssertEqual(gitView.base?.id, "commit:f1f1f1f1")
        gitView.close()
        XCTAssertNil(gitView.base)
        gitView.open()
        XCTAssertTrue(gitView.isOpen)
        XCTAssertNil(gitView.base, "the comparison outlived closing the Git View")
    }

    func testHunkKeysMoveTheTopOrTheCursorBetweenHunksAndTheHeaderCountsThem() async {
        let (store, _, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        // Three hunks of 51 lines: their headers are rows 0, 52 and 104, and each one's first change is two rows down.
        let output = bigPatch("a.txt", hunks: 3)
        await answer(diff(of: "a.txt"), with: .text(output))
        await eventually("the diff did not show") { gitView.content?.output == output }
        func position() -> [Int] { [gitView.hunkPosition.current, gitView.hunkPosition.count] }

        XCTAssertEqual(position(), [1, 3])
        var tops: [Int?] = []
        for command in [GitView.Command.nextHunk, .nextHunk, .nextHunk, .previousHunk, .previousHunk, .previousHunk] {
            gitView.perform(command)
            tops.append(gitView.scrollRow)
        }
        XCTAssertEqual(tops, [52, 104, 104, 52, 0, 0], "the hunk keys did not move the top between the hunks")

        gitView.perform(.focusDiff)
        XCTAssertEqual(gitView.cursor?.row, 2)
        var places: [[Int?]] = []
        for command in [GitView.Command.nextHunk, .nextHunk, .previousHunk] {
            gitView.perform(command)
            places.append([gitView.scrollRow, gitView.cursor?.row] + position())
        }
        XCTAssertEqual(places, [[52, 54, 2, 3], [104, 106, 3, 3], [52, 54, 2, 3]],
                       "the hunk keys did not take the cursor to a hunk's first change")
    }

    func testFileKeysMoveTheTopBetweenTheFilesOfACommit() async {
        let (store, _, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        let output = ["a.txt", "b.txt"].map { "diff --git a/\($0) b/\($0)\n--- a/\($0)\n+++ b/\($0)\n@@ -1 +1,2 @@\n one\n+two\n" }
            .joined()
        gitView.perform(.tab(.history))
        await answer(.commit(root: "/repo", sha: "f1f1f1f1"), with: .text(output))
        await eventually("the commit's diff did not show") { gitView.content?.output == output }
        // The card, then each file's bar, hunk header and two lines: the bars are rows 1 and 5.
        var tops: [Int?] = []
        for command in [GitView.Command.nextFile, .nextFile, .nextFile, .previousFile, .previousFile] {
            gitView.perform(command)
            tops.append(gitView.scrollRow)
        }
        XCTAssertEqual(tops, [1, 5, 5, 1, 1])
    }

    func testTheMouseSelectsLinesFromTheNumbersAndCharactersFromTheCode() async {
        let (store, _, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        let output = patch("a.txt", adding: ["two", "three"])
        await answer(diff(of: "a.txt"), with: .text(output))
        await eventually("the diff did not show") { gitView.content?.output == output }
        // The lines report their frames as the view does: one line high each, among the rows.
        let metrics = gitView.textMetrics
        for row in gitView.diffRows where row.isLine {
            gitView.lineFrames[row.id] = CGRect(x: 0, y: CGFloat(row.id) * metrics.lineHeight, width: 800, height: metrics.lineHeight)
        }
        func point(row: Int, column: Double) -> CGPoint {
            CGPoint(x: metrics.codeX + CGFloat(column) * metrics.charWidth, y: (CGFloat(row) + 0.5) * metrics.lineHeight)
        }

        gitView.mouseDown(at: point(row: 2, column: 1.3), row: 2, clicks: 1, extending: false)
        gitView.mouseDragged(to: point(row: 3, column: 3.3))
        gitView.mouseUp()
        XCTAssertEqual(gitView.selectedText, "wo\nthr", "a drag over the code did not select its characters")
        XCTAssertEqual(gitView.rowSelection(3).part, .characters(0..<3))

        gitView.mouseDown(at: CGPoint(x: 4, y: point(row: 2, column: 0).y), row: 2, clicks: 1, extending: false)
        gitView.mouseDragged(to: CGPoint(x: 4, y: point(row: 3, column: 0).y))
        gitView.mouseUp()
        XCTAssertEqual(gitView.selectedText, "two\nthree", "a drag over the line numbers did not select the lines")
        XCTAssertEqual(gitView.rowSelection(3).part, .whole)

        gitView.mouseDown(at: point(row: 3, column: 2.5), row: 3, clicks: 2, extending: false)
        gitView.mouseUp()
        XCTAssertEqual(gitView.selectedText, "three", "a double click did not select the word")
    }

    func testACursorLineScrolledOutOfThePaneIsLeftAndOneInItIsMovedFrom() async {
        let (store, _, gitView) = await openGitView()
        defer { withExtendedLifetime(store) {} }
        let output = bigPatch("a.txt", hunks: 3)
        await answer(diff(of: "a.txt"), with: .text(output))
        await eventually("the diff did not show") { gitView.content?.output == output }
        gitView.perform(.focusDiff)
        XCTAssertEqual(gitView.cursor?.row, 2)
        // The frames are among the rows, which have scrolled up past the cursor's line: the top is the second hunk.
        let height = gitView.textMetrics.lineHeight
        gitView.lineFrames[2] = CGRect(x: 0, y: 2 * height, width: 800, height: height)
        gitView.scrollRow = 52
        gitView.diffOffset = 52 * height
        gitView.perform(.down)
        XCTAssertEqual(gitView.cursor?.row, 54, "j went on from a cursor out of sight")
        // In sight: j goes on from it.
        gitView.lineFrames[54] = CGRect(x: 0, y: 54 * height, width: 800, height: height)
        gitView.perform(.down)
        XCTAssertEqual(gitView.cursor?.row, 55, "j did not go on from the cursor in sight")
    }
}

private extension GitSnapshot {
    func withChanges(_ changes: [GitChange]) -> GitSnapshot {
        var snapshot = self
        snapshot.changes = changes
        return snapshot
    }
}
